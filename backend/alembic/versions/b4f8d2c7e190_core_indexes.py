"""add core foreign-key indexes

Revision ID: b4f8d2c7e190
Revises: a3c9e2f10b11
Create Date: 2026-11-29 12:00:00.000000

"""
from alembic import op


revision = "b4f8d2c7e190"
down_revision = "a3c9e2f10b11"
branch_labels = None
depends_on = None

INDEXES = [
    ("ix_encounters_member_id", "encounters", ["member_id"]),
    ("ix_encounters_encounter_date", "encounters", ["encounter_date"]),
    ("ix_document_refs_member_id", "document_refs", ["member_id"]),
    ("ix_document_refs_encounter_id", "document_refs", ["encounter_id"]),
    ("ix_encounter_conditions_encounter_id", "encounter_conditions", ["encounter_id"]),
    ("ix_encounter_conditions_condition_id", "encounter_conditions", ["condition_id"]),
    ("ix_document_conditions_document_id", "document_conditions", ["document_id"]),
    ("ix_document_conditions_condition_id", "document_conditions", ["condition_id"]),
    ("ix_observations_member_id", "observations", ["member_id"]),
    ("ix_observations_encounter_id", "observations", ["encounter_id"]),
    ("ix_observations_indicator_id", "observations", ["indicator_id"]),
    ("ix_observations_document_id", "observations", ["document_id"]),
    ("ix_observations_observed_at", "observations", ["observed_at"]),
    ("ix_action_items_member_id", "action_items", ["member_id"]),
    ("ix_action_items_encounter_id", "action_items", ["encounter_id"]),
    ("ix_expenses_encounter_id", "expenses", ["encounter_id"]),
    ("ix_expenses_document_id", "expenses", ["document_id"]),
    ("ix_analysis_runs_document_id", "analysis_runs", ["document_id"]),
    ("ix_auth_sessions_expires_at", "auth_sessions", ["expires_at"]),
]


def upgrade() -> None:
    for name, table, cols in INDEXES:
        op.create_index(name, table, cols, unique=False)


def downgrade() -> None:
    for name, table, _ in reversed(INDEXES):
        op.drop_index(name, table_name=table)
