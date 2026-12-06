"""用药记录路由:手工录入/编辑/停药与按成员或就诊查询。"""
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..auth import audit, require_auth
from ..db import get_db
from ..models import DocumentRef, Encounter, FamilyMember, Medication
from ..validation import parse_date

router = APIRouter(prefix="/api/medications", tags=["medications"])


class MedicationBody(BaseModel):
    member_id: str
    encounter_id: str | None = None
    document_id: str | None = None
    drug_name: str = Field(min_length=1, max_length=120)
    dosage: str | None = Field(default=None, max_length=100)
    frequency: str | None = Field(default=None, max_length=100)
    duration_text: str | None = Field(default=None, max_length=100)
    start_date: str | None = None
    is_active: bool = True
    notes: str | None = None


class MedicationUpdateBody(BaseModel):
    member_id: str | None = None
    encounter_id: str | None = None
    document_id: str | None = None
    drug_name: str | None = Field(default=None, max_length=120)
    dosage: str | None = Field(default=None, max_length=100)
    frequency: str | None = Field(default=None, max_length=100)
    duration_text: str | None = Field(default=None, max_length=100)
    start_date: str | None = None
    is_active: bool | None = None
    notes: str | None = None


def _clean_optional(value: str | None) -> str | None:
    cleaned = value.strip() if value else ""
    return cleaned or None


def to_dict(m: Medication) -> dict:
    return {
        "id": m.id,
        "member_id": m.member_id,
        "encounter_id": m.encounter_id,
        "document_id": m.document_id,
        "drug_name": m.drug_name,
        "dosage": m.dosage,
        "frequency": m.frequency,
        "duration_text": m.duration_text,
        "start_date": m.start_date.date().isoformat() if m.start_date else None,
        "is_active": m.is_active,
        "notes": m.notes,
        "source_snippet": m.source_snippet,
        "source_type": m.source_type,
        "is_confirmed": m.is_confirmed,
    }


def _validate_refs(
    db: Session, member_id: str, encounter_id: str | None, document_id: str | None
) -> None:
    if db.get(FamilyMember, member_id) is None:
        raise HTTPException(status_code=400, detail="家庭成员不存在")
    if encounter_id:
        enc = db.get(Encounter, encounter_id)
        if enc is None:
            raise HTTPException(status_code=400, detail="关联就诊不存在")
        if enc.member_id != member_id:
            raise HTTPException(status_code=400, detail="用药成员与关联就诊的成员不一致")
    if document_id:
        doc = db.get(DocumentRef, document_id)
        if doc is None:
            raise HTTPException(status_code=400, detail="关联单据不存在")
        if doc.member_id is not None and doc.member_id != member_id:
            raise HTTPException(status_code=400, detail="关联单据与用药属于不同家庭成员")
        if encounter_id and doc.encounter_id and doc.encounter_id != encounter_id:
            raise HTTPException(status_code=400, detail="关联单据已归属于其他就诊")


@router.get("")
def list_medications(
    member_id: str | None = None,
    encounter_id: str | None = None,
    active_only: bool = False,
    confirmed_only: bool = False,
    confirmed: bool | None = None,
    db: Session = Depends(get_db),
    _=Depends(require_auth),
):
    q = db.query(Medication)
    if member_id:
        q = q.filter(Medication.member_id == member_id)
    if encounter_id:
        q = q.filter(Medication.encounter_id == encounter_id)
    if active_only:
        q = q.filter(Medication.is_active.is_(True))
    if confirmed_only or confirmed is True:
        q = q.filter(Medication.is_confirmed.is_(True))
    elif confirmed is False:
        q = q.filter(Medication.is_confirmed.is_(False))
    return [
        to_dict(m)
        for m in q.order_by(Medication.start_date.desc().nullslast(), Medication.created_at.desc()).all()
    ]


@router.post("", status_code=201)
def create_medication(body: MedicationBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    name = body.drug_name.strip()
    if not name:
        raise HTTPException(status_code=400, detail="药品名称不能为空")
    _validate_refs(db, body.member_id, body.encounter_id, body.document_id)
    med = Medication(
        member_id=body.member_id,
        encounter_id=body.encounter_id,
        document_id=body.document_id,
        drug_name=name,
        dosage=_clean_optional(body.dosage),
        frequency=_clean_optional(body.frequency),
        duration_text=_clean_optional(body.duration_text),
        start_date=parse_date(body.start_date, "开始用药日期"),
        is_active=body.is_active,
        notes=_clean_optional(body.notes),
        source_type="manual",
        is_confirmed=True,
    )
    db.add(med)
    db.commit()
    audit(db, "medication_create", "medication", med.id)
    return to_dict(med)


@router.patch("/{medication_id}")
def update_medication(
    medication_id: str, body: MedicationUpdateBody, db: Session = Depends(get_db), _=Depends(require_auth)
):
    med = db.get(Medication, medication_id)
    if med is None:
        raise HTTPException(status_code=404, detail="用药记录不存在")
    updates = body.model_dump(exclude_unset=True)
    member_id = updates["member_id"] if updates.get("member_id") is not None else med.member_id
    encounter_id = updates.get("encounter_id", med.encounter_id)
    document_id = updates.get("document_id", med.document_id)
    _validate_refs(db, member_id, encounter_id, document_id)
    if "drug_name" in updates:
        name = (updates["drug_name"] or "").strip()
        if not name:
            raise HTTPException(status_code=400, detail="药品名称不能为空")
        med.drug_name = name
    med.member_id = member_id
    med.encounter_id = encounter_id
    med.document_id = document_id
    for field in ("dosage", "frequency", "duration_text", "notes"):
        if field in updates:
            setattr(med, field, _clean_optional(updates[field]))
    if "start_date" in updates:
        med.start_date = parse_date(updates["start_date"], "开始用药日期")
    if updates.get("is_active") is not None:
        med.is_active = updates["is_active"]
    db.commit()
    return to_dict(med)


@router.post("/{medication_id}/confirm")
def confirm_medication(medication_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    med = db.get(Medication, medication_id)
    if med is None:
        raise HTTPException(status_code=404, detail="用药记录不存在")
    med.is_confirmed = True
    db.commit()
    audit(db, "medication_confirm", "medication", med.id)
    return to_dict(med)


@router.delete("/{medication_id}")
def delete_medication(medication_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    med = db.get(Medication, medication_id)
    if med is None:
        raise HTTPException(status_code=404, detail="用药记录不存在")
    db.delete(med)
    db.commit()
    audit(db, "medication_delete", "medication", medication_id)
    return {"ok": True}
