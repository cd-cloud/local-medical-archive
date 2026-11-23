#!/usr/bin/env python3
"""加载/清除虚构演示数据(M0:家庭成员 + 指标字典种子 + 一个演示就诊)。

演示数据全部为虚构人物与虚构医院,标注"虚构演示,不构成医疗建议"。
用法:
  backend/.venv/bin/python scripts/seed_demo.py load
  backend/.venv/bin/python scripts/seed_demo.py clear
"""
from __future__ import annotations

import sys
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "backend"))

from app.db import SessionLocal, engine  # noqa: E402
from app import models  # noqa: E402

DEMO_MEMBER = "演示成员(虚构)"
DEMO_HOSPITAL = "虚构市第一人民医院"

INDICATORS = [
    ("肾功能", "肌酐", ["Cr", "血肌酐"], ["umol/L"]),
    ("肾功能", "尿素氮", ["BUN"], ["mmol/L"]),
    ("肾功能", "尿酸", ["UA"], ["umol/L"]),
    ("血常规", "血红蛋白", ["Hb", "HGB"], ["g/L"]),
    ("血糖", "糖化血红蛋白", ["HbA1c"], ["%"]),
]

CONDITIONS = ["高血压(演示)", "慢性肾脏病(演示)"]


def load() -> None:
    models.Base.metadata.create_all(engine)
    db = SessionLocal()
    try:
        if db.query(models.FamilyMember).filter_by(display_name=DEMO_MEMBER).first():
            print("演示数据已存在,跳过(先 clear 再 load 可重置)")
            return
        member = models.FamilyMember(
            display_name=DEMO_MEMBER, birth_year=1980, notes="虚构演示,不构成医疗建议"
        )
        db.add(member)
        db.flush()

        cats: dict[str, models.IndicatorCategory] = {}
        for cat_name, canonical, aliases, units in INDICATORS:
            cat = cats.get(cat_name)
            if cat is None:
                cat = models.IndicatorCategory(name=cat_name)
                db.add(cat)
                db.flush()
                cats[cat_name] = cat
            db.add(
                models.Indicator(
                    category_id=cat.id,
                    canonical_name=canonical,
                    aliases=aliases,
                    common_units=units,
                )
            )
        for name in CONDITIONS:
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
        print("演示数据已加载(全部虚构)")
    finally:
        db.close()


def clear() -> None:
    db = SessionLocal()
    try:
        member = db.query(models.FamilyMember).filter_by(display_name=DEMO_MEMBER).first()
        if not member:
            print("无演示数据")
            return
        for model, field in [
            (models.Encounter, "member_id"),
            (models.Observation, "member_id"),
            (models.ActionItem, "member_id"),
        ]:
            db.query(model).filter(getattr(model, field) == member.id).delete()
        db.query(models.FamilyMember).filter_by(id=member.id).delete()
        db.commit()
        print("演示数据已清除")
    finally:
        db.close()


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "load"
    {"load": load, "clear": clear}[cmd]()
