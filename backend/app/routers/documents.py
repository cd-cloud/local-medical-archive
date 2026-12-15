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
        "duplicate_of_ref_id": (d.backend_metadata_json or {}).get("duplicate_of_ref_id"),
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
    查询参数:member_id / document_date / hospital / document_type / encounter_id。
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
                "existing_encounter_id": ref.encounter_id,
                "existing_member_id": ref.member_id,
                "message": "相同内容的原件已归档(单一原件库),可直接查看或归入当前成员",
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


@router.post("/{doc_id}/reprocess-ocr")
def reprocess_ocr(doc_id: str, db: Session = Depends(get_db),
                  adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
                  _=Depends(require_auth)):
    """让归档后端按当前 OCR 配置重新识别原文(不删除原件,不影响已确认结构化记录)。"""
    ref = db.get(DocumentRef, doc_id)
    if ref is None or not ref.archive_document_id:
        raise HTTPException(status_code=404, detail="单据尚未归档")
    if not hasattr(adapter, "reprocess_document"):
        raise HTTPException(status_code=400, detail="当前归档后端不支持重新识别")
    try:
        adapter.reprocess_document(ref.archive_document_id)  # type: ignore[attr-defined]
    except ArchiveUnavailableError:
        raise HTTPException(status_code=503, detail="归档后端暂不可用") from None
    ref.ocr_status = "reprocessing"
    db.commit()
    audit(db, "document_reprocess_ocr", "document_ref", ref.id)
    return {"ok": True, "message": "已提交重新识别,约 15-30 秒后点击「重新分析」即可看到新结果"}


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
    encounter_id: str | None = None
    document_type: str | None = None
    member_id: str | None = None
    title: str | None = None
    document_date: str | None = None
    hospital: str | None = None


