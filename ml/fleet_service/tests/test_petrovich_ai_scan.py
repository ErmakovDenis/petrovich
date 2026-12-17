"""Проверка с сохранением через API Антифрод «Petrovich AI» (лента событий) на стенде:
лента — основной источник; при недоступности без fallbackRules — кэш API; с fallbackRules — правила +
аналитика. Повторного обращения к ленте в паузу FS_PETROVICH_AI_RETRY_PAUSE_SECONDS нет. Бот получает события
ленты через outbox; при сбое ленты без тумблера правил — без новых уведомлений по правилам."""

from datetime import UTC, datetime, timedelta
from urllib.parse import quote

from fleet_service.background.crypto import generate_key

from .conftest import AUTH, test_settings
from .fakes import FAKE_AI_PASSWORD, FAKE_AI_USER, PETROVICH_AI_EVENTS

OFFSET = 300
KEY = generate_key()
BOT_TOKEN = "bot-secret"
BOT = {"Authorization": f"Bearer {BOT_TOKEN}"}
CHAT = "1001"
DEVICE = "device-aaaaaaaaaaaa"
SCAN_UTC = datetime(2026, 9, 16, 4, 0)
# Аномалия fallback-правил на подставных данных AutoGRAPH: почасовой слив 42,5 л у veh-2.
RULE_DRAIN = "rule|fuel_drain|veh-2|TankMainFuelDnVol|2026-09-16T01:30Z"
# Хранилище строит канонический id из источника, типа, машины, параметра и времени (store/repository.py):
# сырой id ленты (27913) в нём не сохраняется, повторные проверки дедуплицируются по каноническому.
DRAIN = "api|fuel_drain|veh-1|fuel_drain|2026-09-16T01:10Z"
TOWING = "api|towing|veh-2|towing|2026-09-16T02:20Z"


def settings(**overrides):
    values = {"petrovich_ai_url": "http://fakes/petrovich", "petrovich_ai_user": FAKE_AI_USER,
              "petrovich_ai_password": FAKE_AI_PASSWORD}
    values.update(overrides)
    return test_settings(**values)


def feed_on(fakes) -> None:
    fakes.state.petrovich_ai = "ok"
    fakes.state.petrovich_ai_events = PETROVICH_AI_EVENTS


def scan(client, frm: str = "2026-09-16T06:00:00", to: str = "2026-09-16T12:00:00", vehicles=None,
         fallback_rules: bool = False) -> dict:
    body = {"from": frm, "to": to, "utcOffsetMinutes": OFFSET, "fallbackRules": fallback_rules}
    if vehicles is not None:
        body["vehicleIds"] = list(vehicles)
    r = client.post("/v1/anomalies/scan", json=body, headers=AUTH)
    assert r.status_code == 200, r.text
    return r.json()


def listing(client, **params) -> dict:
    r = client.get("/v1/anomalies", params={"utcOffsetMinutes": OFFSET, **params}, headers=AUTH)
    assert r.status_code == 200, r.text
    return r.json()


def all_ids(data: dict) -> set[str]:
    return {a["id"] for r in data["results"] for a in r["anomalies"]}


def test_scan_uses_feed_events(fakes, make_client):
    feed_on(fakes)
    with make_client(settings()) as client:
        data = scan(client)
        by_vehicle = {r["vehicleId"]: r for r in data["results"]}
        drain = by_vehicle["veh-1"]["anomalies"][0]
        assert drain["id"] == DRAIN
        assert drain["severity"] == "CRITICAL" and drain["title"] == "Слив топлива"
        assert drain["source"] == "API Петрович AI"
        assert drain["eventTime"] == "2026-09-16T06:10" and drain["value"] == 42.5
        towing = by_vehicle["veh-2"]["anomalies"][0]
        assert towing["id"] == TOWING and towing["severity"] == "WARNING"
        assert towing["eventTime"] == "2026-09-16T07:20" and towing["vehicleId"] == "veh-2"
        # Машина ленты, которой нет в схеме, пропущена; слива veh-2 из AutoGRAPH в выдаче нет — правила не участвовали.
        assert "api|fuel_drain|27915" not in all_ids(data) and RULE_DRAIN not in all_ids(data)
        assert data["feedSource"] == "api" and data["apiUpdatedAt"] is not None
        listed = listing(client)
        assert listed["feedSource"] == "api"
        assert {a["id"] for a in listed["items"]} >= {DRAIN, TOWING}
        assert not any(a["id"].startswith("rule|") for a in listed["items"])


