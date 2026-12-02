"""История событий и личные заметки; решение о событии не является доказанной причиной."""
import hashlib
from uuid import UUID

from sqlalchemy import insert, select, update

from ..store.db import investigation_notes as N, anomalies as A, conversation_turns as T
from .repository import MemoryRepository, MemoryNotFound, MemoryConflict, bounded, owner

STATUSES = ('observation', 'hypothesis', 'verified_reason', 'action')


class Investigations(MemoryRepository):
    async def notes(self, principal, anomaly_id):
        return await self._run(principal, lambda c: [dict(r) for r in c.execute(
            select(N).where(N.c.tenant_id == principal.tenant_id, N.c.author_id == principal.principal_id,
                            N.c.anomaly_id == anomaly_id, N.c.deleted_at.is_(None))
            .order_by(N.c.created_at).limit(50)).mappings()])

    def add(self, conn, principal, anomaly_id, vehicle_id, note, status, identifier, source_message=None, source_type="explicit"):
        bounded(note, 4000)
        if status not in STATUSES:
            raise ValueError('Недопустимый статус заметки')
        record = conn.execute(select(A).where(A.c.schema_id == principal.tenant_id,
                                             A.c.id == anomaly_id, A.c.vehicle_id == vehicle_id)).first()
        if record is None:
            raise MemoryNotFound()
        old = conn.execute(select(N).where(N.c.id == identifier)).mappings().first()
        if old:
            if old['author_id'] != principal.principal_id or old['tenant_id'] != principal.tenant_id:
                raise MemoryConflict()
            if old['deleted_at'] is not None or (old['anomaly_id'], old['vehicle_id'], old['note'], old['status']) != (anomaly_id, vehicle_id, note, status):
                raise MemoryConflict()
            return identifier
        conn.execute(insert(N).values(id=identifier, tenant_id=principal.tenant_id, author_id=principal.principal_id,
                                      anomaly_id=anomaly_id, vehicle_id=vehicle_id, note=note, status=status,
                                      source_message_id=source_message, source_type=source_type,
                                      created_at=self._clock(), updated_at=self._clock()))
        self._audit(conn, principal, 'create', 'investigation_note', identifier, self._clock())
        return identifier

    async def save(self, principal, anomaly_id, vehicle_id, note, status, operation):
        identifier = str(UUID(hashlib.sha256((principal.principal_id + operation).encode()).hexdigest()[:32]))
        def work(c):
            message = c.execute(select(T.c.user_message_id).where(T.c.id == operation)).scalar_one_or_none()
            return self.add(c, principal, anomaly_id, vehicle_id, note, status, identifier, message)
        return await self._run(principal, work, write=True)

    async def all_notes(self, principal, visible, limit=100, offset=0):
        return await self._run(principal, lambda c: [dict(r) for r in c.execute(
            select(N).join(A, (A.c.schema_id == N.c.tenant_id) & (A.c.id == N.c.anomaly_id) & (A.c.vehicle_id == N.c.vehicle_id))
            .where(N.c.tenant_id == principal.tenant_id, N.c.author_id == principal.principal_id,
                   N.c.vehicle_id.in_(visible), N.c.deleted_at.is_(None))
            .order_by(N.c.created_at, N.c.id).limit(limit).offset(offset)).mappings()])

    async def delete(self, principal, identifier):
        def work(conn):
            row = conn.execute(select(N).where(N.c.tenant_id == principal.tenant_id,
                N.c.author_id == principal.principal_id, N.c.id == identifier)).first()
            if not row:
                raise MemoryNotFound()
            conn.execute(update(N).where(N.c.id == identifier).values(note='', deleted_at=self._clock(), updated_at=self._clock()))
            from ..store.db import memory_candidates as K, memory_outbox as O
            conn.execute(update(K).where(owner(K, principal), K.c.kind == 'investigation_note').values(status='rejected', payload_json='{}'))
            conn.execute(update(O).where(owner(O, principal), O.c.state.in_(['pending', 'processing'])).values(state='cancelled', lease_token=None))
            conn.execute(update(K).where(owner(K, principal), K.c.target_id == identifier).values(status='deleted', payload_json='{}'))
            self._audit(conn, principal, 'delete', 'investigation_note', identifier, self._clock())
        await self._run(principal, work, write=True)