@router.get("/{doc_id}")
def get_document(doc_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    ref = db.get(DocumentRef, doc_id)
    if ref is None:
        raise HTTPException(status_code=404, detail="单据不存在")
    return to_dict(ref)


@router.get("/{doc_id}/ocr")
def get_document_ocr(doc_id: str, db: Session = Depends(get_db),
                     adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
                     _=Depends(require_auth)):
    ref = db.get(DocumentRef, doc_id)
    if ref is None:
        raise HTTPException(status_code=404, detail="单据不存在")
    if not ref.archive_document_id:
        return {"document_id": doc_id, "ocr_text": None, "available": False,
                "message": "原件尚未完成归档,OCR 文本暂不可用"}
    try:
        text = adapter.get_ocr_text(ref.archive_document_id)
    except KeyError:
        raise HTTPException(status_code=404, detail="归档后端中找不到该原件") from None
    except ArchiveUnavailableError:
        raise HTTPException(status_code=503, detail="归档后端暂不可用") from None
    return {"document_id": doc_id, "ocr_text": text, "available": True}


@router.patch("/{doc_id}")
def update_document(doc_id: str, body: AssignBody, db: Session = Depends(get_db),
                    _=Depends(require_auth)):
    from ..models import Encounter, FamilyMember, Observation
    from ..services.analysis import DOC_TYPES_VALID
    from ..validation import parse_date

    ref = db.get(DocumentRef, doc_id)
    if ref is None:
        raise HTTPException(status_code=404, detail="单据不存在")
    updates = body.model_dump(exclude_unset=True)

    encounter_changed = False
    if "encounter_id" in updates and updates["encounter_id"] is not None:
        enc = db.get(Encounter, updates["encounter_id"])
        if enc is None:
            raise HTTPException(status_code=400, detail="就诊不存在")
        if ref.member_id is not None and ref.member_id != enc.member_id:
            raise HTTPException(status_code=400, detail="单据与就诊属于不同家庭成员")
        if ref.member_id is None:
            ref.member_id = enc.member_id
        encounter_changed = ref.encounter_id != enc.id
        ref.encounter_id = enc.id
    elif "encounter_id" in updates:
        encounter_changed = ref.encounter_id is not None
        ref.encounter_id = None
    if encounter_changed:
        from ..models import ActionItem, Expense, Medication

        db.query(Observation).filter(Observation.document_id == ref.id).update(
            {"encounter_id": ref.encounter_id})
        db.query(Expense).filter(Expense.document_id == ref.id).update(
            {"encounter_id": ref.encounter_id})
        db.query(ActionItem).filter(ActionItem.source_document_id == ref.id).update(
            {"encounter_id": ref.encounter_id})
        db.query(Medication).filter(Medication.document_id == ref.id).update(
            {"encounter_id": ref.encounter_id})

    if "member_id" in updates and updates["member_id"] is not None:
        if db.get(FamilyMember, updates["member_id"]) is None:
            raise HTTPException(status_code=400, detail="家庭成员不存在")
        if ref.encounter_id:
            enc = db.get(Encounter, ref.encounter_id)
            if enc and enc.member_id != updates["member_id"]:
                raise HTTPException(status_code=400, detail="单据与所属就诊的成员不一致")
        old_member = ref.member_id
        ref.member_id = updates["member_id"]
        if old_member != ref.member_id and ref.encounter_id is None:
            from ..models import Medication

            db.query(Observation).filter(
                Observation.document_id == ref.id, Observation.encounter_id.is_(None)
            ).update({"member_id": ref.member_id})
            db.query(Medication).filter(
                Medication.document_id == ref.id, Medication.encounter_id.is_(None)
            ).update({"member_id": ref.member_id})

    if "document_type" in updates and updates["document_type"] is not None:
        if updates["document_type"] not in DOC_TYPES_VALID:
            raise HTTPException(status_code=400, detail="非法单据类型")
        ref.document_type = updates["document_type"]
    elif "document_type" in updates:
        ref.document_type = None

    if "title" in updates:
        ref.title = (updates["title"] or "").strip() or None
    if "hospital" in updates:
        ref.hospital = (updates["hospital"] or "").strip() or None
    if "document_date" in updates:
        ref.document_date = parse_date(updates["document_date"], "单据日期")

    db.commit()
    return to_dict(ref)


@router.delete("/{doc_id}")
def delete_document(doc_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    """移除本地单据引用与派生关联;不删除归档后端中的原件。"""
    from ..models import (
        AIProposal,
        ActionItem,
        AnalysisRun,
        DocumentCondition,
        EncounterCondition,
        Expense,
        Medication,
        Observation,
    )

    ref = db.get(DocumentRef, doc_id)
    if ref is None:
        raise HTTPException(status_code=404, detail="单据不存在")
    db.query(DocumentCondition).filter(DocumentCondition.document_id == doc_id).delete()
    db.query(AnalysisRun).filter(AnalysisRun.document_id == doc_id).delete()
    db.query(EncounterCondition).filter(
        EncounterCondition.source_document_id == doc_id
    ).update({"source_document_id": None})
    db.query(DocumentCondition).filter(
        DocumentCondition.source_document_id == doc_id
    ).update({"source_document_id": None})
    db.query(Observation).filter(Observation.document_id == doc_id).update({"document_id": None})
    db.query(ActionItem).filter(ActionItem.source_document_id == doc_id).update(
        {"source_document_id": None})
    db.query(Expense).filter(Expense.document_id == doc_id).update({"document_id": None})
    db.query(Medication).filter(Medication.document_id == doc_id).update({"document_id": None})
    db.query(AIProposal).filter(AIProposal.source_document_id == doc_id).update(
        {"source_document_id": None})
    db.delete(ref)
    db.commit()
    audit(db, "document_delete", "document_ref", doc_id,
          {"archive_document_id": ref.archive_document_id})
    return {"ok": True, "note": "已移除本地单据记录;归档库中的原件未删除"}


@router.get("/{doc_id}/preview")
def preview(doc_id: str, db: Session = Depends(get_db),
            adapter: DocumentArchiveAdapter = Depends(get_archive_adapter),
            _=Depends(require_auth)):
    """受保护原件预览:必须登录;不创建公开链接;失败时前端回退到下载。"""
    ref = db.get(DocumentRef, doc_id)
    archive_id = ingest.resolve_archive_document_id(db, ref) if ref is not None else None
    if ref is None or not archive_id:
        raise HTTPException(status_code=404, detail="原件尚未就绪")
    try:
        stream, mime = adapter.stream_original_or_archive(archive_id)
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
    archive_id = ingest.resolve_archive_document_id(db, ref) if ref is not None else None
    if ref is None or not archive_id:
        raise HTTPException(status_code=404, detail="原件尚未就绪")
    try:
        stream, mime = adapter.stream_original_or_archive(archive_id)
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
