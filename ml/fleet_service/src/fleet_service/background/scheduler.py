"""Фоновая проверка на стенде: раз в FS_BACKGROUND_INTERVAL_MINUTES проверяет с сохранением каждую схему, где
приложение выдало доступ, за последние FS_BACKGROUND_WINDOW_HOURS — без телефона.

Одна схема проверяется один раз, сколько бы пользователей и устройств её ни открывали:
- доступы схемы группируются по пользователю (логину): от каждого пользователя берётся один рабочий доступ, самый
  свежий, — EnumDevices показывает, какие машины ему видны (видимость у пользователей схемы может различаться);
- каждая машина проверяется один раз, с доступом первого пользователя, которому она видна. Тяжёлые запросы
  (EnumParameters, GetTripTables) не удваиваются, лёгкий EnumDevices — по одному на пользователя.
Параллельно — не больше FS_BACKGROUND_CONCURRENCY машин по всем схемам; в общих пределах FS_AUTOGRAPH_CONCURRENCY и
FS_PREDICTIVE_CONCURRENCY фоновая проверка занимает не больше половины мест и пропускает запросы пользователей вперёд.

Токен истёк: с паролем (согласие пользователя) стенд входит сам, без пароля доступ ждёт нового токена от
приложения. Отметка последней проверки схемы двигается, только если ответила хотя бы одна машина (как
AnomalyScanner в приложении), иначе сводка сообщит «всё в порядке» при недоступном источнике.
"""

import asyncio
import logging
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import UTC, datetime, time as datetime_time, timedelta

from ..autograph.client import AutoGraphClient
from ..autograph.errors import AutoGraphUnavailable, LoginRejected, SessionInvalid
from ..config import Settings
from ..limits import Limits, background_priority
from ..schemas.contract import Vehicle
from ..schemas.store import FeedSource
from ..store.repository import AnomalyRepository, to_local
from ..store.scan import FeedEvents, ScanService, error_text
from ..telemetry.service import TelemetryService
from ..telemetry.widgets import aggregate
from .access import AccessRepository, Grant, now_ms

log = logging.getLogger(__name__)

TOKEN_EXPIRED = "Сессия AutoGRAPH истекла — фоновая проверка возобновится, когда приложение обновит доступ"
PASSWORD_REJECTED = "AutoGRAPH не принял сохранённый пароль — пароль удалён со стенда, разрешите вход заново"


def utc_now() -> datetime:
    return datetime.now(UTC).replace(tzinfo=None)


@dataclass
class SchemaRun:
    """Итог фоновой проверки схемы."""

    schema_id: str
    vehicles: int = 0
    failed: int = 0
    new: int = 0
    # Доступов, с которыми удалось войти, из всех доступов схемы.
    usable: int = 0
    grants: int = 0
    marked: bool = False
    errors: list[str] = field(default_factory=list)


@dataclass(frozen=True)
class _Owner:
    grant: Grant
    session: str


