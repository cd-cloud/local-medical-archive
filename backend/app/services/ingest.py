"""上传与归档状态同步。

规则(PRD FR-01 / §9.3):
- 上传即计算 SHA-256;原件唯一:本地或归档后端已有同哈希原件时复用/提示已有记录,
  不制造第二份原件,也不会产生无法重试的死任务;
- 归档后端异步消费:本地保存任务状态,后台轮询,重启后恢复;
- 归档后端不可用时抛出 ArchiveUnavailableError,由路由层降级处理。
"""
from __future__ import annotations

import hashlib
import io
from datetime import datetime, timezone

from sqlalchemy.orm import Session

from ..adapters.archive.base import (
    ArchiveDocumentMeta,
    ArchiveUnavailableError,
    DocumentArchiveAdapter,
)
from ..models import DocumentRef
from ..validation import parse_date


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
) -> tuple[DocumentRef, bool]:
    """上传一份文件。返回 (document_ref, is_duplicate)。

    原件唯一约束:本地已存在同哈希单据时直接返回已有引用(is_duplicate=True),
    由前端引导查看或认领;归档后端侧判重则由 sync_pending 复用已有原件 ID。
    """
    digest = sha256_of(data)
    existing = find_by_sha256(db, digest)
    if existing is not None:
        return existing, True

    meta = ArchiveDocumentMeta(
        title=filename.rsplit(".", 1)[0],
        document_date=document_date,
        correspondent=hospital,
        document_type=document_type,
        tags=[t for t in [member_id and f"member:{member_id}"] if t],
    )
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


def resolve_archive_document_id(db: Session, ref: DocumentRef) -> str | None:
    """返回可读取原件的归档 ID；若该引用是归档判重副本，沿 duplicate_of_ref_id 找到规范原件（带环保护）。"""
    if ref.archive_document_id:
        return ref.archive_document_id
    seen = {ref.id}
    cur = ref
    for _ in range(8):
        nxt_id = (cur.backend_metadata_json or {}).get("duplicate_of_ref_id")
        if not nxt_id or nxt_id in seen:
            return None
        seen.add(nxt_id)
        nxt = db.get(DocumentRef, nxt_id)
        if nxt is None:
            return None
        if nxt.archive_document_id:
            return nxt.archive_document_id
        cur = nxt
    return None


def _resolve_duplicate(db: Session, adapter: DocumentArchiveAdapter, ref: DocumentRef,
                       duplicate_of: str | None) -> bool:
    """归档后端判重时,关联到已有唯一原件;返回是否已处理。"""
    archive_id = duplicate_of
    if not archive_id and ref.sha256 and hasattr(adapter, "find_by_checksum"):
        found = adapter.find_by_checksum(ref.sha256)  # type: ignore[attr-defined]
        if found:
            archive_id = found.archive_document_id
    if not archive_id:
        return False
    other = db.query(DocumentRef).filter(
        DocumentRef.archive_backend == ref.archive_backend,
        DocumentRef.archive_document_id == archive_id,
        DocumentRef.id != ref.id,
    ).first()
    if other is not None:
        ref.ingest_status = "duplicate"
        ref.backend_metadata_json = {
            **(ref.backend_metadata_json or {}),
            "duplicate_of_ref_id": other.id,
        }
    else:
        ref.archive_document_id = archive_id
        ref.ingest_status = "consumed"
        ref.ocr_status = "done"
        ref.last_synced_at = datetime.now(timezone.utc)
    return True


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
        status = adapter.get_task_status(ref.archive_task_id)
        if status.state == "success" and status.archive_document_id:
            other = db.query(DocumentRef).filter(
                DocumentRef.archive_backend == ref.archive_backend,
                DocumentRef.archive_document_id == status.archive_document_id,
                DocumentRef.id != ref.id,
            ).first()
            if other is not None:
                _resolve_duplicate(db, adapter, ref, status.archive_document_id)
            else:
                ref.archive_document_id = status.archive_document_id
                ref.ingest_status = "consumed"
                ref.ocr_status = "done"
                ref.last_synced_at = datetime.now(timezone.utc)
            updated += 1
        elif status.state == "failure":
            if _resolve_duplicate(db, adapter, ref, status.duplicate_of):
                updated += 1
            elif ref.ingest_status != "failed":
                ref.ingest_status = "failed"
                updated += 1
    if updated:
        db.commit()
    return updated


def retry_ingest(
    db: Session, adapter: DocumentArchiveAdapter, ref: DocumentRef
) -> DocumentRef:
    """重试失败任务。已有归档文档 ID 时只重新同步状态,不重复上传。"""
    if ref.ingest_status == "duplicate":
        return ref
    if ref.archive_document_id:
        doc = adapter.reconcile_document(ref.archive_document_id)
        ref.ingest_status = "consumed"
        ref.ocr_status = "done" if doc.ocr_done else "pending"
        ref.last_synced_at = datetime.now(timezone.utc)
        db.commit()
        return ref
    if ref.ingest_status != "failed":
        return ref
    # 再查一次归档后端是否其实已存在同哈希原件
    if _resolve_duplicate(db, adapter, ref, None):
        db.commit()
        return ref
    ref.ingest_status = "failed_needs_reupload"
    db.commit()
    return ref
