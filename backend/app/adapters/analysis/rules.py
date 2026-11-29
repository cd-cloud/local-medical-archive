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
from ...shared_rules import load_shared_indicators, load_shared_rules

PROVIDER_VERSION = "rules-0.3.1"

_SHARED = load_shared_rules()
_DOC_TYPE_RULES: list[tuple[str, str]] = [
    (item["pattern"], item["type"]) for item in _SHARED["doc_type_rules"]
]

_DATE_CORE = r"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*[月\-/\.]\s*(\d{1,2})\s*日?"
_DATE_RE = re.compile(_DATE_CORE)
_LABELED_DATE_RE = re.compile(
    r"(?:报告日期|检验日期|采样日期|采样时间|核收日期|审核日期|就诊日期|门诊日期|看诊日期|开票日期|收费日期|结算日期|出院日期|检查日期|体检日期|打印日期|(?<![出生])日期)[:：]?\s*"
    + _DATE_CORE
)
_BIRTH_DATE_RE = re.compile(r"(?:出生日期|出生年月|生日)[:：]?\s*" + _DATE_CORE)

_HOSPITAL_RE = re.compile(
    r"([一-龥A-Za-z0-9]{2,24}(?:医院|卫生院|社区卫生服务中心|妇幼保健院|保健院|体检中心|健康管理中心|医学检验实验室|检验中心|门诊部|诊所|医疗中心)(?:[(（][一-龥A-Za-z0-9]{1,8}[)）])?)"
)

# 数值指标行:中文/英文指标名(支持 Na 钠、C反应蛋白 等) + 可选不等号 + 数值 + 单位(含 OCR 误识字符) + (括号或尾随参考区间)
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

# 定性/文本检验结果行(尿常规、乙肝五项、病原体、便常规等);定性值后须接空白或行尾,避免把负数(-0.5)误拆为"-"
_QUAL_OBS_RE = re.compile(
    r"(?P<name>[A-Za-z][A-Za-z0-9\-]{1,10}\s+[一-龥]{2,14}|[一-龥]{2,14}(?:\s*[A-Za-z][A-Za-z0-9\-]{1,8})?)\s*[:：]?\s+"
    r"(?P<val>阴性(?:\(\-\))?|阳性(?:\(\+\))?|弱阳性|可疑阳性|未检出|检出|正常|异常|微量|少许|[+\-]{1,4}|\(\-\)|\(\+\)|\+\-|[1-4]\+)"
    r"(?=\s|$)"
    r"(?:\s+(?P<ref>阴性(?:\(\-\))?|正常|未检出|\(-\)))?"
)

_TOTAL_RE = re.compile(_SHARED["expense_patterns"]["total"])
_SELF_PAY_RE = re.compile(_SHARED["expense_patterns"]["self_pay"])
_INSURANCE_RE = re.compile(_SHARED["expense_patterns"]["insurance"])
_REF_RANGE_RE = re.compile(r"^\s*([-+]?\d+(?:[.,]\d+)?)\s*[\-~～—]\s*([-+]?\d+(?:[.,]\d+)?)\s*$")
_NOISE_NAMES = set(_SHARED["noise_lab_tokens"])
_VITAL_NAMES = set(_SHARED["vital_names"])
_DRUG_SUFFIXES = tuple(_SHARED.get("drug_form_suffixes", []))
_GUIDANCE_TITLE_RE = re.compile(r"导引单|导诊单|申请单|预约单|挂号单|报到单|指引单")
_KNOWN_INDICATOR_NAMES = {
    n.lower()
    for item in load_shared_indicators()
    for n in [item["canonical"], *item["aliases"]]
}


def _matches_known_indicator(name: str) -> bool:
    tokens = [t for t in name.replace("(", " ").replace(")", " ").split() if t]
    return name.lower() in _KNOWN_INDICATOR_NAMES or any(
        t.lower() in _KNOWN_INDICATOR_NAMES for t in tokens
    )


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


def _clean_yuan(raw: str) -> str:
    return raw.replace(",", "").strip()


def _detect_doc_type(text: str) -> tuple[str, str] | None:
    """标题区(前 2 个非空行)优先匹配单据类型,其次前 6 行,最后全文兜底;
    避免正文第 4 行顺口提及'处方/费用清单'干扰第 1 行的'门诊病历'主类型判断。
    """
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    # 导引单/申请单/预约单常含"超声检查""CT"等预约项目词,在标题区(前 6 行)优先识别为导引/申请单
    header6 = "\n".join(lines[:6])
    gm = _GUIDANCE_TITLE_RE.search(header6)
    if gm:
        return "guidance", gm.group(0)
    scopes = [
        "\n".join(lines[:2]),
        "\n".join(lines[:6]),
        text,
    ]
    for scope in scopes:
        if not scope:
            continue
        for pattern, doc_type in _DOC_TYPE_RULES:
            m = re.search(pattern, scope)
            if m:
                return doc_type, m.group(0)
    return None


