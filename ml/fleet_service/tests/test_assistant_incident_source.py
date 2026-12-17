"""Ассистент читает инциденты команды аналитики без запуска детекторов."""

import json

import pytest

from fleet_service.agent.prompt import build_messages
from fleet_service.agent.tools import ToolContext
from fleet_service.schemas.chat import ChatRequest

from .conftest import ask, test_settings
from .fakes import SCHEMA_ID, VALID_TOKEN
from .test_anomalies_check import run_check
from .test_chat_api import ANOMALY
from .test_petrovich_ai_scan import DRAIN, feed_on, scan, settings


@pytest.mark.parametrize('mode', ['ok', 'empty', 'down', 'disabled', 'bad_credentials'])
def test_assistant_never_runs_detectors_or_raw_telemetry(make_client, fakes, monkeypatch, mode):
    feed_on(fakes)
    if mode in ('empty', 'down'):
        fakes.state.petrovich_ai = mode
    config = test_settings() if mode == 'disabled' else settings()
    if mode == 'bad_credentials':
        config = settings(petrovich_ai_password='wrong')

    def forbidden(*args, **kwargs):
        raise AssertionError('Ассистент не должен запускать детекторы или загружать сырые таблицы')

    with make_client(config) as client:
        monkeypatch.setattr('fleet_service.rules.baseline.detect_episodes', forbidden)
        monkeypatch.setattr(client.app.state.telemetry_service, 'telemetry', forbidden)
        monkeypatch.setattr(client.app.state.check_service._analytics, 'run', forbidden)
        result = run_check(client, {'vehicle_id': 'veh-1', 'from': '2026-09-16T06:00', 'to': '2026-09-16T12:00'})
        expected = 'anomalies_found' if mode == 'ok' else 'no_anomalies' if mode == 'empty' else 'analytics_unavailable'
        assert result['outcome'] == expected
        assert result['rulesAnomalies'] == 0
        assert result['source'] == 'analytics_api'
        assert all(item['source'] == 'API Петрович AI' for item in result['anomalies'])
        assert fakes.state.analytics_requests == []


def test_assistant_cache_never_exposes_rule_incidents(make_client, fakes):
    feed_on(fakes)
    with make_client(settings()) as client:
        scan(client)
        fakes.state.petrovich_ai = 'down'
        fallback = scan(client, fallback_rules=True)
        rule_id = next(a['id'] for row in fallback['results'] for a in row['anomalies'] if a['id'].startswith('rule|'))
        registry = client.app.state.agent._tools
        ctx = ToolContext(VALID_TOKEN, SCHEMA_ID, 300)

        def execute(name, args):
            return json.loads(client.portal.call(registry.execute, name, json.dumps(args), ctx))

        result = execute('list_anomalies', {'from': '2026-09-16T00:00', 'to': '2026-09-17T00:00'})
        assert result['source'] == 'analytics_api_cache'
        assert result['apiUpdatedAt'] is not None
        assert {a['id'] for a in result['anomalies']} >= {DRAIN}
        assert all(a['id'].startswith('api|') for a in result['anomalies'])
        assert 'error' in execute('get_anomaly', {'id': rule_id})
        assert execute('get_anomaly', {'id': DRAIN})['anomaly']['id'] == DRAIN


def test_rule_card_is_not_passed_to_assistant():
    anomaly = {**ANOMALY, 'id': 'rule|fuel_drain|private', 'description': 'СТАРОЕ ПРАВИЛО'}
    request = ChatRequest.model_validate(ask('Объясни событие', anomaly=anomaly))
    messages = build_messages('Промпт', request)
    assert not any('СТАРОЕ ПРАВИЛО' in message['content'] for message in messages)
    assert any('не из API команды аналитики' in message['content'] for message in messages)
    stored = build_messages('Промпт', ChatRequest.model_validate(ask('Объясни', anomalyId=anomaly['id'])),
                            stored_anomaly=anomaly)
    assert not any('СТАРОЕ ПРАВИЛО' in message['content'] for message in stored)
