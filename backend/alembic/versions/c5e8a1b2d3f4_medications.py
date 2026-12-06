"""add medications table for iOS and desktop parity

Revision ID: c5e8a1b2d3f4
Revises: b4f8d2c7e190
Create Date: 2026-12-07 03:00:00.000000

"""
import sqlalchemy as sa

from alembic import op

revision = "c5e8a1b2d3f4"
down_revision = "b4f8d2c7e190"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "medications",
        sa.Column("id", sa.String(length=36), nullable=False),
        sa.Column("member_id", sa.String(length=36), nullable=False),
        sa.Column("encounter_id", sa.String(length=36), nullable=True),
        sa.Column("document_id", sa.String(length=36), nullable=True),
        sa.Column("drug_name", sa.String(length=120), nullable=False),
        sa.Column("dosage", sa.String(length=100), nullable=True),
        sa.Column("frequency", sa.String(length=100), nullable=True),
        sa.Column("duration_text", sa.String(length=100), nullable=True),
        sa.Column("start_date", sa.DateTime(), nullable=True),
        sa.Column("is_active", sa.Boolean(), nullable=False),
        sa.Column("notes", sa.Text(), nullable=True),
        sa.Column("source_snippet", sa.Text(), nullable=True),
        sa.Column("source_type", sa.String(length=20), nullable=False),
        sa.Column("is_confirmed", sa.Boolean(), nullable=False),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.Column("updated_at", sa.DateTime(), nullable=False),
        sa.ForeignKeyConstraint(["document_id"], ["document_refs.id"]),
        sa.ForeignKeyConstraint(["encounter_id"], ["encounters.id"]),
        sa.ForeignKeyConstraint(["member_id"], ["family_members.id"]),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index("ix_medications_member_id", "medications", ["member_id"], unique=False)
    op.create_index("ix_medications_encounter_id", "medications", ["encounter_id"], unique=False)
    op.create_index("ix_medications_document_id", "medications", ["document_id"], unique=False)


def downgrade() -> None:
    op.drop_index("ix_medications_document_id", table_name="medications")
    op.drop_index("ix_medications_encounter_id", table_name="medications")
    op.drop_index("ix_medications_member_id", table_name="medications")
    op.drop_table("medications")