def _extract_doc_date(text: str) -> tuple[str, str] | None:
    """优先提取带语义标签的就诊/报告/开票日期;兜底时跳过明确标注为出生日期的日期。"""
    for m in _LABELED_DATE_RE.finditer(text):
        try:
            dt = datetime(int(m.group(1)), int(m.group(2)), int(m.group(3)))
            return dt.date().isoformat(), m.group(0)
        except ValueError:
            continue

    birth_spans = [bm.span() for bm in _BIRTH_DATE_RE.finditer(text)]
    for m in _DATE_RE.finditer(text):
        if any(bs <= m.start() and m.end() <= be for bs, be in birth_spans):
            continue
        try:
            dt = datetime(int(m.group(1)), int(m.group(2)), int(m.group(3)))
            return dt.date().isoformat(), m.group(0)
        except ValueError:
            continue
    return None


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
            return AnalysisResult(
                run_id=run_id,
                provider=self.provider_name,
                provider_version=PROVIDER_VERSION,
                status="failed",
                error_code="no_ocr_text",
                warnings=["没有可用 OCR 文本,跳过规则分析;可手工整理或稍后重试。"],
            )

        candidates: list[Candidate] = []
        detected_type = _detect_doc_type(text)
        current_doc_type = detected_type[0] if detected_type else None
        if detected_type is not None:
            doc_type, snippet = detected_type
            candidates.append(
                Candidate(
                    kind="document_type",
                    value={"document_type": doc_type},
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    source=SourceSpan(snippet=snippet),
                )
            )

        detected_date = _extract_doc_date(text)
        if detected_date is not None:
            iso_date, snippet = detected_date
            candidates.append(
                Candidate(
                    kind="date",
                    value={"date": iso_date},
                    provider=self.provider_name,
                    provider_version=PROVIDER_VERSION,
                    source=SourceSpan(snippet=snippet),
                )
            )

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

        seen_obs_keys: set[str] = set()
        for raw_line in text.splitlines():
            line = raw_line.strip()
            if len(line) < 4 or len(line) > 320:
                continue
            for m in _OBS_RE.finditer(line):
                if m.group("ref") is None and m.group("ref_bare") is None and m.group("unit") is None:
                    continue
                name = m.group("name").strip()
                raw_unit = m.group("unit") or ""
                if name in _NOISE_NAMES or name.lower() in _VITAL_NAMES or is_noise_lab_name(name):
                    continue
                if re.match(r"^/\d", raw_unit):
                    continue
                raw_ref = (m.group("ref") or m.group("ref_bare") or "").strip()
                # 药品剂型/采血管(如 阿司匹林肠溶片 100mg、血凝管 2ml)不是检验指标
                if name.endswith(_DRUG_SUFFIXES):
                    continue
                # 非检验报告单据(导引单/处方/病历/发票)上,无参考区间且不在标准指标词典中的数字行多为药品剂量/管量/数量
                if current_doc_type != "lab_report" and not raw_ref and not _matches_known_indicator(name):
                    continue
                ref_low, ref_high = _parse_ref(raw_ref)
                ref_text = raw_ref.replace(",", ".") if raw_ref else None
                ineq = m.group("ineq") or ""
                val_num = float(m.group("value").replace(",", "."))
                dedup_key = f"num|{name}|{val_num}"
                if dedup_key in seen_obs_keys:
                    continue
                seen_obs_keys.add(dedup_key)
                value: dict = {
                    "name": name,
                    "value_numeric": val_num,
                    "unit": normalize_ocr_unit(raw_unit or None, name),
                    "reference_low": ref_low,
                    "reference_high": ref_high,
                    "reference_text": ref_text,
                }
                if ineq:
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

            # 定性检验结果(如 尿蛋白 阴性 / 乙肝表面抗原 阳性(+))
            for qm in _QUAL_OBS_RE.finditer(line):
                name = qm.group("name").strip()
                val = qm.group("val").strip()
                ref = (qm.group("ref") or "").strip() or None
                if name in _NOISE_NAMES or name.lower() in _VITAL_NAMES or is_noise_lab_name(name):
                    continue
                dedup_key = f"qual|{name}|{val}"
                if dedup_key in seen_obs_keys:
                    continue
                seen_obs_keys.add(dedup_key)
                candidates.append(
                    Candidate(
                        kind="observation",
                        value={
                            "name": name,
                            "value_numeric": None,
                            "value_text": val,
                            "unit": None,
                            "reference_low": None,
                            "reference_high": None,
                            "reference_text": ref,
                        },
                        provider=self.provider_name,
                        provider_version=PROVIDER_VERSION,
                        confidence=0.45,
                        source=SourceSpan(snippet=qm.group(0)),
                    )
                )

        total_m = _TOTAL_RE.search(text)
        if total_m:
            expense_value: dict = {"amount_yuan": _clean_yuan(total_m.group(1))}
            snippet_parts = [total_m.group(0)]
            self_m = _SELF_PAY_RE.search(text)
            ins_m = _INSURANCE_RE.search(text)
            if self_m:
                expense_value["self_pay_yuan"] = _clean_yuan(self_m.group(1))
                snippet_parts.append(self_m.group(0))
            if ins_m:
                expense_value["insurance_paid_yuan"] = _clean_yuan(ins_m.group(1))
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
        return AnalysisResult(
            run_id=analysis_run_id,
            provider=self.provider_name,
            provider_version=PROVIDER_VERSION,
            status="failed",
            error_code="use_analysis_runs_table",
        )

    def retry_analysis(self, analysis_run_id: str) -> AnalysisResult:
        return self.get_analysis_result(analysis_run_id)
