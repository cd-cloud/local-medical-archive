"""MedicalAnalysisAdapter:确定性医疗分析(规则 / MedMe)统一接口。

分析结果只是候选,必须保留提供方、版本、来源定位,经人工确认后才能写入正式记录。
分析失败不得阻塞原件归档。
"""
from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Protocol, runtime_checkable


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
