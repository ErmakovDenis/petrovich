"""Локальный разбор, исходные факты, повторы, права и бессрочная история."""

import json
from dataclasses import replace
from datetime import datetime, timedelta

import pytest
from sqlalchemy import insert, select

from fleet_service.agent.incident_tools import review_intent
from fleet_service.agent.tools import ToolContext
from fleet_service.store.db import anomalies as A, decisions as D, incident_source_versions as V
from fleet_service.store.incidents import IncidentReviews
from fleet_service.store.migrate import upgrade
from fleet_service.store.db import create_db_engine
from fleet_service.store.repository import AnomalyRepository

from .fakes import PETROVICH_AI_EVENTS, SCHEMA_ID
from .test_anomalies_check import run_check
from .test_identity_memory import enroll
from .test_petrovich_ai_scan import DRAIN, TOWING, feed_on, scan, settings
from .test_store import resolve


def bound_context(client, name="Пётр"):
    bound = enroll(client, name)

    async def verify():
        return await client.app.state.identity.authenticate(bound["credential"], bound["autographSession"], bound["tenantId"])

    principal = client.portal.call(verify)
    return ToolContext(bound["autographSession"], bound["tenantId"], 300, principal=principal,
                       check_principal=verify, user_name=name, operation_id="operation-1", anomaly_id=DRAIN)


def execute(client, ctx, tool, args):
    return json.loads(client.portal.call(client.app.state.agent._tools.execute, tool, json.dumps(args), ctx))


def get(client, ctx, identifier=DRAIN, **page):
    return execute(client, ctx, "get_incident_review", {"id": identifier, **page})


def mutate(client, ctx, command, patch, version, operation, identifier=DRAIN):
    context = replace(ctx, user_message=command, operation_id=operation, incident_review_conflicts=set())
    return execute(client, context, "update_incident_review", {"id": identifier, "expected_version": version, **patch})


def test_stage_result_comments_actions_and_source_refresh_are_independent(make_client, fakes):
    feed_on(fakes)
    with make_client(settings()) as client:
        # Чтение ассистента сохраняет событие и исходный ответ для последующего разбора.
        fresh = run_check(client, {"vehicle_id": "veh-1", "from": "2026-09-16T06:00", "to": "2026-09-16T12:00"})
        assert fresh["anomalies"][0]["id"] == DRAIN
        ctx = bound_context(client)
        initial = get(client, ctx)
        assert initial["review"]["stage"] == "new" and initial["review"]["result"] is None
        assert initial["originals"][0]["facts"] == PETROVICH_AI_EVENTS[0]
        assert mutate(client, ctx, "Возьми этот инцидент в работу", {"stage": "in_progress"}, 0, "start")["status"] == "saved"
        confirmed = mutate(client, ctx, f"Подтверди инцидент {DRAIN}: Сверено с документами",
                           {"result": "confirmed", "reason": "Сверено с документами"}, 1, "confirm")
        assert confirmed["review"]["stage"] == "in_progress"
        assert confirmed["review"]["result"] == "confirmed"
        assert mutate(client, ctx, f"Добавь комментарий к {DRAIN}: Назначена проверка", {"comment": "Назначена проверка"},
                      2, "comment")["status"] == "saved"
        assert mutate(client, ctx, f"Зафиксируй выполненное по {DRAIN}: Датчик проверен", {"action": "Датчик проверен"},
                      3, "action")["status"] == "saved"
        assert mutate(client, ctx, f"Закрой {DRAIN}", {"stage": "closed"}, 4, "close")["status"] == "saved"
        updated = {**PETROVICH_AI_EVENTS[0], "severity": "low", "volume_l": 30.0,
                   "started_at": "2026-09-16T02:10:00+00:00", "status": "dismissed"}
        fakes.state.petrovich_ai_events = [updated]
        scan(client)
        scan(client)
        after = get(client, ctx)
        assert after["id"] == DRAIN and after["review"]["version"] == 5
        assert after["review"]["stage"] == "closed" and after["review"]["result"] == "confirmed"
        assert after["review"]["reason"] == "Сверено с документами"
        assert after["originals"][0]["facts"] == updated and after["originals"][0]["versions"] == 2
        assert after["historyTotal"] == 5
        old_source = after["originals"][0]["versionHistory"][-1]["id"]
        assert get(client, ctx, source_version=old_source)["originals"][0]["facts"] == PETROVICH_AI_EVENTS[0]
        assert any(row["comment"] == "Назначена проверка" for row in after["history"])
        assert any(row["action"] == "Датчик проверен" for row in after["history"])
        assert all(row["actorId"] == ctx.principal.principal_id for row in after["history"])
        stored = client.portal.call(client.app.state.store.get, SCHEMA_ID, DRAIN, {"veh-1"})
        assert stored.severity == "INFO" and stored.value == 30.0
        assert stored.start_utc == datetime(2026, 9, 16, 2, 10)
        assert stored.resolution == "CONFIRMED" and stored.false_alarm_reason is None
        # Исходные версии тоже не перезаписываются.
        versions = client.portal.call(client.app.state.store.run, lambda c: list(c.execute(select(V.c.payload_json)).scalars()))
        assert json.loads(versions[0]) == PETROVICH_AI_EVENTS[0]


