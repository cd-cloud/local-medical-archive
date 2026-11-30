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

PROVIDER_VERSION = "rules-0.4.0"

_SHARED = load_shared_rules()
_DOC_TYPE_RULES: list[tuple[str, str]] = [
    (item["pattern"], item["type"]) for item in _SHARED["doc_type_rules"]
]
_INDICATOR_SEEDS = load_shared_indicators()

_DATE_CORE = r"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*[月\-/\.]\s*(\d{1,2})\s*日?"
_DATE_RE = re.compile(_DATE_CORE)
_LABELED_DATE_RE = re.compile(
    r"(?:报告日期|检验日期|采样日期|采样时间|核收日期|审核日期|就诊日期|门诊日期|看诊日期|开票日期|收费日期|结算日期|出院日期|检查日期|体检日期|打印日期|报告时间|标本接收时间|接收时间|(?<![出生])日期)[:：]?\s*"
    + _DATE_CORE
)
_BIRTH_DATE_RE = re.compile(r"(?:出生日期|出生年月|生日)[:：]?\s*" + _DATE_CORE)

_HOSPITAL_RE = re.compile(
    r"([一-龥A-Za-z0-9]{2,24}(?:医院|卫生院|社区卫生服务中心|妇幼保健院|保健院|体检中心|健康管理中心|医学检验实验室|检验中心|门诊部|诊所|医疗中心)(?:[(（][一-龥A-Za-z0-9]{1,8}[)）])?)"
)

# 两段式数值指标解析:
# 第一段匹配行首 [序号] + [英文缩写(支持 PLT# / LYMPH%Y / RDW-CV)] + [*]中文名(+后置英文缩写) + 数值;
# 数值后不能紧跟 ~ / -数字,避免 OCR 漏掉结果列时把纯参考区间(如 MPV 9.4~12.5)误当结果值。
_LAB_HEAD_RE = re.compile(
    r"^(?:\d{1,3}\s+)?"
    r"(?:(?P<code>[A-Za-z][A-Za-z0-9\-#%]{0,11})\s+\*?\s*(?P<name1>[一-龥]{1,16})"
    r"|\*?\s*(?P<name2>[一-龥]{2,16}))"
    r"(?:\s+(?P<code2>[A-Za-z][A-Za-z0-9\-#%]{0,11}))?\s*[:：]?\s*"
    r"(?P<ineq>[<>≤≥])?\s*(?P<val>[-+]?\d+(?:[.,]\d+)?)(?![\-~～—\d.,])"
    r"(?P<rest>.*)$"
)
# 纯英文缩写行兜底(如 WBC 6.5 10^9/L (3.5-9.5))
_EN_LAB_HEAD_RE = re.compile(
    r"^(?:\d{1,3}\s+)?(?P<code>[A-Za-z][A-Za-z0-9\-#%]{0,11})\s+"
    r"(?P<ineq>[<>≤≥])?\s*(?P<val>[-+]?\d+(?:[.,]\d+)?)(?![\-~～—\d.,])"
    r"(?P<rest>.*)$"
)
# 第二段:在数值右侧文本中定位参考区间,区间前的 token 用于识别单位或异常标记(含 OCR 将 ↓ 误识为 1/l/I)
_REF_IN_REST_RE = re.compile(r"(?P<low>[-+]?\d+(?:[.,]\d+)?)\s*[\-~～—]\s*(?P<high>[-+]?\d+(?:[.,]\d+)?)")
_UNIT_TOKEN_RE = re.compile(r"^[a-zA-Zμµ/%\.\^°*×²⁹0-9\]\[“\"()]+$")
_FLAG_ONLY_TOKENS = {"↑", "↓", "+", "-", "*", "H", "L", "h", "l", "1", "I", "|", "!"}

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
_NOISE_NAMES = set(_SHARED["noise_lab_tokens"])
_VITAL_NAMES = set(_SHARED["vital_names"])
_DRUG_SUFFIXES = tuple(_SHARED.get("drug_form_suffixes", []))
_GUIDANCE_TITLE_RE = re.compile(r"导引单|导诊单|申请单|预约单|挂号单|报到单|指引单")


def match_indicator_seed(code: str | None, name: str | None) -> dict | None:
    """优先按英文缩写精确匹配(区分 RDW-CV/RDW-SD、EO%/EO#),再按中文名与分词匹配别名。"""
    if code:
        c = code.strip().lower()
        for seed in _INDICATOR_SEEDS:
            names = [seed["canonical"], *seed["aliases"]]
            if any(n.lower() == c for n in names):
                return seed
    if name:
        full = name.strip().lower()
        tokens = [t.lower() for t in re.split(r"[\s()（）]+", name) if t.strip()]
        for seed in _INDICATOR_SEEDS:
            names = [n.lower() for n in [seed["canonical"], *seed["aliases"]]]
            if full in names or any(t in names for t in tokens):
                return seed
    return None


def _clean_yuan(raw: str) -> str:
    return raw.replace(",", "").strip()


