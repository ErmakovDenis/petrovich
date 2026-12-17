"""POST /v1/anomalies/check: правила + predictive_antifraud, статус аналитики, доступ к машинам; tool check_vehicle
и три исхода ответа ассистента (найдены / не найдены / проверка недоступна) на подставной модели."""

import json
import re

import httpx
import pytest
from fastapi.testclient import TestClient

from fleet_service.agent.fleet_tools import build_fleet_tools
from fleet_service.agent.tools import ToolContext, ToolRegistry
from fleet_service.main import create_app
from fleet_service.rules.thresholds import RuleThresholds

from .conftest import AUTH, ask, test_settings
from .fakes import FAKE_PA_KEY, OTHER_TOKEN, SCHEMA_ID, VALID_TOKEN

PERIOD = {"from": "2026-09-16T06:00:00", "to": "2026-09-16T12:00:00", "utcOffsetMinutes": 300}


def check(client: TestClient, vehicle_id: str = "veh-2", headers: dict = AUTH, **extra) -> httpx.Response:
    return client.post("/v1/anomalies/check", headers=headers, json={"vehicleId": vehicle_id, **PERIOD, **extra})


def test_rules_find_fuel_drain_and_analytics_not_ready(make_client, fakes):
    with make_client() as client:
        r = check(client)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["vehicleId"] == "veh-2" and body["modelsReady"] is False
    assert body["analytics"]["predictive"] == {"status": "not_ready", "modelVersion": None,
                                               "detail": "предиктивная аналитика: модель не загружена",
                                               "anomaliesFound": 0}
    assert body["analytics"]["antifraud"]["status"] == "not_ready"
    # Слив 42,5 л с 30-й по 39-ю минуту каждого часа: 6 эпизодов, id как у BaselineAnomalyDetector.
    ids = [a["id"] for a in body["anomalies"]]
    assert ids == [f"rule|fuel_drain|veh-2|TankMainFuelDnVol|2026-09-16T{h:02d}:30" for h in range(6, 12)]
    assert body["rulesAnomalies"] == 6
    first = body["anomalies"][0]
    assert (first["severity"], first["title"], first["value"], first["source"]) == \
        ("CRITICAL", "Слив топлива", 42.5, "Базовые правила")
    assert first["vehicleName"] == "Урал NEXT А001АА" and first["category"] == "FUEL"
    assert first["description"] == "AutoGRAPH зафиксировал слив 42,5 л."


def test_analytics_gets_telemetry_and_api_key(make_client, fakes):
    fakes.state.analytics = "ready"
    with make_client() as client:
        body = check(client, "veh-1").json()
        telemetry = client.get("/v1/telemetry", headers=AUTH, params={"vehicleId": "veh-1", **PERIOD}).json()
    assert body["modelsReady"] is True and body["anomalies"] == []
    assert body["analytics"]["predictive"]["modelVersion"] == "fake-1"
    # Обе модели получили VehicleTelemetry в контракте — тот же JSON, что отдаёт /v1/telemetry.
    assert [s for s, _ in fakes.state.analytics_requests] == ["predictive", "antifraud"]
    assert all(payload == telemetry for _, payload in fakes.state.analytics_requests)


def test_ml_anomalies_come_first_without_duplicates(make_client, fakes):
    fakes.state.analytics = "found"
    with make_client() as client:
        body = check(client).json()
    assert body["anomalies"][0]["id"].startswith("ml|fraud|veh-2|")
    assert body["analytics"]["antifraud"]["anomaliesFound"] == 1
    assert len(body["anomalies"]) == 7 and len({a["id"] for a in body["anomalies"]}) == 7


