"""classify_activity и GET /v1/fleet/activity."""

import asyncio
from datetime import datetime, timedelta

import httpx
import pytest

from fleet_service.main import create_app
from fleet_service.schemas.contract import (
    CategoryTable,
    MetricCategory,
    ParameterColumn,
    ParameterInfo,
    Vehicle,
    VehicleTelemetry,
)
from fleet_service.telemetry.activity import VehicleActivity, classify_activity, last_contact_at

from .conftest import AUTH, test_settings
from .fakes import create_fakes


def _telemetry(*, speed: float | None, age_minutes: int, now: datetime) -> VehicleTelemetry:
    ts = now - timedelta(minutes=age_minutes)
    speed_col = ParameterColumn(
        parameter=ParameterInfo(name="Speed", caption="Скорость", unit="км/ч", category=MetricCategory.MOTION),
        values=[speed],
    )
    return VehicleTelemetry(
        vehicle=Vehicle(id="veh-1", name="T"),
        from_=ts,
        to=now,
        tables={
            MetricCategory.MOTION: CategoryTable(
                category=MetricCategory.MOTION, timestamps=[ts], columns=[speed_col]
            )
        },
    )


def test_classify_on_line_stopped_offline():
    now = datetime(2026, 12, 4, 14, 0, 0)
    assert classify_activity(_telemetry(speed=10.0, age_minutes=5, now=now), now) == VehicleActivity.ON_LINE
    assert classify_activity(_telemetry(speed=1.0, age_minutes=5, now=now), now) == VehicleActivity.STOPPED
    assert classify_activity(_telemetry(speed=10.0, age_minutes=60, now=now), now) == VehicleActivity.OFFLINE
    empty = VehicleTelemetry(vehicle=Vehicle(id="v", name="x"), from_=now, to=now, tables={})
    assert classify_activity(empty, now) == VehicleActivity.OFFLINE
    assert last_contact_at(_telemetry(speed=0.0, age_minutes=5, now=now)) == now - timedelta(minutes=5)


def test_fleet_activity_returns_all_vehicles(make_client):
    with make_client() as client:
        r = client.get("/v1/fleet/activity", headers=AUTH, params={"utcOffsetMinutes": 300, "lookbackHours": 2})
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["lookbackHours"] == 2
    assert {v["id"] for v in body["vehicles"]} == {"veh-1", "veh-2"}
    assert all(v["activity"] in {"ON_LINE", "STOPPED", "OFFLINE"} for v in body["vehicles"])


def test_fleet_activity_lookback_validated(make_client):
    with make_client(test_settings(fleet_activity_max_lookback_hours=6)) as client:
        r = client.get("/v1/fleet/activity", headers=AUTH, params={"utcOffsetMinutes": 300, "lookbackHours": 48})
    assert r.status_code == 422


def test_fleet_activity_is_cached(make_client, fakes):
    with make_client() as client:
        assert client.get("/v1/fleet/activity", headers=AUTH, params={"utcOffsetMinutes": 300}).status_code == 200
        trips_after_first = fakes.state.calls.get("GetTripTables", 0)
        assert client.get("/v1/fleet/activity", headers=AUTH, params={"utcOffsetMinutes": 300}).status_code == 200
    # Второй запрос — из кэша, без новых GetTripTables.
    assert fakes.state.calls.get("GetTripTables", 0) == trips_after_first


@pytest.mark.anyio
async def test_third_concurrent_telemetry_is_rejected_at_once():
    """Admission GET /v1/telemetry: concurrency=1, queue_max=1 → третий сразу 503."""
    fakes = create_fakes()
    asgi = httpx.ASGITransport(app=fakes)
    gate = asyncio.Event()
    started = {"n": 0}

    async def blocking(request: httpx.Request) -> httpx.Response:
        if request.url.path.endswith("/GetTripTables"):
            started["n"] += 1
            await gate.wait()
        return await asgi.handle_async_request(request)

    app = create_app(
        test_settings(telemetry_concurrency=1, telemetry_queue_max=1, auth_cache_ttl_seconds=0,
                      telemetry_cache_ttl_seconds=0),
        http=httpx.AsyncClient(transport=httpx.MockTransport(blocking)),
        background_loop=False,
    )
    params = {
        "vehicleId": "veh-1",
        "from": "2026-09-16T00:00:00",
        "to": "2026-09-16T01:00:00",
        "utcOffsetMinutes": "300",
    }

    async def get_tel(client: httpx.AsyncClient) -> httpx.Response:
        return await client.get("/v1/telemetry", headers=AUTH, params=params)

    async with app.router.lifespan_context(app), httpx.AsyncClient(
        transport=httpx.ASGITransport(app=app), base_url="http://stand"
    ) as client:
        first = asyncio.create_task(get_tel(client))
        second = asyncio.create_task(get_tel(client))
        for _ in range(100):
            if started["n"] >= 1 and app.state.limits.telemetry.waiting == 1:
                break
            await asyncio.sleep(0.01)
        third = await asyncio.wait_for(get_tel(client), timeout=5)
        assert third.status_code == 503 and third.headers["retry-after"] == "60"
        assert third.json() == {"detail": "Высокая нагрузка на телеметрию, повторите через минуту"}
        gate.set()
        assert [r.status_code for r in await asyncio.gather(first, second)] == [200, 200]
