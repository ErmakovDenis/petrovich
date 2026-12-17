"""P5: источники, личные заметки, изменённые решения и видимость машин."""
import asyncio
import json
from dataclasses import replace

from fleet_service.agent.tools import ToolContext
from fleet_service.memory.investigations import Investigations
from .conftest import FakeLLM
from .test_memory_conversations import config
from .test_identity_memory import enroll, headers
from .test_store import scan, resolve
from .test_petrovich_ai_scan import TOWING as INCIDENT, feed_on
from .fakes import FAKE_AI_USER, FAKE_AI_PASSWORD


def test_tools_notes_decisions_and_permissions(make_client, fakes):
    feed_on(fakes)
    with make_client(config(memory_investigations_enabled=True, petrovich_ai_url="http://fakes/petrovich",
                            petrovich_ai_user=FAKE_AI_USER, petrovich_ai_password=FAKE_AI_PASSWORD), llm=FakeLLM(), background_loop=False) as client:
        scan(client, '2026-09-16T06:00:00', '2026-09-16T12:00:00')
        bound = enroll(client)
        async def check():
            return await client.app.state.identity.authenticate(bound['credential'], bound['autographSession'], bound['tenantId'])
        principal = asyncio.run(check())
        ctx = ToolContext(bound['autographSession'], bound['tenantId'], 300,
                          features=frozenset({'memory_investigations'}), principal=principal, check_principal=check)
        registry = client.app.state.agent._tools
        def execute(name, args, context=ctx):
            return json.loads(asyncio.run(registry.execute(name, json.dumps(args), context)))
        args = {'anomaly_id': INCIDENT, 'status': 'hypothesis', 'note': 'Возможна неисправность датчика'}
        assert execute('add_investigation_note', args)['status'] == 'confirmation_required'
        command = f"Добавь заметку: {INCIDENT} | hypothesis | Возможна неисправность датчика"
        authorized = replace(ctx, user_message=command, operation_id='turn-1')
        first = execute('add_investigation_note', args, authorized)
        assert first['status'] == 'saved', first
        assert execute('add_investigation_note', args, authorized)['id'] == first['id']
        detail = execute('get_investigation', {'id': INCIDENT})
        assert len(detail['notes']) == 1
        assert detail['notes'][0]['status'] == 'hypothesis'
        assert detail['source']['anomaly_id'] == INCIDENT
        assert resolve(client, INCIDENT, 'CONFIRMED').status_code == 200
        assert execute('get_investigation', {'id': INCIDENT})['anomaly']['status'] == 'подтверждена'
        assert resolve(client, INCIDENT, None).status_code == 200
        assert execute('get_investigation', {'id': INCIDENT})['anomaly']['status'] == 'ждёт решения'
        result = execute('search_investigations', {'from': '2026-09-16T00:00:00', 'to': '2026-09-17T00:00:00', 'kind': 'towing'})
        assert result['total'] > 0
        assert all(row['type'] == 'towing' for row in result['investigations'])
        other = enroll(client, 'Иван')
        other_ctx = replace(ctx, session=other['autographSession'], principal=asyncio.run(client.app.state.identity.authenticate(
            other['credential'], other['autographSession'], other['tenantId'])), check_principal=None)
        assert execute('get_investigation', {'id': INCIDENT}, other_ctx)['status'] == 'not_found'
        path = f"/v2/me/memory/investigation_note/{first['id']}"
        assert client.delete(path, headers=headers(other)).status_code == 404
        assert client.delete(path, headers=headers(bound)).status_code == 204
        assert execute('get_investigation', {'id': INCIDENT})['notes'] == []


def test_verified_reason_and_action_require_explicit_evidence(make_client, fakes):
    feed_on(fakes)
    with make_client(config(memory_investigations_enabled=True, petrovich_ai_url="http://fakes/petrovich",
                            petrovich_ai_user=FAKE_AI_USER, petrovich_ai_password=FAKE_AI_PASSWORD), llm=FakeLLM(), background_loop=False) as client:
        scan(client, '2026-09-16T06:00:00', '2026-09-16T12:00:00')
        bound = enroll(client)
        principal = asyncio.run(client.app.state.identity.authenticate(bound['credential'], bound['autographSession'], bound['tenantId']))
        for status, note in [('verified_reason', 'CONFIRMED'), ('action', 'Проверить датчик')]:
            ctx = ToolContext(bound['autographSession'], bound['tenantId'], 300, features=frozenset({'memory_investigations'}),
                principal=principal, user_message=f'Добавь заметку: {INCIDENT} | {status} | {note}', operation_id=status)
            result = json.loads(asyncio.run(client.app.state.agent._tools.execute('add_investigation_note',
                json.dumps({'anomaly_id': INCIDENT, 'status': status, 'note': note}), ctx)))
            assert result['status'] == 'confirmation_required'
