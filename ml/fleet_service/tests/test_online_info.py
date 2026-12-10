"""GetOnlineInfo → GET /v1/fleet/online и разбор ответа AutoGRAPH."""

from datetime import UTC, datetime

from fleet_service.telemetry.online import (
    OnlineState,
    parse_dotnet_or_iso,
    parse_online_payload,
    parse_state,
)

from .conftest import AUTH


def test_parse_dotnet_date_and_state():
    assert parse_dotnet_or_iso("/Date(1429118160000)/") == datetime.fromtimestamp(1429118160, UTC).replace(tzinfo=None)
    assert parse_dotnet_or_iso("2026-09-16T06:30:00Z") == datetime(2026, 9, 16, 6, 30)
    assert parse_state(1) == OnlineState.MOVE
    assert parse_state("Park") == OnlineState.PARK


def test_parse_key_value_and_dict_payloads():
    ms = int(datetime(2026, 9, 16, 6, 30, tzinfo=UTC).timestamp() * 1000)
    key_value = [
        {"Key": "veh-1", "Value": {
            "ID": "veh-1", "Name": "FAW", "State": 1, "Speed": 10, "Course": -1,
            "Address": "ул. Ленина, 1", "DT": f"/Date({ms})/",
            "LastPosition": {"Lat": 56.8, "Lng": 60.6},
        }},
        {"Key": "veh-2", "Value": None},
    ]
    rows = parse_online_payload(key_value, ["veh-1", "veh-2"], utc_offset_minutes=300)
    assert rows[0].position and rows[0].position.lat == 56.8
    assert rows[0].state == OnlineState.MOVE and rows[0].course is None
    assert rows[0].at == datetime(2026, 9, 16, 11, 30)  # UTC+5
    assert rows[0].address == "ул. Ленина, 1"
    assert rows[1].position is None

    as_dict = {"veh-1": key_value[0]["Value"]}
    assert parse_online_payload(as_dict, ["veh-1"], 0)[0].at == datetime(2026, 9, 16, 6, 30)


def test_fleet_online_endpoint(make_client, fakes):
    with make_client() as client:
        r = client.get(
            "/v1/fleet/online",
            headers=AUTH,
            params={"utcOffsetMinutes": 300, "vehicleIds": "veh-1,veh-2"},
        )
    assert r.status_code == 200, r.text
    body = r.json()
    by_id = {v["id"]: v for v in body["vehicles"]}
    assert by_id["veh-1"]["state"] == "MOVE"
    assert by_id["veh-1"]["position"] == {"lat": 56.8389, "lng": 60.6057}
    assert by_id["veh-1"]["address"] == "Екатеринбург, ул. Малышева, 36"
    assert by_id["veh-1"]["at"] == "2026-09-16T11:30:00"
    assert by_id["veh-2"]["state"] == "PARK" and by_id["veh-2"]["course"] is None
    assert fakes.state.calls["GetOnlineInfo"] == 1


def test_fleet_online_caches_and_hides_foreign(make_client, fakes):
    with make_client() as client:
        first = client.get("/v1/fleet/online", headers=AUTH, params={"utcOffsetMinutes": 300})
        assert first.status_code == 200
        calls = fakes.state.calls["GetOnlineInfo"]
        second = client.get("/v1/fleet/online", headers=AUTH, params={"utcOffsetMinutes": 300})
        assert second.status_code == 200
        assert fakes.state.calls["GetOnlineInfo"] == calls
        # Чужой id — 404, если ни одной доступной машины в запросе.
        bad = client.get(
            "/v1/fleet/online",
            headers=AUTH,
            params={"utcOffsetMinutes": 300, "vehicleIds": "no-such"},
        )
        assert bad.status_code == 404


def test_get_vehicle_location_tool(make_client):
    from .test_fleet_tools import run_tool

    with make_client() as client:
        out = run_tool(client, "get_vehicle_location", {"vehicle_id": "veh-1"})
    assert out["known"] is True and out["lat"] == 56.8389
    assert out["address"].startswith("Екатеринбург")
    assert out["state"] == "MOVE"
