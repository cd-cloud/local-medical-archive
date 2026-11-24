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
    c = IndicatorCategory(**body.model_dump())
    db.add(c)
    db.commit()
    return {"id": c.id, "name": c.name, "sort_order": c.sort_order}


@router.get("/indicators")
def list_indicators(category_id: str | None = None, db: Session = Depends(get_db),
                    _=Depends(require_auth)):
    q = db.query(Indicator)
    if category_id:
        q = q.filter(Indicator.category_id == category_id)
    return [
        {"id": i.id, "category_id": i.category_id, "canonical_name": i.canonical_name,
         "aliases": i.aliases or [], "common_units": i.common_units or [],
         "is_active": i.is_active}
        for i in q.order_by(Indicator.canonical_name)
    ]


@router.post("/indicators", status_code=201)
def create_indicator(body: IndicatorBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    i = Indicator(**body.model_dump())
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
        "reference_low": o.reference_low,
        "reference_high": o.reference_high,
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


@router.post("/observations", status_code=201)
def create_observation(body: ObservationBody, db: Session = Depends(get_db),
                       _=Depends(require_auth)):
    if body.value_numeric is None and not body.value_text:
        raise HTTPException(status_code=400, detail="数值与文本结果至少需要一个")
    if db.get(Indicator, body.indicator_id) is None:
        raise HTTPException(status_code=400, detail="指标不存在")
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
    """趋势:仅已确认数值记录;按单位分组,绝不静默混合单位。"""
    indicator = db.get(Indicator, indicator_id)
    if indicator is None:
        raise HTTPException(status_code=404, detail="指标不存在")
    q = db.query(Observation).filter(
        Observation.indicator_id == indicator_id,
        Observation.is_confirmed.is_(True),
        Observation.value_numeric.isnot(None),
    )
    if member_id:
        q = q.filter(Observation.member_id == member_id)
    obs = q.order_by(Observation.observed_at).all()

    by_unit: dict[str, list] = {}
    for o in obs:
        by_unit.setdefault(o.unit or "(无单位)", []).append({
            "id": o.id,
            "observed_at": o.observed_at.isoformat(),
            "value": float(o.value_numeric),
            "unit": o.unit,
            "reference_low": o.reference_low,
            "reference_high": o.reference_high,
            "reference_text": o.reference_text,
            "hospital_or_lab": o.hospital_or_lab,
            "document_id": o.document_id,
        })
    return {
        "indicator": {"id": indicator.id, "canonical_name": indicator.canonical_name},
        "unit_groups": [
            {"unit": unit, "points": points} for unit, points in sorted(by_unit.items())
        ],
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