def test_replay_conflict_and_rejected_automatic_retry(make_client, fakes):
    feed_on(fakes)
    with make_client(settings()) as client:
        scan(client)
        ctx = bound_context(client)
        command = f"Добавь комментарий к {DRAIN}: Осмотр назначен"
        args = {"id": DRAIN, "expected_version": 0, "comment": "Осмотр назначен"}
        request = replace(ctx, user_message=command, operation_id="same-operation")
        assert execute(client, request, "update_incident_review", args)["status"] == "saved"
        assert execute(client, request, "update_incident_review", args)["replayed"] is True
        assert get(client, ctx)["historyTotal"] == 1
        stale = replace(ctx, user_message=f"Закрой {DRAIN}", operation_id="stale", incident_review_conflicts=set())
        assert execute(client, stale, "update_incident_review", {"id": DRAIN, "stage": "closed", "expected_version": 0})["status"] == "conflict"
        assert execute(client, stale, "update_incident_review", {"id": DRAIN, "stage": "closed", "expected_version": 1})["status"] == "conflict"
        assert get(client, ctx)["review"]["stage"] == "new"


def test_user_command_access_and_original_facts_cannot_be_forged(make_client, fakes):
    feed_on(fakes)
    with make_client(settings()) as client:
        scan(client)
        ctx = bound_context(client)
        forged = execute(client, replace(ctx, user_message="Что произошло?"), "update_incident_review",
                         {"id": DRAIN, "expected_version": 0, "stage": "closed"})
        assert forged["status"] == "confirmation_required"
        raw_edit = execute(client, replace(ctx, user_message=f"Закрой {DRAIN}"), "update_incident_review",
                           {"id": DRAIN, "expected_version": 0, "severity": "low"})
        assert raw_edit["status"] == "invalid_arguments"
        anonymous = replace(ctx, principal=None, check_principal=None, user_message=f"Закрой {DRAIN}")
        assert execute(client, anonymous, "update_incident_review", {"id": DRAIN, "expected_version": 0, "stage": "closed"})["status"] == "unauthorized"
        other = bound_context(client, "Иван")
        assert get(client, other, TOWING)["status"] == "not_found"
        assert mutate(client, other, f"Закрой {TOWING}", {"stage": "closed"}, 0, "forbidden", TOWING)["status"] == "not_found"
        assert get(client, ctx)["historyTotal"] == 0
        assert mutate(client, ctx, f"Добавь комментарий к {DRAIN}: Общий комментарий", {"comment": "Общий комментарий"},
                      0, "shared")["status"] == "saved"
        assert get(client, other)["history"][0]["comment"] == "Общий комментарий"


