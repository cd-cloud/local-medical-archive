"""FastAPI 依赖:归档适配器工厂。

业务代码只依赖 DocumentArchiveAdapter 协议;
同一部署只有一个活动归档后端(ARCHIVE_BACKEND)。
"""
from functools import lru_cache

from .adapters.archive.base import DocumentArchiveAdapter
from .adapters.archive.fake import FakeAdapter
from .adapters.archive.paperless import PaperlessAdapter
from .config import get_settings


@lru_cache
def get_archive_adapter() -> DocumentArchiveAdapter:
    settings = get_settings()
    if settings.archive_backend == "fake":
        # 仅开发/测试:无 Docker 时跑通全流程
        return FakeAdapter()
    if settings.archive_backend == "paperless":
        return PaperlessAdapter(
            base_url=settings.paperless_base_url,
            api_token=settings.paperless_api_token,
        )
    raise ValueError(f"未知归档后端: {settings.archive_backend}")
