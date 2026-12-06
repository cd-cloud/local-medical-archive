"""就诊事件路由:创建、编辑、删除(含影响提示)、拆分、合并、时间线。"""
from datetime import datetime

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..auth import audit, require_auth
from ..db import get_db
from ..models import ActionItem, DocumentRef, Encounter, Expense, Medication, Observation
from .documents import to_dict as doc_to_dict

router = APIRouter(prefix="/api", tags=["encounters"])

ENCOUNTER_TYPES = {"outpatient", "emergency", "inpatient", "checkup", "other"}


class EncounterBody(BaseModel):
    member_id: str
    encounter_date: str | None = None
    hospital: str | None = None
    department: str | None = None
    encounter_type: str = "outpatient"
    diagnosis_text: str | None = None
    summary_text: str | None = None


def to_dict(e: Encounter, doc_count: int | None = None) -> dict:
    return {
        "id": e.id,
        "member_id": e.member_id,
        "encounter_date": e.encounter_date.date().isoformat() if e.encounter_date else None,
        "hospital": e.hospital,
        "department": e.department,
        "encounter_type": e.encounter_type,
        "diagnosis_text": e.diagnosis_text,
        "summary_text": e.summary_text,
        "source_type": e.source_type,
        "document_count": doc_count,
        "created_at": e.created_at.isoformat() if e.created_at else None,
    }


from ..validation import parse_date as _parse_date


def _list_encounters(db: Session, member_id: str | None = None) -> list[dict]:
    from sqlalchemy import func

    q = db.query(Encounter)
    if member_id:
        q = q.filter(Encounter.member_id == member_id)
    encounters = q.order_by(Encounter.encounter_date.desc().nullslast(),
                            Encounter.created_at.desc()).all()
    counts = dict(
        db.query(DocumentRef.encounter_id, func.count())
        .filter(DocumentRef.encounter_id.isnot(None))
        .group_by(DocumentRef.encounter_id)
        .all()
    )
    return [to_dict(e, counts.get(e.id, 0)) for e in encounters]


@router.get("/encounters")
def list_encounters(member_id: str | None = None, db: Session = Depends(get_db),
                    _=Depends(require_auth)):
    return _list_encounters(db, member_id)


@router.post("/encounters", status_code=201)
def create_encounter(body: EncounterBody, db: Session = Depends(get_db),
                     _=Depends(require_auth)):
    if body.encounter_type not in ENCOUNTER_TYPES:
        raise HTTPException(status_code=400, detail="非法就诊类型")
    from ..models import FamilyMember

    if not body.member_id or db.get(FamilyMember, body.member_id) is None:
        raise HTTPException(status_code=400, detail="请先选择家庭成员(可在“家庭成员”页添加)")
    e = Encounter(
        member_id=body.member_id,
        encounter_date=_parse_date(body.encounter_date),
        hospital=body.hospital,
        department=body.department,
        encounter_type=body.encounter_type,
        diagnosis_text=body.diagnosis_text,
        summary_text=body.summary_text,
        source_type="manual",
    )
    db.add(e)
    db.commit()
    audit(db, "encounter_create", "encounter", e.id)
    return to_dict(e, 0)


