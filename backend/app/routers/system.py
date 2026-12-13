"""系统状态、一键导出备份包、演示数据与常用指标字典。"""
from __future__ import annotations

import hashlib
import json
import re
import shutil
import sqlite3
import tempfile
import zipfile
from datetime import datetime, timezone
from pathlib import Path

from fastapi import APIRouter, BackgroundTasks, Depends, Form, HTTPException, UploadFile
from fastapi.responses import FileResponse, StreamingResponse
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from .. import APP_VERSION
from ..adapters.analysis.medme import MedMeAdapter
from ..adapters.archive.base import ArchiveUnavailableError, DocumentArchiveAdapter
from ..auth import audit, require_auth
from ..config import get_settings, resolve_medme_bridge_path
from ..db import get_db
from ..deps import get_archive_adapter
from ..fhir import MAPPING_VERSION
from ..models import DocumentRef, Encounter, Observation
from ..services import demo
from .analysis import get_analyzer

router = APIRouter(prefix="/api/system", tags=["system"])


def _sqlite_path(settings) -> Path | None:
    url = settings.app_database_url
    if url.startswith("sqlite:///"):
        return Path(url.replace("sqlite:///", "/", 1))
    return None


@router.get("/info")
def system_info(db: Session = Depends(get_db),
                adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
                _=Depends(require_auth)):
    settings = get_settings()
    health = adapter.healthcheck()
    data_dir = Path(settings.app_data_dir)
    disk_free = None
    try:
        disk_free = shutil.disk_usage(data_dir if data_dir.exists() else ".").free
    except OSError:
        pass
    db_path = _sqlite_path(settings)
    db_size = db_path.stat().st_size if db_path and db_path.exists() else None
    analyzer = get_analyzer()
    medme = MedMeAdapter(
        bridge_path=resolve_medme_bridge_path(settings) or None,
        version=settings.medme_analysis_version,
    )
    return {
        "version": APP_VERSION,
        "archive": {
            "backend": health.backend,
            "ok": health.ok,
            "detail": health.detail,
        },
        "analysis": {
            "active_provider": analyzer.provider_name,
            "medme_available": medme.healthcheck(),
        },
        "storage": {
            "db_size_bytes": db_size,
            "disk_free_bytes": disk_free,
            "documents": db.query(DocumentRef).count(),
            "encounters": db.query(Encounter).count(),
            "observations": db.query(Observation).count(),
        },
        "demo_loaded": demo.has_demo(db),
    }


def _safe_name(name: str) -> str:
    cleaned = re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", name).strip()
    return cleaned or "document"


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


