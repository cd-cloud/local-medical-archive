"""FastAPI 入口(M0 骨架)。

M0 只提供健康检查与元信息;业务路由在 M1 起逐步实现。
健康检查不泄露配置细节;所有业务 API 将要求登录(M1 实现)。
"""
from fastapi import FastAPI

from .adapters.ai import NullAIProvider
from .adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter
from .config import get_settings
from .fhir import MAPPING_VERSION

app = FastAPI(title="本地就诊档案 · 就诊助手", version="0.0.0+m0")


@app.get("/api/health")
def health() -> dict:
    # 不返回版本号以外的内部信息,不泄露配置
    return {"status": "ok"}


@app.get("/api/meta")
def meta() -> dict:
    """设置页所需的公开元信息;不包含任何密钥。"""
    settings = get_settings()
    return {
        "archive_backend": settings.archive_backend,
        "medical_analysis_provider": settings.medical_analysis_provider,
        "fhir_mapping_version": MAPPING_VERSION,
        "ai": {
            "enabled": False,
            "provider": NullAIProvider.provider_name,
            "remote_allowed": False,
        },
        "rules_analyzer_version": RuleBasedMedicalAnalysisAdapter.provider_name,
    }
