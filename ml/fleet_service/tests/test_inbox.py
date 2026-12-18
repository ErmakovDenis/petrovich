import json
from email.message import EmailMessage
from pathlib import Path
from unittest.mock import MagicMock

from fleet_service.mail.inbox import summarize

from .test_identity_memory import enabled, enroll, headers


def test_overview(make_client, monkeypatch):
    imap = MagicMock()
    monkeypatch.setattr("fleet_service.mail.inbox.imaplib.IMAP4_SSL", imap)
    box = imap.return_value.__enter__.return_value
    box.select.return_value = ("OK", [b"1"])
    box.response.return_value = ("UIDVALIDITY", [b"7"])
    settings = enabled(chat_v2_enabled=True, imap_host="fake", imap_username="fake", imap_password="fake")
    with make_client(settings, background_loop=False) as client:
        owner = enroll(client)
        path = "/v2/emails/inbox"
        assert client.get(path, headers=headers(owner)).status_code == 404
        settings.inbox_principal_id = owner["principalId"]
        settings.inbox_schema_id = owner["tenantId"]
        assert client.get(path, headers=headers(enroll(client, "Иван"))).status_code == 404
        imap.assert_not_called()
        box.fetch.return_value = ("OK", [b"1 (UID 23)"])
        result = client.get(path + "?limit=0", headers=headers(owner))
        assert result.json() == {"validity": 7, "latest": 23, "letters": []}
        box.fetch.assert_called_once_with("1:1", "(UID)")
        msg = EmailMessage()
        msg["From"] = "staff@example.org"
        msg["Subject"] = "Проверка машины"
        msg.set_content("<style>скрыто</style><p>Прошу ответить до 15 часов.</p>", subtype="html")
        msg.add_attachment(b"secret", maintype="application", subtype="octet-stream", filename="file")
        box.fetch.return_value = ("OK", [(b"1 (UID 23 BODY[]<0> {100}", msg.as_bytes()), b")"])
        result = client.get(path, headers=headers(owner))
        assert result.headers["cache-control"] == "no-store"
        fixture = Path(__file__).resolve().parents[3] / "testdata/contract/inbox-response.json"
        assert result.json() == json.loads(fixture.read_text())
        box.select.assert_called_with("INBOX", readonly=True)
        box.fetch.assert_called_with("1:1", "(UID BODY.PEEK[]<0.262144>)")
        box.fetch.side_effect = ValueError("private")
        result = client.get(path, headers=headers(owner))
        assert result.status_code == 502 and "private" not in result.text


def test_request_after_intro():
    msg = EmailMessage()
    msg.set_content("> Старая переписка\n" + "Введение. " * 60 + "Срочно пришлите документы.")
    summary = summarize(msg.as_bytes()).summary
    assert "Старая" not in summary
    assert "Срочно пришлите документы." in summary
