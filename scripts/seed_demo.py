#!/usr/bin/env python3
"""加载/清除虚构演示数据(与设置页共用 app.services.demo)。

演示数据全部为虚构人物与虚构医院,标注"虚构演示,不构成医疗建议"。
用法:
  backend/.venv/bin/python scripts/seed_demo.py load
  backend/.venv/bin/python scripts/seed_demo.py clear
"""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "backend"))

from app import models  # noqa: E402,F401
from app.db import SessionLocal, get_engine  # noqa: E402
from app.services import demo  # noqa: E402


def load() -> None:
    models.Base.metadata.create_all(get_engine())
    db = SessionLocal()
    try:
        if demo.load_demo(db):
            print("演示数据已加载(全部虚构)")
        else:
            print("演示数据已存在,跳过(先 clear 再 load 可重置)")
    finally:
        db.close()


def clear() -> None:
    db = SessionLocal()
    try:
        if demo.clear_demo(db):
            print("演示数据已清除")
        else:
            print("无演示数据")
    finally:
        db.close()


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "load"
    {"load": load, "clear": clear}[cmd]()
