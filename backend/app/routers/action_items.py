"""后续待办路由(FR-08)。

- 类型:复诊/检查检验/资料补办/报销/其他;
- 逾期 = due_at 早于今天且状态仍待处理;
- 不自动修改医嘱或猜测复诊日期;手工创建即确认。
"""
from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..auth import audit, require_auth
from ..db import get_db
from ..models import ActionItem, EncounterCondition
from ..validation import local_today, parse_date

router = APIRouter(prefix="/api/action-items", tags=["action-items"])

ACTION_TYPES = {"followup", "exam", "document", "reimbursement", "other"}
STATUSES = {"pending", "done", "cancelled"}


class ActionItemBody(BaseModel):
    member_id: str
    encounter_id: str | None = None
    source_document_id: str | None = None
    action_type: str = "other"
    title: str = Field(min_length=1, max_length=300)
    instructions_text: str | None = None
    due_at: str | None = None
    due_end: str | None = None
    source_page: int | None = None
    source_snippet: str | None = None


def to_dict(t: ActionItem) -> dict:
    # 逾期按配置的本地时区日期判断:到期日当天不算逾期,次日和状态仍为待处理才算
    today = local_today()
    due_date = t.due_at.date() if t.due_at else None
    return {
        "id": t.id,
        "member_id": t.member_id,
        "encounter_id": t.encounter_id,
        "source_document_id": t.source_document_id,
        "action_type": t.action_type,
        "title": t.title,
        "instructions_text": t.instructions_text,
        "due_at": t.due_at.date().isoformat() if t.due_at else None,
        "due_end": t.due_end.date().isoformat() if t.due_end else None,
        "status": t.status,
        "overdue": bool(t.status == "pending" and due_date is not None and due_date < today),
        "source_page": t.source_page,
        "source_snippet": t.source_snippet,
        "source_type": t.source_type,
        "is_confirmed": t.is_confirmed,
        "completed_at": t.completed_at.isoformat() if t.completed_at else None,
    }


@router.get("")
def list_items(
    member_id: str | None = None,
    status: str | None = None,
    action_type: str | None = None,
    condition_id: str | None = None,
    hospital: str | None = None,
    overdue_only: bool = False,
    db: Session = Depends(get_db),
    _=Depends(require_auth),
):
    q = db.query(ActionItem)
    if member_id:
        q = q.filter(ActionItem.member_id == member_id)
    if status:
        q = q.filter(ActionItem.status == status)
    if action_type:
        q = q.filter(ActionItem.action_type == action_type)
    if condition_id:
        sub = db.query(EncounterCondition.encounter_id).filter(
            EncounterCondition.condition_id == condition_id)
        q = q.filter(ActionItem.encounter_id.in_(sub))
    if hospital:
        from ..models import Encounter

        sub = db.query(Encounter.id).filter(Encounter.hospital.contains(hospital))
        q = q.filter(ActionItem.encounter_id.in_(sub))
    items = [to_dict(t) for t in q.order_by(ActionItem.due_at.asc().nullslast()).all()]
    if overdue_only:
        items = [t for t in items if t["overdue"]]
    return items


def _validate_todo_refs(db: Session, member_id: str, encounter_id: str | None) -> None:
    from ..models import Encounter, FamilyMember

    if db.get(FamilyMember, member_id) is None:
        raise HTTPException(status_code=400, detail="家庭成员不存在")
    if encounter_id:
        enc = db.get(Encounter, encounter_id)
        if enc is None:
            raise HTTPException(status_code=400, detail="关联就诊不存在")
        if enc.member_id != member_id:
            raise HTTPException(status_code=400, detail="待办成员与关联就诊的成员不一致")


@router.post("", status_code=201)
def create_item(body: ActionItemBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    if body.action_type not in ACTION_TYPES:
        raise HTTPException(status_code=400, detail="非法待办类型")
    _validate_todo_refs(db, body.member_id, body.encounter_id)
    t = ActionItem(
        **{k: v for k, v in body.model_dump().items() if k not in ("due_at", "due_end")},
        due_at=parse_date(body.due_at, "截止日期"),
        due_end=parse_date(body.due_end, "截止范围"),
        source_type="manual",
        is_confirmed=True,
    )
    db.add(t)
    db.commit()
    audit(db, "action_item_create", "action_item", t.id)
    return to_dict(t)


@router.patch("/{item_id}")
def update_item(item_id: str, body: ActionItemBody, db: Session = Depends(get_db),
                _=Depends(require_auth)):
    t = db.get(ActionItem, item_id)
    if t is None:
        raise HTTPException(status_code=404, detail="待办不存在")
    if body.action_type not in ACTION_TYPES:
        raise HTTPException(status_code=400, detail="非法待办类型")
    _validate_todo_refs(db, body.member_id, body.encounter_id)
    for k, v in body.model_dump().items():
        if k in ("due_at", "due_end"):
            setattr(t, k, parse_date(v, "截止日期"))
        else:
            setattr(t, k, v)
    db.commit()
    return to_dict(t)


@router.delete("/{item_id}")
def delete_item(item_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    t = db.get(ActionItem, item_id)
    if t is None:
        raise HTTPException(status_code=404, detail="待办不存在")
    db.delete(t)
    db.commit()
    audit(db, "action_item_delete", "action_item", item_id)
    return {"ok": True}


@router.post("/{item_id}/complete")
def complete_item(item_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    t = db.get(ActionItem, item_id)
    if t is None:
        raise HTTPException(status_code=404, detail="待办不存在")
    t.status = "done"
    t.completed_at = datetime.now(timezone.utc)
    db.commit()
    audit(db, "action_item_complete", "action_item", t.id)
    return to_dict(t)


@router.post("/{item_id}/cancel")
def cancel_item(item_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    t = db.get(ActionItem, item_id)
    if t is None:
        raise HTTPException(status_code=404, detail="待办不存在")
    t.status = "cancelled"
    db.commit()
    audit(db, "action_item_cancel", "action_item", t.id)
    return to_dict(t)
