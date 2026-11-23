"""数据模型核心约束:唯一归档引用、金额整数分、确认状态默认值。"""
from datetime import datetime

import pytest
from sqlalchemy.exc import IntegrityError

from app import models


def test_document_ref_unique_per_backend(db_session):
    m = models.FamilyMember(display_name="测试甲")
    db_session.add(m)
    db_session.flush()
    d1 = models.DocumentRef(
        archive_backend="paperless", archive_document_id="42", member_id=m.id
    )
    db_session.add(d1)
    db_session.commit()
    d2 = models.DocumentRef(
        archive_backend="paperless", archive_document_id="42", member_id=m.id
    )
    db_session.add(d2)
    with pytest.raises(IntegrityError):
        db_session.commit()


def test_observation_defaults_unconfirmed(db_session):
    m = models.FamilyMember(display_name="测试甲")
    cat = models.IndicatorCategory(name="肾功能")
    db_session.add_all([m, cat])
    db_session.flush()
    ind = models.Indicator(category_id=cat.id, canonical_name="肌酐", aliases=["Cr"])
    db_session.add(ind)
    db_session.flush()
    obs = models.Observation(
        member_id=m.id,
        indicator_id=ind.id,
        observed_at=datetime(2026, 11, 1),
        value_numeric=87.0,
        unit="umol/L",
        source_type="rule",
    )
    db_session.add(obs)
    db_session.commit()
    assert obs.is_confirmed is False  # 未确认指标不进入默认趋势


def test_expense_amount_in_cents(db_session):
    e = models.Expense(total_amount_cents=12345, currency="CNY")
    db_session.add(e)
    db_session.commit()
    assert e.total_amount_cents == 12345  # 整数分,无浮点累计
    assert e.is_confirmed is False
    assert e.reimbursement_status == "not_submitted"


def test_analysis_run_separate_from_ai_proposal(db_session):
    m = models.FamilyMember(display_name="测试甲")
    db_session.add(m)
    db_session.flush()
    doc = models.DocumentRef(
        archive_backend="paperless", archive_document_id="7", member_id=m.id
    )
    db_session.add(doc)
    db_session.flush()
    run = models.AnalysisRun(document_id=doc.id, provider="rule", status="success")
    proposal = models.AIProposal(task_type="summary", provider="none")
    db_session.add_all([run, proposal])
    db_session.commit()
    assert run.provider == "rule"
    assert proposal.status == "pending"