@pytest.mark.parametrize("setup, detail", [
    ({"mode": "down"}, "ответил ошибкой 500"),
    # Предел нагрузки аналитики: unavailable без повтора, правила работают как раньше.
    ({"mode": "overloaded", "requests": 2}, "сервис аналитики перегружен"),
    ({"settings": {"predictive_api_key": "wrong"}}, "ответил ошибкой 401"),
    ({"settings": {"predictive_url": ""}}, "не настроен"),
])
def test_analytics_failure_does_not_break_rules(make_client, fakes, setup, detail):
    fakes.state.analytics = setup.get("mode", "ready")
    with make_client(test_settings(**setup.get("settings", {}))) as client:
        r = check(client)
    assert r.status_code == 200
    body = r.json()
    assert body["rulesAnomalies"] == 6 and len(body["anomalies"]) == 6
    assert body["modelsReady"] is False
    assert body["analytics"]["predictive"]["status"] == "unavailable"
    assert detail in body["analytics"]["predictive"]["detail"]
    if "requests" in setup:
        # По одному запросу к каждому сервису аналитики — без повторов.
        assert len(fakes.state.analytics_requests) == setup["requests"]


def test_analytics_unreachable(fakes):
    asgi = httpx.ASGITransport(app=fakes)

    async def route(request: httpx.Request) -> httpx.Response:
        if request.url.path.startswith("/predictive"):
            raise httpx.ConnectError("connection refused", request=request)
        return await asgi.handle_async_request(request)

    with TestClient(create_app(test_settings(), http=httpx.AsyncClient(transport=httpx.MockTransport(route)))) as c:
        body = check(c).json()
    assert body["analytics"]["antifraud"] == {"status": "unavailable", "modelVersion": None, "anomaliesFound": 0,
                                              "detail": "антифрод: сервис аналитики не отвечает"}
    assert body["rulesAnomalies"] == 6


def test_thresholds_from_settings():
    """Пороги правил — настройка стенда (FS_RULES__*): детектор получает RuleThresholds из настроек, менять код
    не нужно. Разрыв всех каналов на 20 мин виден при пороге 10 мин и пропускается при пороге 30 мин."""
    from datetime import datetime, timedelta

    from fleet_service.rules.baseline import detect_episodes
    from fleet_service.schemas.contract import (
        CategoryTable, MetricCategory, ParameterColumn, ParameterInfo, Vehicle, VehicleTelemetry,
    )

    times = [datetime(2026, 9, 16, 6, 0) + timedelta(minutes=5 * i) for i in range(13)]
    columns = [
        ParameterColumn(
            parameter=ParameterInfo(name="Power", caption="Питание", unit=None, category=MetricCategory.POWER),
            values=[1.0] * 4 + [None] * 4 + [1.0] * 5,
        ),
        # Второй канал тоже молчит в разрыве: иначе «остальные живы» и срабатывает частичный data_gap.
        ParameterColumn(
            parameter=ParameterInfo(name="TankMainFuelLevel", caption="Уровень топлива", unit="л",
                                    category=MetricCategory.FUEL),
            values=[180.0] * 4 + [None] * 4 + [180.0] * 5,
        ),
    ]
    telemetry = VehicleTelemetry(
        vehicle=Vehicle(id="veh-2", name="Урал NEXT А001АА"), from_=times[0], to=times[-1],
        tables={MetricCategory.POWER: CategoryTable(
            category=MetricCategory.POWER, timestamps=times, columns=columns)},
    )
    assert [e.anomaly.id for e in detect_episodes(telemetry, RuleThresholds())] == \
        ["rule|data_gap_all_channels_unavailable|veh-2|telemetry|2026-09-16T06:20"]
    assert detect_episodes(telemetry, RuleThresholds(gap_all_channels_min_minutes=30)) == []


def test_access_and_validation(make_client):
    with make_client() as client:
        assert check(client, headers={}).status_code == 401
        assert check(client, "veh-2", headers={**AUTH, "Authorization": f"Bearer {OTHER_TOKEN}"}).status_code == 404
        assert check(client, "veh-3").status_code == 404
        r = client.post("/v1/anomalies/check", headers=AUTH,
                        json={"vehicleId": "veh-1", "from": "2026-09-16T12:00:00", "to": "2026-09-16T06:00:00",
                              "utcOffsetMinutes": 0})
        assert r.status_code == 422 and "раньше конца" in r.json()["detail"]


