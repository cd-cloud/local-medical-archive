"""疾病分类与疾病档案路由。"""
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..auth import audit, require_auth
from ..db import get_db
from ..models import (
    ActionItem,
    Condition,
    DocumentCondition,
    DocumentRef,
    Encounter,
    EncounterCondition,
    Expense,
    Observation,
)

router = APIRouter(prefix="/api/conditions", tags=["conditions"])


class ConditionBody(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    parent_id: str | None = None
    aliases: list[str] = []
    is_active: bool = True


def to_dict(c: Condition) -> dict:
    return {
        "id": c.id,
        "name": c.name,
        "parent_id": c.parent_id,
        "aliases": c.aliases or [],
        "is_active": c.is_active,
    }


@router.get("")
def list_conditions(include_inactive: bool = False, db: Session = Depends(get_db),
                    _=Depends(require_auth)):
    q = db.query(Condition)
    if not include_inactive:
        q = q.filter(Condition.is_active.is_(True))
    return [to_dict(c) for c in q.order_by(Condition.name)]


@router.post("", status_code=201)
def create_condition(body: ConditionBody, db: Session = Depends(get_db),
                     _=Depends(require_auth)):
    name = body.name.strip()
    existing = next(
        (c for c in db.query(Condition).all() if c.name.strip().casefold() == name.casefold()),
        None,
    )
    if existing is not None:
        if not existing.is_active:
            existing.is_active = True
            db.commit()
        return to_dict(existing)
    c = Condition(**{**body.model_dump(), "name": name})
    db.add(c)
    db.commit()
    audit(db, "condition_create", "condition", c.id)
    return to_dict(c)


@router.patch("/{condition_id}")
def update_condition(condition_id: str, body: ConditionBody, db: Session = Depends(get_db),
                     _=Depends(require_auth)):
    c = db.get(Condition, condition_id)
    if c is None:
        raise HTTPException(status_code=404, detail="疾病不存在")
    for k, v in body.model_dump().items():
        setattr(c, k, v)
    db.commit()
    return to_dict(c)


@router.delete("/{condition_id}")
def delete_condition(condition_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    c = db.get(Condition, condition_id)
    if c is None:
        raise HTTPException(status_code=404, detail="疾病不存在")
    used = db.query(EncounterCondition).filter_by(condition_id=condition_id).count()
    used += db.query(DocumentCondition).filter_by(condition_id=condition_id).count()
    if used:
        raise HTTPException(status_code=400, detail="该疾病已关联就诊或单据,请先解除关联或改为停用")
    db.delete(c)
    db.commit()
    audit(db, "condition_delete", "condition", condition_id)
    return {"ok": True}


class LinkBody(BaseModel):
    target: str = Field(pattern="^(encounter|document)$")
    target_id: str
    source_type: str = "manual"
    source_document_id: str | None = None
    source_snippet: str | None = None


@router.post("/{condition_id}/link", status_code=201)
def link_condition(condition_id: str, body: LinkBody, db: Session = Depends(get_db),
                   _=Depends(require_auth)):
    """人工关联疾病到就诊或单据(人工关联即已确认)。重复关联幂等返回已有记录。"""
    c = db.get(Condition, condition_id)
    if c is None:
        raise HTTPException(status_code=404, detail="疾病不存在")
    if body.source_document_id and db.get(DocumentRef, body.source_document_id) is None:
        raise HTTPException(status_code=400, detail="来源单据不存在")
    from datetime import datetime, timezone

    now = datetime.now(timezone.utc)
    if body.target == "encounter":
        if db.get(Encounter, body.target_id) is None:
            raise HTTPException(status_code=404, detail="就诊不存在")
        existing = db.query(EncounterCondition).filter_by(
            encounter_id=body.target_id, condition_id=condition_id).first()
        if existing:
            return {"id": existing.id, "duplicate": True}
        link = EncounterCondition(
            encounter_id=body.target_id, condition_id=condition_id,
            source_type=body.source_type, source_document_id=body.source_document_id,
            source_snippet=body.source_snippet, is_confirmed=True, confirmed_at=now,
        )
    else:
        if db.get(DocumentRef, body.target_id) is None:
            raise HTTPException(status_code=404, detail="单据不存在")
        existing = db.query(DocumentCondition).filter_by(
            document_id=body.target_id, condition_id=condition_id).first()
        if existing:
            return {"id": existing.id, "duplicate": True}
        link = DocumentCondition(
            document_id=body.target_id, condition_id=condition_id,
            source_type=body.source_type, source_document_id=body.source_document_id,
            source_snippet=body.source_snippet, is_confirmed=True, confirmed_at=now,
        )
    db.add(link)
    db.commit()
    audit(db, "condition_link", "condition", condition_id,
          {"target": body.target, "target_id": body.target_id})
    return {"id": link.id}


@router.post("/links/{link_id}/confirm")
def confirm_link(link_id: str, target: str, db: Session = Depends(get_db),
                 _=Depends(require_auth)):
    """确认待确认的疾病关联(分析候选来源)。"""
    from datetime import datetime, timezone

    model = EncounterCondition if target == "encounter" else DocumentCondition
    link = db.get(model, link_id)
    if link is None:
        raise HTTPException(status_code=404, detail="关联不存在")
    link.is_confirmed = True
    link.confirmed_at = datetime.now(timezone.utc)
    db.commit()
    audit(db, "condition_link_confirm", "condition", link.condition_id)
    return {"ok": True}


@router.delete("/links/{link_id}")
def unlink(link_id: str, target: str, db: Session = Depends(get_db),
           _=Depends(require_auth)):
    """解除疾病关联(不删除疾病本体)。"""
    model = EncounterCondition if target == "encounter" else DocumentCondition
    link = db.get(model, link_id)
    if link is None:
        raise HTTPException(status_code=404, detail="关联不存在")
    db.delete(link)
    db.commit()
    audit(db, "condition_unlink", "condition", link_id)
    return {"ok": True}


@router.get("/{condition_id}/archive")
def condition_archive(condition_id: str, member_id: str | None = None,
                      db: Session = Depends(get_db), _=Depends(require_auth)):
    """疾病档案:相关就诊、单据、指标、待办、费用汇总(支持按成员隔离)。"""
    c = db.get(Condition, condition_id)
    if c is None:
        raise HTTPException(status_code=404, detail="疾病不存在")

    enc_ids = [r[0] for r in db.query(EncounterCondition.encounter_id)
               .filter(EncounterCondition.condition_id == condition_id)]
    doc_ids = [r[0] for r in db.query(DocumentCondition.document_id)
               .filter(DocumentCondition.condition_id == condition_id)]
    enc_q = db.query(Encounter).filter(Encounter.id.in_(enc_ids)) if enc_ids else None
    doc_q = db.query(DocumentRef).filter(DocumentRef.id.in_(doc_ids)) if doc_ids else None
    if member_id:
        if enc_q is not None:
            enc_q = enc_q.filter(Encounter.member_id == member_id)
        if doc_q is not None:
            doc_q = doc_q.filter(DocumentRef.member_id == member_id)
    encounters = enc_q.all() if enc_q is not None else []
    documents = doc_q.all() if doc_q is not None else []
    scoped_enc_ids = [e.id for e in encounters]
    observations = (
        db.query(Observation).filter(Observation.encounter_id.in_(scoped_enc_ids)).all()
        if scoped_enc_ids else []
    )
    todos = (
        db.query(ActionItem).filter(ActionItem.encounter_id.in_(scoped_enc_ids)).all()
        if scoped_enc_ids else []
    )
    expenses = (
        db.query(Expense).filter(Expense.encounter_id.in_(scoped_enc_ids)).all()
        if scoped_enc_ids else []
    )
    confirmed_expenses = [e for e in expenses if e.is_confirmed]
    return {
        "condition": to_dict(c),
        "encounters": [
            {"id": e.id, "encounter_date": e.encounter_date.date().isoformat() if e.encounter_date else None,
             "hospital": e.hospital, "department": e.department,
             "diagnosis_text": e.diagnosis_text, "member_id": e.member_id}
            for e in encounters
        ],
        "documents": [
            {"id": d.id, "title": d.title, "document_type": d.document_type,
             "document_date": d.document_date.date().isoformat() if d.document_date else None}
            for d in documents
        ],
        "observation_count": len(observations),
        "action_items": [
            {"id": t.id, "title": t.title, "status": t.status,
             "due_at": t.due_at.date().isoformat() if t.due_at else None}
            for t in todos
        ],
        "expense_summary": {
            "count": len(confirmed_expenses),
            "total_cents": sum(e.total_amount_cents or 0 for e in confirmed_expenses),
            "self_pay_cents": sum(e.self_pay_amount_cents or 0 for e in confirmed_expenses),
            "insurance_paid_cents": sum(e.insurance_paid_amount_cents or 0 for e in confirmed_expenses),
            "reimbursed_cents": sum(e.reimbursed_amount_cents or 0 for e in confirmed_expenses),
        },
    }


@router.get("/filters/unconfirmed")
def unconfirmed_links(member_id: str | None = None, db: Session = Depends(get_db),
                      _=Depends(require_auth)):
    """待确认疾病关联(可按成员过滤,附带疾病名与目标标题)。"""
    enc_q = db.query(EncounterCondition).filter(EncounterCondition.is_confirmed.is_(False))
    doc_q = db.query(DocumentCondition).filter(DocumentCondition.is_confirmed.is_(False))
    if member_id:
        enc_q = enc_q.join(Encounter, EncounterCondition.encounter_id == Encounter.id).filter(
            Encounter.member_id == member_id)
        doc_q = doc_q.join(DocumentRef, DocumentCondition.document_id == DocumentRef.id).filter(
            DocumentRef.member_id == member_id)
    pending_enc = enc_q.all()
    pending_doc = doc_q.all()
    cond_names = {c.id: c.name for c in db.query(Condition).all()}
    return {
        "pending_encounter_links": [
            {"id": l.id, "encounter_id": l.encounter_id, "condition_id": l.condition_id,
             "condition_name": cond_names.get(l.condition_id),
             "target_label": _encounter_label(db, l.encounter_id),
             "source_type": l.source_type, "source_snippet": l.source_snippet}
            for l in pending_enc
        ],
        "pending_document_links": [
            {"id": l.id, "document_id": l.document_id, "condition_id": l.condition_id,
             "condition_name": cond_names.get(l.condition_id),
             "target_label": _document_label(db, l.document_id),
             "source_type": l.source_type, "source_snippet": l.source_snippet}
            for l in pending_doc
        ],
    }


def _encounter_label(db: Session, encounter_id: str) -> str:
    e = db.get(Encounter, encounter_id)
    if not e:
        return "(未知就诊)"
    return f"{e.encounter_date.date().isoformat() if e.encounter_date else '未定日期'} {e.hospital or ''}".strip()


def _document_label(db: Session, document_id: str) -> str:
    d = db.get(DocumentRef, document_id)
    return (d.title or d.original_filename or "(未知单据)") if d else "(未知单据)"
