"""单据路由:批量上传、收件箱、状态、重试、受保护预览、下载。"""
from fastapi import APIRouter, Depends, HTTPException, Query, Request, UploadFile
from fastapi.responses import StreamingResponse
from pydantic import BaseModel
from sqlalchemy.orm import Session
from starlette.datastructures import UploadFile as StarletteUploadFile

from ..adapters.archive.base import (
    ArchiveUnavailableError,
    DocumentArchiveAdapter,
    DuplicateDocumentError,
)
from ..auth import audit, require_auth
from ..config import get_settings
from ..db import get_db
from ..deps import get_archive_adapter
from ..models import DocumentRef
from ..services import ingest

router = APIRouter(prefix="/api/documents", tags=["documents"])

ALLOWED_MIME = {"application/pdf", "image/jpeg", "image/png"}


def to_dict(d: DocumentRef) -> dict:
    return {
        "id": d.id,
        "archive_backend": d.archive_backend,
        "archive_document_id": d.archive_document_id,
        "member_id": d.member_id,
        "encounter_id": d.encounter_id,
        "title": d.title,
        "document_type": d.document_type,
        "document_date": d.document_date.date().isoformat() if d.document_date else None,
        "hospital": d.hospital,
        "original_filename": d.original_filename,
        "mime_type": d.mime_type,
        "sha256": d.sha256,
        "ingest_status": d.ingest_status,
        "ocr_status": d.ocr_status,
        "analysis_status": d.analysis_status,
        "created_at": d.created_at.isoformat() if d.created_at else None,
    }


@router.post("/upload", status_code=201)
async def upload(
    request: Request,
    db: Session = Depends(get_db),
    adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
    _=Depends(require_auth),
):
    """批量上传(multipart,字段 files[])。
    查询参数:member_id / document_date / hospital / document_type / encounter_id /
    allow_duplicate(用户确认保留副本时为 true)。
    """
    settings = get_settings()
    form = await request.form()
    files = [v for k, v in form.multi_items() if k == "files"]
    if not files:
        raise HTTPException(status_code=400, detail="没有文件")
    qp = request.query_params
    results = []
    for f in files:
        if not isinstance(f, (UploadFile, StarletteUploadFile)):
            continue
        # 前置检查 Content-Length,避免大文件先读进内存
        declared = int(request.headers.get("content-length") or 0)
        limit = settings.max_upload_mb * 1024 * 1024
        if declared > limit * (len(files) or 1):
            results.append({"filename": f.filename, "error": f"超过大小限制 {settings.max_upload_mb}MB"})
            continue
        data = await f.read()
        if len(data) > limit:
            results.append({"filename": f.filename, "error": f"超过大小限制 {settings.max_upload_mb}MB"})
            continue
        if f.content_type not in ALLOWED_MIME:
            results.append({"filename": f.filename, "error": f"不支持的类型 {f.content_type}"})
            continue
        try:
            ref, is_dup = ingest.ingest_file(
                db,
                adapter,
                data=data,
                filename=f.filename or "unnamed",
                mime_type=f.content_type,
                member_id=qp.get("member_id") or None,
                document_date=qp.get("document_date") or None,
                hospital=qp.get("hospital") or None,
                document_type=qp.get("document_type") or None,
                encounter_id=qp.get("encounter_id") or None,
                allow_duplicate=qp.get("allow_duplicate") == "true",
            )
        except DuplicateDocumentError:
            results.append({"filename": f.filename, "duplicate": True,
                            "message": "归档后端判定重复;可选择跳过或保留副本"})
            continue
        except ArchiveUnavailableError:
            results.append({"filename": f.filename, "error": "归档后端暂不可用,请稍后重试"})
            continue
        if is_dup:
            results.append({
                "filename": f.filename,
                "duplicate": True,
                "existing_id": ref.id,
                "message": "相同内容的文件已存在,可选择跳过、关联或保留副本",
            })
        else:
            audit(db, "document_upload", "document_ref", ref.id,
                  {"filename": f.filename, "sha256": ref.sha256[:12]})
            results.append({"filename": f.filename, "document": to_dict(ref)})
    return {"results": results}


