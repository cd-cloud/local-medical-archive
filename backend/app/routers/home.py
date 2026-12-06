"""首页聚合与就诊摘要(FR-03 / §11.2-A)。"""
from datetime import datetime

from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from ..auth import require_auth
from ..db import get_db
from ..validation import local_now
from ..models import (
    ActionItem,
    Condition,
    DocumentCondition,
    DocumentRef,
    Encounter,
    EncounterCondition,
    Expense,
    FamilyMember,
    Indicator,
    Medication,
    Observation,
)
from .action_items import to_dict as todo_to_dict
from .documents import to_dict as doc_to_dict
from .encounters import to_dict as enc_to_dict
from .medications import to_dict as med_to_dict

router = APIRouter(prefix="/api", tags=["home"])


@router.get("/home")
def home(member_id: str | None = None, db: Session = Depends(get_db), _=Depends(require_auth)):
    """首页:近期就诊、近期与逾期待办、待整理单据、待确认记录、本年费用概览。"""
    now = local_now()
    year_start = datetime(now.year, 1, 1)

    enc_q = db.query(Encounter)
    if member_id:
        enc_q = enc_q.filter(Encounter.member_id == member_id)
    recent_encounters = enc_q.order_by(
        Encounter.encounter_date.desc().nullslast()).limit(5).all()

    todo_q = db.query(ActionItem).filter(ActionItem.status == "pending")
    if member_id:
        todo_q = todo_q.filter(ActionItem.member_id == member_id)
    pending_todos = [todo_to_dict(t) for t in todo_q.order_by(
        ActionItem.due_at.asc().nullslast()).all()]
    overdue = [t for t in pending_todos if t["overdue"]]
    upcoming = [t for t in pending_todos if not t["overdue"]][:10]

    inbox_q = db.query(DocumentRef).filter(DocumentRef.encounter_id.is_(None))
    if member_id:
        inbox_q = inbox_q.filter(
            (DocumentRef.member_id == member_id) | (DocumentRef.member_id.is_(None))
        )
    inbox_count = inbox_q.count()

    pending_obs_q = db.query(Observation).filter(Observation.is_confirmed.is_(False))
    pending_enc_cond_q = db.query(EncounterCondition).filter(
        EncounterCondition.is_confirmed.is_(False))
    pending_doc_cond_q = db.query(DocumentCondition).filter(
        DocumentCondition.is_confirmed.is_(False))
    pending_exp_q = db.query(Expense).filter(Expense.is_confirmed.is_(False))
    pending_med_q = db.query(Medication).filter(Medication.is_confirmed.is_(False))
    year_exp_q = db.query(Expense).filter(
        Expense.is_confirmed.is_(True), Expense.expense_date >= year_start)
    if member_id:
        pending_obs_q = pending_obs_q.filter(Observation.member_id == member_id)
        pending_enc_cond_q = pending_enc_cond_q.join(
            Encounter, EncounterCondition.encounter_id == Encounter.id
        ).filter(Encounter.member_id == member_id)
        pending_doc_cond_q = pending_doc_cond_q.join(
            DocumentRef, DocumentCondition.document_id == DocumentRef.id
        ).filter(DocumentRef.member_id == member_id)
        member_enc_sub = db.query(Encounter.id).filter(Encounter.member_id == member_id)
        member_doc_sub = db.query(DocumentRef.id).filter(DocumentRef.member_id == member_id)
        member_exp_filter = (
            Expense.encounter_id.in_(member_enc_sub)
            | (Expense.encounter_id.is_(None) & Expense.document_id.in_(member_doc_sub))
        )
        pending_exp_q = pending_exp_q.filter(member_exp_filter)
        pending_med_q = pending_med_q.filter(Medication.member_id == member_id)
        year_exp_q = year_exp_q.filter(member_exp_filter)

    pending_obs = pending_obs_q.count()
    pending_cond = pending_enc_cond_q.count() + pending_doc_cond_q.count()
    pending_expenses = pending_exp_q.count()
    pending_meds = pending_med_q.count()
    year_expenses = year_exp_q.all()
    year_total = sum(x.total_amount_cents or 0 for x in year_expenses)
    year_self_pay = sum(x.self_pay_amount_cents or 0 for x in year_expenses)

    return {
        "recent_encounters": [enc_to_dict(e) for e in recent_encounters],
        "overdue_todos": overdue,
        "upcoming_todos": upcoming,
        "inbox_count": inbox_count,
        "pending_confirmations": {
            "observations": pending_obs,
            "condition_links": pending_cond,
            "expenses": pending_expenses,
            "medications": pending_meds,
            "total": pending_obs + pending_cond + pending_expenses + pending_meds,
        },
        "year_expense": {
            "year": now.year,
            "total_cents": year_total,
            "self_pay_cents": year_self_pay,
            "count": len(year_expenses),
        },
    }