def test_feed_events_saved_and_deduplicated(fakes, make_client):
    feed_on(fakes)
    with make_client(settings()) as client:
        first = scan(client)
        by_vehicle = {r["vehicleId"]: r for r in first["results"]}
        assert by_vehicle["veh-1"]["newIds"] == [DRAIN]
        stored = {a["id"] for a in listing(client)["items"]}
        assert {DRAIN, TOWING} <= stored
        # Повторная проверка тех же событий — без дублей и без новых id.
        again = {r["vehicleId"]: r for r in scan(client)["results"]}
        assert again["veh-1"]["newIds"] == [] and again["veh-1"]["anomalies"][0]["id"] == DRAIN


def test_session_expiry_relogs_in_once(fakes, make_client):
    """Сессия cookie живёт в клиенте между проверками; отозванная (401) — повторный вход и тот же забор ленты."""
    feed_on(fakes)
    with make_client(settings()) as client:
        scan(client)
        assert fakes.state.calls["ai_login"] == 1 and fakes.state.calls["ai_events"] == 1
        fakes.state.petrovich_ai_sessions.clear()
        data = scan(client)
        assert {DRAIN, TOWING} <= all_ids(data)
        assert fakes.state.calls["ai_login"] == 2


def test_scan_serves_api_cache_when_feed_down(fakes, make_client):
    feed_on(fakes)
    with make_client(settings()) as client:
        first = scan(client)
        api_at = first["apiUpdatedAt"]
        fakes.state.petrovich_ai = "down"
        down = scan(client)
        ids = all_ids(down)
        assert DRAIN in ids and TOWING in ids and RULE_DRAIN not in ids
        assert down["feedSource"] == "api_cache" and down["apiUpdatedAt"] == api_at
        listed = listing(client)
        assert listed["feedSource"] == "api_cache" and listed["apiUpdatedAt"] == api_at
        assert {a["id"] for a in listed["items"]} >= {DRAIN, TOWING}
        # Пауза: повторная проверка сразу после сбоя к ленте не обращается.
        calls = fakes.state.calls["ai_events"]
        scan(client)
        assert fakes.state.calls["ai_events"] == calls


def test_scan_falls_back_to_rules_when_feed_down_and_allowed(fakes, make_client):
    feed_on(fakes)
    with make_client(settings()) as client:
        scan(client)
        fakes.state.petrovich_ai = "down"
        down = scan(client, fallback_rules=True)
        ids = all_ids(down)
        assert RULE_DRAIN in ids and not any(i.startswith("api|") for i in ids)
        assert down["feedSource"] == "rules"
        listed = listing(client)
        assert listed["feedSource"] == "rules"
        assert RULE_DRAIN in {a["id"] for a in listed["items"]}
        assert not any(a["id"].startswith("api|") for a in listed["items"])


def test_feed_rejects_credentials_and_uses_cache_or_empty(make_client):
    with make_client(settings(petrovich_ai_password="wrong")) as client:
        data = scan(client)
        assert data["feedSource"] == "unavailable"
        assert all_ids(data) == set()
        # С тумблером правил — обычный путь стенда.
        ids = all_ids(scan(client, fallback_rules=True))
        assert RULE_DRAIN in ids and not any(i.startswith("api|") for i in ids)


def test_feed_disabled_keeps_rules_path(fakes, make_client):
    # Без адреса и кредов лента не используется, даже когда подставной сервис отдаёт события.
    feed_on(fakes)
    with make_client(test_settings()) as client:
        ids = all_ids(scan(client))
        assert RULE_DRAIN in ids and not any(i.startswith("api|") for i in ids)
        assert fakes.state.calls["ai_events"] == 0


# --- бот получает события ленты ---

def as_user(name: str | None = "Пётр", headers=AUTH) -> dict:
    return {**headers, **({"X-User-Name": quote(name)} if name else {})}


def grant(client) -> None:
    r = client.post("/v1/background/access", json={"deviceId": DEVICE, "utcOffsetMinutes": OFFSET},
                    headers=as_user())
    assert r.status_code == 200, r.text