def test_false_alarm_reopening_and_application_updates_share_one_history(make_client, fakes):
    feed_on(fakes)
    with make_client(settings()) as client:
        scan(client)
        ctx = bound_context(client)
        changed = mutate(client, ctx, f"Отметь {DRAIN} ложной тревогой: Ошибка датчика",
                         {"result": "false_alarm", "reason": "Ошибка датчика"}, 0, "false-alarm")
        assert changed["review"]["stage"] == "new"
        assert changed["review"]["reason"] == "Ошибка датчика"
        assert resolve(client, DRAIN, "CONFIRMED", user="Оператор приложения").status_code == 200
        current = get(client, ctx)
        assert current["review"]["version"] == 2
        assert current["review"]["result"] == "confirmed" and current["review"]["stage"] == "new"
        assert current["historyTotal"] == 2  # решений в старом API и новом журнале не дублируем
        removed = mutate(client, ctx, f"Сними решение по {DRAIN}", {"result": None}, 2, "reopen")
        assert removed["review"]["result"] is None
        assert get(client, ctx, limit=1, offset=0)["historyTruncated"] is True
        assert get(client, ctx, limit=1, offset=2)["historyTruncated"] is False
        assert len(get(client, ctx, limit=1, offset=2)["history"]) == 1


def test_api_incidents_and_review_survive_retention_and_restart(make_client, fakes):
    feed_on(fakes)
    with make_client(settings()) as client:
        scan(client)
        ctx = bound_context(client)
        assert mutate(client, ctx, f"Закрой {DRAIN}", {"stage": "closed"}, 0, "closed")["status"] == "saved"
        assert client.portal.call(client.app.state.store.purge, datetime(2036, 1, 1)) == 0
        assert get(client, ctx)["historyTotal"] == 1
    with make_client(settings()) as client:
        ctx = bound_context(client)
        kept = get(client, ctx)
        assert kept["review"]["stage"] == "closed" and kept["historyTotal"] == 1
        assert kept["originals"][0]["facts"] == PETROVICH_AI_EVENTS[0]


def test_distinct_external_ids_at_the_same_time_do_not_share_a_review(make_client, fakes):
    feed_on(fakes)
    first = PETROVICH_AI_EVENTS[0]
    fakes.state.petrovich_ai_events = [first, {**first, "id": 123456}]
    with make_client(settings()) as client:
        result = scan(client)
        ids = [a["id"] for row in result["results"] for a in row["anomalies"]]
        assert len(ids) == len(set(ids)) == 2
        ctx = bound_context(client)
        assert mutate(client, ctx, f"Закрой {DRAIN}", {"stage": "closed"}, 0, "first")["status"] == "saved"
        other = next(identifier for identifier in ids if identifier != DRAIN)
        assert get(client, ctx, other)["review"]["stage"] == "new"
        assert get(client, ctx, other)["originals"][0]["externalId"] == "123456"


def test_durable_chat_changes_local_review_once_and_keeps_context(make_client, fakes):
    from .conftest import FakeLLM, text, tool_call
    from .test_identity_memory import headers
    from .test_memory_conversations import question

    feed_on(fakes)
    llm = FakeLLM(
        tool_call("read", "get_incident_review", json.dumps({"id": DRAIN})),
        tool_call("write", "update_incident_review", json.dumps({"id": DRAIN, "expected_version": 0, "stage": "in_progress"})),
        text("Инцидент взят в работу."),
    )
    with make_client(settings(), llm=llm) as client:
        scan(client)
        bound = enroll(client)
        body = question(content="Возьми этот инцидент в работу", anomalyId=DRAIN)
        first = client.post("/v2/chat", headers=headers(bound), json=body)
        assert first.status_code == 200, first.text
        assert client.post("/v2/chat", headers=headers(bound), json=body).json() == first.json()
        assert len(llm.calls) == 3
        ctx = bound_context(client)
        result = get(client, ctx)
        assert result["review"]["stage"] == "in_progress" and result["historyTotal"] == 1
        assert result["review"]["result"] is None
        assert fakes.state.analytics_requests == []


