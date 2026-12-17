"""Ошибки и границы выгрузки ленты соседнего сервиса без внешних запросов."""

import asyncio
from datetime import date

import httpx
import pytest

from fleet_service.petrovich_ai.client import PetrovichAiClient

from .test_petrovich_ai_scan import settings


def fetch(handler):
    async def run():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as http:
            return await PetrovichAiClient(settings(), http).events(date(2026, 9, 15), date(2026, 9, 16))

    return asyncio.run(run())


def test_pagination_excludes_synthetic_events():
    offsets = []

    def handle(request):
        if request.url.path.endswith('/auth/login'):
            return httpx.Response(200, headers={'set-cookie': 'petrovich_session=fake; Path=/'})
        assert request.headers['cookie'] == 'petrovich_session=fake'
        assert request.url.params['synthetic'] == 'exclude'
        assert request.url.params['date_from'] == '2026-09-15'
        assert request.url.params['date_to'] == '2026-09-16'
        offset = int(request.url.params['offset'])
        offsets.append(offset)
        return httpx.Response(200, json={'items': [{'id': i} for i in range(offset, min(offset + 200, 201))],
                                         'total': 201})

    assert len(fetch(handle)) == 201
    assert offsets == [0, 200]


@pytest.mark.parametrize('body', [[], None, {'items': [None], 'total': 1},
                                      {'items': [], 'total': 1}, {'items': [], 'total': True}])
def test_invalid_or_incomplete_feed_is_unavailable(body):
    logins = []

    def handle(request):
        if request.url.path.endswith('/auth/login'):
            logins.append(request)
            return httpx.Response(200, headers={'set-cookie': 'petrovich_session=fake; Path=/'})
        return httpx.Response(200, json=body)

    assert fetch(handle) is None
    assert len(logins) == 1


def test_limit_does_not_return_partial_feed_as_success():
    def handle(request):
        if request.url.path.endswith('/auth/login'):
            return httpx.Response(200, headers={'set-cookie': 'petrovich_session=fake; Path=/'})
        offset = int(request.url.params['offset'])
        return httpx.Response(200, json={'items': [{'id': i} for i in range(offset, offset + 200)], 'total': 2001})

    assert fetch(handle) is None


def test_event_timestamp_does_not_depend_on_server_timezone(monkeypatch):
    import os
    import time
    from datetime import UTC, datetime

    from fleet_service.petrovich_ai.mapping import to_anomaly
    from fleet_service.schemas.contract import Vehicle

    if not hasattr(time, 'tzset'):
        pytest.skip('Смена часового пояса процесса недоступна')
    original = os.environ.get('TZ')
    try:
        monkeypatch.setenv('TZ', 'Asia/Yekaterinburg')
        time.tzset()
        anomaly, start, _ = to_anomaly(
            {'id': 1, 'kind': 'fuel_drain', 'severity': 'medium', 'started_at': '2026-09-16T01:10:00Z'},
            Vehicle(id='veh-1', name='Машина'), 300,
        )
        assert anomaly.detected_at == int(datetime(2026, 9, 16, 1, 10, tzinfo=UTC).timestamp() * 1000)
        assert start == datetime(2026, 9, 16, 6, 10)
    finally:
        if original is None:
            monkeypatch.delenv('TZ', raising=False)
        else:
            monkeypatch.setenv('TZ', original)
        time.tzset()