class BackgroundScanner:
    def __init__(self, settings: Settings, telemetry: TelemetryService, client: AutoGraphClient, scans: ScanService,
                 store: AnomalyRepository, access: AccessRepository, limits: Limits | None = None,
                 clock: Callable[[], datetime] = utc_now):
        """[clock] — текущее время UTC без пояса (в тестах — подставное). [limits] — чтобы не стартовать
        GetTripTables, пока интерактив ждёт слот AutoGRAPH / телеметрии."""
        self._settings = settings
        self._telemetry = telemetry
        self._client = client
        self._scans = scans
        self._store = store
        self._access = access
        self._limits = limits
        self.clock = clock
        self._limit = asyncio.Semaphore(settings.background_concurrency)
        self._running = asyncio.Lock()

    def _defer_heavy(self) -> bool:
        return self._limits is not None and self._limits.defer_background_heavy()

    async def run_forever(self) -> None:
        interval = self._settings.background_interval_minutes * 60
        log.info("фоновая проверка: каждые %s мин, окно %d ч", self._settings.background_interval_minutes,
                 self._settings.background_window_hours)
        while True:
            started = time.monotonic()
            try:
                await self.run_once()
            except Exception:  # noqa: BLE001 — сбой одного прохода не останавливает расписание
                log.exception("фоновая проверка: проход прерван")
            await asyncio.sleep(max(0.0, interval - (time.monotonic() - started)))

    async def run_once(self) -> list[SchemaRun]:
        """Один проход по всем схемам. Если предыдущий проход ещё идёт — пропуск (пустой список)."""
        if self._running.locked():
            log.warning("фоновая проверка: предыдущий проход ещё идёт — пропуск")
            return []
        # Запросы к AutoGRAPH и аналитике прохода — фоновые: уступают запросам пользователей (limits.UpstreamLimiter).
        with background_priority():
            return await self._run_once()

    async def _run_once(self) -> list[SchemaRun]:
        async with self._running:
            s = self._settings
            day_ms = 24 * 3600 * 1000
            removed = await self._access.purge_stale(now_ms() - s.background_access_ttl_days * day_ms)
            if removed:
                log.info("фоновая проверка: удалено доступов, не подтверждённых %d дн.: %d",
                         s.background_access_ttl_days, removed)
            await self._access.purge_claims(now_ms() - s.store_retention_days * day_ms)
            # Один ответ ленты API 1 курса на все схемы этого тика.
            self._scans.begin_background_pass()
            try:
                by_schema: dict[str, list[Grant]] = {}
                for g in await self._access.usable():
                    by_schema.setdefault(g.schema_id, []).append(g)
                runs = list(await asyncio.gather(*(self._schema(k, v) for k, v in sorted(by_schema.items()))))
            finally:
                self._scans.end_background_pass()
            await self._store.purge_if_due(self.clock())
            return runs

    async def _schema(self, schema_id: str, grants: list[Grant]) -> SchemaRun:
        run = SchemaRun(schema_id, grants=len(grants))
        # Самый свежий доступ пользователя первым: его токен вероятнее жив.
        by_user: dict[str, list[Grant]] = {}
        for g in sorted(grants, key=lambda g: g.refreshed_at, reverse=True):
            by_user.setdefault(g.user_key, []).append(g)
        owners: dict[str, _Owner] = {}
        vehicles: dict[str, Vehicle] = {}
        used: list[str] = []
        for user_grants in by_user.values():
            for g in user_grants:
                opened = await self._open(g)
                if opened is None:
                    continue
                session, opened_vehicles = opened
                run.usable += 1
                used.append(g.device_id)
                for v in opened_vehicles:
                    owners.setdefault(v.id, _Owner(g, session))
                    vehicles.setdefault(v.id, v)
                break
        if not used:
            run.errors.append("нет действующего доступа к AutoGRAPH")
            log.warning("фоновая проверка: схема %s — нет действующего доступа (доступов %d)", schema_id, len(grants))
            return run
        # Доступ жив, но машин в схеме нет (другая колонна / пустой EnumDevices) — отметить и выйти.
        if not owners:
            await self._store.mark_scan(schema_id)
            run.marked = True
            await self._access.mark(used, ok=True, schema_id=schema_id)
            log.info("фоновая проверка: схема %s — машин нет", schema_id)
            return run

        # Источник — лента API Антифрод одним запросом; при сбое — кэш API или правила по последнему
        # предпочтению пользователя (fallback_rules в ai_feed_state).
        offset = next(iter(o.grant.utc_offset_minutes for o in owners.values()))
        to = to_local(self.clock(), offset)
        f, t = self._scans.canonical_period(to - timedelta(hours=self._settings.background_window_hours), to, offset)
        feed = await self._scans.ai_events(f, t, offset, list(vehicles.values()))
        _, _, prefer_rules = await self._store.feed_state(schema_id)
        ai_on = self._scans.ai_configured
        use_rules = feed is None and (not ai_on or prefer_rules)
        if feed is not None:
            await self._store.set_feed_state(schema_id, FeedSource.API, api_updated_at=now_ms(),
                                            fallback_rules=prefer_rules)
        elif ai_on and prefer_rules:
            await self._store.set_feed_state(schema_id, FeedSource.RULES, fallback_rules=True,
                                            keep_api_updated_at=True)
        elif ai_on:
            _, api_at, _ = await self._store.feed_state(schema_id)
            source = FeedSource.API_CACHE if api_at is not None else FeedSource.UNAVAILABLE
            await self._store.set_feed_state(schema_id, source, fallback_rules=False, keep_api_updated_at=True)
            await self._access.mark(used, ok=True, schema_id=schema_id)
            log.info("фоновая проверка: схема %s — лента недоступна, %s (машин не перепроверяем правилами)",
                     schema_id, source.value)
            return run
        else:
            await self._store.set_feed_state(schema_id, FeedSource.RULES, fallback_rules=prefer_rules,
                                            keep_api_updated_at=True)

        results = await asyncio.gather(
            *(self._vehicle(schema_id, vid, o, feed, use_rules=use_rules) for vid, o in owners.items())
        )
        run.vehicles = len(results)
        run.failed = sum(isinstance(r, str) for r in results)
        run.new = sum(r for r in results if isinstance(r, int))
        run.errors += [r for r in results if isinstance(r, str)]
        ok = run.vehicles > run.failed
        if not owners or ok:
            await self._store.mark_scan(schema_id)
            run.marked = True
            await self._access.mark(used, ok=True, schema_id=schema_id)
        else:
            await self._access.mark(used, ok=False, error=f"AutoGRAPH не ответил ни по одной машине: {run.errors[0]}",
                                    schema_id=schema_id)
        log.info("фоновая проверка: схема %s, пользователей %d, машин %d, с ошибкой %d, новых аномалий %d%s",
                 schema_id, len(used), run.vehicles, run.failed, run.new,
                 "" if run.marked else " — отметка проверки не сдвинута")
        return run

    async def _open(self, g: Grant) -> tuple[str, list[Vehicle]] | None:
        """Рабочий токен доступа и машины пользователя; None — войти не удалось (причина — в доступе)."""
        if g.token:
            try:
                # Мимо кэша машин: кэш мог пережить токен, и тогда истёкший токен прошёл бы проверку, а машины — нет.
                return g.token, await self._telemetry.fresh_vehicles(g.token, g.schema_id)
            except SessionInvalid:
                lived = (now_ms() - g.token_since) / 3_600_000 if g.token_since else None
                # Для оценки срока жизни токена (ml/docs/assistant-server-plan.md, шаг 5): от выдачи стенду до отказа.
                log.info("фоновая проверка: токен устройства %s истёк, стенд знал его %s", _short(g.device_id),
                         f"{lived:.1f} ч" if lived is not None else "неизвестно сколько")
                await self._access.drop_token(g.device_id, None if g.password else TOKEN_EXPIRED)
            except AutoGraphUnavailable as e:
                await self._access.mark([g.device_id], ok=False, error=str(e), schema_id=g.schema_id)
                return None
        if not g.password or not g.user_name:
            return None
        try:
            token = await self._client.login(g.user_name, g.password, g.utc_offset_minutes)
            vehicles = await self._telemetry.fresh_vehicles(token, g.schema_id)
        except LoginRejected:
            log.warning("фоновая проверка: устройство %s — AutoGRAPH не принял сохранённый пароль, пароль удалён",
                        _short(g.device_id))
            await self._access.drop_password(g.device_id, PASSWORD_REJECTED)
            return None
        except (SessionInvalid, AutoGraphUnavailable) as e:
            await self._access.mark([g.device_id], ok=False, error=str(e), schema_id=g.schema_id)
            return None
        log.info("фоновая проверка: устройство %s — стенд вошёл в AutoGRAPH по сохранённому паролю", _short(g.device_id))
        await self._access.set_token(g.device_id, token)
        return token, vehicles

    async def _vehicle(self, schema_id: str, vehicle_id: str, owner: _Owner,
                       feed: FeedEvents | None, *, use_rules: bool) -> int | str:
        """Новых аномалий машины или текст ошибки. [feed] — события ленты API; иначе при [use_rules] —
        обычная проверка (правила + аналитика)."""
        offset = owner.grant.utc_offset_minutes
        to = to_local(self.clock(), offset)
        from_ = to - timedelta(hours=self._settings.background_window_hours)
        async with self._limit:
            try:
                if feed is not None:
                    result = await self._scans.scan_vehicle_feed(schema_id, vehicle_id, feed.get(vehicle_id, []),
                                                                 offset)
                elif use_rules:
                    # Интерактив впереди: не копить GetTripTables, пока ждут пользователи.
                    if self._defer_heavy():
                        log.info("фоновая проверка: машина %s — GetTripTables отложен (очередь AutoGRAPH/телеметрии)",
                                 vehicle_id)
                        return f"машина {vehicle_id}: отложено — занят интерактив"
                    f, t = self._scans.canonical_period(from_, to, offset)
                    result = await self._scans.scan_vehicle(owner.session, schema_id, vehicle_id, f, t, offset)
                else:
                    return 0
                await self._update_widget_stats(schema_id, vehicle_id, owner, to)
                return len(result.new_ids)
            except SessionInvalid:
                return f"машина {vehicle_id}: сессия AutoGRAPH истекла во время проверки"
            except Exception as e:  # noqa: BLE001 — сбой одной машины не прерывает проверку остальных
                return f"машина {vehicle_id}: {error_text(e)}"

    async def _update_widget_stats(self, schema_id: str, vehicle_id: str, owner: _Owner, now_local: datetime) -> None:
        if self._defer_heavy():
            log.info("фоновая проверка: виджеты %s — GetTripTables отложен (очередь AutoGRAPH/телеметрии)", vehicle_id)
            return
        today = now_local.date()
        # Как TimeRange.MAX_DAYS / FS_TELEMETRY_MAX_PERIOD_HOURS: чтобы «свой период» на главной имел данные.
        history_days = max(1, self._settings.telemetry_max_period_hours // 24)
        first = today - timedelta(days=history_days - 1)
        existing = await self._store.widget_stats(schema_id, first.isoformat(), today.isoformat())
        known = {item.day for item in existing if item.vehicle.id == vehicle_id}

        async def _load_and_save(range_from: datetime, range_to: datetime, day_list: list) -> None:
            loaded = await self._telemetry.telemetry(
                owner.session, schema_id, vehicle_id, range_from, range_to, owner.grant.utc_offset_minutes,
            )
            stats = [
                aggregate(
                    loaded.telemetry,
                    datetime.combine(day, datetime_time()),
                    datetime.combine(day + timedelta(days=1), datetime_time()),
                )
                for day in day_list
            ]
            await self._store.save_widget_stats(schema_id, stats)

        # Всегда пересчитываем последние ~14 дней (в т.ч. уже в БД): иначе после смены формулы
        # расхода (level-drop) старые строки с UpVol/DnVol остаются и раздувают виджеты.
        refresh_days = 14
        refresh: list = []
        cursor = today
        while cursor >= first and len(refresh) < refresh_days:
            refresh.append(cursor)
            cursor -= timedelta(days=1)
        chunk_size = 7
        for i in range(0, len(refresh), chunk_size):
            chunk = refresh[i:i + chunk_size]
            start_day, end_day = min(chunk), max(chunk)
            range_to = now_local if end_day == today else datetime.combine(end_day + timedelta(days=1), datetime_time())
            await _load_and_save(
                datetime.combine(start_day, datetime_time()),
                range_to,
                sorted(chunk),
            )
        known.update(refresh)

        # Дальше — только дырки старше окна refresh (от новых к старым), до 14 за проход.
        missing: list = []
        cursor = today - timedelta(days=refresh_days)
        while cursor >= first:
            if cursor not in known:
                missing.append(cursor)
            cursor -= timedelta(days=1)
        missing = missing[:14]
        for i in range(0, len(missing), chunk_size):
            chunk = missing[i:i + chunk_size]
            start_day, end_day = min(chunk), max(chunk)
            await _load_and_save(
                datetime.combine(start_day, datetime_time()),
                datetime.combine(end_day + timedelta(days=1), datetime_time()),
                sorted(chunk),
            )


def _short(device_id: str) -> str:
    """Начало id устройства для логов: достаточно, чтобы отличить, и не годится для отзыва чужого доступа."""
    return device_id[:6] + "…"
