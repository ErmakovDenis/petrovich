"""Клиент стенда fleet_service для бота: ключ бота и id чата в заголовках, стенд сам подставляет сессию AutoGRAPH
пользователя чата (`ml/fleet_service`, api/telegram.py). Ответы — JSON стенда как есть (camelCase)."""

import logging
from datetime import datetime
from typing import Any
from urllib.parse import quote

import httpx

log = logging.getLogger(__name__)

UNAVAILABLE = "Стенд «Петровича» сейчас не отвечает — попробуйте чуть позже."


class StandError(Exception):
    """Отказ стенда: [status] — HTTP-код (None — стенд не ответил), текст — для пользователя."""

    def __init__(self, status: int | None, detail: str):
        super().__init__(detail)
        self.status = status
        self.detail = detail


class Stand:
    def __init__(self, base_url: str, token: str, timeout: float, http: httpx.AsyncClient | None = None):
        """[http] подменяется в тестах (транспорт к приложению стенда)."""
        self._http = http or httpx.AsyncClient()
        self._base = base_url.rstrip("/")
        self._token = token
        self._timeout = timeout

    async def aclose(self) -> None:
        await self._http.aclose()

    async def _call(self, method: str, path: str, chat_id: str | int | None = None,
                    identity_user_id: int | None = None, allow_interrupted: bool = False, **kwargs: Any) -> Any:
        headers = {"Authorization": f"Bearer {self._token}"}
        if chat_id is not None:
            headers["X-Telegram-Chat-Id"] = str(chat_id)
        if identity_user_id is not None:
            headers["X-Telegram-User-Id"] = str(identity_user_id)
            headers["X-Telegram-Chat-Type"] = "private"
        try:
            resp = await self._http.request(method, self._base + path, headers=headers, timeout=self._timeout, **kwargs)
        except httpx.HTTPError as e:
            log.warning("стенд: %s %s не ответил: %s", method, path.split("?")[0], type(e).__name__)
            raise StandError(None, UNAVAILABLE) from e
        if allow_interrupted and resp.status_code == 409:
            try:
                if resp.json().get("state") == "interrupted":
                    return resp.json()
            except (ValueError, AttributeError):
                pass
        if resp.status_code >= 400:
            detail = _detail(resp)
            if resp.status_code >= 500 and not detail:
                detail = UNAVAILABLE
            raise StandError(resp.status_code, detail or f"Стенд ответил {resp.status_code}")
        return resp.json() if resp.content else None

    async def personal(self, chat_id: int, method: str, path: str, **kwargs: Any) -> Any:
        if chat_id <= 0:
            raise StandError(403, "Личная история доступна только в личном чате")
        return await self._call(method, path, chat_id, identity_user_id=chat_id, **kwargs)

    # --- подключение и подписка ---

    async def connect(self, chat_id: int, code: str, title: str | None = None) -> dict:
        return await self._call("POST", "/v1/telegram/bot/connect",
                                json={"chatId": str(chat_id), "code": code, "title": title})

    async def pair_code(self, chat_id: int, title: str | None = None) -> dict:
        return await self._call("POST", "/v1/telegram/bot/pair-code", json={"chatId": str(chat_id), "title": title})

    async def me(self, chat_id: int) -> dict:
        return await self._call("GET", "/v1/telegram/me", chat_id)

    async def schemas(self, chat_id: int) -> dict:
        return await self._call("GET", "/v1/telegram/me/schemas", chat_id)

    async def set_schema(self, chat_id: int, schema_id: str) -> dict:
        return await self._call("POST", "/v1/telegram/me/schema", chat_id, json={"schemaId": schema_id})

    async def set_subscription(self, chat_id: int, subscription: dict) -> dict:
        return await self._call("PUT", "/v1/telegram/me/subscription", chat_id, json=subscription)
    async def unlink(self, chat_id: int) -> None:
        await self._call("DELETE", "/v1/telegram/me", chat_id)

    async def outbox(self) -> dict:
        return await self._call("POST", "/v1/telegram/bot/outbox")

    # --- отдельная персональная привязка: обычное подключение к схеме не даёт этих полномочий ---

    async def identity_code(self, chat_id: int, user_id: int) -> dict:
        return await self._call("POST", "/v2/identity/telegram/pair-code", json={
            "chatId": str(chat_id), "telegramUserId": str(user_id), "chatType": "private",
        })

    async def identity_me(self, chat_id: int, user_id: int) -> dict:
        return await self._call("GET", "/v2/identity/telegram/me", chat_id, identity_user_id=user_id)

    async def identity_unlink(self, chat_id: int, user_id: int) -> None:
        await self._call("DELETE", "/v2/identity/telegram/me", chat_id, identity_user_id=user_id)

    # --- аномалии и решения ---

    async def problems(self, chat_id: int, limit: int | None = None) -> dict:
        """Ждущие решения по настройкам списков чата; без [limit] — сколько строк выбрал пользователь."""
        return await self._call("GET", "/v1/telegram/me/problems", chat_id,
                                params={"limit": limit} if limit is not None else None)

    async def report(self, chat_id: int, kind: str = "daily") -> dict:
        """Доклад за сутки (daily) или сводка за прошлую неделю (weekly) сейчас."""
        return await self._call("GET", "/v1/telegram/me/report", chat_id, params={"kind": kind})

    async def events(self, chat_id: int, start: datetime, end: datetime, offset: int, page: int = 500,
                     most: int = 5000) -> list[dict]:
        """Все события машин пользователя, пересекающиеся с периодом (местное время), с решениями — для выгрузки."""
        items: list[dict] = []
        while len(items) < most:
            data = await self._call("GET", "/v1/anomalies", chat_id, params={
                "utcOffsetMinutes": offset, "from": f"{start:%Y-%m-%dT%H:%M}", "to": f"{end:%Y-%m-%dT%H:%M}",
                "limit": page, "offset": len(items)})
            items += data["items"]
            if len(items) >= data["total"] or not data["items"]:
                break
        return items

    async def telemetry(self, chat_id: int, vehicle_id: str, start: datetime, end: datetime, offset: int) -> dict:
        """VehicleTelemetry машины за период (местное время): интервалы и значения параметров."""
        return await self._call("GET", "/v1/telemetry", chat_id, params={
            "vehicleId": vehicle_id, "from": f"{start:%Y-%m-%dT%H:%M}", "to": f"{end:%Y-%m-%dT%H:%M}",
            "utcOffsetMinutes": offset})

    async def anomaly(self, chat_id: int, anomaly_id: str, offset: int) -> dict:
        return await self._call("GET", f"/v1/anomalies/{_segment(anomaly_id)}", chat_id,
                                params={"utcOffsetMinutes": offset})

    async def resolve(self, chat_id: int, anomaly_id: str, resolution: str | None, reason: str | None,
                      offset: int) -> dict:
        return await self._call("POST", f"/v1/anomalies/{_segment(anomaly_id)}/resolve", chat_id,
                                json={"resolution": resolution, "reason": reason, "utcOffsetMinutes": offset})

    async def archive(self, chat_id: int, before: datetime, offset: int, resolution: str = "CONFIRMED",
                      reason: str | None = None) -> dict:
        """Закрыть открытые события старше [before] (местное время) — вкладка «Закрыты»."""
        return await self._call("POST", "/v1/anomalies/archive", chat_id, json={
            "before": f"{before:%Y-%m-%dT%H:%M}", "utcOffsetMinutes": offset,
            "resolution": resolution, "reason": reason,
        })

    # --- ассистент и письма ---

    async def chat(self, chat_id: int, messages: list[dict], offset: int, anomaly_id: str | None = None) -> dict:
        body: dict[str, Any] = {"messages": messages, "utcOffsetMinutes": offset, "allowEmail": True}
        if anomaly_id:
            body["anomalyId"] = anomaly_id
        return await self._call("POST", "/v1/chat", chat_id, json=body)

    async def send_email(self, chat_id: int, draft_id: str) -> dict:
        return await self._call("POST", f"/v1/emails/{_segment(draft_id)}/confirm", chat_id, json={})

    async def cancel_email(self, chat_id: int, draft_id: str) -> dict:
        return await self._call("POST", f"/v1/emails/{_segment(draft_id)}/cancel", chat_id, json={})


def _segment(value: str) -> str:
    return quote(value, safe="")


def _detail(resp: httpx.Response) -> str:
    try:
        detail = resp.json().get("detail")
    except (ValueError, AttributeError):
        return ""
    return detail if isinstance(detail, str) else ""
