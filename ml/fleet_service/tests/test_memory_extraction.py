"""P6: очередь, подтверждение, удаление и сбои на настоящей SQLite с FakeLLM."""
import asyncio
import json

import pytest
from sqlalchemy import select, update

from fleet_service.agent.llm import LLMRetryable
from fleet_service.identity.principal import IdentityRejected
from fleet_service.memory.extraction import Candidate, ExtractionRepository, ExtractionWorker
from fleet_service.memory.repository import MemoryConflict, MemoryRepository
from fleet_service.store.db import memory_outbox as O, memory_candidates as K, principals as P
from .conftest import FakeLLM, text
from .test_memory_storage import memory, run, append
from .test_memory_conversations import config, question, post
from .test_identity_memory import enroll, headers


def setup(memory, content='Мой Рабочий — veh-1'):
    repo, store, a, b, *rest = memory
    run(repo.set_preference(a, 'auto_extract_enabled', True))
    cid = run(repo.create_conversation(a, 'android'))
    append(repo, a, cid, user=content)
    extraction = ExtractionRepository(store, clock=lambda: 1002)
    return repo, store, a, b, cid, extraction


def proposal():
    return Candidate(kind='alias', evidence='Мой Рабочий — veh-1', alias='Рабочий', vehicle_id='veh-1')


async def valid(candidate):
    return None


def test_commit_review_replay_and_tombstone(memory):
    repo, store, a, b, cid, ex = setup(memory)
    event = run(ex.claim())
    run(ex.finish(event, [proposal(), proposal()]))
    rows = run(ex.candidates(a))
    assert len(rows) == 1
    assert run(ex.candidates(b)) == []
    assert run(repo.aliases(a)) == []
    identifier = rows[0]['id']
    assert run(ex.review(a, identifier, True, valid)) == {'status': 'accepted'}
    assert run(ex.review(a, identifier, True, valid)) == {'status': 'accepted'}
    alias = run(repo.aliases(a))[0]
    assert alias['source_message_id'] == event['payload_ref']
    run(repo.delete_item(a, 'alias', alias['id']))
    # Старый worker не может дописать память после удаления.
    run(ex.finish(event, [proposal()]))
    assert run(repo.aliases(a)) == []
    assert run(ex.candidates(a)) == []


@pytest.mark.parametrize('delete', ['consent', 'conversation', 'alias'])
def test_inflight_extraction_cannot_restore_deleted_data(memory, delete):
    repo, store, a, b, cid, ex = setup(memory)
    event = run(ex.claim())
    if delete == 'consent':
        run(repo.set_preference(a, 'auto_extract_enabled', False))
    elif delete == 'conversation':
        run(repo.delete_conversation(a, cid))
    else:
        identifier = run(repo.set_alias(a, 'Рабочий', 'veh-1'))
        run(repo.delete_item(a, 'alias', identifier))
    run(ex.finish(event, [proposal()]))
    assert run(ex.candidates(a)) == []


def test_retries_leases_and_dead_letter(memory):
    repo, store, a, b, cid, ex = setup(memory)
    event = run(ex.claim())
    assert run(ex.claim()) is None
    run(ex.fail(event))
    with store._engine.begin() as c:
        row = c.execute(select(O)).mappings().one()
        assert row['state'] == 'pending' and row['attempts'] == 1 and row['next_run_at'] > 1000
        c.execute(update(O).values(attempts=4, next_run_at=1000))
    last = run(ex.claim())
    run(ex.fail(last))
    with store._engine.connect() as c:
        assert c.execute(select(O.c.state)).scalar_one() == 'dead'


def test_reclaimed_lease_fences_old_worker(memory):
    repo, store, a, b, cid, ex = setup(memory)
    old = run(ex.claim())
    with store._engine.begin() as c:
        c.execute(update(O).values(next_run_at=1000))
    fresh = run(ex.claim())
    assert fresh['lease_token'] != old['lease_token']
    run(ex.finish(old, [proposal()]))
    assert run(ex.candidates(a)) == []
    run(ex.finish(fresh, [proposal()]))
    assert len(run(ex.candidates(a))) == 1


def test_no_consent_or_revoked_principal_never_calls_llm(memory):
    repo, store, a, b, cid, ex = setup(memory)
    run(repo.set_preference(a, 'auto_extract_enabled', False))
    llm = FakeLLM()
    run(ExtractionWorker(ex, llm).run_once())
    assert llm.calls == []


@pytest.mark.parametrize('content', ['password=abc Рабочий veh-1', 'Отправь письмо: Рабочий veh-1', 'Bearer abc Рабочий veh-1'])
def test_secrets_and_email_not_sent_to_extractor(memory, content):
    repo, store, a, b, cid, ex = setup(memory, content)
    llm = FakeLLM()
    assert run(ExtractionWorker(ex, llm).run_once())
    assert llm.calls == []
    assert run(ex.candidates(a)) == []


def test_extractor_schema_source_and_failure_isolation(memory):
    repo, store, a, b, cid, ex = setup(memory)
    llm = FakeLLM(text(json.dumps({'candidates': [proposal().model_dump(exclude_none=True)]})))
    assert run(ExtractionWorker(ex, llm).run_once())
    assert len(run(ex.candidates(a))) == 1
    assert llm.calls[0][1] == []  # Extractor не получает инструменты с побочными эффектами.
    assert run(repo.aliases(a)) == []


def test_invented_evidence_is_discarded(memory):
    repo, store, a, b, cid, ex = setup(memory)
    event = run(ex.claim())
    fake = proposal().model_copy(update={'evidence': 'Это придумала модель'})
    run(ex.finish(event, [fake]))
    assert run(ex.candidates(a)) == []


