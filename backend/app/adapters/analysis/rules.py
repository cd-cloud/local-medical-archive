"""RuleBasedMedicalAnalysisAdapter:M0 必备兜底,不依赖任何外部服务。

只使用确定性规则(正则/关键词)从 OCR 文本中提取候选;
所有输出都是候选,必须经人工确认。重复分析不得覆盖已确认数据
(由业务层保证:候选写入 analysis_runs.output_json,确认后另存正式记录)。
"""
from __future__ import annotations

import re
import uuid
from datetime import datetime

from .base import (
    AnalysisResult,
    Candidate,
    DocumentReference,
    SourceSpan,
)

PROVIDER_VERSION = "rules-0.1.0"

_DOC_TYPE_RULES: list[tuple[str, str]] = [
    (r"检验报告|化验单|检验单", "lab_report"),
    (r"门诊病历|门诊记录", "outpatient_record"),
    (r"急诊病历|急诊记录", "emergency_record"),
    (r"出院小结|出院记录|住院", "discharge_summary"),
    (r"处方|医嘱", "prescription"),
    (r"影像|CT|MRI|超声|X线|DR报告", "imaging_report"),
    (r"病理", "pathology_report"),
    (r"发票|费用清单|收费明细", "invoice"),
]

_DATE_RE = re.compile(r"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*[月\-/\.]\s*(\d{1,2})\s*日?")
_HOSPITAL_RE = re.compile(r"([一-龥]{2,20}(?:医院|卫生院|社区卫生服务中心|妇幼保健院))")
# 指标行:名称 数值 单位 (参考区间)—— 只作候选,允许漏报
_OBS_RE = re.compile(
    r"(?P<name>[一-龥]{2,12}(?:\s*[A-Za-z]{1,10})?)\s+"
    r"(?P<value>\d+(?:\.\d+)?)\s*"
    r"(?P<unit>[a-zA-Zμ/%\.\^0-9]+)?\s*"
    r"(?:[(（](?P<ref>[\d\.\s\-~]+)[)）])?"
)
_AMOUNT_RE = re.compile(r"(?:总费用|合计|金额|自付|自费)[:：]?\s*(?:￥|¥)?\s*(\d+(?:\.\d{1,2})?)\s*元?")


class RuleBasedMedicalAnalysisAdapter:
    provider_name = "rule"

    def __init__(self):
        self._runs: dict[str, AnalysisResult] = {}

    def healthcheck(self) -> bool:
        return True

    def analyze_document(
        self, document: DocumentReference, analysis_profile: str = "default"
    ) -> AnalysisResult:
        run_id = str(uuid.uuid4())
        text = document.ocr_text or ""
        if not text.strip():
            result = AnalysisResult(
                run_id=run_id,
                provider=self.provider_name,
                provider_version=PROVIDER_VERSION,
                status="failed",
                error_code="no_ocr_text",
                warnings=["没有可用 OCR 文本,跳过规则分析;可手工整理或稍后重试。"],
            )
            self._runs[run_id] = result
            return result

        candidates: list[Candidate] = []
        for pattern, doc_type in _DOC_TYPE_RULES:
            m = re.search(pattern, text)
            if m:
                candidates.append(
                    Candidate(
                        kind="document_type",
                        value={"document_type": doc_type},
                        provider=self.provider_name,
                        provider_version=PROVIDER_VERSION,
                        source=SourceSpan(snippet=m.group(0)),
                    )
                )
                break

        m = _DATE_RE.search(text)
        if m:
            try:
                date = datetime(int(m.group(1)), int(m.group(2)), int(m.group(3)))
                candidates.append(
                    Candidate(
                        kind="date",
                        value={"date": date.date().isoformat()},
                        provider=self.provider_name,
                        provider_version=PROVIDER_VERSION,
                        source=SourceSpan(snippet=m.group(0)),
                    )
                )
            except ValueError:
                pass

        m = _HOSPITAL_RE.search(text)
        if m:
            candidates.append(
                Candidate(
                    kind="hospital",
                    value={"hospital": m.group(1)},
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    source=SourceSpan(snippet=m.group(0)),
                )
            )

        for m in _OBS_RE.finditer(text):
            if m.group("ref") is None and m.group("unit") is None:
                continue  # 无单位也无参考区间的数字不视为指标候选
            candidates.append(
                Candidate(
                    kind="observation",
                    value={
                        "name": m.group("name").strip(),
                        "value_numeric": float(m.group("value")),
                        "unit": (m.group("unit") or "").strip() or None,
                        "reference_text": (m.group("ref") or "").strip() or None,
                    },
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    confidence=0.4,
                    source=SourceSpan(snippet=m.group(0)),
                )
            )

        for m in _AMOUNT_RE.finditer(text):
            candidates.append(
                Candidate(
                    kind="expense",
                    value={"amount_yuan": m.group(1)},
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    confidence=0.5,
                    source=SourceSpan(snippet=m.group(0)),
                )
            )

        result = AnalysisResult(
            run_id=run_id,
            provider=self.provider_name,
            provider_version=PROVIDER_VERSION,
            status="success",
            candidates=candidates,
        )
        self._runs[run_id] = result
        return result

    def get_analysis_result(self, analysis_run_id: str) -> AnalysisResult:
        try:
            return self._runs[analysis_run_id]
        except KeyError:
            return AnalysisResult(
                run_id=analysis_run_id,
                provider=self.provider_name,
                provider_version=PROVIDER_VERSION,
                status="failed",
                error_code="run_not_found",
            )

    def retry_analysis(self, analysis_run_id: str) -> AnalysisResult:
        # 规则分析是无状态纯函数,重试即重新执行由调用方发起;
        # 此处返回原运行记录,业务层重新调用 analyze_document。
        return self.get_analysis_result(analysis_run_id)
