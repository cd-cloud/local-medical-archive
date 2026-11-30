"""AI 路由:状态、生成提案、确认、驳回。

- 未启用时生成接口返回 503 与明确说明;
- 状态接口不暴露 API Key;
- 确认/驳回写审计。
"""
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from ..adapters.ai import AIUnavailableError
from ..adapters.archive.base import DocumentArchiveAdapter
from ..auth import audit, require_auth
from ..config import get_settings
from ..db import get_db
from ..deps import get_archive_adapter
from ..models import AIProposal, DocumentRef, Encounter
from ..services import ai as ai_svc
from ..services import runtime_config

router = APIRouter(prefix="/api/ai", tags=["ai"])


@router.get("/status")
def status(db: Session = Depends(get_db), _=Depends(require_auth)):
    cfg = runtime_config.get_effective_ai_config(db)
    settings = get_settings()
    try:
        provider = runtime_config.build_provider_from_config(cfg)
        enabled = provider.provider_name != "none"
        error = None
    except AIUnavailableError as exc:
        enabled = False
        error = str(exc)
    return {
        "enabled": enabled,
        "provider": provider.provider_name if enabled else "none",
        "model": (cfg["model"] or provider.model_name) if enabled else None,
        "remote_allowed": bool(cfg["allow_remote"]),
        "prompt_version": settings.ai_prompt_version,
        "error": error,
        "note": "AI 建议仅为候选,确认后才写入正式记录。" if enabled
                else "AI 未启用;可在「设置 → AI 接入」中直接配置并测试连接。",
    }


@router.get("/config")
def get_config(db: Session = Depends(get_db), _=Depends(require_auth)):
    return runtime_config.public_ai_config(runtime_config.get_effective_ai_config(db))


class AIConfigBody(BaseModel):
    enabled: bool = False
    provider: str = "none"
    base_url: str = ""
    api_key: str | None = None
    clear_api_key: bool = False
    model: str = ""
    allow_remote: bool = False


@router.put("/config")
def put_config(body: AIConfigBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    try:
        result = runtime_config.save_ai_config(
            db,
            enabled=body.enabled,
            provider=body.provider,
            base_url=body.base_url,
            api_key=body.api_key,
            clear_api_key=body.clear_api_key,
            model=body.model,
            allow_remote=body.allow_remote,
        )
    except (ValueError, AIUnavailableError) as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from None
    audit(db, "ai_config_update", detail={"enabled": body.enabled, "provider": body.provider})
    return result


@router.post("/test")
def test_connection(body: AIConfigBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    current = runtime_config.get_effective_ai_config(db)
    candidate = {
        **current,
        "enabled": body.enabled,
        "provider": body.provider,
        "base_url": body.base_url,
        "model": body.model,
        "allow_remote": body.allow_remote,
        "api_key": runtime_config.resolve_api_key(
            current, provider=body.provider, base_url=body.base_url,
            api_key=body.api_key, clear_api_key=body.clear_api_key,
        ),
    }
    try:
        return runtime_config.test_ai_connection(candidate)
    except AIUnavailableError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from None
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from None


class ProposalBody(BaseModel):
    task_type: str = Field(pattern="^(document_classification|encounter_summary|action_item_candidates|encounter_organize_draft)$")
    target_type: str = Field(pattern="^(document|encounter)$")
    target_id: str


# 任务类型与目标的合法组合
_ALLOWED_COMBOS = {
    ("document_classification", "document"),
    ("encounter_summary", "encounter"),
    ("action_item_candidates", "encounter"),
    ("encounter_organize_draft", "encounter"),
}


class BatchOrganizeBody(BaseModel):
    member_id: str | None = None
    limit: int = Field(default=10, ge=1, le=50)


@router.post("/batch-organize")
def batch_organize(body: BatchOrganizeBody, db: Session = Depends(get_db),
                   archive: DocumentArchiveAdapter = Depends(get_archive_adapter),
                   _=Depends(require_auth)):
    """批量梳理已归档但缺少诊断/摘要/已确认指标或费用的就诊,为每次就诊生成一份待确认 AI 整理草稿。"""
    from ..models import Expense, Observation

    try:
        provider = runtime_config.get_ai_provider_for_db(db)
    except AIUnavailableError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from None
    if provider.provider_name == "none":
        raise HTTPException(status_code=503, detail="AI 未启用,请先在「设置 → AI 接入」中配置")

    eq = db.query(Encounter).order_by(Encounter.encounter_date.desc().nullslast())
    if body.member_id:
        eq = eq.filter(Encounter.member_id == body.member_id)
    encounters = eq.limit(200).all()

    created: list[dict] = []
    errors: list[str] = []
    for enc in encounters:
        if len(created) >= body.limit:
            break
        has_obs = db.query(Observation).filter(
            Observation.encounter_id == enc.id, Observation.is_confirmed.is_(True)
        ).count() > 0
        has_exp = db.query(Expense).filter(
            Expense.encounter_id == enc.id, Expense.is_confirmed.is_(True)
        ).count() > 0
        incomplete = not enc.summary_text or not enc.diagnosis_text or (not has_obs and not has_exp)
        if not incomplete:
            continue
        existing = db.query(AIProposal).filter(
            AIProposal.task_type == "encounter_organize_draft",
            AIProposal.target_id == enc.id,
            AIProposal.status == "pending",
        ).first()
        if existing is not None:
            continue

        docs = db.query(DocumentRef).filter(DocumentRef.encounter_id == enc.id).all()
        parts: list[str] = []
        for d in docs:
            if not d.archive_document_id:
                continue
            try:
                txt = archive.get_ocr_text(d.archive_document_id)
            except Exception:
                txt = None
            if txt:
                parts.append(f"【{d.title or d.original_filename}】\n{txt}")
        combined = "\n\n".join(parts)
        if not combined.strip():
            continue
        try:
            p = ai_svc.create_proposal(
                db, provider,
                task_type="encounter_organize_draft",
                target_type="encounter",
                target_id=enc.id,
                context={"ocr_text": combined},
            )
            created.append(proposal_to_dict(p))
        except AIUnavailableError as exc:
            errors.append(f"{enc.hospital or enc.id}: {exc}")

    audit(db, "ai_batch_organize", detail={"created": len(created), "failed": len(errors)})
    return {"ok": True, "created_count": len(created), "proposals": created, "errors": errors}


@router.post("/proposals", status_code=201)
def create_proposal(body: ProposalBody, db: Session = Depends(get_db),
                    archive: DocumentArchiveAdapter = Depends(get_archive_adapter),
                    _=Depends(require_auth)):
    try:
        provider = runtime_config.get_ai_provider_for_db(db)
    except AIUnavailableError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from None
    if provider.provider_name == "none":
        raise HTTPException(status_code=503, detail="AI 未启用(AI_ENABLED=false)")
    if (body.task_type, body.target_type) not in _ALLOWED_COMBOS:
        raise HTTPException(status_code=400, detail="该任务类型不支持此目标")

    # 组装上下文(在后端取 OCR 文本,不经前端)
    source_document_id = None
    if body.target_type == "document":
        target = db.get(DocumentRef, body.target_id)
        if target is None:
            raise HTTPException(status_code=404, detail="单据不存在")
        ocr_text = None
        if target.archive_document_id:
            try:
                ocr_text = archive.get_ocr_text(target.archive_document_id)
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
                   task_type: str | None = None, status: str | None = None,
                   db: Session = Depends(get_db), _=Depends(require_auth)):
    return [proposal_to_dict(p) for p in ai_svc.list_proposals(
        db, target_type=target_type, target_id=target_id, task_type=task_type, status=status)]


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