def test_api_key_is_not_logged(make_client, caplog):
    with make_client() as client:
        check(client)
    assert FAKE_PA_KEY not in caplog.text and VALID_TOKEN not in caplog.text


# --- tool check_vehicle и ответы ассистента ---

def run_check(client: TestClient, args: dict) -> dict:
    settings = client.app.state.settings
    registry = ToolRegistry(max_result_chars=settings.tool_max_result_chars)
    for tool in build_fleet_tools(settings, client.app.state.telemetry_service, client.app.state.check_service):
        registry.register(tool)
    return json.loads(client.portal.call(registry.execute, "check_vehicle", json.dumps(args),
                                         ToolContext(VALID_TOKEN, SCHEMA_ID, 300)))


def test_tool_outcomes(make_client, fakes):
    from .test_petrovich_ai_scan import feed_on, settings
    from .fakes import PETROVICH_AI_EVENTS

    args = {"from": "2026-09-16T06:00", "to": "2026-09-16T12:00"}
    feed_on(fakes)
    event = PETROVICH_AI_EVENTS[0]
    fakes.state.petrovich_ai_events = [event, {**event, "id": 999, "started_at": "2026-09-16T02:10:00Z"}]
    with make_client(settings(tool_max_anomalies=1)) as client:
        found = run_check(client, {"vehicle_id": "veh-1", **args})
        none = run_check(client, {"vehicle_id": "veh-2", **args})
        fakes.state.petrovich_ai = "down"
        unavailable = run_check(client, {"vehicle_id": "veh-1", **args})
    assert found["outcome"] == "anomalies_found" and found["total"] == 2 and found["truncated"] is True
    assert found["source"] == "analytics_api" and found["rulesAnomalies"] == 0
    assert found["predictiveCheckAvailable"] is True
    assert unavailable["outcome"] == "analytics_unavailable" and unavailable["total"] == 0
    assert unavailable["rulesAnomalies"] == 0
    assert "API команды аналитики недоступен" in unavailable["message"]
    assert "не означает, что нарушений нет" in unavailable["message"]
    assert none["outcome"] == "no_anomalies" and none["predictiveCheckAvailable"] is True
    assert fakes.state.analytics_requests == []


def test_anomaly_kind_tolerates_foreign_id_format():
    from fleet_service.agent.fleet_tools import _kind

    assert _kind("rule|overheat|42|TemperatureCOOL|2026-09-16T10:30") == "overheat"
    assert _kind("3f1c2a9e-uuid-без-разделителей") == ""


@pytest.mark.parametrize("mode, question, reply", [
    ("ok", "Есть ли аномалии у Урал за сутки?", "Урал NEXT А001АА: найдено аномалий — 1 (Буксировка)."),
    ("empty", "Проверь FAW на нарушения", "FAW №1: API команды аналитики не вернул инцидентов за этот период."),
    ("down", "Проверь FAW на нарушения", "FAW №1: API команды аналитики недоступен, получить инциденты не удалось."),
])
def test_assistant_distinguishes_three_outcomes(make_client, fakes, monkeypatch, mode, question, reply):
    from datetime import datetime
    from .test_petrovich_ai_scan import feed_on, settings

    monkeypatch.setattr("fleet_service.agent.fleet_tools.local_now", lambda ctx: datetime(2026, 9, 16, 12))
    feed_on(fakes)
    fakes.state.petrovich_ai = mode
    with make_client(settings()) as client:
        r = client.post("/v1/chat", json=ask(question), headers=AUTH)
    assert r.status_code == 200
    assert r.json()["reply"] == reply
    assert fakes.state.analytics_requests == []
    called = [c["function"]["name"] for m in fakes.state.llm_requests[-1]["messages"] for c in m.get("tool_calls") or []]
    assert called == ["list_vehicles", "check_vehicle"]
