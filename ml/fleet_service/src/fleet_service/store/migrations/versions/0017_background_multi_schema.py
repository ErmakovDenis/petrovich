"""Фоновый доступ: одна запись на (устройство, схема) — скан и отчёты по всем схемам логина.

Revision ID: 0017
Revises: 0016
Create Date: 2026-12-08
"""

import sqlalchemy as sa
from alembic import op

revision = "0017"
down_revision = "0016"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "background_access_v2",
        sa.Column("device_id", sa.String(64), nullable=False),
        sa.Column("schema_id", sa.String(64), nullable=False),
        sa.Column("user_name", sa.String(200)),
        sa.Column("utc_offset_minutes", sa.Integer, nullable=False),
        sa.Column("token_enc", sa.Text),
        sa.Column("token_since", sa.BigInteger),
        sa.Column("password_enc", sa.Text),
        sa.Column("registered_at", sa.BigInteger, nullable=False),
        sa.Column("refreshed_at", sa.BigInteger, nullable=False),
        sa.Column("last_ok_at", sa.BigInteger),
        sa.Column("last_error", sa.Text),
        sa.PrimaryKeyConstraint("device_id", "schema_id", name="pk_background_access"),
    )
    op.execute(
        """
        INSERT INTO background_access_v2 (
            device_id, schema_id, user_name, utc_offset_minutes, token_enc, token_since,
            password_enc, registered_at, refreshed_at, last_ok_at, last_error
        )
        SELECT device_id, schema_id, user_name, utc_offset_minutes, token_enc, token_since,
               password_enc, registered_at, refreshed_at, last_ok_at, last_error
        FROM background_access
        """
    )
    # SQLite: имя индекса глобально — сначала снимаем со старой таблицы.
    op.drop_index("ix_background_access_schema", table_name="background_access")
    op.drop_table("background_access")
    op.rename_table("background_access_v2", "background_access")
    op.create_index("ix_background_access_schema", "background_access", ["schema_id"])


def downgrade() -> None:
    op.create_table(
        "background_access_v1",
        sa.Column("device_id", sa.String(64), primary_key=True),
        sa.Column("schema_id", sa.String(64), nullable=False),
        sa.Column("user_name", sa.String(200)),
        sa.Column("utc_offset_minutes", sa.Integer, nullable=False),
        sa.Column("token_enc", sa.Text),
        sa.Column("token_since", sa.BigInteger),
        sa.Column("password_enc", sa.Text),
        sa.Column("registered_at", sa.BigInteger, nullable=False),
        sa.Column("refreshed_at", sa.BigInteger, nullable=False),
        sa.Column("last_ok_at", sa.BigInteger),
        sa.Column("last_error", sa.Text),
    )
    # Одна схема на устройство: берём самую свежую запись.
    op.execute(
        """
        INSERT INTO background_access_v1 (
            device_id, schema_id, user_name, utc_offset_minutes, token_enc, token_since,
            password_enc, registered_at, refreshed_at, last_ok_at, last_error
        )
        SELECT device_id, schema_id, user_name, utc_offset_minutes, token_enc, token_since,
               password_enc, registered_at, refreshed_at, last_ok_at, last_error
        FROM background_access AS b
        WHERE refreshed_at = (
            SELECT MAX(refreshed_at) FROM background_access AS b2 WHERE b2.device_id = b.device_id
        )
        """
    )
    op.drop_index("ix_background_access_schema", table_name="background_access")
    op.drop_table("background_access")
    op.rename_table("background_access_v1", "background_access")
    op.create_index("ix_background_access_schema", "background_access", ["schema_id"])
