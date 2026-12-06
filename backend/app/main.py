"""FastAPI 入口。

M1:认证、家庭成员、批量上传、收件箱、就诊事件、受保护预览、时间线。
业务 API 全部要求登录;健康检查不泄露配置。
"""
import asyncio
import contextlib
from pathlib import Path

from fastapi import Depends, FastAPI
from fastapi.staticfiles import StaticFiles

from .auth import require_auth

from .adapters.ai import AIUnavailableError
from .adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter
from .adapters.archive.base import ArchiveUnavailableError
from .config import get_settings
from .db import SessionLocal, get_db
from .deps import get_archive_adapter
from .fhir import MAPPING_VERSION
from .routers import (
    action_items,
    ai,
    analysis,
    auth,
    conditions,
    documents,
    encounters,
    expenses,
    home,
    indicators,
    medications,
    members,
    search,
    system,
)
from .services import runtime_config
from .services import ingest

SYNC_INTERVAL_SECONDS = 15


async def _sync_loop():
    """后台轮询归档后端的异步消费任务;重启后自动恢复未完成任务。"""
    while True:
        await asyncio.sleep(SYNC_INTERVAL_SECONDS)
        db = SessionLocal()
        try:
            # 同步 HTTP 调用放到线程,避免后端卡顿时冻结事件循环
            await asyncio.to_thread(ingest.sync_pending, db, get_archive_adapter())
        except ArchiveUnavailableError:
            pass  # 降级:保持本地状态,下个周期再试
        except Exception:
            db.rollback()
        finally:
            db.close()


@contextlib.asynccontextmanager
async def lifespan(app: FastAPI):
    task = asyncio.create_task(_sync_loop())
    yield
    task.cancel()
    with contextlib.suppress(asyncio.CancelledError):
        await task


from . import APP_VERSION

app = FastAPI(title="本地就诊档案 · 就诊助手", version=APP_VERSION, lifespan=lifespan)

app.include_router(auth.router)
app.include_router(members.router)
app.include_router(documents.router)
app.include_router(encounters.router)
app.include_router(analysis.router)
app.include_router(conditions.router)
app.include_router(indicators.router)
app.include_router(search.router)
app.include_router(action_items.router)
app.include_router(expenses.router)
app.include_router(medications.router)
app.include_router(home.router)
app.include_router(ai.router)
app.include_router(system.router)


@app.get("/api/health")
def health() -> dict:
    # 不返回版本号以外的内部信息,不泄露配置
    return {"status": "ok"}


@app.get("/api/meta")
def meta(db=Depends(get_db), _=Depends(require_auth)) -> dict:
    """设置页所需的公开元信息;不包含任何密钥。"""
    settings = get_settings()
    cfg = runtime_config.get_effective_ai_config(db)
    try:
        provider_name = runtime_config.build_provider_from_config(cfg).provider_name
    except AIUnavailableError:
        provider_name = "none"  # 配置被护栏拒绝时按未启用展示,详情见 /api/ai/status
    return {
        "archive_backend": settings.archive_backend,
        "medical_analysis_provider": settings.medical_analysis_provider,
        "fhir_mapping_version": MAPPING_VERSION,
        "ai": {
            "enabled": provider_name != "none",
            "provider": provider_name,
            "remote_allowed": bool(cfg["allow_remote"]),
        },
        "rules_analyzer_version": RuleBasedMedicalAnalysisAdapter.provider_name,
    }


# 生产形态:单容器同时提供构建后的前端静态文件与 API。
_static_dir = Path(__file__).resolve().parent.parent / "static"
if _static_dir.is_dir():
    app.mount("/", StaticFiles(directory=_static_dir, html=True), name="static")
