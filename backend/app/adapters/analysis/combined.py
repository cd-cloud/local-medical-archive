"""CombinedMedicalAnalysisAdapter:MedMe 与规则解析互补合并。

分工:
- MedMe:检验指标标准名归一 + LOINC + 诊断关联;
- 规则:医院名称、发票/费用金额、MedMe 漏掉的指标行与单位补全。
合并只在候选层进行,去重不改变数值,所有候选仍需人工确认。
"""
from __future__ import annotations

import re

from .base import (
    AnalysisResult,
    Candidate,
    DocumentReference,
    MedicalAnalysisAdapter,
    is_noise_lab_name,
)
from .rules import RuleBasedMedicalAnalysisAdapter

_TOK_SPLIT = re.compile(r"[\s()（）,，;；\-_/]+")


def _name_tokens(name: str) -> set[str]:
    return {t.lower() for t in _TOK_SPLIT.split(name or "") if len(t.strip()) >= 2}


class CombinedMedicalAnalysisAdapter:
    provider_name = "medme+rules"

    def __init__(self, primary: MedicalAnalysisAdapter):
        self._primary = primary
        self._rules = RuleBasedMedicalAnalysisAdapter()

    def healthcheck(self) -> bool:
        return True

    def analyze_document(
        self, document: DocumentReference, analysis_profile: str = "default"
    ) -> AnalysisResult:
        primary_res = self._primary.analyze_document(document, analysis_profile)
        rules_res = self._rules.analyze_document(document, analysis_profile)

        if primary_res.status != "success" and rules_res.status != "success":
            return primary_res if primary_res.status != "success" else rules_res

        p_cands = list(primary_res.candidates) if primary_res.status == "success" else []
        r_cands = list(rules_res.candidates) if rules_res.status == "success" else []
        merged: list[Candidate] = []

        def pick(kind: str) -> Candidate | None:
            p = next((c for c in p_cands if c.kind == kind), None)
            r = next((c for c in r_cands if c.kind == kind), None)
            if kind == "document_type" and r is not None:
                # 规则命中明确印刷标题(provider=="rule" 且非 other)时以印刷标题为准,避免被模型猜测覆盖;
                # 仅正文弱兜底(rule_body)或规则未识别时优先模型语义判断
                r_type = r.value.get("document_type")
                p_type = p.value.get("document_type") if p else None
                if r.provider == "rule" and r_type not in (None, "other"):
                    if not (r_type == "invoice" and p_type == "reimbursement"):
                        return r
                if r_type in ("invoice", "reimbursement") and p_type != "reimbursement":
                    return r
                if p_type in (None, "other"):
                    return r
            return p or r

        for kind in ("document_type", "date", "hospital"):
            chosen = pick(kind)
            if chosen is not None:
                merged.append(chosen)

        # 指标:以 MedMe 为主,用规则补全缺失单位/参考区间;MedMe 漏掉的规则指标追加
        medme_obs = [c for c in p_cands if c.kind == "observation"]
        rules_obs = [c for c in r_cands if c.kind == "observation"]
        used_rule_indices: set[int] = set()

        for mc in medme_obs:
            mv = mc.value
            best_idx = None
            for idx, rc in enumerate(rules_obs):
                if idx in used_rule_indices:
                    continue
                rv = rc.value
                if mv.get("value_numeric") != rv.get("value_numeric"):
                    continue
                same_unit = (mv.get("unit") or "") == (rv.get("unit") or "")
                overlap = bool(_name_tokens(str(mv.get("name", ""))) & _name_tokens(str(rv.get("name", ""))))
                raw_overlap = str(rv.get("name", "")).lower() in str(mv.get("raw_name", "")).lower()
                if same_unit or overlap or raw_overlap:
                    best_idx = idx
                    break
            if best_idx is not None:
                used_rule_indices.add(best_idx)
                rv = rules_obs[best_idx].value
                enriched = dict(mv)
                for field_name in ("unit", "reference_low", "reference_high", "reference_text"):
                    if enriched.get(field_name) is None and rv.get(field_name) is not None:
                        enriched[field_name] = rv[field_name]
                mc = Candidate(
                    kind="observation", value=enriched, provider=mc.provider,
                    provider_version=mc.provider_version, confidence=mc.confidence, source=mc.source,
                )
            merged.append(mc)

        for idx, rc in enumerate(rules_obs):
            if idx in used_rule_indices or is_noise_lab_name(str(rc.value.get("name", ""))):
                continue
            merged.append(rc)

        merged.extend(c for c in p_cands if c.kind == "condition_link")
        merged.extend(c for c in r_cands if c.kind == "expense")

        version = f"{primary_res.provider_version or 'bundled'}+{rules_res.provider_version}"
        return AnalysisResult(
            run_id=None,
            provider=self.provider_name,
            provider_version=version,
            status="success",
            candidates=merged,
            warnings=[*(primary_res.warnings or []), *(rules_res.warnings or [])],
        )

    def get_analysis_result(self, analysis_run_id: str) -> AnalysisResult:
        return AnalysisResult(
            run_id=analysis_run_id, provider=self.provider_name, provider_version=None,
            status="failed", error_code="use_analysis_runs_table",
        )

    def retry_analysis(self, analysis_run_id: str) -> AnalysisResult:
        return self.get_analysis_result(analysis_run_id)
