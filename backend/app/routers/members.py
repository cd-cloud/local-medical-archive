"""家庭成员路由(档案主体,非登录账号)。"""
from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..auth import audit, require_auth
from ..db import get_db
from ..models import (
    AIProposal,
    ActionItem,
    AnalysisRun,
    DocumentCondition,
    DocumentRef,
    Encounter,
    EncounterCondition,
    Expense,
    FamilyMember,
    Medication,
    Observation,
)

router = APIRouter(prefix="/api/members", tags=["members"])


class MemberBody(BaseModel):
    display_name: str = Field(min_length=1, max_length=100)
    birth_year: int | None = None
    notes: str | None = None


def _validate(body: MemberBody) -> dict:
    name = body.display_name.strip()
    if not name:
        raise HTTPException(status_code=400, detail="姓名/称呼不能为空")
    if body.birth_year is not None:
        current_year = datetime.now().year
        if not (1900 <= body.birth_year <= current_year):
            raise HTTPException(status_code=400, detail=f"请输入有效的出生年份(1900-{current_year})")
    notes = body.notes.strip() if body.notes else None
    return {"display_name": name, "birth_year": body.birth_year, "notes": notes or None}


def to_dict(m: FamilyMember) -> dict:
    return {
        "id": m.id,
        "display_name": m.display_name,
        "birth_year": m.birth_year,
        "notes": m.notes,
        "archived_at": m.archived_at.isoformat() if m.archived_at else None,
    }


@router.get("")
def list_members(
    include_archived: bool = False,
    db: Session = Depends(get_db),
    _=Depends(require_auth),
):
    q = db.query(FamilyMember)
    if not include_archived:
        q = q.filter(FamilyMember.archived_at.is_(None))
    return [to_dict(m) for m in q.order_by(FamilyMember.created_at)]


@router.post("", status_code=201)
def create_member(body: MemberBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    m = FamilyMember(**_validate(body))
    db.add(m)
    db.commit()
    audit(db, "member_create", "family_member", m.id)
    return to_dict(m)


@router.patch("/{member_id}")
def update_member(member_id: str, body: MemberBody, db: Session = Depends(get_db),
                  _=Depends(require_auth)):
    m = db.get(FamilyMember, member_id)
    if m is None:
        raise HTTPException(status_code=404, detail="成员不存在")
    for k, v in _validate(body).items():
        setattr(m, k, v)
    db.commit()
    return to_dict(m)


@router.post("/{member_id}/archive")
def archive_member(member_id: str, restore: bool = False, db: Session = Depends(get_db),
                   _=Depends(require_auth)):
    m = db.get(FamilyMember, member_id)
    if m is None:
        raise HTTPException(status_code=404, detail="成员不存在")
    m.archived_at = None if restore else datetime.now(timezone.utc)
    db.commit()
    audit(db, "member_restore" if restore else "member_archive", "family_member", m.id)
    return to_dict(m)


@router.delete("/{member_id}")
def delete_member(member_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    """删除成员及其名下本地就诊/指标/待办/用药/费用/单据引用(不删除归档后端中的原件)。"""
    m = db.get(FamilyMember, member_id)
    if m is None:
        raise HTTPException(status_code=404, detail="成员不存在")

    enc_ids = [r[0] for r in db.query(Encounter.id).filter(Encounter.member_id == member_id).all()]
    doc_id_set = {
        r[0] for r in db.query(DocumentRef.id).filter(DocumentRef.member_id == member_id).all()
    }
    if enc_ids:
        # 兼容挂在该成员就诊下但 member_id 为空的单据
        doc_id_set.update(
            r[0] for r in db.query(DocumentRef.id).filter(DocumentRef.encounter_id.in_(enc_ids)).all()
        )
    doc_ids = list(doc_id_set)

    if enc_ids:
        db.query(EncounterCondition).filter(EncounterCondition.encounter_id.in_(enc_ids)).delete(
            synchronize_session=False
        )
        db.query(Expense).filter(Expense.encounter_id.in_(enc_ids)).delete(
            synchronize_session=False
        )
        db.query(Observation).filter(Observation.encounter_id.in_(enc_ids)).delete(
            synchronize_session=False
        )
        db.query(ActionItem).filter(ActionItem.encounter_id.in_(enc_ids)).delete(
            synchronize_session=False
        )
        db.query(Medication).filter(Medication.encounter_id.in_(enc_ids)).delete(
            synchronize_session=False
        )
        db.query(AIProposal).filter(
            AIProposal.target_type == "encounter", AIProposal.target_id.in_(enc_ids)
        ).delete(synchronize_session=False)

    if doc_ids:
        db.query(DocumentCondition).filter(DocumentCondition.document_id.in_(doc_ids)).delete(
            synchronize_session=False
        )
        db.query(EncounterCondition).filter(
            EncounterCondition.source_document_id.in_(doc_ids)
        ).update({"source_document_id": None}, synchronize_session=False)
        db.query(DocumentCondition).filter(
            DocumentCondition.source_document_id.in_(doc_ids)
        ).update({"source_document_id": None}, synchronize_session=False)
        db.query(AnalysisRun).filter(AnalysisRun.document_id.in_(doc_ids)).delete(
            synchronize_session=False
        )
        db.query(AIProposal).filter(AIProposal.source_document_id.in_(doc_ids)).delete(
            synchronize_session=False
        )
        db.query(Expense).filter(Expense.document_id.in_(doc_ids)).delete(
            synchronize_session=False
        )
        db.query(Medication).filter(Medication.document_id.in_(doc_ids)).delete(
            synchronize_session=False
        )
        db.query(Observation).filter(Observation.document_id.in_(doc_ids)).update(
            {"document_id": None}, synchronize_session=False
        )
        db.query(ActionItem).filter(ActionItem.source_document_id.in_(doc_ids)).update(
            {"source_document_id": None}, synchronize_session=False
        )

    db.query(Observation).filter(Observation.member_id == member_id).delete(
        synchronize_session=False
    )
    db.query(ActionItem).filter(ActionItem.member_id == member_id).delete(
        synchronize_session=False
    )
    db.query(Medication).filter(Medication.member_id == member_id).delete(
        synchronize_session=False
    )
    if doc_ids:
        db.query(DocumentRef).filter(DocumentRef.id.in_(doc_ids)).delete(
            synchronize_session=False
        )
    if enc_ids:
        db.query(Encounter).filter(Encounter.id.in_(enc_ids)).delete(
            synchronize_session=False
        )
    db.delete(m)
    db.commit()
    audit(
        db,
        "member_delete",
        "family_member",
        member_id,
        {"encounters_deleted": len(enc_ids), "documents_unlinked": len(doc_ids)},
    )
    return {"ok": True, "note": "已删除成员及本地记录;归档库中的原件未删除"}
