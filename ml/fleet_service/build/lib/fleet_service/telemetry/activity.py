"""Активность машины по телеметрии — как Android `classifyActivity` (FRESHNESS 45 мин, Speed ≥ 3 км/ч)."""

from datetime import datetime, timedelta
from enum import Enum

from ..schemas.contract import CamelModel, VehicleTelemetry


class VehicleActivity(str, Enum):
    ON_LINE = "ON_LINE"
    STOPPED = "STOPPED"
    OFFLINE = "OFFLINE"


FRESHNESS = timedelta(minutes=45)
MOVING_SPEED_KMH = 3.0


def classify_activity(telemetry: VehicleTelemetry, now: datetime) -> VehicleActivity:
    """Последняя точка с хоть одним значением → едет / стоит / давно не на связи."""
    tables = list(telemetry.tables.values())
    if not tables:
        return VehicleActivity.OFFLINE
    columns = [c for t in tables for c in t.columns]
    timestamps = tables[0].timestamps
    last_idx = None
    for i in range(len(timestamps) - 1, -1, -1):
        if any(c.values[i] is not None for c in columns if i < len(c.values)):
            last_idx = i
            break
    if last_idx is None:
        return VehicleActivity.OFFLINE
    if now - timestamps[last_idx] > FRESHNESS:
        return VehicleActivity.OFFLINE
    speed = None
    for c in columns:
        if c.parameter.name == "Speed" and last_idx < len(c.values):
            speed = c.values[last_idx]
            break
    if (speed or 0.0) >= MOVING_SPEED_KMH:
        return VehicleActivity.ON_LINE
    return VehicleActivity.STOPPED


def last_contact_at(telemetry: VehicleTelemetry) -> datetime | None:
    best: datetime | None = None
    for table in telemetry.tables.values():
        for i, ts in enumerate(table.timestamps):
            if any(c.values[i] is not None for c in table.columns if i < len(c.values)):
                if best is None or ts > best:
                    best = ts
    return best


class FleetVehicleActivity(CamelModel):
    id: str
    activity: VehicleActivity
    last_contact: datetime | None = None


class FleetActivityResponse(CamelModel):
    lookback_hours: int
    updated_at: datetime
    vehicles: list[FleetVehicleActivity]
