"""MedicalAnalysisAdapter:确定性医疗分析(规则 / MedMe)统一接口。

分析结果只是候选,必须保留提供方、版本、来源定位,经人工确认后才能写入正式记录。
分析失败不得阻塞原件归档。
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Protocol, runtime_checkable

_OCR_UNIT_FIXES: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"^(?:[O0]|\]O|10[4“\"°*]?|1O)[\^⁹°*]?9/L$", re.I), "10^9/L"),
    (re.compile(r"^(?:10[\^°*x×]?)?12/L$", re.I), "10^12/L"),
    (re.compile(r"^(?:u|μ|µ)molML$", re.I), "umol/L"),
    (re.compile(r"^mmolML$", re.I), "mmol/L"),
    (re.compile(r"^mL/min/1\.73m[MAA]?[2²]$", re.I), "mL/min/1.73m^2"),
]
_NOISE_LAB_TOKENS = (
    "日期", "时间", "年龄", "条码", "编号", "序号", "参考范围", "参考值", "门诊号", "电话",
)


def normalize_ocr_unit(unit: str | None, name: str | None = None) -> str | None:
    """仅修正常见 OCR 字符误识(如 O^9/L→10^9/L、umolML→umol/L),不做数值换算。"""
    if not unit:
        return None
    u = unit.strip()
    for pat, fixed in _OCR_UNIT_FIXES:
        if pat.match(u):
            return fixed
    if name and "红细胞" in name and "白细胞" not in name and (
        u.upper() in ("LE", "1E") or _OCR_UNIT_FIXES[1][0].match(u)
    ):
        return "10^12/L"
    return u


def is_noise_lab_name(name: str | None) -> bool:
    if not name:
        return True
    return any(tok in name for tok in _NOISE_LAB_TOKENS)


@dataclass
class SourceSpan:
    """候选结果的来源定位。"""

    page: int | None = None
    snippet: str | None = None


@dataclass
class Candidate:
    """单条候选结果。kind 例:document_type / date / hospital / department /
    observation / expense / condition_link / medication / todo"""

    kind: str
    value: dict
    provider: str
    provider_version: str | None = None
    confidence: float | None = None
    source: SourceSpan = field(default_factory=SourceSpan)


@dataclass
class DocumentReference:
    """分析输入:原件引用或受控临时副本路径 + 已获得的 OCR 文本。"""

    document_id: str
    local_path: Path | None = None
    ocr_text: str | None = None
    mime_type: str | None = None


@dataclass
class AnalysisResult:
    run_id: str | None
    provider: str
    provider_version: str | None
    status: str  # success / failed / skipped
    candidates: list[Candidate] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    error_code: str | None = None


@runtime_checkable
class MedicalAnalysisAdapter(Protocol):
    provider_name: str

    def healthcheck(self) -> bool: ...

    def analyze_document(
        self, document: DocumentReference, analysis_profile: str = "default"
    ) -> AnalysisResult: ...

    def get_analysis_result(self, analysis_run_id: str) -> AnalysisResult: ...

    def retry_analysis(self, analysis_run_id: str) -> AnalysisResult: ...