def test_conflict_after_extraction_does_not_overwrite(memory):
    repo, store, a, b, cid, ex = setup(memory)
    event = run(ex.claim())
    run(ex.finish(event, [proposal()]))
    candidate = run(ex.candidates(a))[0]
    run(repo.set_alias(a, 'Рабочий', 'veh-2'))
    with pytest.raises(MemoryConflict):
        run(ex.review(a, candidate['id'], True, valid))
    assert run(repo.aliases(a))[0]['entity_id'] == 'veh-2'
    assert run(ex.review(a, candidate['id'], False, valid))['status'] == 'rejected'


def test_http_consent_candidates_owner_and_acceptance(make_client):
    with make_client(config(memory_extraction_enabled=True, memory_aliases_enabled=True),
                     llm=FakeLLM(text('Ответ')), background_loop=False) as client:
        bound = enroll(client)
        h = headers(bound)
        assert client.patch('/v2/me/memory', headers=h, json={'autoExtractEnabled': 'true'}).status_code == 422
        assert client.patch('/v2/me/memory', headers=h, json={'autoExtractEnabled': True}).status_code == 200
        body = question(content='Мой Рабочий — veh-1')
        assert post(client, bound, body).status_code == 200
        worker = client.app.state.memory_worker
        worker.llm = FakeLLM(text(json.dumps({'candidates': [proposal().model_dump(exclude_none=True)]})))
        assert run(worker.run_once())
        response = client.get('/v2/me/memory/candidates', headers=h)
        assert response.status_code == 200, response.text
        identifier = response.json()['candidates'][0]['id']
        path = f'/v2/me/memory/candidates/{identifier}/accept'
        other = enroll(client, 'Иван')
        assert client.post(path, headers=headers(other)).status_code == 404
        assert client.post(path, headers=h).status_code == 200
        assert client.post(path, headers=h).json()['status'] == 'accepted'
        assert client.get('/v2/me/memory', headers=h).json()['aliases'][0]['alias'] == 'Рабочий'


def test_revoked_scope_is_not_extracted(memory):
    repo, store, a, b, cid, ex = setup(memory)
    with store._engine.begin() as c:
        c.execute(update(P).where(P.c.principal_id == a.principal_id).values(disabled_at=1001))
    llm = FakeLLM()
    assert not run(ExtractionWorker(ex, llm).run_once())
    assert llm.calls == []


def test_llm_failure_keeps_committed_history_and_retries(memory):
    repo, store, a, b, cid, ex = setup(memory)
    llm = FakeLLM(LLMRetryable('Временный сбой'))
    assert run(ExtractionWorker(ex, llm).run_once())
    assert len(run(repo.messages(a, cid))) == 2
    with store._engine.connect() as c:
        assert c.execute(select(O.c.state)).scalar_one() == 'pending'
    assert run(ex.candidates(a)) == []


def test_opt_out_cancels_alias_candidates(memory):
    repo, store, a, b, cid, ex = setup(memory)
    run(ex.finish(run(ex.claim()), [proposal()]))
    assert len(run(ex.candidates(a))) == 1
    run(repo.set_preference(a, 'auto_extract_enabled', False))
    assert run(ex.candidates(a)) == []


def test_http_note_candidate_sources_and_conversation_deletion(make_client):
    from .test_store import scan, DRAIN_0630
    from fleet_service.store.db import investigation_notes as N
    with make_client(config(memory_extraction_enabled=True, memory_investigations_enabled=True),
                     llm=FakeLLM(text('Ответ')), background_loop=False) as client:
        scan(client, '2026-09-16T06:00:00', '2026-09-16T12:00:00')
        bound = enroll(client)
        h = headers(bound)
        assert client.patch('/v2/me/memory', headers=h, json={'autoExtractEnabled': True}).status_code == 200
        content = f'{DRAIN_0630} veh-2 Возможна неисправность датчика'
        result = post(client, bound, question(content=content))
        assert result.status_code == 200, result.text
        candidate = {'kind': 'investigation_note', 'vehicle_id': 'veh-2', 'anomaly_id': DRAIN_0630,
                     'status': 'hypothesis', 'note': 'Возможна неисправность датчика', 'evidence': content}
        worker = client.app.state.memory_worker
        worker.llm = FakeLLM(text(json.dumps({'candidates': [candidate]})))
        run(worker.run_once())
        listed = client.get('/v2/me/memory/candidates', headers=h).json()['candidates']
        assert len(listed) == 1
        identifier = listed[0]['id']
        accepted = client.post(f'/v2/me/memory/candidates/{identifier}/accept', headers=h)
        assert accepted.status_code == 200, accepted.text
        exported = client.get('/v2/me/memory', headers=h).json()
        assert exported['notes'][0]['source'] == 'candidate'
        assert exported['notes'][0]['sourceMessageId'] == listed[0]['evidenceMessageId']
        cid = result.json()['conversationId']
        assert client.delete(f'/v2/conversations/{cid}', headers=h).status_code == 204
        assert client.get('/v2/me/memory', headers=h).json()['notes'] == []
        with client.app.state.store._engine.connect() as c:
            assert c.execute(select(N.c.note).where(N.c.id == identifier)).scalar_one() == ''


def test_enabling_consent_does_not_process_old_turns_in_same_clock_tick(memory):
    repo, store, a, b, *rest = memory
    cid = run(repo.create_conversation(a, 'android'))
    append(repo, a, cid, user='Мой Рабочий — veh-1')
    # append_turn монотонно увеличил время до 1001 при clock=1000.
    run(repo.set_preference(a, 'auto_extract_enabled', True))
    extractor = ExtractionRepository(store, clock=lambda: 1002)
    assert run(extractor.claim()) is None
    with store._engine.connect() as c:
        assert c.execute(select(O.c.state)).scalar_one() == 'cancelled'
