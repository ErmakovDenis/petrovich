"""Личный обзор входящих. Содержимое писем не попадает в историю модели."""

import imaplib
import re
import ssl
from email import policy
from email.parser import BytesParser
from html.parser import HTMLParser

from ..schemas.emails import Inbox, InboxLetter


class VisibleText(HTMLParser):
    def __init__(self):
        super().__init__()
        self.parts = []
        self.hidden = 0

    def handle_starttag(self, tag, attrs):
        if tag in {"head", "style", "script", "blockquote"}:
            self.hidden += 1

    def handle_endtag(self, tag):
        if tag in {"head", "style", "script", "blockquote"} and self.hidden:
            self.hidden -= 1

    def handle_data(self, data):
        if not self.hidden:
            self.parts.append(data)


def short(text, limit):
    text = " ".join(text.split())
    return text if len(text) <= limit else text[:limit].rstrip() + "…"


def summarize(raw):
    msg = BytesParser(policy=policy.default).parsebytes(raw)
    sender = short(str(msg.get("From", "")), 150) or "Отправитель не указан"
    subject = short(str(msg.get("Subject", "")), 200) or "Без темы"
    part = msg.get_body(preferencelist=("plain", "html"))
    body = ""
    if part and not part.is_attachment():
        body = part.get_content()
        if part.get_content_type() == "text/html":
            parser = VisibleText()
            parser.feed(body)
            body = " ".join(parser.parts)
        body = "\n".join(line for line in body.splitlines() if not line.lstrip().startswith(">"))
    # Выделяем просьбу или срок дословно, даже если они ниже вступления.
    sentences = re.split(r"(?<=[.!?])\s+|\n+", body)
    action = next((s for s in sentences if re.search(
        r"\b(прошу|просим|нужно|необходимо|срочно|срок|до \d|подтвердите|пришлите|ответьте)|\?", s, re.I)), "")
    summary = short(body, 300) or "Нет доступного текста. Проверьте письмо и вложения в почте."
    if action and short(action, 180) not in summary:
        summary += "\nИз письма — " + short(action, 180)
    return InboxLetter(sender=sender, subject=subject, summary=summary)


def read_inbox(settings, limit):
    with imaplib.IMAP4_SSL(settings.imap_host, settings.imap_port, ssl_context=ssl.create_default_context(),
                          timeout=15) as box:
        box.login(settings.imap_username, settings.imap_password.get_secret_value())
        status, rows = box.select("INBOX", readonly=True)
        if status != "OK":
            raise ValueError("INBOX")
        count = int(rows[0])
        result = Inbox(validity=int(box.response("UIDVALIDITY")[1][0]), latest=0, letters=[])
        if not count:
            return result
        # В фоне запрашивается только UID. Ограничиваем объём даже для писем с большими вложениями.
        fields = "(UID BODY.PEEK[]<0.262144>)" if limit else "(UID)"
        status, data = box.fetch(f"{max(1, count - max(limit, 1) + 1)}:{count}", fields)
        if status != "OK":
            raise ValueError("FETCH")
        letters = {}
        for item in data:
            header = item[0] if isinstance(item, tuple) else item
            match = re.search(rb"\bUID (\d+)", header or b"")
            if not match:
                continue
            uid = int(match[1])
            result.latest = max(uid, result.latest)
            if isinstance(item, tuple):
                try:
                    letters[uid] = summarize(item[1])
                except Exception:
                    letters[uid] = InboxLetter(sender="Неизвестно", subject="Не удалось разобрать письмо",
                                               summary="Откройте оригинал в почте.")
        if not result.latest or (limit and not letters):
            raise ValueError("UID")
        result.letters = [letters[k] for k in sorted(letters, reverse=True)]
        return result
