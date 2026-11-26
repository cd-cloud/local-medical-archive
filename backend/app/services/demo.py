"""虚构演示数据与常用指标字典(供 CLI 脚本与设置页共用)。"""
from __future__ import annotations

from datetime import datetime

from sqlalchemy.orm import Session

from .. import models

DEMO_MEMBER = "演示成员(虚构)"
DEMO_HOSPITAL = "虚构市第一人民医院"

DEFAULT_INDICATORS: list[tuple[str, str, list[str], list[str]]] = [
    ("血常规", "白细胞计数", ["WBC", "白细胞"], ["10^9/L"]),
    ("血常规", "红细胞计数", ["RBC", "红细胞"], ["10^12/L"]),
    ("血常规", "血红蛋白", ["Hb", "HGB", "血色素"], ["g/L"]),
    ("血常规", "血小板计数", ["PLT", "血小板"], ["10^9/L"]),
    ("血常规", "中性粒细胞百分比", ["NEUT%", "NEUT", "中性粒细胞比率"], ["%"]),
    ("血常规", "淋巴细胞百分比", ["LYMPH%", "LYM%", "淋巴细胞比率"], ["%"]),
    ("血常规", "红细胞压积", ["HCT", "红细胞比容"], ["%"]),
    ("血常规", "平均红细胞体积", ["MCV"], ["fL"]),
    ("炎症指标", "C反应蛋白", ["CRP", "超敏C反应蛋白", "hs-CRP"], ["mg/L"]),
    ("肝功能", "丙氨酸氨基转移酶", ["ALT", "谷丙转氨酶"], ["U/L"]),
    ("肝功能", "天门冬氨酸氨基转移酶", ["AST", "谷草转氨酶"], ["U/L"]),
    ("肝功能", "总胆红素", ["TBIL"], ["umol/L"]),
    ("肝功能", "白蛋白", ["ALB"], ["g/L"]),
    ("肾功能", "肌酐", ["Cr", "血肌酐", "CREA"], ["umol/L"]),
    ("肾功能", "尿素氮", ["BUN", "尿素"], ["mmol/L"]),
    ("肾功能", "尿酸", ["UA"], ["umol/L"]),
    ("肾功能", "估算肾小球滤过率", ["eGFR"], ["mL/min/1.73m^2"]),
    ("电解质", "钾", ["K", "血钾"], ["mmol/L"]),
    ("电解质", "钠", ["Na", "血钠"], ["mmol/L"]),
    ("电解质", "氯", ["Cl", "血氯"], ["mmol/L"]),
    ("电解质", "钙", ["Ca", "血钙"], ["mmol/L"]),
    ("血糖", "空腹血糖", ["GLU", "血糖", "FPG"], ["mmol/L"]),
    ("血糖", "糖化血红蛋白", ["HbA1c"], ["%"]),
    ("血脂", "总胆固醇", ["TC", "CHOL"], ["mmol/L"]),
    ("血脂", "甘油三酯", ["TG"], ["mmol/L"]),
    ("血脂", "低密度脂蛋白胆固醇", ["LDL-C", "低密度脂蛋白"], ["mmol/L"]),
    ("血脂", "高密度脂蛋白胆固醇", ["HDL-C", "高密度脂蛋白"], ["mmol/L"]),
    ("甲状腺功能", "促甲状腺激素", ["TSH"], ["mIU/L", "mU/L", "uIU/mL"]),
    ("甲状腺功能", "游离甲状腺素", ["FT4"], ["pmol/L"]),
    ("甲状腺功能", "游离三碘甲状腺原氨酸", ["FT3"], ["pmol/L"]),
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
