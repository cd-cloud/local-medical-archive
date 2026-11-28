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
    is_noise_lab_name,
    normalize_ocr_unit,
)

PROVIDER_VERSION = "rules-0.2.0"

_DOC_TYPE_RULES: list[tuple[str, str]] = [
    # 票据必须优先于"住院/处方"关键词,否则"缴费凭条(含处方号)""住院收费票据"会被误判
    (r"发票|收费票据|缴费凭条|收费凭条|结算凭条|预交金|门诊收费|住院收费|费用清单|收费明细|结算单|缴费回执|支付凭证|门诊收据|住院收据|医疗收据", "invoice"),
    (r"检验报告|化验单|检验单", "lab_report"),
    (r"门诊病历|门诊记录", "outpatient_record"),
    (r"急诊病历|急诊记录", "emergency_record"),
    (r"出院小结|出院记录|住院病历|入院记录|住院病案", "discharge_summary"),
    (r"处方|医嘱", "prescription"),
    (r"影像|CT|MRI|超声|X线|DR报告", "imaging_report"),
    (r"病理", "pathology_report"),
    (r"报销|医保结算|异地就医|理赔", "reimbursement"),
]

_DATE_RE = re.compile(r"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*[月\-/\.]\s*(\d{1,2})\s*日?")
_HOSPITAL_RE = re.compile(r"([一-龥]{2,20}(?:医院|卫生院|社区卫生服务中心|妇幼保健院))")
# 指标行:中文/英文指标名(支持 Na 钠、C反应蛋白 等) + 可选不等号 + 数值 + 单位(含 OCR 误识字符) + (括号或尾随参考区间)
_OBS_RE = re.compile(
    r"(?P<name>[A-Za-z][A-Za-z0-9\-]{1,11}\s+[一-龥]{1,12}"
    r"|[A-Za-z][一-龥]{1,12}(?:\s+[A-Za-z][A-Za-z0-9%]{0,10})?"
    r"|[一-龥]{2,12}(?:\s*[A-Za-z][A-Za-z0-9%]{0,10})?"
    r"|[A-Za-z][A-Za-z0-9\-]{1,11})\s*[:：]?\s+"
    r"(?P<ineq>[<>≤≥])?\s*(?P<value>[-+]?\d+(?:[.,]\d+)?)\s*[↑↓]?\s*(?P<flag>[HLhl])?\s*"
    r"(?P<unit>[a-zA-Zμµ/%\.\^0-9°*×²⁹\]“\"]+)?\s*"
    r"(?:[(（](?P<ref>[\d\.,\s\-~～—]+)[)）]"
    r"|(?P<ref_bare>[-+]?\d+(?:[.,]\d+)?\s*[\-~～—]\s*[-+]?\d+(?:[.,]\d+)?))?"
)
_TOTAL_RE = re.compile(r"(?:总费用|费用合计|合计金额|总计|合计|总金额|实收金额|应收金额|缴费金额|支付金额|实付金额)[:：]?\s*(?:￥|¥)?\s*(\d+(?:\.\d{1,2})?)\s*元?")
_SELF_PAY_RE = re.compile(r"(?:个人自付|个人现金支付|自付金额|自付|自费|现金支付|个人账户支付|个账支付)[:：]?\s*(?:￥|¥)?\s*(\d+(?:\.\d{1,2})?)\s*元?")
_INSURANCE_RE = re.compile(r"(?:医保统筹支付|统筹支付|医保支付|医保基金支付|统筹基金支付)[:：]?\s*(?:￥|¥)?\s*(\d+(?:\.\d{1,2})?)\s*元?")
_REF_RANGE_RE = re.compile(r"^\s*([-+]?\d+(?:[.,]\d+)?)\s*[\-~～—]\s*([-+]?\d+(?:[.,]\d+)?)\s*$")
_NOISE_NAMES = {"结果", "提示", "项目", "单位"}
_VITAL_NAMES = {"bp", "血压", "收缩压", "舒张压", "脉搏", "心率", "体温", "呼吸"}


def _parse_ref(ref: str | None) -> tuple[float | None, float | None]:
    if not ref:
        return None, None
    m = _REF_RANGE_RE.match(ref)
    if not m:
        return None, None
    try:
        return float(m.group(1).replace(",", ".")), float(m.group(2).replace(",", "."))
    except ValueError:
        return None, None


class RuleBasedMedicalAnalysisAdapter:
    provider_name = "rule"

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
            if m.group("ref") is None and m.group("ref_bare") is None and m.group("unit") is None:
                continue  # 无单位也无参考区间的数字不视为指标候选
            name = m.group("name").strip()
            raw_unit = m.group("unit") or ""
            if name in _NOISE_NAMES or name.lower() in _VITAL_NAMES or is_noise_lab_name(name):
                continue
            # 排除血压等比值(如 138/84mmHg)被误抓为 "/84mmHg" 单位
            if re.match(r"^/\d", raw_unit):
                continue
            raw_ref = (m.group("ref") or m.group("ref_bare") or "").strip()
            ref_low, ref_high = _parse_ref(raw_ref)
            ref_text = raw_ref.replace(",", ".") if raw_ref else None
            ineq = m.group("ineq") or ""
            value: dict = {
                "name": name,
                "value_numeric": float(m.group("value").replace(",", ".")),
                "unit": normalize_ocr_unit(raw_unit or None, name),
                "reference_low": ref_low,
                "reference_high": ref_high,
                "reference_text": ref_text,
            }
            if ineq:
                # 保留 "<0.5" 等阈值方向,不静默丢失不等号
                value["value_text"] = f"{ineq}{m.group('value')}"
            candidates.append(
                Candidate(
                    kind="observation",
                    value=value,
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    confidence=0.45,
                    source=SourceSpan(snippet=m.group(0)),
                )
            )

        total_m = _TOTAL_RE.search(text)
        if total_m:
            expense_value: dict = {"amount_yuan": total_m.group(1)}
            snippet_parts = [total_m.group(0)]
            self_m = _SELF_PAY_RE.search(text)
            ins_m = _INSURANCE_RE.search(text)
            if self_m:
                expense_value["self_pay_yuan"] = self_m.group(1)
                snippet_parts.append(self_m.group(0))
            if ins_m:
                expense_value["insurance_paid_yuan"] = ins_m.group(1)
                snippet_parts.append(ins_m.group(0))
            candidates.append(
                Candidate(
                    kind="expense",
                    value=expense_value,
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    confidence=0.6,
                    source=SourceSpan(snippet="; ".join(snippet_parts)),
                )
            )

        return AnalysisResult(
            run_id=run_id,
            provider=self.provider_name,
            provider_version=PROVIDER_VERSION,
            status="success",
            candidates=candidates,
        )

    def get_analysis_result(self, analysis_run_id: str) -> AnalysisResult:
        # 规则分析是无状态纯函数,运行记录由业务层 analysis_runs 表持久化
        return AnalysisResult(
            run_id=analysis_run_id,
            provider=self.provider_name,
            provider_version=PROVIDER_VERSION,
            status="failed",
            error_code="use_analysis_runs_table",
        )

    def retry_analysis(self, analysis_run_id: str) -> AnalysisResult:
        return self.get_analysis_result(analysis_run_id)
