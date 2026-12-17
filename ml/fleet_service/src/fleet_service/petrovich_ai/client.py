"""Клиент ленты событий API Антифрод «Petrovich AI» (`GET /api/v1/anomaly-events`): готовые аномалии парка
за даты, страницы по 200 (потолок 2000 на проверку).

Авторизация по контракту сервиса: вход `POST /api/v1/auth/login` (логин/пароль) выдаёт cookie-сессию
(`petrovich_session`, 30 дней); лента и остальные пути принимают только её, HTTP Basic больше не работает.
Сессия хранится в клиенте и обновляется повторным входом при 401 (истекла или отозвана). Креды только в
FS_PETROVICH_AI_*.

Сбой не ломает проверку: любая ошибка (сеть, таймаут, не 2xx, ответ не по контракту) — events() вернёт None,
и вызывающий выбирает кэш API или общие правила по fallbackRules. Креды в логи не пишутся.
"""

import asyncio
import logging
from datetime import date
from typing import Any

import httpx

from ..config import Settings

log = logging.getLogger(__name__)

EVENTS_PAGE = 200
# Потолок на случай огромной ленты: проверка не должна завалить стенд тысячами записей.
EVENTS_MAX = 2000


class PetrovichAiClient:
    def __init__(self, settings: Settings, http: httpx.AsyncClient):
        self._settings = settings
        self._http = http
        # Cookie-сессия (значение petrovich_session); None — вход не выполнен или сессия отклонена (401).
        self._session: str | None = None
        # Параллельные схемы фона не должны одновременно логиниться и затирать cookie.
        self._lock = asyncio.Lock()

    @property
    def enabled(self) -> bool:
        s = self._settings
        return bool(
            s.petrovich_ai_url.strip() and s.petrovich_ai_user.strip()
            and s.petrovich_ai_password is not None and s.petrovich_ai_password.get_secret_value()
        )

    async def events(self, date_from: date, date_to: date) -> list[dict[str, Any]] | None:
        """Все события ленты за даты; None — сервис недоступен или ответ не по контракту (вызывающий уходит
        в обычный путь)."""
        if not self.enabled:
            return None
        try:
            async with self._lock:
                if self._session is None and not await self._login():
                    return None
                return await self._pages(date_from, date_to)
        except (httpx.HTTPError, ValueError):
            log.warning("petrovich ai: лента событий не ответила", exc_info=True)
            return None

    async def _pages(self, date_from: date, date_to: date) -> list[dict[str, Any]] | None:
        """Страницы ленты с текущей сессией; при 401 — один повторный вход и запрос заново.
        Вызывать под self._lock."""
        items = await self._fetch(date_from, date_to)
        if items is not None or self._session is not None:
            return items
        # Сессия истекла между проверкой и запросом (или отозвана): входим заново, повторяем один раз.
        self._session = None
        if not await self._login():
            return None
        return await self._fetch(date_from, date_to)

    async def _fetch(self, date_from: date, date_to: date) -> list[dict[str, Any]] | None:
        s = self._settings
        items: list[dict[str, Any]] = []
        offset = 0
        while True:
            resp = await self._http.get(
                s.petrovich_ai_url.rstrip("/") + "/api/v1/anomaly-events",
                params={"date_from": date_from.isoformat(), "date_to": date_to.isoformat(),
                        "limit": EVENTS_PAGE, "offset": offset, "synthetic": "exclude"},
                headers={"Cookie": f"petrovich_session={self._session or ''}"},
                timeout=s.petrovich_ai_timeout_seconds,
            )
            if resp.status_code == 401:
                log.warning("petrovich ai: сессия ленты отклонена (401)")
                self._session = None
                return None
            if resp.status_code != 200:
                log.warning("petrovich ai: лента событий ответила %d", resp.status_code)
                return None
            data = resp.json()
            page = data.get("items") if isinstance(data, dict) else None
            total = data.get("total") if isinstance(data, dict) else None
            if (not isinstance(page, list) or type(total) is not int or total < 0
                    or any(not isinstance(item, dict) for item in page)):
                log.warning("petrovich ai: ответ ленты не по контракту")
                return None
            items += page
            offset += len(page)
            if offset >= total:
                return items
            if not page or offset >= EVENTS_MAX:
                log.warning("petrovich ai: лента получена не полностью (%d из %d)", offset, total)
                return None

    async def _login(self) -> bool:
        """Вход по логину/паролю; False — креды не приняты или сервис не ответил (проверка уходит в резерв)."""
        s = self._settings
        try:
            resp = await self._http.post(
                s.petrovich_ai_url.rstrip("/") + "/api/v1/auth/login",
                json={"username": s.petrovich_ai_user.strip(),
                      "password": s.petrovich_ai_password.get_secret_value()},
                timeout=s.petrovich_ai_timeout_seconds,
            )
        except httpx.HTTPError:
            log.warning("petrovich ai: вход не выполнен — сервис не ответил", exc_info=True)
            return False
        if resp.status_code != 200:
            log.warning("petrovich ai: вход не выполнен, сервис ответил %d", resp.status_code)
            return False
        session = resp.cookies.get("petrovich_session")
        if not session:
            log.warning("petrovich ai: вход выполнен, но сессия (petrovich_session) не выдана")
            return False
        self._session = session
        return True
