"""Исходные факты аналитики, локальный разбор и неизменяемый журнал действий."""

import hashlib
import json
from uuid import uuid4

from sqlalchemy import String, cast, exists, func, insert, literal, select, union_all, update

from .db import anomalies as A, decisions as D
from .db import incident_audit as H, incident_sources as S, incident_source_versions as V, incident_workflows as W

STAGES = ("new", "in_progress", "closed")
RESULTS = {"CONFIRMED": "confirmed", "FALSE_ALARM": "false_alarm", None: None}
RESOLUTIONS = {value: key for key, value in RESULTS.items()}


class IncidentNotFound(ValueError):
    pass


class IncidentConflict(ValueError):
    pass


def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)


def digest(value):
    return hashlib.sha256(encoded(value).encode()).hexdigest()


def state(record, workflow):
    return {
        "stage": workflow["stage"] if workflow else ("closed" if record.resolution else "new"),
        "result": RESULTS[record.resolution],
        "reason": workflow["decision_reason"] if workflow else record.false_alarm_reason,
        "version": workflow["version"] if workflow else 0,
        "updatedAt": workflow["updated_at"] if workflow else record.resolved_at,
    }


def workflow(conn, schema_id, anomaly_id):
    return conn.execute(select(W).where(W.c.schema_id == schema_id, W.c.anomaly_id == anomaly_id)).mappings().first()


def put_workflow(conn, schema_id, anomaly_id, value, old):
    fields = dict(stage=value["stage"], version=value["version"], decision_reason=value["reason"],
                  updated_at=value["updatedAt"])
    if old is None:
        conn.execute(insert(W).values(schema_id=schema_id, anomaly_id=anomaly_id, **fields))
    else:
        conn.execute(update(W).where(W.c.schema_id == schema_id, W.c.anomaly_id == anomaly_id).values(**fields))


def record_resolution(conn, record, resolution, reason, actor_name, origin, decision_id, at, *, stage=None):
    """Согласует решения из старого API приложения с новым журналом в той же транзакции."""
    if not record.id.startswith("api|"):
        return
    old = workflow(conn, record.schema_id, record.id)
    before = state(record, old)
    after = {**before, "result": RESULTS[resolution], "reason": reason,
             "version": before["version"] + 1, "updatedAt": at}
    if stage is not None:
        after["stage"] = stage
    put_workflow(conn, record.schema_id, record.id, after, old)
    conn.execute(insert(H).values(
        id=uuid4().hex, schema_id=record.schema_id, anomaly_id=record.id, actor_name=actor_name,
        origin=origin, occurred_at=at, version=after["version"], before_json=encoded(before), after_json=encoded(after), decision_id=decision_id,
    ))


def save_source(conn, schema_id, detection, at, canonical_id):
    """Один внешний ID — одно событие: новые факты не затрагивают локальный разбор."""
    raw, a = detection.source_event, detection.anomaly
    if type(raw.get("id")) is not int or raw["id"] <= 0:
        raise ValueError("У события аналитики отсутствует положительный числовой ID")
    external = str(raw["id"])
    old = conn.execute(select(S).where(S.c.schema_id == schema_id, S.c.external_id == external)).mappings().first()
    if old and old["vehicle_id"] != a.vehicle_id:
        raise IncidentConflict("Внешнее событие изменило привязку к машине")
    sid = old["anomaly_id"] if old else canonical_id
    if old is None and conn.execute(select(S.c.external_id).where(
        S.c.schema_id == schema_id, S.c.anomaly_id == sid, S.c.external_id != external,
    )).first():
        # Разные события в одну минуту не должны слиться в один разбор.
        sid = f"api|{a.parameter_name}|{external}"
    existing = conn.execute(select(A).where(A.c.schema_id == schema_id, A.c.id == sid)).first()
    facts = dict(
        vehicle_id=a.vehicle_id, vehicle_name=a.vehicle_name, kind=a.parameter_name,
        category=a.category.value, parameter_name=a.parameter_name, parameter_caption=a.parameter_caption,
        source=a.source, severity=a.severity.value, title=a.title, description=a.description,
        value=a.value, score=a.score, start_utc=detection.start_utc, end_utc=detection.end_utc,
        last_detected_at=at,
    )
    if existing is None:
        conn.execute(insert(A).values(schema_id=schema_id, id=sid, first_detected_at=at, **facts))
    else:
        conn.execute(update(A).where(A.c.schema_id == schema_id, A.c.id == sid).values(**facts))
    payload, fingerprint = encoded(raw), digest(raw)
    if old is None or old["payload_hash"] != fingerprint:
        conn.execute(insert(V).values(schema_id=schema_id, external_id=external, payload_json=payload,
                                      payload_hash=fingerprint, observed_at=at))
    if old is None:
        conn.execute(insert(S).values(schema_id=schema_id, external_id=external, anomaly_id=sid,
                                      vehicle_id=a.vehicle_id, payload_json=payload, payload_hash=fingerprint,
                                      first_seen_at=at, last_seen_at=at))
    else:
        conn.execute(update(S).where(S.c.schema_id == schema_id, S.c.external_id == external).values(
            payload_json=payload, payload_hash=fingerprint, last_seen_at=at,
        ))
    return conn.execute(select(A).where(A.c.schema_id == schema_id, A.c.id == sid)).first(), existing is None


