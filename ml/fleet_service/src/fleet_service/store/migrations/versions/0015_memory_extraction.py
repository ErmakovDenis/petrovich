"""P6: типизированные кандидаты заметок расследований."""
from alembic import op
import sqlalchemy as sa

revision = '0015'
down_revision = '0014'
branch_labels = None
depends_on = None


def upgrade():
    with op.batch_alter_table('investigation_notes') as batch:
        batch.add_column(sa.Column('source_message_id', sa.String(36)))
        batch.add_column(sa.Column('source_type', sa.String(16), nullable=False, server_default='explicit'))
        batch.create_foreign_key('fk_notes_source_message', 'conversation_messages', ['source_message_id'], ['id'])
    with op.batch_alter_table('memory_candidates') as batch:
        batch.drop_constraint('ck_candidates_status', type_='check')
        batch.drop_constraint('ck_candidates_kind', type_='check')
        batch.alter_column('kind', existing_type=sa.String(16), type_=sa.String(24))
        batch.add_column(sa.Column('target_id', sa.String(36)))
        batch.create_check_constraint('ck_candidates_status', "status IN ('pending','accepted','rejected','expired','superseded','deleted')")
        batch.create_check_constraint('ck_candidates_kind', "kind IN ('alias','preference','investigation_note')")


def downgrade():
    op.execute("UPDATE memory_candidates SET status = 'rejected' WHERE status IN ('superseded','deleted')")
    with op.batch_alter_table('memory_candidates') as batch:
        batch.drop_constraint('ck_candidates_status', type_='check')
        batch.create_check_constraint('ck_candidates_status', "status IN ('pending','accepted','rejected','expired')")
        batch.drop_column('target_id')
        batch.alter_column('kind', existing_type=sa.String(24), type_=sa.String(16))
    with op.batch_alter_table('investigation_notes') as batch:
        batch.drop_constraint('fk_notes_source_message', type_='foreignkey')
        batch.drop_column('source_type')
        batch.drop_column('source_message_id')
    op.execute("DELETE FROM memory_candidates WHERE kind = 'investigation_note'")
    with op.batch_alter_table('memory_candidates') as batch:
        batch.drop_constraint('ck_candidates_kind', type_='check')
        batch.create_check_constraint('ck_candidates_kind', "kind IN ('alias','preference')")
