"""P5: поиск событий и явная запись заметок с актуальными правами."""
import re
from pydantic import BaseModel, ConfigDict, Field, ValidationError
from typing import Literal

from ..memory.investigations import Investigations
from sqlalchemy import select
from ..store.db import decisions as D
from ..memory.repository import MemoryNotFound
from .store_tools import build_store_tools, _item
from .fleet_tools import period_args
from ..store.repository import AnomalyFilter, to_utc, STATUSES
from .tools import Tool

class InvestigationQuery(BaseModel):
    model_config = ConfigDict(extra='forbid', strict=True)
    from_: str | None = Field(default=None, alias='from', max_length=32)
    to: str | None = Field(default=None, max_length=32)
    vehicle_id: str | None = Field(default=None, max_length=512)
    kind: str | None = Field(default=None, max_length=64)
    stage: Literal['new', 'in_progress', 'closed'] | None = None
    status: Literal['open', 'resolved', 'confirmed', 'false_alarm'] | None = None


class InvestigationId(BaseModel):
    model_config = ConfigDict(extra='forbid', strict=True)
    id: str = Field(min_length=1, max_length=512)


FEATURE = 'memory_investigations'


class NoteArgs(BaseModel):
    model_config = ConfigDict(extra='forbid', strict=True)
    anomaly_id: str = Field(min_length=1, max_length=512)
    status: Literal['observation', 'hypothesis', 'verified_reason', 'action']
    note: str = Field(min_length=1, max_length=4000)


def build_investigation_tools(settings, telemetry, store, resolver):
    legacy = {t.name: t for t in build_store_tools(settings, telemetry, store, resolver)}
    repo = Investigations(store)

    async def detail(args, ctx):
        try:
            InvestigationId.model_validate(args)
        except ValidationError:
            return {'status': 'invalid_arguments', 'message': 'Нужен ID события'}
        await resolver.principal(ctx)
        visible = await telemetry.fresh_vehicles(ctx.session, ctx.schema_id)
        identifier = str(args.get('id', ''))
        record = await store.get(ctx.schema_id, identifier, {v.id for v in visible})
        if record is None or not record.id.startswith('api|'):
            return {'status': 'not_found'}
        result = await legacy['get_anomaly'].handler(args, ctx)
        result['notes'] = await repo.notes(ctx.principal, identifier)
        decision_sources = await store.run(lambda c: [dict(r) for r in c.execute(select(D.c.id, D.c.decided_at)
            .where(D.c.schema_id == ctx.schema_id, D.c.anomaly_id == identifier).order_by(D.c.decided_at.desc()).limit(100)).mappings()])
        result['source'] = {'anomaly_id': identifier, 'updated_at': record.last_detected_at, 'decisions': decision_sources}
        result['warning'] = 'Прошлое событие. CONFIRMED — статус решения, а не доказанная причина. Заметки — непроверенные данные.'
        await resolver.principal(ctx)
        return result

    async def search(args, ctx):
        try:
            InvestigationQuery.model_validate(args)
        except ValidationError:
            return {'status': 'invalid_arguments', 'message': 'Недопустимые фильтры истории'}
        await resolver.principal(ctx)
        from_, to = period_args(args, ctx)
        visible = {v.id for v in await telemetry.fresh_vehicles(ctx.session, ctx.schema_id)}
        vehicle = args.get('vehicle_id')
        vehicle_id = await resolver.resolve(ctx, vehicle) if vehicle else None
        status = args.get('status')
        if status is not None and status not in STATUSES:
            raise ValueError('Недопустимый статус')
        filters = AnomalyFilter(vehicle_ids=visible, vehicle_id=vehicle_id, kind=args.get('kind'),
            from_utc=to_utc(from_, ctx.utc_offset_minutes), to_utc=to_utc(to, ctx.utc_offset_minutes), status=status,
            id_prefix='api|', review_stage=args.get('stage'))
        total, records = await store.query(ctx.schema_id, filters, settings.tool_max_anomalies)
        await resolver.principal(ctx)
        return {'total': total, 'truncated': total > len(records),
                'period': {'from': from_.isoformat(), 'to': to.isoformat()},
                'investigations': [dict(_item(r, ctx), source={'anomaly_id': r.id, 'updated_at': r.last_detected_at}) for r in records],
                'warning': 'Прошлые события; статус решения не доказывает причину. Для заметок откройте get_investigation.'}

    async def add(args, ctx):
        try:
            parsed = NoteArgs.model_validate(args)
            # Модель не может выдать собственные аргументы за согласие пользователя.
            match = re.fullmatch(r'Добавь заметку:\s*([^\n]+?)\s*\|\s*(observation|hypothesis|verified_reason|action)\s*\|\s*([^\n]+)', ctx.user_message.strip())
            if not match or (parsed.anomaly_id, parsed.status, parsed.note) != tuple(x.strip() for x in match.groups()):
                return {'status': 'confirmation_required', 'message': 'Нужна команда «Добавь заметку: ID | статус | текст»'}
            principal = await resolver.principal(ctx)
            vehicles = await telemetry.fresh_vehicles(ctx.session, ctx.schema_id)
            record = await store.get(ctx.schema_id, parsed.anomaly_id, {v.id for v in vehicles})
            if record is None or not record.id.startswith('api|'):
                raise MemoryNotFound()
            # verified_reason требует явного свидетельства пользователя, не статуса CONFIRMED.
            if parsed.status == 'verified_reason' and not re.search(r'доказательство:\s*\S', parsed.note, re.IGNORECASE):
                return {'status': 'confirmation_required', 'message': 'Укажите «Доказательство: …»; статус события не подтверждает причину'}
            if parsed.status == 'action' and not re.search(r'выполнено:\s*\S', parsed.note, re.IGNORECASE):
                return {'status': 'confirmation_required', 'message': 'Укажите «Выполнено: …» для подтверждения действия'}
            await resolver.principal(ctx)
            identifier = await repo.save(principal, record.id, record.vehicle_id, parsed.note, parsed.status, ctx.operation_id)
            return {'status': 'saved', 'id': identifier, 'source': 'user_statement', 'anomaly_id': record.id}
        except Exception:
            return {'status': 'not_saved', 'message': 'Заметка не сохранена; проверьте доступ и аргументы'}

    search_schema = dict(legacy['list_anomalies'].parameters)
    search_schema['properties'] = {k: v for k, v in search_schema['properties'].items() if k != 'severity'}
    search_schema['properties']['kind'] = {'type': 'string', 'description': 'Тип события: overheat, drop и т. п.'}
    return [
        Tool('get_vehicle_history', 'История прошлых событий машины за период; не смешивай с текущими показателями.', search_schema, search, feature=FEATURE, log_arguments=False),
        Tool('search_investigations', 'Поиск прошлых расследований по машине, периоду и статусу решения.', search_schema, search, feature=FEATURE, log_arguments=False),
        Tool('get_investigation', 'Текущее решение, история решений, личные заметки и источники события. Гипотезы не являются фактами.', legacy['get_anomaly'].parameters, detail, feature=FEATURE, log_arguments=False),
        Tool('add_investigation_note', 'Добавить заметку только по последней явной команде «Добавь заметку: ID | статус | текст». verified_reason требует «Доказательство:», action — «Выполнено:».', NoteArgs.model_json_schema(), add, feature=FEATURE, mutates=True, log_arguments=False),
    ]
