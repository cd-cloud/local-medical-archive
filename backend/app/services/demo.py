"""虚构演示数据与常用指标字典(供 CLI 脚本与设置页共用)。"""
from __future__ import annotations

from datetime import datetime

from sqlalchemy.orm import Session

from .. import models
from ..shared_rules import load_shared_indicators

DEMO_MEMBER = "演示成员(虚构)"
DEMO_HOSPITAL = "虚构市第一人民医院"

DEFAULT_INDICATORS: list[tuple[str, str, list[str], list[str]]] = [
    (item["category"], item["canonical"], list(item["aliases"]), list(item["units"]))
    for item in load_shared_indicators()
]

DEMO_CONDITIONS = ["高血压(演示)", "慢性肾脏病(演示)"]


def seed_indicators(db: Session, items: list[tuple[str, str, list[str], list[str]]]) -> int:
    """按标准名幂等补齐常用指标字典,返回新增条数。"""
    cats = {c.name: c for c in db.query(models.IndicatorCategory).all()}
    existing = {i.canonical_name for i in db.query(models.Indicator).all()}
    added = 0
    for idx, (cat_name, canonical, aliases, units) in enumerate(items):
        cat = cats.get(cat_name)
        if cat is None:
            cat = models.IndicatorCategory(name=cat_name, sort_order=idx)
            db.add(cat)
            db.flush()
            cats[cat_name] = cat
        if canonical in existing:
            continue
        db.add(models.Indicator(
            category_id=cat.id, canonical_name=canonical, aliases=aliases, common_units=units
        ))
        existing.add(canonical)
        added += 1
    db.commit()
    return added


def seed_default_indicators(db: Session) -> int:
    return seed_indicators(db, DEFAULT_INDICATORS)


def load_demo(db: Session) -> bool:
    if db.query(models.FamilyMember).filter_by(display_name=DEMO_MEMBER).first():
        return False
    member = models.FamilyMember(
        display_name=DEMO_MEMBER, birth_year=1980, notes="虚构演示,不构成医疗建议"
    )
    db.add(member)
    db.flush()

    seed_indicators(db, DEFAULT_INDICATORS)
    existing_conditions = {c.name for c in db.query(models.Condition).all()}
    for name in DEMO_CONDITIONS:
        if name not in existing_conditions:
            db.add(models.Condition(name=name, aliases=[]))

    enc = models.Encounter(
        member_id=member.id,
        encounter_date=datetime(2026, 11, 1),
        hospital=DEMO_HOSPITAL,
        department="肾内科",
        encounter_type="outpatient",
        diagnosis_text="慢性肾脏病 2 期(虚构演示诊断)",
        summary_text="虚构演示就诊,不构成医疗建议",
        source_type="manual",
    )
    db.add(enc)
    db.commit()
    return True


def clear_demo(db: Session) -> bool:
    member = db.query(models.FamilyMember).filter_by(display_name=DEMO_MEMBER).first()
    if not member:
        return False
    enc_ids = [
        r[0] for r in db.query(models.Encounter.id).filter(models.Encounter.member_id == member.id)
    ]
    if enc_ids:
        db.query(models.EncounterCondition).filter(
            models.EncounterCondition.encounter_id.in_(enc_ids)
        ).delete(synchronize_session=False)
        db.query(models.Expense).filter(models.Expense.encounter_id.in_(enc_ids)).delete(
            synchronize_session=False
        )
        db.query(models.DocumentRef).filter(models.DocumentRef.encounter_id.in_(enc_ids)).update(
            {"encounter_id": None}, synchronize_session=False
        )
    db.query(models.DocumentRef).filter(models.DocumentRef.member_id == member.id).update(
        {"member_id": None}, synchronize_session=False
    )
    db.query(models.Observation).filter(models.Observation.member_id == member.id).delete(
        synchronize_session=False
    )
    db.query(models.ActionItem).filter(models.ActionItem.member_id == member.id).delete(
        synchronize_session=False
    )
    db.query(models.Encounter).filter(models.Encounter.member_id == member.id).delete(
        synchronize_session=False
    )
    db.query(models.FamilyMember).filter_by(id=member.id).delete()
    db.commit()
    return True


def has_demo(db: Session) -> bool:
    return db.query(models.FamilyMember).filter_by(display_name=DEMO_MEMBER).first() is not None
