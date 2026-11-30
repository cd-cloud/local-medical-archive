"""医疗分析路由:执行分析、查看运行记录、确认候选。"""
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from sqlalchemy.orm import Session

from ..adapters.analysis.base import MedicalAnalysisAdapter
from ..adapters.analysis.medme import MedMeAdapter
from ..adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter
from ..adapters.archive.base import DocumentArchiveAdapter
from ..auth import audit, require_auth
from ..config import get_settings
from ..db import get_db
from ..deps import get_archive_adapter
from ..models import AnalysisRun, DocumentRef
from ..services import analysis as analysis_svc

router = APIRouter(prefix="/api", tags=["analysis"])


def get_analyzer() -> MedicalAnalysisAdapter:
    """MedMe 可用时返回 MedMe+规则组合解析器(互补提取指标/医院/费用),否则规则兜底。"""
    from ..adapters.analysis.combined import CombinedMedicalAnalysisAdapter
    from ..config import resolve_medme_bridge_path

    settings = get_settings()
    if settings.medical_analysis_provider == "medme" and settings.medme_analysis_enabled:
        adapter = MedMeAdapter(
            bridge_path=resolve_medme_bridge_path(settings) or None,
            version=settings.medme_analysis_version or "bundled",
        )
        if adapter.healthcheck():
            return CombinedMedicalAnalysisAdapter(adapter)
    return RuleBasedMedicalAnalysisAdapter()


def run_to_dict(run: AnalysisRun) -> dict:
    return {
        "id": run.id,
        "document_id": run.document_id,
        "provider": run.provider,
        "provider_version": run.provider_version,
        "status": run.status,
        "output": run.output_json,
        "warnings": run.warnings_json,
        "error_code": run.error_code,
        "created_at": run.created_at.isoformat() if run.created_at else None,
    }


@router.post("/documents/{doc_id}/analyze", status_code=201)
def analyze(doc_id: str, db: Session = Depends(get_db),
            archive: DocumentArchiveAdapter = Depends(get_archive_adapter),
            analyzer: MedicalAnalysisAdapter = Depends(get_analyzer),
            _=Depends(require_auth)):
    doc = db.get(DocumentRef, doc_id)
    if doc is None:
        raise HTTPException(status_code=404, detail="单据不存在")
    run = analysis_svc.run_analysis(db, archive, analyzer, doc)
    audit(db, "analysis_run", "analysis_run", run.id,
          {"provider": run.provider, "status": run.status})
    return run_to_dict(run)


@router.post("/documents/{doc_id}/analyze-ai", status_code=201)
def analyze_with_ai(doc_id: str, db: Session = Depends(get_db),
                    archive: DocumentArchiveAdapter = Depends(get_archive_adapter),
                    analyzer: MedicalAnalysisAdapter = Depends(get_analyzer),
                    _=Depends(require_auth)):
    """先跑本地规则/MedMe 解析,再调用已配置的 AI 对 OCR 文本做结构化提取并合并候选。
    结果仍只是 AnalysisRun 候选,需人工确认后才写入正式记录。
    """
    from ..adapters.ai import AIUnavailableError
    from ..services import ai as ai_svc
    from ..services import runtime_config

    doc = db.get(DocumentRef, doc_id)
    if doc is None:
        raise HTTPException(status_code=404, detail="单据不存在")
    try:
        provider = runtime_config.get_ai_provider_for_db(db)
    except AIUnavailableError as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from None
    if provider.provider_name == "none":
        raise HTTPException(status_code=503, detail="AI 未启用,请先在「设置 → AI 接入」中配置")

    run = analysis_svc.run_analysis(db, archive, analyzer, doc)
    ocr_text = None
    if doc.archive_document_id:
        try:
            ocr_text = archive.get_ocr_text(doc.archive_document_id)
        except Exception:
            ocr_text = None
    if not ocr_text:
        return run_to_dict(run)

    try:
        ai_cands = ai_svc.extract_document_candidates(provider, ocr_text)
    except AIUnavailableError as exc:
        raise HTTPException(status_code=502, detail=str(exc)) from None

    out = ai_svc.merge_ai_and_rule_candidates(run.output_json or {}, ai_cands)
    run.output_json = out
    run.provider = f"{run.provider}+ai"
    db.commit()
    audit(db, "analysis_run_ai", "document", doc.id,
          {"provider": run.provider, "ai_candidates": len(ai_cands)})
    return run_to_dict(run)


