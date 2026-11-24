"""runtime app_settings

Revision ID: a3c9e2f10b11
Revises: 1976f0a1799f
Create Date: 2026-11-24 21:30:00.000000

"""
from alembic import op
import sqlalchemy as sa


revision = 'a3c9e2f10b11'
down_revision = '1976f0a1799f'
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        'app_settings',
        sa.Column('key', sa.String(length=50), nullable=False),
        sa.Column('value_json', sa.JSON(), nullable=False),
        sa.Column('updated_at', sa.DateTime(), nullable=False),
        sa.PrimaryKeyConstraint('key'),
    )


def downgrade() -> None:
    op.drop_table('app_settings')