class IncidentReviews:
    def __init__(self, store):
        self.store = store

    @staticmethod
    def _record(conn, schema_id, anomaly_id, visible):
        record = conn.execute(select(A).where(A.c.schema_id == schema_id, A.c.id == anomaly_id,
                                              A.c.vehicle_id.in_(list(visible)))).first()
        if record is None or not record.id.startswith("api|"):
            raise IncidentNotFound("Инцидент не найден или недоступен")
        return record

    async def summaries(self, schema_id, records):
        def read(conn):
            rows = {r["anomaly_id"]: r for r in conn.execute(select(W).where(
                W.c.schema_id == schema_id, W.c.anomaly_id.in_([r.id for r in records]),
            )).mappings()}
            return {r.id: state(r, rows.get(r.id)) for r in records}
        return await self.store.run(read)

    async def get(self, schema_id, anomaly_id, visible, *, limit=20, offset=0, source_version=None, include_originals=True):
        if not 1 <= limit <= 50 or offset < 0:
            raise ValueError("Недопустимые параметры истории")

        def read(conn):
            record = self._record(conn, schema_id, anomaly_id, visible)
            current = state(record, workflow(conn, schema_id, anomaly_id))
            new = select(
                H.c.id, H.c.occurred_at, H.c.actor_id, H.c.actor_name, H.c.origin,
                H.c.before_json, H.c.after_json, H.c.comment, H.c.action,
                literal(None).label("resolution"), literal(None).label("reason"), H.c.version,
            ).where(H.c.schema_id == schema_id, H.c.anomaly_id == anomaly_id)
            legacy = select(
                literal("legacy:") + cast(D.c.id, String), D.c.decided_at, literal(None), D.c.user_name, D.c.origin,
                literal(None), literal(None), literal(None), literal(None), D.c.resolution, D.c.reason, literal(0),
            ).where(D.c.schema_id == schema_id, D.c.anomaly_id == anomaly_id,
                    ~exists().where(H.c.decision_id == D.c.id))
            timeline = union_all(new, legacy).subquery()
            total = conn.execute(select(func.count()).select_from(timeline)).scalar_one()
            history = []
            for row in conn.execute(select(timeline).order_by(
                timeline.c.occurred_at.desc(), timeline.c.version.desc(), timeline.c.id.desc(),
            ).limit(limit).offset(offset)).mappings():
                history.append(dict(
                    id=row["id"], at=row["occurred_at"], actorId=row["actor_id"], actorName=row["actor_name"],
                    origin=row["origin"], before=json.loads(row["before_json"]) if row["before_json"] else None,
                    after=json.loads(row["after_json"]) if row["after_json"] else {
                        "result": RESULTS[row["resolution"]], "reason": row["reason"],
                    }, comment=row["comment"], action=row["action"],
                ))
            originals = []
            for row in conn.execute(select(S).where(S.c.schema_id == schema_id, S.c.anomaly_id == anomaly_id)).mappings():
                count = conn.execute(select(func.count()).select_from(V).where(
                    V.c.schema_id == schema_id, V.c.external_id == row["external_id"],
                )).scalar_one()
                version_history = [dict(id=v.id, observedAt=v.observed_at) for v in conn.execute(
                    select(V.c.id, V.c.observed_at).where(V.c.schema_id == schema_id,
                                                        V.c.external_id == row["external_id"])
                    .order_by(V.c.id.desc()).limit(limit).offset(offset)
                )]
                chosen = conn.execute(select(V).where(
                    V.c.schema_id == schema_id, V.c.external_id == row["external_id"],
                    *([V.c.id == source_version] if source_version is not None else []),
                ).order_by(V.c.id.desc()).limit(1)).mappings().first()
                if source_version is not None and chosen is None:
                    continue
                original = dict(
                    externalId=row["external_id"], firstSeenAt=row["first_seen_at"],
                    lastSeenAt=row["last_seen_at"], versions=count,
                    selectedVersion=chosen["id"] if chosen else None, versionHistory=version_history,
                    versionsOffset=offset, versionsTruncated=offset + len(version_history) < count,
                )
                if include_originals:
                    original["facts"] = json.loads(chosen["payload_json"] if chosen else row["payload_json"])
                originals.append(original)
            if source_version is not None and not originals:
                raise IncidentNotFound("Исходная версия события не найдена или недоступна")
            return dict(id=anomaly_id, review=current, history=history, historyTotal=total,
                        historyOffset=offset, historyTruncated=offset + len(history) < total,
                        originals=originals, source="analytics_api_cache")
        return await self.store.run(read)

    async def update(self, schema_id, anomaly_id, visible, patch, expected_version, actor_id, actor_name, operation, at):
        allowed = {"stage", "result", "reason", "comment", "action"}
        if (not patch or set(patch) - allowed or not operation or not actor_id
                or type(expected_version) is not int or expected_version < 0):
            raise ValueError("Недопустимое изменение разбора")
        if "stage" in patch and patch["stage"] not in STAGES:
            raise ValueError("Недопустимый этап")
        if "result" in patch and patch["result"] not in RESOLUTIONS:
            raise ValueError("Недопустимый результат")
        for key in ("reason", "comment", "action"):
            if key in patch and patch[key] is not None:
                value = patch[key]
                if not isinstance(value, str) or not value.strip() or len(value) > (500 if key == "reason" else 4000):
                    raise ValueError("Недопустимый текст разбора")
            elif key in patch and key != "reason":
                raise ValueError("Комментарий и выполненное действие не могут быть пустыми")
        operation_key = digest([schema_id, actor_id, operation])
        fingerprint = digest([anomaly_id, patch, expected_version])

        def write(conn):
            record = self._record(conn, schema_id, anomaly_id, visible)
            previous = conn.execute(select(H).where(H.c.id == operation_key)).mappings().first()
            if previous:
                if previous["request_hash"] != fingerprint:
                    raise IncidentConflict("Операция уже выполнена с другими параметрами")
                return dict(status="saved", id=anomaly_id, review=json.loads(previous["after_json"]), replayed=True)
            old = workflow(conn, schema_id, anomaly_id)
            before = state(record, old)
            if before["version"] != expected_version:
                raise IncidentConflict("Разбор уже изменён другим пользователем; перечитайте карточку")
            after = {**before, **{k: v for k, v in patch.items() if k in ("stage", "result", "reason")},
                     "version": before["version"] + 1, "updatedAt": at}
            if "result" in patch and patch["result"] != before["result"] and "reason" not in patch:
                after["reason"] = None
            if after["result"] == "false_alarm" and not after["reason"]:
                raise ValueError("Для ложной тревоги нужна причина")
            decision_id = None
            if after["result"] != before["result"] or after["reason"] != before["reason"]:
                resolution = RESOLUTIONS[after["result"]]
                conn.execute(update(A).where(A.c.schema_id == schema_id, A.c.id == anomaly_id).values(
                    resolution=resolution, false_alarm_reason=after["reason"] if resolution == "FALSE_ALARM" else None,
                    resolved_by=(actor_name or actor_id) if resolution else None, resolved_at=at if resolution else None,
                ))
                decision_id = conn.execute(insert(D).values(
                    schema_id=schema_id, anomaly_id=anomaly_id, resolution=resolution, reason=after["reason"],
                    user_name=actor_name or actor_id, decided_at=at, origin="assistant",
                )).inserted_primary_key[0]
            put_workflow(conn, schema_id, anomaly_id, after, old)
            conn.execute(insert(H).values(
                id=operation_key, schema_id=schema_id, anomaly_id=anomaly_id, actor_id=actor_id,
                actor_name=actor_name, origin="assistant", occurred_at=at, version=after["version"], before_json=encoded(before),
                after_json=encoded(after), comment=patch.get("comment"), action=patch.get("action"),
                request_hash=fingerprint, decision_id=decision_id,
            ))
            return dict(status="saved", id=anomaly_id, review=after, replayed=False)
        return await self.store.run(write, write=True)