@router.get("/encounters/{encounter_id}")
def get_encounter(encounter_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    e = db.get(Encounter, encounter_id)
    if e is None:
        raise HTTPException(status_code=404, detail="就诊不存在")
    docs = db.query(DocumentRef).filter(DocumentRef.encounter_id == encounter_id).all()
    return {**to_dict(e, len(docs)), "documents": [doc_to_dict(d) for d in docs]}


@router.patch("/encounters/{encounter_id}")
def update_encounter(encounter_id: str, body: EncounterBody, db: Session = Depends(get_db),
                     _=Depends(require_auth)):
    from ..models import FamilyMember

    e = db.get(Encounter, encounter_id)
    if e is None:
        raise HTTPException(status_code=404, detail="就诊不存在")
    if body.encounter_type not in ENCOUNTER_TYPES:
        raise HTTPException(status_code=400, detail="非法就诊类型")
    if not body.member_id or db.get(FamilyMember, body.member_id) is None:
        raise HTTPException(status_code=400, detail="成员不存在")
    member_changed = e.member_id != body.member_id
    e.member_id = body.member_id
    e.encounter_date = _parse_date(body.encounter_date)
    e.hospital = body.hospital
    e.department = body.department
    e.encounter_type = body.encounter_type
    e.diagnosis_text = body.diagnosis_text
    e.summary_text = body.summary_text
    if member_changed:
        # 跨成员移动就诊时,其下单据/指标/待办/用药的成员归属同步更新
        db.query(DocumentRef).filter(DocumentRef.encounter_id == e.id).update(
            {"member_id": e.member_id}
        )
        db.query(Observation).filter(Observation.encounter_id == e.id).update(
            {"member_id": e.member_id}
        )
        db.query(ActionItem).filter(ActionItem.encounter_id == e.id).update(
            {"member_id": e.member_id}
        )
        db.query(Medication).filter(Medication.encounter_id == e.id).update(
            {"member_id": e.member_id}
        )
    db.commit()
    audit(db, "encounter_update", "encounter", e.id)
    return to_dict(e)


@router.get("/encounters/{encounter_id}/delete-impact")
def delete_impact(encounter_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    """删除前的影响预览:关联单据回到收件箱,不级联删除原件。"""
    from ..models import EncounterCondition

    docs = db.query(DocumentRef).filter(DocumentRef.encounter_id == encounter_id).count()
    obs = db.query(Observation).filter(Observation.encounter_id == encounter_id).count()
    todos = db.query(ActionItem).filter(ActionItem.encounter_id == encounter_id).count()
    expenses = db.query(Expense).filter(Expense.encounter_id == encounter_id).count()
    medications = db.query(Medication).filter(Medication.encounter_id == encounter_id).count()
    condition_links = db.query(EncounterCondition).filter(
        EncounterCondition.encounter_id == encounter_id).count()
    return {
        "documents_to_inbox": docs,
        "observations_detached": obs,
        "action_items_detached": todos,
        "expenses_detached": expenses,
        "medications_detached": medications,
        "condition_links_removed": condition_links,
        "note": "删除就诊不会删除原件与成员名下的用药记录;关联单据将回到待整理收件箱;疾病关联将一并移除。",
    }


@router.delete("/encounters/{encounter_id}")
def delete_encounter(encounter_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    from ..models import EncounterCondition

    e = db.get(Encounter, encounter_id)
    if e is None:
        raise HTTPException(status_code=404, detail="就诊不存在")
    # 单据回到收件箱,不删除原件
    db.query(DocumentRef).filter(DocumentRef.encounter_id == encounter_id).update(
        {"encounter_id": None}
    )
    db.query(Observation).filter(Observation.encounter_id == encounter_id).update(
        {"encounter_id": None}
    )
    db.query(ActionItem).filter(ActionItem.encounter_id == encounter_id).update(
        {"encounter_id": None}
    )
    db.query(Expense).filter(Expense.encounter_id == encounter_id).update(
        {"encounter_id": None}
    )
    db.query(Medication).filter(Medication.encounter_id == encounter_id).update(
        {"encounter_id": None}
    )
    # 疾病关联随就诊删除(FK 约束;疾病本体保留)
    db.query(EncounterCondition).filter(
        EncounterCondition.encounter_id == encounter_id).delete()
    db.delete(e)
    db.commit()
    audit(db, "encounter_delete", "encounter", encounter_id)
    return {"ok": True}


class SplitBody(BaseModel):
    document_ids: list[str] = Field(min_length=1)


@router.post("/encounters/{encounter_id}/split", status_code=201)
def split_encounter(encounter_id: str, body: SplitBody, db: Session = Depends(get_db),
                    _=Depends(require_auth)):
    """把选定单据拆分为新就诊(复制原就诊基本信息与疾病关联)。"""
    from ..models import DocumentCondition, EncounterCondition

    src = db.get(Encounter, encounter_id)
    if src is None:
        raise HTTPException(status_code=404, detail="就诊不存在")
    new = Encounter(
        member_id=src.member_id,
        encounter_date=src.encounter_date,
        hospital=src.hospital,
        department=src.department,
        encounter_type=src.encounter_type,
        diagnosis_text=src.diagnosis_text,
        source_type=src.source_type,
    )
    db.add(new)
    db.flush()
    moved_ids: list[str] = []
    for doc_id in body.document_ids:
        doc = db.get(DocumentRef, doc_id)
        if doc and doc.encounter_id == encounter_id:
            doc.encounter_id = new.id
            moved_ids.append(doc.id)
    if not moved_ids:
        db.rollback()
        raise HTTPException(status_code=400, detail="没有属于该就诊的单据被移动")
    # 随单据一并迁移其派生的指标、费用、待办与用药,避免滞留在旧就诊
    db.query(Observation).filter(Observation.document_id.in_(moved_ids)).update(
        {"encounter_id": new.id}, synchronize_session=False
    )
    db.query(Expense).filter(Expense.document_id.in_(moved_ids)).update(
        {"encounter_id": new.id}, synchronize_session=False
    )
    db.query(ActionItem).filter(ActionItem.source_document_id.in_(moved_ids)).update(
        {"encounter_id": new.id}, synchronize_session=False
    )
    db.query(Medication).filter(Medication.document_id.in_(moved_ids)).update(
        {"encounter_id": new.id}, synchronize_session=False
    )
    # 复制原就诊疾病关联 + 被拆分单据上确认过的疾病关联(去重)
    cond_ids = {
        row.condition_id
        for row in db.query(EncounterCondition).filter(EncounterCondition.encounter_id == src.id).all()
    }
    cond_ids.update(
        row.condition_id
        for row in db.query(DocumentCondition).filter(DocumentCondition.document_id.in_(moved_ids)).all()
    )
    for cid in cond_ids:
        db.add(EncounterCondition(
            encounter_id=new.id, condition_id=cid, source_type="split", is_confirmed=True
        ))
    moved = len(moved_ids)
    db.commit()
    audit(db, "encounter_split", "encounter", encounter_id, {"new_id": new.id, "moved": moved})
    return {"new_encounter": to_dict(new, moved), "moved": moved}


class MergeBody(BaseModel):
    source_encounter_id: str


@router.post("/encounters/{encounter_id}/merge")
def merge_encounter(encounter_id: str, body: MergeBody, db: Session = Depends(get_db),
                    _=Depends(require_auth)):
    """把 source 就诊合并进目标就诊,source 删除。原件不动,只改关联。"""
    from ..models import EncounterCondition

    target = db.get(Encounter, encounter_id)
    source = db.get(Encounter, body.source_encounter_id)
    if target is None or source is None:
        raise HTTPException(status_code=404, detail="就诊不存在")
    if target.id == source.id:
        raise HTTPException(status_code=400, detail="不能与自身合并")
    if target.member_id != source.member_id:
        raise HTTPException(status_code=400, detail="不能合并不同成员的就诊")
    moved = db.query(DocumentRef).filter(DocumentRef.encounter_id == source.id).update(
        {"encounter_id": target.id}
    )
    for model in (Observation, ActionItem, Expense, Medication):
        db.query(model).filter(model.encounter_id == source.id).update(
            {"encounter_id": target.id}
        )
    # 疾病关联转移到目标就诊(去重:目标已有的关联不重复)
    existing = {
        r[0] for r in db.query(EncounterCondition.condition_id).filter(
            EncounterCondition.encounter_id == target.id)
    }
    for link in db.query(EncounterCondition).filter(
            EncounterCondition.encounter_id == source.id):
        if link.condition_id in existing:
            db.delete(link)
        else:
            link.encounter_id = target.id
    db.delete(source)
    db.commit()
    audit(db, "encounter_merge", "encounter", target.id,
          {"source_id": body.source_encounter_id, "moved": moved})
    return {"merged_into": target.id, "documents_moved": moved}


class OrganizeBody(BaseModel):
    member_id: str
    document_ids: list[str] = Field(min_length=1)
    encounter_id: str | None = None
    encounter_date: str | None = None
    hospital: str | None = None
    department: str | None = None
    encounter_type: str = "outpatient"
    diagnosis_text: str | None = None


@router.post("/encounters/organize", status_code=201)
def organize_documents(body: OrganizeBody, db: Session = Depends(get_db),
                       _=Depends(require_auth)):
    """一键整理:把多份单据原子化归入已有就诊,或新建就诊并自动带出单据日期/医院。"""
    from ..models import FamilyMember

    if db.get(FamilyMember, body.member_id) is None:
        raise HTTPException(status_code=400, detail="家庭成员不存在")
    if body.encounter_type not in ENCOUNTER_TYPES:
        raise HTTPException(status_code=400, detail="非法就诊类型")

    docs = db.query(DocumentRef).filter(DocumentRef.id.in_(body.document_ids)).all()
    if len(docs) != len(set(body.document_ids)):
        raise HTTPException(status_code=400, detail="部分单据不存在")
    for d in docs:
        if d.member_id is not None and d.member_id != body.member_id:
            raise HTTPException(status_code=400, detail="所选单据包含其他家庭成员的资料")
        d.member_id = body.member_id

    if body.encounter_id:
        enc = db.get(Encounter, body.encounter_id)
        if enc is None or enc.member_id != body.member_id:
            raise HTTPException(status_code=400, detail="目标就诊不存在或不属于该成员")
    else:
        inferred_date = _parse_date(body.encounter_date) or next(
            (d.document_date for d in docs if d.document_date), None
        )
        inferred_hospital = (body.hospital or "").strip() or next(
            (d.hospital for d in docs if d.hospital), None
        )
        enc = Encounter(
            member_id=body.member_id,
            encounter_date=inferred_date,
            hospital=inferred_hospital,
            department=(body.department or "").strip() or None,
            encounter_type=body.encounter_type,
            diagnosis_text=(body.diagnosis_text or "").strip() or None,
            source_type="manual",
        )
        db.add(enc)
        db.flush()

    doc_ids = [d.id for d in docs]
    for d in docs:
        d.encounter_id = enc.id
        if d.document_date is None and enc.encounter_date is not None:
            d.document_date = enc.encounter_date
        if not d.hospital and enc.hospital:
            d.hospital = enc.hospital
    db.query(Observation).filter(Observation.document_id.in_(doc_ids)).update(
        {"encounter_id": enc.id, "member_id": body.member_id}, synchronize_session=False
    )
    db.query(Expense).filter(Expense.document_id.in_(doc_ids)).update(
        {"encounter_id": enc.id}, synchronize_session=False
    )
    db.query(ActionItem).filter(ActionItem.source_document_id.in_(doc_ids)).update(
        {"encounter_id": enc.id, "member_id": body.member_id}, synchronize_session=False
    )
    db.query(Medication).filter(Medication.document_id.in_(doc_ids)).update(
        {"encounter_id": enc.id, "member_id": body.member_id}, synchronize_session=False
    )
    db.commit()
    audit(db, "encounter_organize", "encounter", enc.id, {"documents_moved": len(doc_ids)})
    return {"encounter": to_dict(enc, len(doc_ids)), "documents_moved": len(doc_ids)}


@router.get("/timeline")
def timeline(member_id: str | None = None, db: Session = Depends(get_db),
             _=Depends(require_auth)):
    """基础时间线:按就诊日期倒序的就诊卡片。"""
    return _list_encounters(db, member_id)