def connect(client, chat_id: str = CHAT) -> None:
    r = client.post("/v1/telegram/link", json={"deviceId": DEVICE, "schemaName": "Колонна",
                                               "utcOffsetMinutes": OFFSET}, headers=as_user())
    assert r.status_code == 200, r.text
    code = r.json()["url"].split("?start=")[1]
    r = client.post("/v1/telegram/bot/connect", json={"chatId": chat_id, "code": code}, headers=BOT)
    assert r.status_code == 200, r.text


def background_scan(client, now=SCAN_UTC) -> None:
    background = client.app.state.background
    background.clock = lambda: now
    client.portal.call(background.run_once)


def at_local_hour(hour: int) -> int:
    """Сегодня в [hour]:00 по местному времени пользователя, epoch millis — как хелпер в test_telegram."""
    day = datetime.now(UTC).replace(hour=0, minute=0, second=0, microsecond=0)
    return int((day + timedelta(hours=hour) - timedelta(minutes=OFFSET)).timestamp() * 1000)


def outbox(client, local_hour: int = 12) -> dict:
    client.app.state.telegram_notifier.clock = lambda: at_local_hour(local_hour)
    r = client.post("/v1/telegram/bot/outbox", headers=BOT)
    assert r.status_code == 200, r.text
    return r.json()


def test_bot_outbox_carries_feed_events(fakes, make_client):
    feed_on(fakes)
    with make_client(settings(access_encryption_key=KEY, telegram_bot_username="petrovich_test_bot",
                              telegram_service_token=BOT_TOKEN, auth_cache_ttl_seconds=0),
                     background_loop=False) as client:
        grant(client)
        connect(client)
        assert outbox(client)["notices"] == []
        background_scan(client)
        notices = outbox(client)["notices"]
        assert {n["anomaly"]["id"] for n in notices} == {DRAIN, TOWING}
        assert {n["chatId"] for n in notices} == {CHAT}
        # Повторный outbox без новой проверки — уведомлений нет.
        assert outbox(client)["notices"] == []


def test_bot_uses_rules_when_feed_down_and_fallback_was_on(fakes, make_client):
    feed_on(fakes)
    with make_client(settings(access_encryption_key=KEY, telegram_bot_username="petrovich_test_bot",
                              telegram_service_token=BOT_TOKEN, auth_cache_ttl_seconds=0),
                     background_loop=False) as client:
        grant(client)
        connect(client)
        # Предпочтение пользователя: при сбое API — общие правила (и сразу забираем события ленты из outbox).
        scan(client, fallback_rules=True)
        background_scan(client)
        assert {n["anomaly"]["id"] for n in outbox(client)["notices"]} == {DRAIN, TOWING}
        assert outbox(client)["notices"] == []
        fakes.state.petrovich_ai = "down"
        # То же окно, что у ленты: иначе эпизоды перегрева выпадут из background_window.
        background_scan(client)
        notices = outbox(client)["notices"]
        assert {n["anomaly"]["id"] for n in notices} == {
            "rule|fuel_drain|veh-2|TankMainFuelDnVol|2026-09-16T01:30Z",
            "rule|fuel_drain|veh-2|TankMainFuelDnVol|2026-09-16T02:30Z",
            "rule|fuel_drain|veh-2|TankMainFuelDnVol|2026-09-16T03:30Z",
        }


def test_bot_keeps_api_cache_when_feed_down_without_fallback(fakes, make_client):
    feed_on(fakes)
    with make_client(settings(access_encryption_key=KEY, telegram_bot_username="petrovich_test_bot",
                              telegram_service_token=BOT_TOKEN, auth_cache_ttl_seconds=0),
                     background_loop=False) as client:
        grant(client)
        connect(client)
        background_scan(client)
        assert outbox(client)["notices"]  # события ленты уже ушли
        fakes.state.petrovich_ai = "down"
        background_scan(client, now=SCAN_UTC + timedelta(hours=1))
        # Без тумблера правил новых rule| уведомлений нет — кэш API без новых id.
        assert outbox(client)["notices"] == []
        assert listing(client)["feedSource"] == "api_cache"


