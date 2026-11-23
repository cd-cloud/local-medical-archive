"""MedMeAdapter 占位:M0 验证决定是否启用。

约束(PRD §FR-14 / §9.4):
- 只通过 medme-cli / 本地库获取分析结果,不启动 MedMe 保险箱,不产生第二份原件库;
- 未启用(MEDME_ANALYSIS_ENABLED=false)时 healthcheck 必须为 False,
  不得伪造可用状态。
"""
from __future__ import annotations

from .base import AnalysisResult, DocumentReference


class MedMeAdapter:
    provider_name = "medme"

    def __init__(self, enabled: bool = False, cli_path: str | None = None, version: str = ""):
        self._enabled = enabled
        self._cli_path = cli_path
        self._version = version

    def healthcheck(self) -> bool:
        return bool(self._enabled and self._cli_path)

    def analyze_document(
        self, document: DocumentReference, analysis_profile: str = "default"
    ) -> AnalysisResult:
        return AnalysisResult(
            run_id=None,
            provider=self.provider_name,
            provider_version=self._version or None,
            status="failed",
            error_code="medme_not_enabled",
            warnings=["MedMe 适配器未启用;M0 验证通过并显式配置后可用。"],
        )

    def get_analysis_result(self, analysis_run_id: str) -> AnalysisResult:
        return self.analyze_document(DocumentReference(document_id=""))

    def retry_analysis(self, analysis_run_id: str) -> AnalysisResult:
        return self.analyze_document(DocumentReference(document_id=""))