@router.get("/backup/export")
def export_backup(background_tasks: BackgroundTasks,
                  db: Session = Depends(get_db),
                  adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
                  _=Depends(require_auth)):
    """直接在浏览器下载完整备份 ZIP:SQLite 一致性快照 + 全部原件 + manifest + 校验和。"""
    tmp_dir = Path(tempfile.mkdtemp(prefix="lma-export-"))
    background_tasks.add_task(shutil.rmtree, tmp_dir, ignore_errors=True)
    try:
        stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
        db_snapshot = tmp_dir / "app.db"
        raw = db.connection().connection.dbapi_connection
        target = sqlite3.connect(str(db_snapshot))
        try:
            raw.backup(target)
            # 脱敏整机备份中的第三方 AI API Key,避免未加密 ZIP 泄露密钥
            row = target.execute(
                "SELECT value_json FROM app_settings WHERE key = 'ai_config'"
            ).fetchone()
            if row and row[0]:
                try:
                    cfg = json.loads(row[0])
                    if isinstance(cfg, dict) and cfg.get("api_key"):
                        cfg["api_key"] = ""
                        target.execute(
                            "UPDATE app_settings SET value_json = ? WHERE key = 'ai_config'",
                            (json.dumps(cfg, ensure_ascii=False),),
                        )
                        target.commit()
                except (ValueError, TypeError):
                    pass
        finally:
            target.close()

        docs_dir = tmp_dir / "documents"
        docs_dir.mkdir()
        docs = db.query(DocumentRef).order_by(DocumentRef.created_at).all()
        warnings: list[str] = []
        exported_docs = 0
        for d in docs:
            if not d.archive_document_id:
                warnings.append(f"单据 {d.id} 尚未完成归档,无原件可导出")
                continue
            try:
                stream, _mime = adapter.stream_original_or_archive(d.archive_document_id)
            except (ArchiveUnavailableError, KeyError) as exc:
                warnings.append(f"单据 {d.original_filename or d.id} 原件导出失败: {exc}")
                continue
            fname = f"{d.id}_{_safe_name(d.original_filename or 'document')}"
            with (docs_dir / fname).open("wb") as out:
                shutil.copyfileobj(stream, out)
            stream.close()
            exported_docs += 1

        archive_files = [("assistant/app.db", db_snapshot)] + [
            (f"documents/{p.name}", p) for p in sorted(docs_dir.iterdir())
        ]
        checksums = "\n".join(
            f"{_sha256_file(p)}  {arc_name}" for arc_name, p in archive_files
        ) + "\n"
        (tmp_dir / "checksums.txt").write_text(checksums, encoding="utf-8")
        manifest = {
            "format": "lma-portable-backup-v1",
            "created_at": datetime.now(timezone.utc).isoformat(),
            "assistant_version": APP_VERSION,
            "fhir_mapping_version": MAPPING_VERSION,
            "documents_total": len(docs),
            "documents_exported": exported_docs,
            "contents": {
                "assistant/app.db": "就诊助手 SQLite 在线一致性快照(含全部结构化记录与运行时配置)",
                "documents/": "归档后端中的原始单据文件",
                "checksums.txt": "全部文件 SHA-256 校验和",
            },
            "warnings": warnings,
        }
        (tmp_dir / "manifest.json").write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8"
        )

        zip_path = tmp_dir / f"local-medical-archive-backup-{stamp}.zip"
        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.write(db_snapshot, "assistant/app.db")
            for p in sorted(docs_dir.iterdir()):
                zf.write(p, f"documents/{p.name}")
            zf.write(tmp_dir / "manifest.json", "manifest.json")
            zf.write(tmp_dir / "checksums.txt", "checksums.txt")
        audit(db, "backup_export", detail={"documents_exported": exported_docs})
        return FileResponse(
            zip_path,
            media_type="application/zip",
            filename=zip_path.name,
        )
    except Exception:
        shutil.rmtree(tmp_dir, ignore_errors=True)
        raise


class PortableExportBody(BaseModel):
    password: str = Field(default="", max_length=256)


@router.post("/backup/export-portable")
def export_portable_backup(body: PortableExportBody,
                           db: Session = Depends(get_db),
                           adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
                           _=Depends(require_auth)):
    """导出与 iOS 独立版互通的 .lma-backup 备份包(密码走 POST 请求体,避免落入访问日志)。"""
    from ..services import portable_backup

    password = body.password
    try:
        content = portable_backup.export_portable(db, adapter, password=password)
    except portable_backup.PortableBackupError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    filename = f"local-medical-archive-{stamp}.lma-backup"
    audit(db, "portable_backup_export", detail={"encrypted": bool(password)})
    import io as _io

    return StreamingResponse(
        _io.BytesIO(content), media_type="application/zip",
        headers={"Content-Disposition": f"attachment; filename=\"{filename}\""},
    )


@router.post("/backup/import-portable")
async def import_portable_backup(file: UploadFile,
                                 password: str = Form(""),
                                 db: Session = Depends(get_db),
                                 adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
                                 _=Depends(require_auth)):
    """导入 iOS 独立版导出的 .lma-backup 备份包(按 UUID 与原件哈希幂等合并)。"""
    from ..services import portable_backup

    data = await file.read()
    if len(data) > portable_backup.MAX_BACKUP_BYTES:
        raise HTTPException(status_code=400, detail=f"备份包超过 {portable_backup.MAX_BACKUP_BYTES // (1024 ** 3)} GiB 大小限制")
    try:
        result = portable_backup.import_portable(db, adapter, data, password=password)
    except portable_backup.PortableBackupError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from None
    audit(db, "portable_backup_import", detail=result)
    return result


class DemoBody(BaseModel):
    action: str = Field(pattern="^(load|clear)$")


@router.post("/demo")
def manage_demo(body: DemoBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    if body.action == "load":
        changed = demo.load_demo(db)
    else:
        changed = demo.clear_demo(db)
    audit(db, f"demo_{body.action}")
    return {"ok": True, "changed": changed, "demo_loaded": demo.has_demo(db)}


@router.post("/indicators/seed-defaults")
def seed_default_indicators(db: Session = Depends(get_db), _=Depends(require_auth)):
    added = demo.seed_default_indicators(db)
    audit(db, "indicators_seed_defaults", detail={"added": added})
    return {"ok": True, "added": added}
