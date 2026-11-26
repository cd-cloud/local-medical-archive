"""MedMeAdapter:通过 medme-parse-bridge 子进程调用 MedMe parser(ADR-0002)。

- 只输出候选结果;不创建 MedMe 保险箱,不写任何文件;
- 未启用或桥接不存在时 healthcheck=False,调用返回明确失败,不伪造可用;
- 桥接以 AGPL-3.0 独立发布,主程序仅以子进程方式调用。
"""
from __future__ import annotations

import json
import subprocess
import tempfile
from pathlib import Path

from .base import (
    AnalysisResult,
    Candidate,
    DocumentReference,
    SourceSpan,
    is_noise_lab_name,
    normalize_ocr_unit,
)

# MedMe doc_type → 本项目单据类型
_DOC_TYPE_MAP = {
    "lab_report": "lab_report",
    "imaging_report": "imaging_report",
    "discharge_summary": "discharge_summary",
    "prescription": "prescription",
    "clinical_note": "outpatient_record",
    "pathology": "pathology_report",
}


class MedMeAdapter:
    provider_name = "medme"

    def __init__(self, bridge_path: str | None, version: str = "", timeout: float = 120.0):
        self._bridge = Path(bridge_path) if bridge_path else None
        self._version = version or "unknown"
        self._timeout = timeout

    def healthcheck(self) -> bool:
        return bool(self._bridge and self._bridge.is_file())

    def _run_bridge(self, path: Path) -> dict:
        proc = subprocess.run(
            [str(self._bridge), str(path)],
            capture_output=True,
            text=True,
            timeout=self._timeout,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"medme bridge 失败: {proc.stderr.strip()[:200]}")
        return json.loads(proc.stdout)

    def analyze_document(
        self, document: DocumentReference, analysis_profile: str = "default"
    ) -> AnalysisResult:
        if not self.healthcheck():
            return AnalysisResult(
                run_id=None,
                provider=self.provider_name,
                provider_version=self._version,
                status="failed",
                error_code="medme_not_available",
                warnings=["MedMe 桥接未启用或不存在;可改用规则分析或手工整理。"],
            )

        tmp_path: Path | None = None
        try:
            if document.local_path and Path(document.local_path).exists():
                path = Path(document.local_path)
            elif document.ocr_text:
                # 受控临时副本:仅本次分析使用,用完即删
                tmp = tempfile.NamedTemporaryFile(
                    mode="w", suffix=".txt", delete=False, encoding="utf-8"
                )
                tmp.write(document.ocr_text)
                tmp.close()
                tmp_path = Path(tmp.name)
                path = tmp_path
            else:
                return AnalysisResult(
                    run_id=None,
                    provider=self.provider_name,
                    provider_version=self._version,
                    status="failed",
                    error_code="no_input",
                    warnings=["没有可用输入(无原件副本也无 OCR 文本)。"],
                )

            out = self._run_bridge(path)
        except (RuntimeError, subprocess.TimeoutExpired, json.JSONDecodeError, OSError) as exc:
            return AnalysisResult(
                run_id=None,
                provider=self.provider_name,
                provider_version=self._version,
                status="failed",
                error_code="bridge_error",
                warnings=[f"MedMe 分析失败:{exc};可重试或改用规则/手工。"],
            )
        finally:
            if tmp_path is not None:
                tmp_path.unlink(missing_ok=True)

        candidates: list[Candidate] = []
        if out.get("doc_type"):
            candidates.append(
                Candidate(
                    kind="document_type",
                    value={"document_type": _DOC_TYPE_MAP.get(out["doc_type"], "other")},
                    provider=self.provider_name,
                    provider_version=self._version,
                    confidence=0.8,
                )
            )
        if out.get("doc_date"):
            candidates.append(
                Candidate(
                    kind="date",
                    value={"date": out["doc_date"][:10]},
                    provider=self.provider_name,
                    provider_version=self._version,
                    confidence=0.8,
                )
            )
        for lab in out.get("labs", []):
            # 药品剂量行会混入 labs(见 docs/m0/medme-verification.md 限制 3),过滤:
            # 有 LOINC 或参考区间的才是检验指标候选
            if not (lab.get("loinc") or lab.get("ref_low") is not None):
                continue
            name = lab.get("canonical_name") or lab.get("raw_name")
            if is_noise_lab_name(name) or lab.get("value_num") is None:
                continue
            candidates.append(
                Candidate(
                    kind="observation",
                    value={
                        "name": name,
                        "raw_name": lab.get("raw_name"),
                        "value_numeric": lab.get("value_num"),
                        "unit": normalize_ocr_unit(
                            lab.get("unit_raw") or lab.get("unit_canonical"), str(name)
                        ),
                        "reference_low": lab.get("ref_low"),
                        "reference_high": lab.get("ref_high"),
                        "loinc": lab.get("loinc"),
                    },
                    provider=self.provider_name,
                    provider_version=self._version or "bundled",
                    confidence=lab.get("confidence"),
                    source=SourceSpan(snippet=lab.get("raw_name")),
                )
            )
        for cond in out.get("conditions", []):
            candidates.append(
                Candidate(
                    kind="condition_link",
                    value={"name": cond.get("raw_text"), "icd_code": cond.get("icd_code")},
                    provider=self.provider_name,
                    provider_version=self._version,
                    source=SourceSpan(snippet=cond.get("raw_text")),
                )
            )

        return AnalysisResult(
            run_id=None,
            provider=self.provider_name,
            provider_version=self._version,
            status="success",
            candidates=candidates,
        )

    def get_analysis_result(self, analysis_run_id: str) -> AnalysisResult:
        # 桥接是无状态单次调用;结果由业务层 analysis_runs 表持久化
        return AnalysisResult(
            run_id=analysis_run_id,
            provider=self.provider_name,
            provider_version=self._version,
            status="failed",
            error_code="use_analysis_runs_table",
        )

    def retry_analysis(self, analysis_run_id: str) -> AnalysisResult:
        return self.get_analysis_result(analysis_run_id)
