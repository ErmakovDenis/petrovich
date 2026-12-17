"""Проверка машины за период: готовые инциденты Petrovich AI, в резерве — телеметрия, правила и аналитика.

`POST /v1/anomalies/check` результат не сохраняет; проверку с сохранением (store/scan.py) делает тот же код на
канонической сетке. Сбой или неготовность аналитики не ломает проверку по правилам: статус каждого сервиса аналитики
возвращается вместе с аномалиями.
"""

import asyncio
import logging
import time
from dataclasses import dataclass
from datetime import datetime, timedelta

from ..analytics.client import AnalyticsClient, AnalyticsStatus
from ..petrovich_ai.client import PetrovichAiClient
from ..petrovich_ai.mapping import match_vehicle, to_anomaly
from ..config import Settings
from ..schemas.anomalies import Analytics, CheckResponse
from ..schemas.contract import VehicleTelemetry
from ..schemas.store import FeedSource
from ..store.repository import AnomalyRepository, Detection, now_ms, to_utc
from ..telemetry.mapper import BuildResult
from ..telemetry.service import TelemetryService
from . import baseline

log = logging.getLogger(__name__)


@dataclass
class CheckResult:
    response: CheckResponse
    telemetry: BuildResult
    # Конец эпизода по id аномалии правил (rules.baseline.Episode); у аналитики эпизода нет — конец = начало.
    ends: dict[str, datetime]


class AnomalyCheckService:
    def __init__(self, settings: Settings, telemetry: TelemetryService, analytics: AnalyticsClient,
                 ai: PetrovichAiClient | None = None, store: AnomalyRepository | None = None):
        self._settings = settings
        self._telemetry = telemetry
        self._analytics = analytics
        self._ai = ai
        self._store = store

    async def check(
        self, session: str, schema_id: str, vehicle_id: str, from_: datetime, to: datetime, utc_offset_minutes: int,
        bucket: timedelta | None = None, *, prefer_feed: bool = True, feed_only: bool = False,
    ) -> CheckResult:
        """[bucket] — шаг интервалов; [feed_only] запрещает любые детекторы и резервные источники."""
        started = time.monotonic()
        # Разовая проверка и check_vehicle используют ту же основную ленту, что /scan и фон.
        # Резервный проход /scan явно отключает повторное обращение к API.
        if feed_only or (prefer_feed and self._ai is not None and self._ai.enabled):
            self._telemetry.check_period(from_, to)
            target = await self._telemetry.vehicle(session, schema_id, vehicle_id)
            visible = await self._telemetry.vehicles(session, schema_id)
            shift = timedelta(minutes=utc_offset_minutes)
            events = await self._ai.events(
                min(from_.date(), (from_ - shift).date()),
                max(to.date(), (to - shift).date()),
            ) if self._ai is not None and self._ai.enabled else None
            if events is not None:
                anomalies, ends, detections = [], {}, []
                for raw in events:
                    vehicle = match_vehicle(str(raw.get("vehicle") or ""), visible,
                                            plate=raw.get("plate") if isinstance(raw.get("plate"), str) else None)
                    if vehicle is None or vehicle.id != vehicle_id:
                        continue
                    mapped = to_anomaly(raw, vehicle, utc_offset_minutes)
                    if mapped is not None and from_ <= mapped[1] <= to:
                        anomaly, start, end = mapped
                        anomalies.append(anomaly)
                        ends[anomaly.id] = end
                        detections.append(Detection(anomaly, to_utc(start, utc_offset_minutes),
                                                    to_utc(end, utc_offset_minutes), raw))
                if feed_only and self._store is not None:
                    saved = await self._store.save(schema_id, detections)
                    records = {record.id: record for record, _ in saved}
                    anomalies = [record.to_api(utc_offset_minutes) for record in records.values()]
                    ends = {record.id: record.end_utc + shift for record in records.values()}
                    _, _, fallback = await self._store.feed_state(schema_id)
                    await self._store.set_feed_state(schema_id, FeedSource.API, api_updated_at=now_ms(),
                                                     fallback_rules=fallback)
                status = AnalyticsStatus(status="ok", detail="Источник: API Петрович AI")
                return CheckResult(CheckResponse(
                    vehicle_id=vehicle_id, anomalies=anomalies, rules_anomalies=0,
                    analytics=Analytics(predictive=status, antifraud=AnalyticsStatus(
                        status="ok", detail="Источник: API Петрович AI", anomalies_found=len(anomalies),
                    )), models_ready=True,
                ), BuildResult(VehicleTelemetry(vehicle=target, from_=from_, to=to)), ends)
            if feed_only:
                status = AnalyticsStatus(status="unavailable", detail="API команды аналитики недоступен или не настроен")
                return CheckResult(CheckResponse(
                    vehicle_id=vehicle_id, anomalies=[], rules_anomalies=0,
                    analytics=Analytics(predictive=status, antifraud=status), models_ready=False,
                ), BuildResult(VehicleTelemetry(vehicle=target, from_=from_, to=to)), {})
        loaded = await self._telemetry.telemetry(
            session, schema_id, vehicle_id, from_, to, utc_offset_minutes, bucket
        )
        telemetry = loaded.telemetry
        episodes = baseline.detect_episodes(telemetry, self._settings.rules)
        rules = [e.anomaly for e in episodes]
        payload = self._analytics.payload(telemetry)
        # Результат аналитики кэшируется по ключу телеметрии и с её сроком: закрытым считается период, закрытый уже
        # при загрузке этих данных (иначе результат по неполным данным прожил бы 6 ч).
        cache = (self._telemetry.cache_key(schema_id, vehicle_id, from_, to, utc_offset_minutes, bucket),
                 self._telemetry.cache_ttl(loaded.closed))
        predictive, antifraud = await asyncio.gather(
            self._analytics.run("predictive", payload, cache), self._analytics.run("antifraud", payload, cache)
        )
        # Как CompositeAnomalyDetector(ml, правила): порядок детекторов и без повторов по id.
        merged, seen = [], set()
        for a in [*predictive.anomalies, *antifraud.anomalies, *rules]:
            if a.id not in seen:
                seen.add(a.id)
                merged.append(a)
        response = CheckResponse(
            vehicle_id=telemetry.vehicle.id,
            anomalies=merged,
            rules_anomalies=len(rules),
            analytics=Analytics(predictive=predictive, antifraud=antifraud),
            models_ready=predictive.status == "ok" and antifraud.status == "ok",
        )
        log.info(
            "проверка: схема %s, машина %s, %s — %s: правила %d, аналитика %s/%s, всего %d, %.1f с",
            schema_id, vehicle_id, from_, to, len(rules), predictive.status, antifraud.status, len(merged),
            time.monotonic() - started,
        )
        return CheckResult(response, loaded, {e.anomaly.id: e.end for e in episodes})
