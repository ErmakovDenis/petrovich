"""Последнее местоположение ТС из AutoGRAPH GetOnlineInfo (ROnlineInfo).

Контракт: http://oldwiki.tk-chel.ru/index.php/AutoGRAPH.NET_Service_GetOnlineInfo
JSON бывает словарём `{id: ROnlineInfo|null}` или массивом `[{Key, Value}, …]`; DT — UTC
(ISO или `/Date(ms)/`).
"""

from __future__ import annotations

import re
from datetime import UTC, datetime, timedelta
from enum import Enum
from typing import Any

from ..schemas.contract import CamelModel

_DOTNET_DATE = re.compile(r"/Date\((-?\d+)(?:[+-]\d{4})?\)/")


class OnlineState(str, Enum):
    PARK = "PARK"
    MOVE = "MOVE"
    FLIGHT = "FLIGHT"


class GeoPoint(CamelModel):
    lat: float
    lng: float


class VehicleOnlineInfo(CamelModel):
    id: str
    name: str | None = None
    position: GeoPoint | None = None
    # Время последних координат, местное без пояса (как остальной контракт стенда).
    at: datetime | None = None
    state: OnlineState | None = None
    speed_kmh: float | None = None
    # Азимут в градусах; None — недостоверно (у AutoGRAPH course == -1).
    course: float | None = None
    address: str | None = None
    last_coords_at: datetime | None = None
    last_data_at: datetime | None = None


class FleetOnlineResponse(CamelModel):
    updated_at: datetime
    vehicles: list[VehicleOnlineInfo]


def parse_dotnet_or_iso(value: Any) -> datetime | None:
    """UTC без пояса из ISO или `/Date(ms)/`."""
    if value is None:
        return None
    if isinstance(value, (int, float)):
        return datetime.fromtimestamp(float(value) / 1000.0, UTC).replace(tzinfo=None)
    if not isinstance(value, str):
        return None
    text = value.strip()
    if not text:
        return None
    m = _DOTNET_DATE.fullmatch(text)
    if m:
        return datetime.fromtimestamp(int(m.group(1)) / 1000.0, UTC).replace(tzinfo=None)
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(text)
    except ValueError:
        return None
    if dt.tzinfo is not None:
        return dt.astimezone(UTC).replace(tzinfo=None)
    return dt


def _to_local(utc: datetime | None, offset_minutes: int) -> datetime | None:
    return None if utc is None else utc + timedelta(minutes=offset_minutes)


def parse_state(value: Any) -> OnlineState | None:
    if value is None:
        return None
    if isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        return {0: OnlineState.PARK, 1: OnlineState.MOVE, 2: OnlineState.FLIGHT}.get(int(value))
    text = str(value).strip().lower()
    return {
        "0": OnlineState.PARK, "park": OnlineState.PARK,
        "1": OnlineState.MOVE, "move": OnlineState.MOVE,
        "2": OnlineState.FLIGHT, "flight": OnlineState.FLIGHT,
    }.get(text)


def parse_point(raw: Any) -> GeoPoint | None:
    if not isinstance(raw, dict):
        return None
    lat, lng = raw.get("Lat", raw.get("lat")), raw.get("Lng", raw.get("lng"))
    try:
        if lat is None or lng is None:
            return None
        return GeoPoint(lat=float(lat), lng=float(lng))
    except (TypeError, ValueError):
        return None


def parse_online_item(vehicle_id: str, raw: Any, utc_offset_minutes: int) -> VehicleOnlineInfo:
    """Один элемент ответа GetOnlineInfo; raw=None — машина без координат."""
    if not isinstance(raw, dict):
        return VehicleOnlineInfo(id=vehicle_id)
    name = raw.get("Name") or raw.get("name")
    course_raw = raw.get("Course", raw.get("course"))
    try:
        course = float(course_raw) if course_raw is not None else None
    except (TypeError, ValueError):
        course = None
    if course is not None and course < 0:
        course = None
    try:
        speed = float(raw.get("Speed", raw.get("speed"))) if raw.get("Speed", raw.get("speed")) is not None else None
    except (TypeError, ValueError):
        speed = None
    address = raw.get("Address") or raw.get("address")
    if isinstance(address, str):
        address = address.strip() or None
    else:
        address = None
    at = _to_local(parse_dotnet_or_iso(raw.get("DT") or raw.get("dt")), utc_offset_minutes)
    return VehicleOnlineInfo(
        id=str(raw.get("ID") or raw.get("id") or vehicle_id),
        name=str(name) if name is not None else None,
        position=parse_point(raw.get("LastPosition") or raw.get("lastPosition")),
        at=at,
        state=parse_state(raw.get("State", raw.get("state"))),
        speed_kmh=speed,
        course=course,
        address=address,
        last_coords_at=_to_local(
            parse_dotnet_or_iso(raw.get("_LastCoords") or raw.get("lastCoords")), utc_offset_minutes,
        ),
        last_data_at=_to_local(
            parse_dotnet_or_iso(raw.get("_LastData") or raw.get("lastData")), utc_offset_minutes,
        ),
    )


def iter_online_entries(payload: Any) -> list[tuple[str, Any]]:
    """Нормализует словарь или массив Key/Value к списку (id, value)."""
    if isinstance(payload, dict):
        return [(str(k), v) for k, v in payload.items()]
    if isinstance(payload, list):
        out: list[tuple[str, Any]] = []
        for item in payload:
            if not isinstance(item, dict):
                continue
            key = item.get("Key", item.get("key", item.get("ID", item.get("id"))))
            if key is None:
                continue
            value = item.get("Value", item.get("value", item))
            # Элемент уже ROnlineInfo без обёртки Key/Value.
            if "Value" not in item and "value" not in item and ("LastPosition" in item or "DT" in item):
                value = item
            out.append((str(key), value))
        return out
    return []


def parse_online_payload(
    payload: Any, requested_ids: list[str], utc_offset_minutes: int,
) -> list[VehicleOnlineInfo]:
    """Разбор ответа GetOnlineInfo; для запрошенных id без записи — пустой VehicleOnlineInfo."""
    by_id = {
        vid: parse_online_item(vid, raw, utc_offset_minutes)
        for vid, raw in iter_online_entries(payload)
    }
    if not requested_ids:
        return list(by_id.values())
    return [by_id.get(vid) or VehicleOnlineInfo(id=vid) for vid in requested_ids]