@router.get("/documents/{doc_id}/analysis")
def list_runs(doc_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    runs = (
        db.query(AnalysisRun)
        .filter(AnalysisRun.document_id == doc_id)
        .order_by(AnalysisRun.created_at.desc())
        .all()
    )
    return [run_to_dict(r) for r in runs]


class ConfirmBody(BaseModel):
    candidate_index: int
    overrides: dict | None = None


@router.post("/analysis-runs/{run_id}/reject")
def reject(run_id: str, body: ConfirmBody, db: Session = Depends(get_db),
           _=Depends(require_auth)):
    """驳回候选:记录在运行记录中,不写入任何正式记录。"""
    run = db.get(AnalysisRun, run_id)
    if run is None:
        raise HTTPException(status_code=404, detail="分析记录不存在")
    output = dict(run.output_json or {})
    candidates = output.get("candidates", [])
    if body.candidate_index < 0 or body.candidate_index >= len(candidates):
        raise HTTPException(status_code=400, detail="候选序号越界")
    if body.candidate_index in (output.get("confirmed_indices") or []):
        raise HTTPException(status_code=400, detail="该候选已确认,不能驳回")
    rejected = set(output.get("rejected_indices", []))
    rejected.add(body.candidate_index)
    output["rejected_indices"] = sorted(rejected)
    run.output_json = output
    db.commit()
    audit(db, "candidate_reject", "analysis_run", run_id,
          {"index": body.candidate_index})
    return {"ok": True, "rejected_indices": output["rejected_indices"]}


@router.post("/analysis-runs/{run_id}/confirm", status_code=201)
def confirm(run_id: str, body: ConfirmBody, db: Session = Depends(get_db),
            _=Depends(require_auth)):
    run = db.get(AnalysisRun, run_id)
    if run is None:
        raise HTTPException(status_code=404, detail="分析记录不存在")
    try:
        result = analysis_svc.confirm_candidate(db, run, body.candidate_index, body.overrides)
    except IndexError:
        raise HTTPException(status_code=400, detail="候选序号越界") from None
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from None
    audit(db, "candidate_confirm", "analysis_run", run_id,
          {"kind": result.get("created") or result.get("updated")})
    return result


class ConfirmAllBody(BaseModel):
    # JSON 对象的字符串键由 Pydantic 自动转为 int(候选序号)
    overrides_by_index: dict[int, dict] = {}


@router.post("/analysis-runs/{run_id}/confirm-all")
def confirm_all(run_id: str, body: ConfirmAllBody | None = None,
                db: Session = Depends(get_db), _=Depends(require_auth)):
    """一键确认全部未处理候选(支持携带前端修正值):单条失败不阻塞其他候选。"""
    run = db.get(AnalysisRun, run_id)
    if run is None:
        raise HTTPException(status_code=404, detail="分析记录不存在")
    overrides_map = body.overrides_by_index if body else {}
    candidates = (run.output_json or {}).get("candidates", [])
    confirmed_now = 0
    errors: list[dict] = []
    for idx, cand in enumerate(candidates):
        try:
            analysis_svc.confirm_candidate(db, run, idx, overrides_map.get(idx))
            confirmed_now += 1
        except (ValueError, ArithmeticError, TypeError) as exc:
            db.rollback()
            if "已确认过" in str(exc) or "已被驳回" in str(exc):
                continue
            errors.append({"index": idx, "kind": cand.get("kind"), "reason": str(exc)})
    confirmed_indices = (run.output_json or {}).get("confirmed_indices") or []
    audit(db, "candidate_confirm_all", "analysis_run", run_id,
          {"confirmed": confirmed_now, "failed": len(errors)})
    return {
        "ok": len(errors) == 0,
        "confirmed_count": confirmed_now,
        "confirmed_indices": confirmed_indices,
        "errors": errors,
    }
