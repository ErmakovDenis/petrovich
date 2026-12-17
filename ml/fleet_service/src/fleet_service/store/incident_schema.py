"""Таблицы исходных событий аналитики и отдельного локального разбора."""

from sqlalchemy import BigInteger, CheckConstraint, Column, Index, Integer, String, Table, Text


def define_incident_tables(metadata):
    sources = Table(
        "incident_sources", metadata,
        Column("schema_id", String(64), primary_key=True),
        Column("external_id", String(128), primary_key=True),
        Column("anomaly_id", String(512), nullable=False),
        Column("vehicle_id", String(128), nullable=False),
        Column("payload_json", Text, nullable=False),
        Column("payload_hash", String(64), nullable=False),
        Column("first_seen_at", BigInteger, nullable=False),
        Column("last_seen_at", BigInteger, nullable=False),
        Index("ix_incident_sources_anomaly", "schema_id", "anomaly_id"),
    )
    versions = Table(
        "incident_source_versions", metadata,
        Column("id", Integer, primary_key=True, autoincrement=True),
        Column("schema_id", String(64), nullable=False),
        Column("external_id", String(128), nullable=False),
        Column("payload_json", Text, nullable=False),
        Column("payload_hash", String(64), nullable=False),
        Column("observed_at", BigInteger, nullable=False),
        Index("ix_incident_source_versions_event", "schema_id", "external_id", "id"),
    )
    workflows = Table(
        "incident_workflows", metadata,
        Column("schema_id", String(64), primary_key=True),
        Column("anomaly_id", String(512), primary_key=True),
        Column("stage", String(16), nullable=False),
        Column("version", Integer, nullable=False),
        Column("decision_reason", Text),
        Column("updated_at", BigInteger, nullable=False),
        CheckConstraint("stage IN ('new','in_progress','closed')", name="ck_incident_workflow_stage"),
        CheckConstraint("version >= 0", name="ck_incident_workflow_version"),
    )
    audit = Table(
        "incident_audit", metadata,
        Column("id", String(64), primary_key=True),
        Column("schema_id", String(64), nullable=False),
        Column("anomaly_id", String(512), nullable=False),
        Column("actor_id", String(64)),
        Column("actor_name", String(200)),
        Column("origin", String(16), nullable=False),
        Column("occurred_at", BigInteger, nullable=False),
        Column("version", Integer, nullable=False),
        Column("before_json", Text, nullable=False),
        Column("after_json", Text, nullable=False),
        Column("comment", Text),
        Column("action", Text),
        Column("request_hash", String(64)),
        Column("decision_id", Integer),
        Index("ix_incident_audit_event", "schema_id", "anomaly_id", "occurred_at"),
        Index("ix_incident_audit_decision", "decision_id"),
    )
    return sources, versions, workflows, audit
