"""上传与归档状态同步。

规则(PRD FR-01 / §9.3):
- 上传即计算 SHA-256;本地已存在同哈希文档时返回重复提示,由用户决定;
- 归档后端异步消费:本地保存任务状态,后台轮询,重启后恢复;
- 重试依赖本地导入记录与哈希,不得制造重复档案;
- 归档后端不可用时抛出 ArchiveUnavailableError,由路由层降级处理。
"""
from __future__ import annotations

import hashlib
from datetime import datetime, timezone

from sqlalchemy.orm import Session

from ..adapters.archive.base import (
    ArchiveDocumentMeta,
    ArchiveUnavailableError,
    DocumentArchiveAdapter,
)
from ..models import DocumentRef
from ..validation import parse_date

CHUNK = 1024 * 1024


def sha256_of(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def find_by_sha256(db: Session, sha256: str) -> DocumentRef | None:
    return (
        db.query(DocumentRef)
        .filter(DocumentRef.sha256 == sha256)
        .order_by(DocumentRef.created_at.asc())
        .first()
    )


def ingest_file(
    db: Session,
    adapter: DocumentArchiveAdapter,
    *,
    data: bytes,
    filename: str,
    mime_type: str,
    member_id: str | None,
    document_date: str | None,
    hospital: str | None,
    document_type: str | None,
    encounter_id: str | None,
    allow_duplicate: bool = False,
) -> tuple[DocumentRef, bool]:
    """上传一份文件。返回 (document_ref, is_duplicate)。

    is_duplicate=True 且 allow_duplicate=False 时不创建新记录,
    由调用方提示用户决定(跳过/关联已有/保留副本)。
    """
    digest = sha256_of(data)
    existing = find_by_sha256(db, digest)
    if existing is not None and not allow_duplicate:
        return existing, True

    meta = ArchiveDocumentMeta(
        title=filename.rsplit(".", 1)[0],
        document_date=document_date,
        correspondent=hospital,
        document_type=document_type,
        tags=[t for t in [member_id and f"member:{member_id}"] if t],
    )
    import io

    receipt = adapter.upload_document(io.BytesIO(data), filename, mime_type, meta)

    ref = DocumentRef(
        archive_backend=receipt.archive_backend,
        archive_document_id=receipt.archive_document_id,
        archive_task_id=receipt.task_id,
        member_id=member_id,
        encounter_id=encounter_id,
        title=meta.title,
        document_type=document_type,
        document_date=parse_date(document_date, "单据日期"),
        hospital=hospital,
        original_filename=filename,
        mime_type=mime_type,
        sha256=digest,
        ingest_status="uploaded" if receipt.task_id else "consumed",
        ocr_status="pending",
        analysis_status="pending",
    )
    if receipt.archive_document_id and not receipt.task_id:
        ref.ingest_status = "consumed"
        ref.ocr_status = "done"
        ref.last_synced_at = datetime.now(timezone.utc)
    db.add(ref)
    db.commit()
    return ref, False


def sync_pending(db: Session, adapter: DocumentArchiveAdapter) -> int:
    """轮询所有未完成的导入任务,返回更新条数。启动时与后台定时调用。"""
    pending = (
        db.query(DocumentRef)
        .filter(DocumentRef.ingest_status.in_(["uploaded", "pending"]))
        .all()
    )
    updated = 0
    for ref in pending:
        if not ref.archive_task_id:
            continue
        # 后端不可用时 ArchiveUnavailableError 直接上抛,由调用方降级处理
        status = adapter.get_task_status(ref.archive_task_id)
        if status.state == "success" and status.archive_document_id:
            ref.archive_document_id = status.archive_document_id
            ref.ingest_status = "consumed"
            ref.ocr_status = "done"
            ref.last_synced_at = datetime.now(timezone.utc)
            updated += 1
        elif status.state == "failure":
            ref.ingest_status = "failed"
            updated += 1
    if updated:
        db.commit()
    return updated


def retry_ingest(
    db: Session, adapter: DocumentArchiveAdapter, ref: DocumentRef
) -> DocumentRef:
    """重试失败任务。已有归档文档 ID 时只重新同步状态,不重复上传。"""
    if ref.archive_document_id:
        doc = adapter.reconcile_document(ref.archive_document_id)
        ref.ingest_status = "consumed"
        ref.ocr_status = "done" if doc.ocr_done else "pending"
        ref.last_synced_at = datetime.now(timezone.utc)
        db.commit()
        return ref
    if ref.ingest_status != "failed":
        return ref
    # 无归档文档 ID 的失败:需要原件重新上传;原件在归档后端消费前不落地本地,
    # 因此提示用户重新上传文件(不静默伪造)。
    ref.ingest_status = "failed_needs_reupload"
    db.commit()
    return ref
