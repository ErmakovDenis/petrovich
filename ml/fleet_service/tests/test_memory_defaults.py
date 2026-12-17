"""Штатная память без технических переключателей; согласие остаётся отдельным."""

import json

import pytest

from fleet_service.config import Settings

from .conftest import FakeLLM, test_settings, text
from .test_identity_memory import enroll, headers
from .test_memory_conversations import question, post


FLAGS = (
    'identity_enabled', 'chat_v2_enabled', 'memory_aliases_enabled',
    'memory_preferences_enabled', 'memory_investigations_enabled', 'memory_extraction_enabled',
)


def test_memory_defaults_and_explicit_environment_opt_out(monkeypatch):
    for field in FLAGS:
        monkeypatch.delenv('FS_' + field.upper(), raising=False)
    monkeypatch.delenv('FS_IDENTITY_ACCOUNT_LIFECYCLE', raising=False)
    settings = Settings(_env_file=None)
    assert all(getattr(settings, field) for field in FLAGS)
    assert settings.identity_account_lifecycle == 'managed'
    for field in FLAGS:
        monkeypatch.setenv('FS_' + field.upper(), 'false')
    monkeypatch.setenv('FS_IDENTITY_ACCOUNT_LIFECYCLE', 'unconfigured')
    settings = Settings(_env_file=None)
    assert not any(getattr(settings, field) for field in FLAGS)
    assert settings.identity_account_lifecycle == 'unconfigured'


def test_default_chat_requires_identity_replays_and_keeps_memory_private(make_client):
    llm = FakeLLM(text('Ответ из личного разговора'))
    with make_client(llm=llm, background_loop=False) as client:
        assert client.post('/v2/chat', json=question()).status_code == 401
        bound = enroll(client)
        other = enroll(client, 'Иван')
        first = post(client, bound, question())
        assert first.status_code == 200, first.text
        cid = first.json()['conversationId']
        assert post(client, bound, question()).json() == first.json()
        assert len(llm.calls) == 1
        tools = {item['function']['name'] for item in llm.calls[0][1]}
        assert {'set_vehicle_alias', 'set_user_preference', 'get_investigation'} <= tools
        assert client.get(f'/v2/conversations/{cid}/messages', headers=headers(other)).status_code == 404
        memory = client.get('/v2/me/memory', headers=headers(bound))
        assert memory.status_code == 200
        assert memory.json()['extractionAvailable'] is True
        assert memory.json()['autoExtractEnabled'] is False


def test_default_extraction_needs_consent_and_confirmation(make_client):
    content = 'Мой Рабочий — veh-1'
    llm = FakeLLM(text('Ответ без извлечения'), text('Ответ после согласия'), text(json.dumps({
        'candidates': [{'kind': 'alias', 'alias': 'Рабочий', 'vehicle_id': 'veh-1', 'evidence': content}],
    }, ensure_ascii=False)))
    with make_client(llm=llm, background_loop=False) as client:
        bound = enroll(client)
        h = headers(bound)
        assert post(client, bound, question(content=content)).status_code == 200
        # Отсутствие согласия запрещает отдельное обращение к модели для извлечения.
        assert client.portal.call(client.app.state.memory_worker.run_once) is False
        assert len(llm.calls) == 1
        assert client.patch('/v2/me/memory', headers=h, json={'autoExtractEnabled': True}).status_code == 200
        assert post(client, bound, question(identifier='new-message', content=content)).status_code == 200
        assert client.portal.call(client.app.state.memory_worker.run_once) is True
        candidates = client.get('/v2/me/memory/candidates', headers=h).json()['candidates']
        assert len(candidates) == 1
        assert client.get('/v2/me/memory', headers=h).json()['aliases'] == []
        path = f"/v2/me/memory/candidates/{candidates[0]['id']}/accept"
        assert client.post(path, headers=h).status_code == 200
        assert client.post(path, headers=h).json()['status'] == 'accepted'
        memory = client.get('/v2/me/memory', headers=h).json()
        assert memory['aliases'][0]['alias'] == 'Рабочий'


@pytest.mark.parametrize('enabled', [True, False])
def test_preference_tool_reports_extraction_only_with_consent(make_client, enabled):
    from .test_memory_preferences import context
    from .test_memory_aliases import registry, execute

    with make_client(test_settings(memory_extraction_enabled=enabled), background_loop=False) as client:
        bound = enroll(client)
        ctx = context(client, bound)
        tools = registry(client)
        assert execute(client, tools, 'get_user_preferences', {}, ctx)['extractionRunning'] is False
        result = client.patch('/v2/me/memory', headers=headers(bound), json={'autoExtractEnabled': True})
        assert result.status_code == (200 if enabled else 503)
        assert execute(client, tools, 'get_user_preferences', {}, ctx)['extractionRunning'] is enabled


@pytest.mark.parametrize('enabled', [True, False])
def test_consent_reply_describes_actual_server_setting(enabled):
    from fleet_service.agent.tools import ToolContext
    from fleet_service.identity.principal import Principal
    from fleet_service.memory.preferences import preference_intent, preference_reply

    ctx = ToolContext('fake-session', 'schema-1', 300,
        principal=Principal('schema-1', 'fake-principal', frozenset({'schema-1'})),
        preference_intent=preference_intent('Разрешаю предлагать память из переписки'))
    ctx.preference_results.append({'status': 'saved'})
    reply = preference_reply(ctx, 'Готово', extraction_enabled=enabled)
    if enabled:
        assert 'Каждую запись нужно подтвердить' in reply
        assert 'выключен' not in reply
    else:
        assert 'Согласие сохранено' in reply and 'выключен' in reply