def test_large_original_does_not_block_local_review(make_client, fakes):
    feed_on(fakes)
    fakes.state.petrovich_ai_events = [{**PETROVICH_AI_EVENTS[0], "explanation": {"text": "x" * 6000}}]
    with make_client(settings(tool_max_result_chars=4000)) as client:
        scan(client)
        ctx = bound_context(client)
        assert "error" in get(client, ctx)
        metadata = get(client, ctx, include_originals=False)
        assert metadata["review"]["version"] == 0
        assert "facts" not in metadata["originals"][0]
        assert mutate(client, ctx, f"Закрой {DRAIN}", {"stage": "closed"}, 0, "large")["status"] == "saved"


def test_read_and_write_recheck_revoked_vehicle_access(make_client, fakes, monkeypatch):
    from .fakes import VALID_TOKEN

    feed_on(fakes)
    with make_client(settings()) as client:
        scan(client)
        ctx = bound_context(client)
        session_only = ToolContext(VALID_TOKEN, SCHEMA_ID, 300)
        assert get(client, session_only)["id"] == DRAIN

        async def revoked(*args, **kwargs):
            return []

        monkeypatch.setattr(client.app.state.telemetry_service, "fresh_vehicles", revoked)
        assert get(client, session_only)["status"] == "not_found"
        assert mutate(client, ctx, f"Закрой {DRAIN}", {"stage": "closed"}, 0, "revoked")["status"] == "not_found"


@pytest.mark.parametrize("command, expected", [
    ("Возьми этот инцидент в работу", {"stage": "in_progress"}),
    ("Подтверди этот инцидент", {"result": "confirmed"}),
    ("Закрой этот инцидент", {"stage": "closed"}),
    ("Обнови инцидент: api|fuel_drain|1 | этап=в работе | результат=подтверждён | причина=Документы сверены",
     {"stage": "in_progress", "result": "confirmed", "reason": "Документы сверены"}),
])
def test_explicit_intent_keeps_stage_and_result_separate(command, expected):
    assert review_intent(command, "api|fuel_drain|1") == ("api|fuel_drain|1", expected)


def test_upgrade_keeps_legacy_decisions_without_inventing_original_facts(tmp_path):
    url = f"sqlite:///{tmp_path / 'legacy.db'}"
    upgrade(url, "0017")
    engine = create_db_engine(url)
    with engine.begin() as conn:
        conn.execute(insert(A).values(schema_id=SCHEMA_ID, id=DRAIN, vehicle_id="veh-1", vehicle_name="Машина",
            kind="fuel_drain", category="FUEL", parameter_name="fuel_drain", parameter_caption="Слив",
            source="API Петрович AI", severity="WARNING", title="Слив", description="Исходный ответ не сохранён",
            start_utc=datetime(2026, 9, 16, 1, 10), end_utc=datetime(2026, 9, 16, 1, 40), first_detected_at=1,
            last_detected_at=2, resolution="CONFIRMED", resolved_by="Оператор", resolved_at=3))
        conn.execute(insert(D).values(schema_id=SCHEMA_ID, anomaly_id=DRAIN, resolution="CONFIRMED", user_name="Оператор",
                                     decided_at=3, origin="app"))
    upgrade(url)
    store = AnomalyRepository(engine, timedelta(minutes=1), timedelta(minutes=10), timedelta(days=180))
    import asyncio
    result = asyncio.run(IncidentReviews(store).get(SCHEMA_ID, DRAIN, {"veh-1"}))
    assert result["review"]["result"] == "confirmed" and result["historyTotal"] == 1
    assert result["history"][0]["before"] is None and result["originals"] == []
    assert asyncio.run(store.purge(datetime(2036, 1, 1))) == 0
    engine.dispose()
