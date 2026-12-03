"""指标字典与指标记录路由。

铁律(PRD FR-06/07):
- 趋势默认只含已确认数值记录;
- 不同单位不静默合并:趋势按单位分组返回;
- 别名归一只影响匹配,不修改原始报告文本。
"""
from datetime import datetime

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..auth import audit, require_auth
from ..db import get_db
from ..models import DocumentRef, Indicator, IndicatorCategory, Observation
from ..validation import validate_observation_values

router = APIRouter(prefix="/api", tags=["indicators"])


# ---- 字典 ----

class CategoryBody(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    sort_order: int = 0


class IndicatorBody(BaseModel):
    category_id: str | None = None
    canonical_name: str = Field(min_length=1, max_length=100)
    aliases: list[str] = []
    common_units: list[str] = []
    is_active: bool = True


@router.get("/indicator-categories")
def list_categories(db: Session = Depends(get_db), _=Depends(require_auth)):
    cats = db.query(IndicatorCategory).order_by(IndicatorCategory.sort_order).all()
    return [{"id": c.id, "name": c.name, "sort_order": c.sort_order} for c in cats]


@router.post("/indicator-categories", status_code=201)
def create_category(body: CategoryBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    name = body.name.strip()
    existing = next(
        (c for c in db.query(IndicatorCategory).all() if c.name.strip().casefold() == name.casefold()),
        None,
    )
    if existing is not None:
        return {"id": existing.id, "name": existing.name, "sort_order": existing.sort_order}
    c = IndicatorCategory(**{**body.model_dump(), "name": name})
    db.add(c)
    db.commit()
    return {"id": c.id, "name": c.name, "sort_order": c.sort_order}


@router.patch("/indicator-categories/{category_id}")
def update_category(category_id: str, body: CategoryBody, db: Session = Depends(get_db),
                    _=Depends(require_auth)):
    c = db.get(IndicatorCategory, category_id)
    if c is None:
        raise HTTPException(status_code=404, detail="类别不存在")
    c.name = body.name
    c.sort_order = body.sort_order
    db.commit()
    return {"id": c.id, "name": c.name, "sort_order": c.sort_order}


@router.delete("/indicator-categories/{category_id}")
def delete_category(category_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    c = db.get(IndicatorCategory, category_id)
    if c is None:
        raise HTTPException(status_code=404, detail="类别不存在")
    used = db.query(Indicator).filter(Indicator.category_id == category_id).count()
    if used:
        raise HTTPException(status_code=400, detail="该类别下仍有指标,请先移出或删除指标")
    db.delete(c)
    db.commit()
    return {"ok": True}


@router.get("/indicators")
def list_indicators(
    category_id: str | None = None,
    member_id: str | None = None,
    db: Session = Depends(get_db),
    _=Depends(require_auth),
):
    from sqlalchemy import func

    q = db.query(Indicator)
    if category_id:
        q = q.filter(Indicator.category_id == category_id)
    count_q = db.query(Observation.indicator_id, func.count()).filter(
        Observation.is_confirmed.is_(True)
    )
    if member_id:
        count_q = count_q.filter(Observation.member_id == member_id)
    counts = dict(count_q.group_by(Observation.indicator_id).all())
    return [
        {"id": i.id, "category_id": i.category_id, "canonical_name": i.canonical_name,
         "aliases": i.aliases or [], "common_units": i.common_units or [],
         "is_active": i.is_active, "confirmed_count": counts.get(i.id, 0)}
        for i in q.order_by(Indicator.canonical_name)
    ]


@router.post("/indicators", status_code=201)
def create_indicator(body: IndicatorBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    name = body.canonical_name.strip()
    existing = next(
        (i for i in db.query(Indicator).all() if i.canonical_name.strip().casefold() == name.casefold()),
        None,
    )
    if existing is not None:
        merged_aliases = list(dict.fromkeys([*(existing.aliases or []), *body.aliases]))
        if not existing.is_active or merged_aliases != (existing.aliases or []):
            existing.is_active = True
            existing.aliases = merged_aliases
            if body.category_id and not existing.category_id:
                existing.category_id = body.category_id
            db.commit()
        return {"id": existing.id, "canonical_name": existing.canonical_name}
    i = Indicator(**{**body.model_dump(), "canonical_name": name})
    db.add(i)
    db.commit()
    audit(db, "indicator_create", "indicator", i.id)
    return {"id": i.id, "canonical_name": i.canonical_name}


@router.patch("/indicators/{indicator_id}")
def update_indicator(indicator_id: str, body: IndicatorBody, db: Session = Depends(get_db),
                     _=Depends(require_auth)):
    i = db.get(Indicator, indicator_id)
    if i is None:
        raise HTTPException(status_code=404, detail="指标不存在")
    for k, v in body.model_dump().items():
        setattr(i, k, v)
    db.commit()
    return {"id": i.id}


@router.delete("/indicators/{indicator_id}")
def delete_indicator(indicator_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    i = db.get(Indicator, indicator_id)
    if i is None:
        raise HTTPException(status_code=404, detail="指标不存在")
    used = db.query(Observation).filter(Observation.indicator_id == indicator_id).count()
    if used:
        raise HTTPException(status_code=400, detail="该指标已有检测记录,请先删除记录或停用指标")
    db.delete(i)
    db.commit()
    audit(db, "indicator_delete", "indicator", indicator_id)
    return {"ok": True}


# ---- 指标记录 ----

class ObservationBody(BaseModel):
    member_id: str
    indicator_id: str
    encounter_id: str | None = None
    document_id: str | None = None
    observed_at: str
    value_numeric: float | None = None
    value_text: str | None = None
    unit: str | None = None
    reference_low: float | None = None
    reference_high: float | None = None
    reference_text: str | None = None
    method: str | None = None
    hospital_or_lab: str | None = None
    source_page: int | None = None
    source_snippet: str | None = None


def _validate_observation_values(numeric, text, low, high):
    try:
        validate_observation_values(numeric, text, low, high)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from None


def obs_to_dict(o: Observation) -> dict:
    return {
        "id": o.id,
        "member_id": o.member_id,
        "encounter_id": o.encounter_id,
        "indicator_id": o.indicator_id,
        "document_id": o.document_id,
        "observed_at": o.observed_at.isoformat() if o.observed_at else None,
        "value_numeric": float(o.value_numeric) if o.value_numeric is not None else None,
        "value_text": o.value_text,
        "unit": o.unit,
        "reference_low": float(o.reference_low) if o.reference_low is not None else None,
        "reference_high": float(o.reference_high) if o.reference_high is not None else None,
        "reference_text": o.reference_text,
        "hospital_or_lab": o.hospital_or_lab,
        "source_page": o.source_page,
        "source_snippet": o.source_snippet,
        "source_type": o.source_type,
        "is_confirmed": o.is_confirmed,
    }


@router.get("/observations")
def list_observations(
    member_id: str | None = None,
    indicator_id: str | None = None,
    confirmed_only: bool = False,
    db: Session = Depends(get_db),
    _=Depends(require_auth),
):
    q = db.query(Observation)
    if member_id:
        q = q.filter(Observation.member_id == member_id)
    if indicator_id:
        q = q.filter(Observation.indicator_id == indicator_id)
    if confirmed_only:
        q = q.filter(Observation.is_confirmed.is_(True))
    return [obs_to_dict(o) for o in q.order_by(Observation.observed_at)]


def _validate_observation_refs(db: Session, member_id: str, indicator_id: str,
                               encounter_id: str | None, document_id: str | None) -> None:
    from ..models import Encounter, FamilyMember

    if db.get(FamilyMember, member_id) is None:
        raise HTTPException(status_code=400, detail="家庭成员不存在")
    if db.get(Indicator, indicator_id) is None:
        raise HTTPException(status_code=400, detail="指标不存在")
    if encounter_id:
        enc = db.get(Encounter, encounter_id)
        if enc is None:
            raise HTTPException(status_code=400, detail="就诊不存在")
        if enc.member_id != member_id:
            raise HTTPException(status_code=400, detail="指标记录与关联就诊的成员不一致")
    if document_id:
        doc = db.get(DocumentRef, document_id)
        if doc is None:
            raise HTTPException(status_code=400, detail="单据不存在")
        if doc.member_id is not None and doc.member_id != member_id:
            raise HTTPException(status_code=400, detail="指标记录与关联单据的成员不一致")
        if not encounter_id and doc.encounter_id:
            enc = db.get(Encounter, doc.encounter_id)
            if enc and enc.member_id != member_id:
                raise HTTPException(status_code=400, detail="指标记录与单据所属就诊的成员不一致")


@router.post("/observations", status_code=201)
def create_observation(body: ObservationBody, db: Session = Depends(get_db),
                       _=Depends(require_auth)):
    _validate_observation_values(body.value_numeric, body.value_text, body.reference_low, body.reference_high)
    if body.value_numeric is None and not body.value_text:
        raise HTTPException(status_code=400, detail="数值与文本结果至少需要一个")
    _validate_observation_refs(db, body.member_id, body.indicator_id,
                               body.encounter_id, body.document_id)
    from ..validation import parse_date

    o = Observation(
        **{**body.model_dump(), "observed_at": parse_date(body.observed_at, "检测日期")},
        source_type="manual",
        is_confirmed=True,  # 手工录入即用户确认
        confirmed_at=datetime.now(),
    )
    db.add(o)
    db.commit()
    audit(db, "observation_create", "observation", o.id)
    return obs_to_dict(o)


@router.patch("/observations/{obs_id}")
def update_observation(obs_id: str, body: ObservationBody, db: Session = Depends(get_db),
                       _=Depends(require_auth)):
    from ..validation import parse_date

    o = db.get(Observation, obs_id)
    if o is None:
        raise HTTPException(status_code=404, detail="记录不存在")
    updates = body.model_dump(exclude_unset=True)
    value_numeric = updates.get("value_numeric", o.value_numeric)
    value_text = updates.get("value_text", o.value_text)
    _validate_observation_values(value_numeric, value_text,
        updates.get("reference_low", o.reference_low), updates.get("reference_high", o.reference_high))
    if value_numeric is None and not value_text:
        raise HTTPException(status_code=400, detail="数值与文本结果至少需要一个")
    _validate_observation_refs(
        db,
        updates.get("member_id", o.member_id),
        updates.get("indicator_id", o.indicator_id),
        updates.get("encounter_id", o.encounter_id),
        updates.get("document_id", o.document_id),
    )
    for k, v in updates.items():
        if k == "observed_at":
            o.observed_at = parse_date(v, "检测日期")
        else:
            setattr(o, k, v)
    db.commit()
    audit(db, "observation_update", "observation", o.id)
    return obs_to_dict(o)


@router.delete("/observations/{obs_id}")
def delete_observation(obs_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    o = db.get(Observation, obs_id)
    if o is None:
        raise HTTPException(status_code=404, detail="记录不存在")
    db.delete(o)
    db.commit()
    audit(db, "observation_delete", "observation", obs_id)
    return {"ok": True}


@router.post("/observations/{obs_id}/confirm")
def confirm_observation(obs_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    o = db.get(Observation, obs_id)
    if o is None:
        raise HTTPException(status_code=404, detail="记录不存在")
    o.is_confirmed = True
    o.confirmed_at = datetime.now()
    db.commit()
    audit(db, "observation_confirm", "observation", o.id)
    return obs_to_dict(o)


@router.get("/indicators/{indicator_id}/trend")
def trend(indicator_id: str, member_id: str | None = None, db: Session = Depends(get_db),
          _=Depends(require_auth)):
    """趋势:数值记录按单位分组(绝不静默混合单位),同时返回纯文本结果记录。"""
    indicator = db.get(Indicator, indicator_id)
    if indicator is None:
        raise HTTPException(status_code=404, detail="指标不存在")
    q = db.query(Observation).filter(
        Observation.indicator_id == indicator_id,
        Observation.is_confirmed.is_(True),
    )
    if member_id:
        q = q.filter(Observation.member_id == member_id)
    obs = q.order_by(Observation.observed_at).all()

    by_unit: dict[str, list] = {}
    text_records: list[dict] = []
    for o in obs:
        if o.value_numeric is not None:
            by_unit.setdefault(o.unit or "(无单位)", []).append({
                "id": o.id,
                "observed_at": o.observed_at.isoformat(),
                "value": float(o.value_numeric),
                "value_text": o.value_text,
                "unit": o.unit,
                "reference_low": float(o.reference_low) if o.reference_low is not None else None,
                "reference_high": float(o.reference_high) if o.reference_high is not None else None,
                "reference_text": o.reference_text,
                "hospital_or_lab": o.hospital_or_lab,
                "document_id": o.document_id,
                "encounter_id": o.encounter_id,
            })
        elif o.value_text:
            text_records.append({
                "id": o.id,
                "observed_at": o.observed_at.isoformat(),
                "value_text": o.value_text,
                "unit": o.unit,
                "reference_text": o.reference_text,
                "hospital_or_lab": o.hospital_or_lab,
                "document_id": o.document_id,
                "encounter_id": o.encounter_id,
            })
    return {
        "indicator": {"id": indicator.id, "canonical_name": indicator.canonical_name},
        "unit_groups": [
            {"unit": unit, "points": points} for unit, points in sorted(by_unit.items())
        ],
        "text_records": text_records,
        "unit_mixed": len(by_unit) > 1,
        "note": "不同单位的数据已分组,未做换算;如需合并请先确认换算规则。" if len(by_unit) > 1 else None,
    }


@router.get("/observations/pending")
def pending_observations(member_id: str | None = None, db: Session = Depends(get_db),
                         _=Depends(require_auth)):
    """待确认指标(未识别/未确认入口)。"""
    q = db.query(Observation).filter(Observation.is_confirmed.is_(False))
    if member_id:
        q = q.filter(Observation.member_id == member_id)
    return [obs_to_dict(o) for o in q.order_by(Observation.created_at.desc())]
