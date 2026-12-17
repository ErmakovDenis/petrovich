"""Исходные события команды аналитики и независимый локальный разбор.

Старые решения остаются в decisions и доступны вместе с новым журналом.
Исходные ответы API для старых записей не восстанавливаются предположениями.
"""

import sqlalchemy as sa
from alembic import op

revision = "0018"
down_revision = "0017"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "incident_sources",
        sa.Column("schema_id", sa.String(64), primary_key=True),
        sa.Column("external_id", sa.String(128), primary_key=True),
        sa.Column("anomaly_id", sa.String(512), nullable=False),
        sa.Column("vehicle_id", sa.String(128), nullable=False),
        sa.Column("payload_json", sa.Text, nullable=False),
        sa.Column("payload_hash", sa.String(64), nullable=False),
        sa.Column("first_seen_at", sa.BigInteger, nullable=False),
        sa.Column("last_seen_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_incident_sources_anomaly", "incident_sources", ["schema_id", "anomaly_id"])
    op.create_table(
        "incident_source_versions",
        sa.Column("id", sa.Integer, primary_key=True, autoincrement=True),
        sa.Column("schema_id", sa.String(64), nullable=False),
        sa.Column("external_id", sa.String(128), nullable=False),
        sa.Column("payload_json", sa.Text, nullable=False),
        sa.Column("payload_hash", sa.String(64), nullable=False),
        sa.Column("observed_at", sa.BigInteger, nullable=False),
    )
    op.create_index("ix_incident_source_versions_event", "incident_source_versions", ["schema_id", "external_id", "id"])
    op.create_table(
        "incident_workflows",
        sa.Column("schema_id", sa.String(64), primary_key=True),
        sa.Column("anomaly_id", sa.String(512), primary_key=True),
        sa.Column("stage", sa.String(16), nullable=False),
        sa.Column("version", sa.Integer, nullable=False),
        sa.Column("decision_reason", sa.Text),
        sa.Column("updated_at", sa.BigInteger, nullable=False),
        sa.CheckConstraint("stage IN ('new','in_progress','closed')", name="ck_incident_workflow_stage"),
        sa.CheckConstraint("version >= 0", name="ck_incident_workflow_version"),
    )
    op.create_table(
        "incident_audit",
        sa.Column("id", sa.String(64), primary_key=True),
        sa.Column("schema_id", sa.String(64), nullable=False),
        sa.Column("anomaly_id", sa.String(512), nullable=False),
        sa.Column("actor_id", sa.String(64)),
        sa.Column("actor_name", sa.String(200)),
        sa.Column("origin", sa.String(16), nullable=False),
        sa.Column("occurred_at", sa.BigInteger, nullable=False),
        sa.Column("version", sa.Integer, nullable=False),
        sa.Column("before_json", sa.Text, nullable=False),
        sa.Column("after_json", sa.Text, nullable=False),
        sa.Column("comment", sa.Text),
        sa.Column("action", sa.Text),
        sa.Column("request_hash", sa.String(64)),
        sa.Column("decision_id", sa.Integer),
    )
    op.create_index("ix_incident_audit_event", "incident_audit", ["schema_id", "anomaly_id", "occurred_at"])
    op.create_index("ix_incident_audit_decision", "incident_audit", ["decision_id"])


def downgrade():
    # Явный откат схемы удаляет новый журнал; автоматическая очистка этого не делает.
    for name in ("incident_audit", "incident_workflows", "incident_source_versions", "incident_sources"):
        op.drop_table(name)
