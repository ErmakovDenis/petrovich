import json
from email.message import EmailMessage
from pathlib import Path
from unittest.mock import MagicMock

import pytest
from sqlalchemy import select

from fleet_service.mail.cases import reply_text, requested
from fleet_service.schemas.conversations import IncidentCase
from fleet_service.store.db import anomalies, incident_workflows, mail_cases

from .conftest import FakeLLM, text, tool_call
from .test_emails import smtp as smtp
from .test_identity_memory import enroll, headers
from .test_memory_conversations import question, post
from .test_petrovich_ai_scan import DRAIN, feed_on, scan, settings
from .test_store import resolve


def test_contract_and_command():
    fixture = Path(__file__).resolve().parents[3] / "testdata/contract/incidents-response.json"
    assert IncidentCase.model_validate(json.loads(fixture.read_text())[0]).letters[0].body == "Событие подтверждаю"
    assert requested("Разберись с инцидентом", DRAIN, DRAIN)
    assert requested(f"Разбери аномалию {DRAIN}", None, DRAIN)
    assert not requested("Не расследуй инцидент", DRAIN, DRAIN)
    assert not requested("Расследуй инцидент", DRAIN, "другой")


@pytest.mark.parametrize("first,second,manual,expected", [
    ("confirmed", "confirmed", False, "CONFIRMED"),
    ("false_alarm", "false_alarm", False, "FALSE_ALARM"),
    ("confirmed", "false_alarm", False, None),
    ("false_alarm", "false_alarm", True, "CONFIRMED"),
])
def test_investigation(make_client, fakes, smtp, monkeypatch, tmp_path, first, second, manual, expected):
    imap = MagicMock()
    monkeypatch.setattr("fleet_service.mail.cases.imaplib.IMAP4_SSL", imap)
    inbox = imap.return_value.__enter__.return_value
    inbox.select.return_value = ("OK", [b"1"])
    feed_on(fakes)
    recipients = tmp_path / "staff.toml"
    recipients.write_text((Path(__file__).parent / "recipients.toml").read_text()
                          .replace("Механик", "Аналитик").replace("Диспетчер", "Служба безопасности"))
    options = settings(identity_enabled=True, identity_account_lifecycle="managed", chat_v2_enabled=True,
                       smtp_host="127.0.0.1", smtp_port=smtp.port, smtp_security="none",
                       smtp_from="stand@example.org", email_recipients_path=recipients,
                       imap_host="fake", imap_username="fake", imap_password="fake")
    llm = FakeLLM(tool_call("start", "start_incident", json.dumps(
        dict(id=DRAIN))), text("Готово"),
        text(json.dumps(dict(verdict=first, evidence="Ответ сотрудника", summary="Сводка", question="Проверьте событие"))),
        text(json.dumps(dict(verdict=second, evidence="Ответ сотрудника", summary="Проверка завершена"))))
    with make_client(options, llm=llm, background_loop=False) as client:
        scan(client)
        owner, other = enroll(client), enroll(client, "Иван")
        auth = headers(owner)
        response = post(client, owner, question(content="Расследуй инцидент", anomalyId=DRAIN, allowEmail=True))
        assert response.status_code == 200, response.text
        worker = client.app.state.mail_cases

        def current():
            response = client.get("/v2/incidents", headers=auth)
            assert response.status_code == 200, response.text
            return response.json()[0]

        assert current()["stage"] == "draft" and not smtp.messages
        assert client.get("/v2/incidents", headers=headers(other)).json() == []
        for address in ("mechanic@example.org", "dispatcher@example.org"):
            assert not response.json()["drafts"]
            client.portal.call(worker.run_once)
            assert smtp.messages[-1]["to"] == [address]
            assert current()["letters"][-1]["body"] == smtp.messages[-1]["body"].strip()
            if manual and address.startswith("dispatcher"):
                assert resolve(client, DRAIN, "CONFIRMED").status_code == 200
            assert current()["stage"] == "waiting"
            with client.app.state.store._engine.connect() as conn:
                case = conn.execute(select(mail_cases)).one()
            assert case.message_id == smtp.messages[-1]["headers"]["Message-ID"]
            msg = EmailMessage()
            msg["From"] = address
            msg["In-Reply-To"] = "<wrong@example.org>"
            msg.set_content("Ответ сотрудника")
            assert not reply_text(msg.as_bytes(), case)
            msg.replace_header("In-Reply-To", case.message_id)
            msg.replace_header("From", "other@example.org")
            assert not reply_text(msg.as_bytes(), case)
            msg.replace_header("From", address)
            msg["Auto-Submitted"] = "auto-replied"
            auto = msg.as_bytes()
            del msg["Auto-Submitted"]
            inbox.uid.side_effect = [("OK", [b"1 2"]), ("OK", [(b"", auto)]), ("OK", [(b"", msg.as_bytes())])]
            client.portal.call(worker.run_once)
            inbox.select.assert_called_with("INBOX", readonly=True)
            inbox.uid.assert_called_with("FETCH", b"2", "(BODY.PEEK[])")
            assert current()["stage"] == "analyzing"
            assert current()["letters"][-1]["body"] == "Ответ сотрудника"
            client.portal.call(worker.run_once)
            if address.startswith("mechanic"):
                assert len(smtp.messages) == 1
                assert len(current()["letters"]) == 2 and not current()["report"]
                assert "analysis" not in current()
        assert current()["stage"] == "done" and current()["report"].endswith("Проверка завершена")
        assert len(current()["letters"]) == 4
        if manual:
            assert "не изменено" in current()["report"]
        with client.app.state.store._engine.connect() as conn:
            assert conn.scalar(select(anomalies.c.resolution).where(anomalies.c.id == DRAIN)) == expected
            if not manual:
                stage = conn.scalar(select(incident_workflows.c.stage).where(incident_workflows.c.anomaly_id == DRAIN))
                assert stage == ("closed" if expected else "in_progress")
        client.portal.call(worker.run_once)
        assert len(smtp.messages) == 2 and len(llm.calls) == 4
        assert all(not tools for _, tools in llm.calls[-2:])