def _detect_doc_type(text: str) -> tuple[str, str] | None:
    """标题区(前 2 个非空行)优先匹配单据类型,其次前 6 行,最后全文兜底。"""
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    header6 = "\n".join(lines[:6])
    gm = _GUIDANCE_TITLE_RE.search(header6)
    if gm:
        return "guidance", gm.group(0)
    scopes = [
        "\n".join(lines[:2]),
        header6,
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


def _parse_rest_for_unit_and_ref(rest: str) -> tuple[str | None, float | None, float | None, str | None, str | None]:
    """解析数值右侧文本,返回 (unit_raw, ref_low, ref_high, ref_text, explicit_flag)。"""
    s = rest.strip()
    explicit_flag = None
    # 先抓紧邻数值的 ↑↓ 标记
    if s and s[0] in ("↑", "↓"):
        explicit_flag = s[0]
        s = s[1:].strip()

    rm = _REF_IN_REST_RE.search(s)
    if rm:
        between = s[: rm.start()].strip(" •·\t")
        ref_low = float(rm.group("low").replace(",", "."))
        ref_high = float(rm.group("high").replace(",", "."))
        ref_text = f"{rm.group('low').replace(',', '.')}-{rm.group('high').replace(',', '.')}"
        if between in _FLAG_ONLY_TOKENS:
            if between in ("↑", "H", "+"):
                explicit_flag = explicit_flag or "↑"
            elif between in ("↓", "L", "-"):
                explicit_flag = explicit_flag or "↓"
            return None, ref_low, ref_high, ref_text, explicit_flag
        if between and _UNIT_TOKEN_RE.match(between) and re.search(r"[a-zA-Zμ%]", between):
            return between, ref_low, ref_high, ref_text, explicit_flag
        return None, ref_low, ref_high, ref_text, explicit_flag

    # 无参考区间:尝试提取单位
    tokens = s.split()
    if tokens:
        first = tokens[0].strip("()（）•·")
        if first in _FLAG_ONLY_TOKENS and len(tokens) >= 2:
            first = tokens[1].strip("()（）•·")
        if _UNIT_TOKEN_RE.match(first) and re.search(r"[a-zA-Zμ%]", first) and not re.match(r"^/\d", first):
            return first, None, None, None, explicit_flag
    return None, None, None, None, explicit_flag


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

            # 循环切分同一行:支持左右双栏化验单在同一物理行拼出多个「项目+结果+参考值」
            segment = line
            while segment:
                segment = segment.lstrip()
                head = _LAB_HEAD_RE.match(segment) or _EN_LAB_HEAD_RE.match(segment)
                if not head:
                    break
                code1 = (head.groupdict().get("code") or "").strip()
                code2 = (head.groupdict().get("code2") or "").strip()
                code = code1 or code2
                cname = (head.groupdict().get("name1") or head.groupdict().get("name2") or code).strip()
                if code1 and cname != code1:
                    raw_label = f"{code1} {cname}".strip()
                elif code2:
                    raw_label = f"{cname} {code2}".strip()
                else:
                    raw_label = cname
                lower_name = cname.lower()
                rest = head.group("rest") or ""
                rm = _REF_IN_REST_RE.search(rest)
                segment = rest[rm.end():] if rm else ""

                if (
                    cname in _NOISE_NAMES
                    or lower_name in _VITAL_NAMES
                    or is_noise_lab_name(cname)
                    or cname.endswith(_DRUG_SUFFIXES)
                ):
                    continue

                val_num = float(head.group("val").replace(",", "."))
                ineq = head.group("ineq") or ""
                unit_raw, ref_low, ref_high, ref_text, flag = _parse_rest_for_unit_and_ref(rest)
                seed = match_indicator_seed(code or None, cname)
                has_ref = ref_low is not None and ref_high is not None

                if not (unit_raw or has_ref):
                    continue
                # 非检验报告单据上,无参考区间且不在标准指标词典中的数字行多为药品剂量/管量/数量
                if current_doc_type != "lab_report" and not has_ref and seed is None:
                    continue

                canonical_name = seed["canonical"] if seed else cname
                unit = normalize_ocr_unit(unit_raw, canonical_name)
                # 报告无单位列时,若标准词典中该指标只有一个常用单位,作为候选单位带出供人工确认
                if not unit and seed and len(seed.get("units") or []) == 1:
                    unit = seed["units"][0]
                # 有数值参考上下限时以实际数值比较为准,避免 OCR 把 ↓ 误识为 +/1 导致方向反判
                if has_ref:
                    if val_num > ref_high:
                        flag = "↑"
                    elif val_num < ref_low:
                        flag = "↓"
                    elif flag in ("+", "1", "I", "l", "|", "!"):
                        flag = None
                dedup_key = f"num|{canonical_name}|{val_num}|{unit or ''}"
                if dedup_key in seen_obs_keys:
                    continue
                seen_obs_keys.add(dedup_key)
                value: dict = {
                    "name": raw_label,
                    "canonical_name": canonical_name,
                    "raw_name": raw_label,
                    "value_numeric": val_num,
                    "unit": unit,
                    "reference_low": ref_low,
                    "reference_high": ref_high,
                    "reference_text": ref_text,
                }
                if ineq:
                    value["value_text"] = f"{ineq}{head.group('val')}"
                if flag:
                    value["flag"] = flag
                if seed and seed.get("loinc"):
                    value["loinc"] = seed["loinc"]
                candidates.append(
                    Candidate(
                        kind="observation",
                        value=value,
                        provider=self.provider_name,
                        provider_version=PROVIDER_VERSION,
                        confidence=0.5,
                        source=SourceSpan(snippet=head.group(0)[:120]),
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
                seed = match_indicator_seed(None, name)
                candidates.append(
                    Candidate(
                        kind="observation",
                        value={
                            "name": seed["canonical"] if seed else name,
                            "raw_name": name,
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
