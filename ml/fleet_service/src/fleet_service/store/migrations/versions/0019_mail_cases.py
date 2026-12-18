"""Личная переписка по инцидентам."""

from alembic import op
from sqlalchemy import BigInteger, Column, String, Text

revision = "0019"
down_revision = "0018"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "mail_cases",
        Column("id", String(36), primary_key=True),
        Column("schema_id", String(64), nullable=False),
        Column("owner", String(100), nullable=False),
        Column("anomaly_id", String(512), nullable=False),
        Column("vehicle_id", String(128), nullable=False),
        Column("subject", Text, nullable=False),
        Column("question", Text, nullable=False),
        Column("security_id", String(128), nullable=False),
        Column("security_email", Text, nullable=False),
        Column("letters", Text, nullable=False),
        Column("review_version", BigInteger, nullable=False),
        Column("stage", String(32), nullable=False),
        Column("draft_id", String(64), unique=True),
        Column("message_id", Text),
        Column("sender", Text),
        Column("analysis", Text),
        Column("report", Text),
        Column("error", Text),
        Column("created_at", BigInteger, nullable=False),
    )


def downgrade():
    op.drop_table("mail_cases")
