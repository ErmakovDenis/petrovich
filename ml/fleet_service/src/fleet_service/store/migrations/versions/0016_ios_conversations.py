"""Разрешить отдельный канал разговоров iOS, сохранив существующую историю."""

from alembic import op

revision = "0016"
down_revision = "0015"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("conversations") as batch:
        batch.drop_constraint("ck_conversations_channel", type_="check")
        batch.create_check_constraint("ck_conversations_channel", "channel IN ('android','ios','telegram')")


def downgrade() -> None:
    # Старые версии видят историю iOS как историю приложения; сообщения и решения сохраняются.
    op.execute("UPDATE conversations SET channel = 'android' WHERE channel = 'ios'")
    with op.batch_alter_table("conversations") as batch:
        batch.drop_constraint("ck_conversations_channel", type_="check")
        batch.create_check_constraint("ck_conversations_channel", "channel IN ('android','telegram')")
