"""AI 路由:状态、生成提案、确认、驳回。

- 未启用时生成接口返回 503 与明确说明;
- 状态接口不暴露 API Key;
- 确认/驳回写审计。
"""
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..adapters.ai import AIUnavailableError, get_ai_provider
from ..auth import audit, require_auth
from ..config import get_settings
from ..db import get_db
from ..models import AIProposal, DocumentRef, Encounter
from ..services import ai as ai_svc

router = APIRouter(prefix="/api/ai", tags=["ai"])


@router.get("/status")
def status(db: Session = Depends(get_db), _=Depends(require_auth)):
    settings = get_settings()
    enabled = False
    error = None
    provider = get_ai_provider(settings)
    try:
        # 构造即完成护栏校验;不实际调用
        enabled = provider.provider_name != "none"
    except AIUnavailableError as exc:
        error = str(exc)
    return {
        "enabled": enabled,
        "provider": settings.ai_provider if enabled else "none",
        "model": settings.ai_model or None,
        "remote_allowed": settings.ai_allow_remote,
        "prompt_version": settings.ai_prompt_version,
        "error": error,
        "note": "AI 建议仅为候选,确认后才写入正式记录。" if enabled
                else "AI 未启用;启用方式见 README「AI 接入」。",
    }


class ProposalBody(BaseModel):
    task_type: str = Field(pattern="^(document_classification|encounter_summary|action_item_candidates)$")
    target_type: str = Field(pattern="^(document|encounter)$")
    target_id: str


@router.post("/proposals", status_code=201)
def create_proposal(body: ProposalBody, db: Session = Depends(get_db),
                    _=Depends(require_auth)):
    settings = get_settings()
    provider = get_ai_provider(settings)
    if provider.provider_name == "none":
        raise HTTPException(status_code=503, detail="AI 未启用(AI_ENABLED=false)")

    # 组装上下文(在后端取 OCR 文本,不经前端)
    source_document_id = None
    if body.target_type == "document":
        target = db.get(DocumentRef, body.target_id)
        if target is None:
            raise HTTPException(status_code=404, detail="单据不存在")
        ocr_text = None
        if target.archive_document_id:
            from ..deps import get_archive_adapter

            try:
                ocr_text = get_archive_adapter().get_ocr_text(target.archive_document_id)
            except Exception:
                ocr_text = None
        context = {"ocr_text": ocr_text or target.title or ""}
        source_document_id = target.id
    else:
        target = db.get(Encounter, body.target_id)
        if target is None:
            raise HTTPException(status_code=404, detail="就诊不存在")
        docs = db.query(DocumentRef).filter(DocumentRef.encounter_id == target.id).all()
        # 上下文包含各单据的 OCR 文本(截断),否则模型只能看到标题
        from ..deps import get_archive_adapter

        archive = get_archive_adapter()
        parts = []
        budget = 6000
        for d in docs:
            text = None
            if d.archive_document_id:
                try:
                    text = archive.get_ocr_text(d.archive_document_id)
                except Exception:
                    text = None
            header = f"【{d.title or d.original_filename}】{d.document_type or ''} {d.hospital or ''}"
            chunk = f"{header}\n{(text or '')[:2000]}"
            parts.append(chunk[: max(budget, 0)])
            budget -= len(chunk)
            if budget <= 0:
                break
        context = {
            "ocr_text": "\n\n".join(parts)
            + f"\n\n诊断:{target.diagnosis_text or ''}"
        }

    try:
        proposal = ai_svc.create_proposal(
            db, provider,
            task_type=body.task_type,
            target_type=body.target_type,
            target_id=body.target_id,
            context=context,
            source_document_id=source_document_id,
        )
    except AIUnavailableError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from None
    audit(db, "ai_proposal_create", "ai_proposal", proposal.id,
          {"task_type": body.task_type, "provider": proposal.provider})
    return proposal_to_dict(proposal)


def proposal_to_dict(p: AIProposal) -> dict:
    return {
        "id": p.id,
        "task_type": p.task_type,
        "target_type": p.target_type,
        "target_id": p.target_id,
        "payload": p.payload_json,
        "provider": p.provider,
        "model": p.model,
        "prompt_version": p.prompt_version,
        "status": p.status,
        "source_document_id": p.source_document_id,
        "created_at": p.created_at.isoformat() if p.created_at else None,
        "reviewed_at": p.reviewed_at.isoformat() if p.reviewed_at else None,
    }


@router.get("/proposals")
def list_proposals(target_type: str | None = None, target_id: str | None = None,
                   status: str | None = None, db: Session = Depends(get_db),
                   _=Depends(require_auth)):
    return [proposal_to_dict(p) for p in ai_svc.list_proposals(
        db, target_type=target_type, target_id=target_id, status=status)]


class ReviewBody(BaseModel):
    overrides: dict | None = None


@router.post("/proposals/{proposal_id}/accept")
def accept(proposal_id: str, body: ReviewBody, db: Session = Depends(get_db),
           _=Depends(require_auth)):
    p = db.get(AIProposal, proposal_id)
    if p is None:
        raise HTTPException(status_code=404, detail="提案不存在")
    try:
        result = ai_svc.accept_proposal(db, p, body.overrides)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from None
    audit(db, "ai_proposal_accept", "ai_proposal", p.id,
          {"task_type": p.task_type, "provider": p.provider, "model": p.model})
    return {"ok": True, "result": result}


@router.post("/proposals/{proposal_id}/reject")
def reject(proposal_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    p = db.get(AIProposal, proposal_id)
    if p is None:
        raise HTTPException(status_code=404, detail="提案不存在")
    try:
        ai_svc.reject_proposal(db, p)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from None
    audit(db, "ai_proposal_reject", "ai_proposal", p.id)
    return {"ok": True}