@router.get("/encounters/{encounter_id}/summary")
def encounter_summary(encounter_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    """就诊摘要(FR-03 固定结构)。

    每个部分携带来源标记:manual(用户整理)/ rule / medme / ai_confirmed / mixed,
    以及来源单据链接;正式摘要只能由用户录入或确认。
    """
    e = db.get(Encounter, encounter_id)
    if e is None:
        raise HTTPException(status_code=404, detail="就诊不存在")
    member = db.get(FamilyMember, e.member_id)
    docs = db.query(DocumentRef).filter(DocumentRef.encounter_id == encounter_id).all()
    todos = db.query(ActionItem).filter(ActionItem.encounter_id == encounter_id).all()
    expenses = db.query(Expense).filter(Expense.encounter_id == encounter_id).all()
    confirmed_expenses = [x for x in expenses if x.is_confirmed]
    observations = db.query(Observation).filter(Observation.encounter_id == encounter_id).all()
    medications = db.query(Medication).filter(
        Medication.encounter_id == encounter_id
    ).order_by(Medication.start_date.desc().nullslast(), Medication.created_at.desc()).all()
    cond_links = db.query(EncounterCondition).filter(
        EncounterCondition.encounter_id == encounter_id).all()
    conditions = []
    for link in cond_links:
        c = db.get(Condition, link.condition_id)
        if c:
            conditions.append({
                "id": c.id, "link_id": link.id, "name": c.name,
                "source_type": link.source_type,
                "is_confirmed": link.is_confirmed,
                "source_document_id": link.source_document_id,
                "source_snippet": link.source_snippet,
            })
    indicator_names = {
        i.id: i.canonical_name
        for i in db.query(Indicator).filter(
            Indicator.id.in_([o.indicator_id for o in observations] or ["-"])
        )
    }

    return {
        "basic": {
            "member": member.display_name if member else None,
            "encounter_date": e.encounter_date.date().isoformat() if e.encounter_date else None,
            "hospital": e.hospital,
            "department": e.department,
            "encounter_type": e.encounter_type,
            "source_type": "manual",
        },
        "diagnosis": {
            "text": e.diagnosis_text,
            "source_type": e.source_type,
        },
        "summary": {
            "text": e.summary_text,
            "source_type": e.source_type,
            "note": "正式摘要只能由用户录入或确认;规则/MedMe/AI 内容仅为建议。",
        },
        "conditions": conditions,
        "action_items": [todo_to_dict(t) for t in todos],
        "medications": [med_to_dict(m) for m in medications],
        "observations": [
            {
                "id": o.id, "indicator_id": o.indicator_id,
                "indicator_name": indicator_names.get(o.indicator_id),
                "value_numeric": float(o.value_numeric) if o.value_numeric is not None else None,
                "value_text": o.value_text, "unit": o.unit,
                "is_confirmed": o.is_confirmed, "source_type": o.source_type,
                "source_document_id": o.document_id, "source_snippet": o.source_snippet,
            }
            for o in observations
        ],
        "expense_overview": {
            "confirmed_count": len(confirmed_expenses),
            "total_cents": sum(x.total_amount_cents or 0 for x in confirmed_expenses),
            "self_pay_cents": sum(x.self_pay_amount_cents or 0 for x in confirmed_expenses),
            "insurance_paid_cents": sum(x.insurance_paid_amount_cents or 0 for x in confirmed_expenses),
            "reimbursed_cents": sum(x.reimbursed_amount_cents or 0 for x in confirmed_expenses),
            "pending_count": len(expenses) - len(confirmed_expenses),
        },
        "documents": [doc_to_dict(d) for d in docs],
    }
