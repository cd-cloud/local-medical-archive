"""跨端共享规则与常用指标字典加载器(单一数据源: shared/rules.json 与 shared/indicators.json)。"""
from __future__ import annotations

import json
from functools import lru_cache
from pathlib import Path


def _shared_dir() -> Path:
    here = Path(__file__).resolve()
    # 容器内: /app/shared; 仓库开发态: <repo>/shared
    for base in (here.parent.parent, here.parent.parent.parent):
        cand = base / "shared"
        if cand.is_dir():
            return cand
    raise FileNotFoundError("未找到共享规则目录 shared/")


@lru_cache(maxsize=1)
def load_shared_rules() -> dict:
    return json.loads((_shared_dir() / "rules.json").read_text(encoding="utf-8"))


@lru_cache(maxsize=1)
def load_shared_indicators() -> list[dict]:
    return json.loads((_shared_dir() / "indicators.json").read_text(encoding="utf-8"))


@lru_cache(maxsize=1)
def load_ai_prompt_pack() -> dict:
    return json.loads((_shared_dir() / "ai_extraction_prompt.json").read_text(encoding="utf-8"))