def test_app_and_bot_share_feed_scope(fakes, make_client):
    """Пока лента API активна, в приложении и в outbox бота только api|, даже если в базе есть rule|."""
    feed_on(fakes)
    # Без паузы после сбоя — иначе восстановление ленты не проверяется в том же тесте.
    with make_client(settings(access_encryption_key=KEY, telegram_bot_username="petrovich_test_bot",
                              telegram_service_token=BOT_TOKEN, auth_cache_ttl_seconds=0,
                              petrovich_ai_retry_pause_seconds=0),
                     background_loop=False) as client:
        grant(client)
        connect(client)
        scan(client, fallback_rules=True)
        fakes.state.petrovich_ai = "down"
        scan(client, fallback_rules=True)
        assert RULE_DRAIN in {a["id"] for a in listing(client)["items"]}
        # API снова отвечает — источник снова api, rule| скрыты и у клиента, и у бота.
        fakes.state.petrovich_ai = "ok"
        scan(client)
        listed = {a["id"] for a in listing(client)["items"]}
        assert DRAIN in listed and TOWING in listed and RULE_DRAIN not in listed
        assert listing(client)["feedSource"] == "api"
        # Outbox не должен утащить старые rule|, оставшиеся в базе.
        background_scan(client)
        notices = outbox(client)["notices"]
        assert {n["anomaly"]["id"] for n in notices} <= {DRAIN, TOWING}
        assert not any(n["anomaly"]["id"].startswith("rule|") for n in notices)


def test_single_check_prefers_feed_to_rules(fakes, make_client, monkeypatch):
    feed_on(fakes)
    with make_client(settings()) as client:
        async def no_telemetry(*args, **kwargs):
            raise AssertionError("Готовым инцидентам не нужна сырая телеметрия")

        monkeypatch.setattr(client.app.state.telemetry_service, "telemetry", no_telemetry)
        response = client.post("/v1/anomalies/check", headers=AUTH, json={
            "vehicleId": "veh-2", "from": "2026-09-16T06:00:00",
            "to": "2026-09-16T12:00:00", "utcOffsetMinutes": OFFSET,
        })
        assert response.status_code == 200, response.text
        data = response.json()
        assert [a["id"] for a in data["anomalies"]] == ["api|towing|27914"]
        assert data["anomalies"][0]["severity"] == "WARNING"
        assert data["rulesAnomalies"] == 0
        assert data["modelsReady"] is True
        assert fakes.state.analytics_requests == []


def test_empty_feed_does_not_run_rules_for_single_check(fakes, make_client):
    fakes.state.petrovich_ai = "empty"
    with make_client(settings()) as client:
        response = client.post("/v1/anomalies/check", headers=AUTH, json={
            "vehicleId": "veh-2", "from": "2026-09-16T06:00:00",
            "to": "2026-09-16T12:00:00", "utcOffsetMinutes": OFFSET,
        })
        assert response.status_code == 200, response.text
        assert response.json()["anomalies"] == []
        assert response.json()["modelsReady"] is True
        assert fakes.state.analytics_requests == []


def test_assistant_check_prefers_feed(fakes, make_client):
    from .test_anomalies_check import run_check

    feed_on(fakes)
    with make_client(settings()) as client:
        data = run_check(client, {"vehicle_id": "veh-2", "from": "2026-09-16T06:00:00",
                                  "to": "2026-09-16T12:00:00"})
        assert data["outcome"] == "anomalies_found"
        assert data["total"] == 1 and data["rulesAnomalies"] == 0
        assert data["anomalies"][0]["source"] == "API Петрович AI"
        assert fakes.state.analytics_requests == []


def test_scan_includes_previous_utc_date_and_excludes_synthetic(fakes, make_client):
    feed_on(fakes)
    event = {**PETROVICH_AI_EVENTS[0], "started_at": "2026-09-15T23:10:00+00:00",
             "ended_at": None}
    fakes.state.petrovich_ai_events = [event, {**event, "id": 999, "is_synthetic": True,
                                             "started_at": "2026-09-15T23:20:00+00:00"}]
    with make_client(settings()) as client:
        data = scan(client, frm="2026-09-16T03:00:00", to="2026-09-16T05:00:00")
        anomalies = [a for result in data["results"] for a in result["anomalies"]]
        assert len(anomalies) == 1
        assert anomalies[0]["eventTime"] == "2026-09-16T04:10"
