"""家庭成员路由(档案主体,非登录账号)。"""
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..auth import audit, require_auth
from ..db import get_db
from ..models import FamilyMember

router = APIRouter(prefix="/api/members", tags=["members"])


class MemberBody(BaseModel):
    display_name: str = Field(min_length=1, max_length=100)
    birth_year: int | None = None
    notes: str | None = None


def to_dict(m: FamilyMember) -> dict:
    return {
        "id": m.id,
        "display_name": m.display_name,
        "birth_year": m.birth_year,
        "notes": m.notes,
        "archived_at": m.archived_at.isoformat() if m.archived_at else None,
    }


@router.get("")
def list_members(db: Session = Depends(get_db), _=Depends(require_auth)):
    return [to_dict(m) for m in db.query(FamilyMember).order_by(FamilyMember.created_at)]


@router.post("", status_code=201)
def create_member(body: MemberBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    m = FamilyMember(**body.model_dump())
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
    for k, v in body.model_dump().items():
        setattr(m, k, v)
    db.commit()
    return to_dict(m)
