"""Личная история включена по умолчанию, явное отключение сохранено."""

from pathlib import Path

from telegram_bot.config import Settings


def test_history_default_and_explicit_opt_out(monkeypatch):
    monkeypatch.delenv('TB_CHAT_V2_ENABLED', raising=False)
    credentials = dict(bot_token='fake-bot-token', stand_token='fake-stand-token')
    assert Settings(_env_file=None, **credentials).chat_v2_enabled is True
    example = Path(__file__).resolve().parents[1] / '.env.example'
    assert Settings(_env_file=example, **credentials).chat_v2_enabled is True
    monkeypatch.setenv('TB_CHAT_V2_ENABLED', 'false')
    assert Settings(_env_file=None, **credentials).chat_v2_enabled is False
