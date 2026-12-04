"""Проверка токена сессии AutoGRAPH, который приложение передаёт стенду.

Дешёвый запрос `EnumSchemas?session=<токен>`: токен действителен, если AutoGRAPH вернул список схем, и схема
доступна пользователю, если её id есть в этом списке. Итог кэшируется на FS_AUTH_CACHE_TTL_SECONDS по хэшу
токена (сам токен в памяти кэша не хранится). Недоступность AutoGRAPH не кэшируется и не превращается в 401.
"""

import asyncio
import hashlib
import logging
import time
from collections import OrderedDict
from enum import Enum

import httpx

from ..breaker import BreakerOpen, CircuitBreaker, counts_as_failure
from ..config import Settings
from ..limits import Overloaded, UpstreamLimiter
from ..metrics import Metrics
from .errors import AutoGraphUnavailable, SchemaForbidden, SessionInvalid

from .schema_ids import parse_schema_ids

log = logging.getLogger(__name__)

__all__ = ["AutoGraphSessionChecker", "AutoGraphUnavailable", "SchemaForbidden", "SessionInvalid", "session_key"]


def session_key(session: str, schema_id: str) -> str:
    """Ключ пользователя стенда в кэшах и лимитах — хэш токена и схемы: сам токен в памяти не хранится."""
    return hashlib.sha256(f"{session}\n{schema_id}".encode()).hexdigest()


class _Outcome(Enum):
    OK = "ok"
    INVALID = "invalid"
    FORBIDDEN = "forbidden"


class AutoGraphSessionChecker:
    def __init__(self, settings: Settings, http: httpx.AsyncClient, limiter: UpstreamLimiter, breaker: CircuitBreaker,
                 metrics: Metrics | None = None):
        """[limiter] и [breaker] — общие с AutoGraphClient (один на процесс)."""
        self._settings = settings
        self._http = http
        self._limiter = limiter
        self._breaker = breaker
        self._metrics = metrics or Metrics()
        self._cache: OrderedDict[str, tuple[float, _Outcome]] = OrderedDict()
        self._lock = asyncio.Lock()

    async def verify(self, session: str, schema_id: str) -> None:
        """Ничего не возвращает при успехе; иначе SessionInvalid / SchemaForbidden / AutoGraphUnavailable."""
        key = session_key(session, schema_id)
        outcome = await self._cached(key)
        if outcome is None:
            outcome = await self._check(session, schema_id)
            await self._store(key, outcome)
        if outcome is _Outcome.INVALID:
            raise SessionInvalid()
        if outcome is _Outcome.FORBIDDEN:
            raise SchemaForbidden()

    async def _cached(self, key: str) -> _Outcome | None:
        async with self._lock:
            entry = self._cache.get(key)
            if entry is None:
                return None
            expires, outcome = entry
            if expires <= time.monotonic():
                del self._cache[key]
                return None
            return outcome

    async def _store(self, key: str, outcome: _Outcome) -> None:
        ttl = self._settings.auth_cache_ttl_seconds
        if ttl <= 0:
            return
        async with self._lock:
            self._cache[key] = (time.monotonic() + ttl, outcome)
            self._cache.move_to_end(key)
            while len(self._cache) > self._settings.auth_cache_max_entries:
                self._cache.popitem(last=False)

    async def _check(self, session: str, schema_id: str) -> _Outcome:
        url = self._settings.autograph_base_url.rstrip("/") + "/EnumSchemas"
        timeout = self._settings.autograph_timeout_seconds
        # Проверка сессии идёт до срока любого запроса (в том числе чата) — место ждём не дольше таймаута AutoGRAPH,
        # иначе приложение висело бы, пока все места заняты длинными GetTripTables.
        try:
            async with asyncio.timeout(timeout):
                slot = await self._limiter.acquire()
        except Overloaded:
            log.warning("AutoGRAPH: очередь FS_AUTOGRAPH_QUEUE_MAX заполнена (проверка сессии)")
            raise AutoGraphUnavailable(
                "AutoGRAPH перегружен, повторите через минуту",
                upstream_failure=False,
                reason="autograph_no_slot",
            ) from None
        except TimeoutError:
            log.warning("AutoGRAPH: нет места для проверки сессии за %g с (FS_AUTOGRAPH_CONCURRENCY)", timeout)
            raise AutoGraphUnavailable(reason="autograph_no_slot") from None
        try:
            with self._breaker.attempt() as outcome, self._metrics.upstream("autograph") as call:
                try:
                    resp = await self._http.get(url, params={"session": session}, timeout=timeout)
                except httpx.HTTPError as e:
                    if isinstance(e, httpx.TimeoutException):
                        call.outcome = "timeout"
                    outcome.fail()
                    raise
                call.status(resp.status_code)
                if counts_as_failure(resp.status_code):
                    outcome.fail()
        except BreakerOpen:
            # Недоступность AutoGRAPH не кэшируется и не превращается в 401 — как и при сетевой ошибке.
            raise AutoGraphUnavailable(reason="breaker_autograph") from None
        except httpx.HTTPError as e:
            log.warning("AutoGRAPH: проверка сессии не удалась: %s", type(e).__name__)
            raise AutoGraphUnavailable() from e
        finally:
            slot.release()
        if resp.status_code in (401, 403):
            return _Outcome.INVALID
        if resp.status_code != 200:
            log.warning("AutoGRAPH: EnumSchemas ответил %d", resp.status_code)
            raise AutoGraphUnavailable()
        try:
            schemas = resp.json()
        except ValueError:
            schemas = None
        # С недействительным токеном AutoGRAPH может ответить 200 не со списком — это тоже отказ.
        if not isinstance(schemas, list):
            return _Outcome.INVALID
        ids = parse_schema_ids(schemas)
        return _Outcome.OK if schema_id in ids else _Outcome.FORBIDDEN