@router.get("")
def list_documents(
    inbox: bool = Query(False),
    encounter_id: str | None = Query(None),
    member_id: str | None = Query(None),
    db: Session = Depends(get_db),
    _=Depends(require_auth),
):
    q = db.query(DocumentRef)
    if inbox:
        q = q.filter(DocumentRef.encounter_id.is_(None))
        if member_id:
            # 收件箱按当前成员过滤;未指定成员的单据对所有成员可见(待认领)
            q = q.filter(
                (DocumentRef.member_id == member_id) | (DocumentRef.member_id.is_(None))
            )
    elif member_id:
        q = q.filter(DocumentRef.member_id == member_id)
    if encounter_id:
        q = q.filter(DocumentRef.encounter_id == encounter_id)
    return [to_dict(d) for d in q.order_by(DocumentRef.created_at.desc())]


@router.post("/sync")
def sync_now(db: Session = Depends(get_db),
             adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
             _=Depends(require_auth)):
    try:
        updated = ingest.sync_pending(db, adapter)
    except ArchiveUnavailableError:
        raise HTTPException(status_code=503, detail="归档后端暂不可用") from None
    return {"updated": updated}


@router.post("/{doc_id}/retry")
def retry(doc_id: str, db: Session = Depends(get_db),
          adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
          _=Depends(require_auth)):
    ref = db.get(DocumentRef, doc_id)
    if ref is None:
        raise HTTPException(status_code=404, detail="单据不存在")
    try:
        ref = ingest.retry_ingest(db, adapter, ref)
    except ArchiveUnavailableError:
        raise HTTPException(status_code=503, detail="归档后端暂不可用") from None
    audit(db, "document_retry", "document_ref", ref.id)
    return to_dict(ref)


class AssignBody(BaseModel):
    encounter_id: str | None
    document_type: str | None = None


@router.patch("/{doc_id}")
def update_document(doc_id: str, body: AssignBody, db: Session = Depends(get_db),
                    _=Depends(require_auth)):
    from ..models import Encounter

    ref = db.get(DocumentRef, doc_id)
    if ref is None:
        raise HTTPException(status_code=404, detail="单据不存在")
    if body.encounter_id is not None:
        enc = db.get(Encounter, body.encounter_id)
        if enc is None:
            raise HTTPException(status_code=400, detail="就诊不存在")
        # 待认领单据(无成员)移入就诊时回填成员归属
        if ref.member_id is None:
            ref.member_id = enc.member_id
    ref.encounter_id = body.encounter_id
    if body.document_type is not None:
        ref.document_type = body.document_type
    db.commit()
    return to_dict(ref)


@router.get("/{doc_id}/preview")
def preview(doc_id: str, db: Session = Depends(get_db),
            adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
            _=Depends(require_auth)):
    """受保护原件预览:必须登录;不创建公开链接;失败时前端回退到下载。"""
    ref = db.get(DocumentRef, doc_id)
    if ref is None or not ref.archive_document_id:
        raise HTTPException(status_code=404, detail="原件尚未就绪")
    try:
        stream, mime = adapter.stream_original_or_archive(ref.archive_document_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="归档后端中找不到该原件") from None
    except ArchiveUnavailableError:
        raise HTTPException(status_code=503, detail="归档后端暂不可用,预览暂不可用") from None
    audit(db, "document_preview", "document_ref", ref.id)
    return StreamingResponse(stream, media_type=mime or ref.mime_type or "application/octet-stream",
                             headers={"X-Content-Type-Options": "nosniff"})


@router.get("/{doc_id}/download")
def download(doc_id: str, db: Session = Depends(get_db),
             adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
             _=Depends(require_auth)):
    ref = db.get(DocumentRef, doc_id)
    if ref is None or not ref.archive_document_id:
        raise HTTPException(status_code=404, detail="原件尚未就绪")
    try:
        stream, mime = adapter.stream_original_or_archive(ref.archive_document_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="归档后端中找不到该原件") from None
    except ArchiveUnavailableError:
        raise HTTPException(status_code=503, detail="归档后端暂不可用") from None
    import urllib.parse

    filename = ref.original_filename or "document"
    # RFC 5987:非 ASCII 文件名必须 percent-encode,并附 ASCII 兜底
    quoted = urllib.parse.quote(filename)
    return StreamingResponse(
        stream,
        media_type=mime,
        headers={
            "Content-Disposition": f"attachment; filename=\"document\"; filename*=UTF-8''{quoted}",
            "X-Content-Type-Options": "nosniff",
        },
    )
