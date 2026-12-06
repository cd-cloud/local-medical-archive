"""医疗分析业务:执行分析、持久化运行记录、候选确认。

铁律(PRD FR-14 / §10.3):
- 分析输出只是候选,存 analysis_runs.output_json;
- 确认后才写入正式记录(Observation/Condition 关联/用药/费用/待办/单据字段),
  正式记录带来源与 is_confirmed=True;
- 重新分析只产生新的 AnalysisRun,绝不覆盖已确认数据。
"""
from __future__ import annotations

import uuid
import json
from datetime import datetime, timezone

from sqlalchemy.orm import Session

from ..validation import validate_observation_values
from ..adapters.analysis.base import AnalysisResult, DocumentReference, MedicalAnalysisAdapter
from ..adapters.archive.base import DocumentArchiveAdapter
from ..models import (
    AnalysisRun,
    Condition,
    DocumentCondition,
    DocumentRef,
    Expense,
    Indicator,
    Medication,
    Observation,
)

# 单据类型白名单(FR-04 预置类型)
DOC_TYPES_VALID = {
    "outpatient_record", "emergency_record", "discharge_summary", "prescription",
    "lab_report", "imaging_report", "pathology_report", "invoice",
    "reimbursement", "guidance", "other",
}

ACTION_TYPES_VALID = {"followup", "exam", "document", "reimbursement", "other"}


def normalize_action_type(raw: str | None, default: str = "other") -> str:
    val = (raw or "").strip().lower()
    return val if val in ACTION_TYPES_VALID else default


def _serialize(result: AnalysisResult) -> dict:
    return {
        "status": result.status,
        "candidates": [
            {
                "kind": c.kind,
                "value": c.value,
                "provider": c.provider,
                "provider_version": c.provider_version,
                "confidence": c.confidence,
                "source": {"page": c.source.page, "snippet": c.source.snippet},
            }
            for c in result.candidates
        ],
        "warnings": result.warnings,
        "error_code": result.error_code,
    }


def candidate_fingerprint(cand: dict) -> str:
    """稳定内容指纹:用于重新分析后继承用户此前的已确认与已驳回状态。"""
    kind = cand.get("kind") or ""
    v = cand.get("value") or {}
    if kind == "document_type":
        return f"type:{v.get('document_type') or ''}"
    if kind == "date":
        return f"date:{v.get('date') or ''}"
    if kind == "hospital":
        return f"hospital:{v.get('hospital') or ''}"
    if kind == "observation":
        fields = [v.get(key) for key in ("name", "value_numeric", "value_text", "unit",
                                         "reference_low", "reference_high", "reference_text", "flag", "loinc")]
        return "obs:" + json.dumps(fields, ensure_ascii=False, separators=(",", ":"))
    if kind == "expense":
        return f"exp:{v.get('amount_yuan') or ''}|{v.get('self_pay_yuan') or ''}|{v.get('insurance_paid_yuan') or ''}"
    if kind == "condition_link":
        return f"cond:{v.get('name') or ''}"
    if kind == "action_item":
        return f"todo:{v.get('title') or ''}|{v.get('due_date') or ''}"
    if kind == "medication":
        return f"med:{v.get('name') or ''}|{v.get('dosage') or ''}|{v.get('frequency') or ''}|{v.get('duration_text') or ''}"
    return f"{kind}:{v}"


def _inherit_review_state(db: Session, doc_id: str, output: dict) -> dict:
    """从该单据上一次成功分析继承已确认/已驳回索引,避免重复分析把驳回项全部复活。"""
    prev = (
        db.query(AnalysisRun)
        .filter(AnalysisRun.document_id == doc_id, AnalysisRun.status == "success")
        .order_by(AnalysisRun.created_at.desc())
        .first()
    )
    if prev is None or not prev.output_json:
        return output
    prev_out = prev.output_json
    prev_cands = prev_out.get("candidates") or []
    prev_confirmed = prev_out.get("confirmed_indices") or []
    prev_rejected = prev_out.get("rejected_indices") or []
    if not prev_confirmed and not prev_rejected:
        return output
    confirmed_fps = {
        candidate_fingerprint(prev_cands[i]) for i in prev_confirmed if 0 <= i < len(prev_cands)
    }
    rejected_fps = {
        candidate_fingerprint(prev_cands[i]) for i in prev_rejected if 0 <= i < len(prev_cands)
    }
    used_c: set[str] = set()
    used_r: set[str] = set()
    new_confirmed: list[int] = []
    new_rejected: list[int] = []
    for idx, cand in enumerate(output.get("candidates") or []):
        fp = candidate_fingerprint(cand)
        if fp in confirmed_fps and fp not in used_c:
            new_confirmed.append(idx)
            used_c.add(fp)
        elif fp in rejected_fps and fp not in used_r:
            new_rejected.append(idx)
            used_r.add(fp)
    if new_confirmed:
        output["confirmed_indices"] = new_confirmed
    if new_rejected:
        output["rejected_indices"] = new_rejected
    return output


def run_analysis(
    db: Session,
    archive: DocumentArchiveAdapter,
    analyzer: MedicalAnalysisAdapter,
    doc: DocumentRef,
    profile: str = "default",
) -> AnalysisRun:
    """对单据执行一次分析,持久化 AnalysisRun。失败也记录,不阻塞归档。"""
    run = AnalysisRun(
        id=str(uuid.uuid4()),
        document_id=doc.id,
        provider=analyzer.provider_name,
        analysis_profile=profile,
        status="running",
        started_at=datetime.now(timezone.utc),
    )
    db.add(run)
    db.commit()

    ocr_text = None
    if doc.archive_document_id:
        try:
            ocr_text = archive.get_ocr_text(doc.archive_document_id)
        except Exception:
            ocr_text = None  # 归档不可用不阻塞: analyzer 会得到 no_input

    result = None
    try:
        result = analyzer.analyze_document(
            DocumentReference(document_id=doc.id, ocr_text=ocr_text, mime_type=doc.mime_type),
            analysis_profile=profile,
        )
    except Exception as exc:  # 分析器未预期异常不得让运行记录卡 running
        run.status = "failed"
        run.error_code = "internal_error"
        run.warnings_json = [f"分析器内部错误: {type(exc).__name__}"]
        run.completed_at = datetime.now(timezone.utc)
        doc.analysis_status = "failed"
        db.commit()
        return run
    serialized = _serialize(result)
    if result.status == "success":
        serialized = _inherit_review_state(db, doc.id, serialized)
    run.provider_version = result.provider_version
    run.status = result.status
    run.output_json = serialized
    run.warnings_json = result.warnings
    run.error_code = result.error_code
    run.completed_at = datetime.now(timezone.utc)
    doc.analysis_status = "done" if result.status == "success" else "failed"
    db.commit()
    return run


def confirm_candidate(
    db: Session,
    run: AnalysisRun,
    candidate_index: int,
    overrides: dict | None = None,
) -> dict:
    """确认一条候选(幂等),写入正式记录并记录 confirmed_indices。"""
    output = run.output_json or {}
    candidates = output.get("candidates", [])
    if candidate_index < 0 or candidate_index >= len(candidates):
        raise IndexError("候选序号越界")
    if candidate_index in (output.get("confirmed_indices") or []):
        raise ValueError("该候选已确认过,不能重复确认")
    if candidate_index in (output.get("rejected_indices") or []):
        raise ValueError("该候选已被驳回")

    result = _apply_candidate(db, run, candidate_index, overrides)

    output = dict(run.output_json or {})
    confirmed = set(output.get("confirmed_indices") or [])
    confirmed.add(candidate_index)
    output["confirmed_indices"] = sorted(confirmed)
    run.output_json = output
    db.commit()
    return result


def _apply_candidate(
    db: Session,
    run: AnalysisRun,
    candidate_index: int,
    overrides: dict | None = None,
) -> dict:
    """把候选写入正式记录(内部;幂等与状态检查由 confirm_candidate 负责)。"""
    output = run.output_json or {}
    candidates = output.get("candidates", [])
    cand = candidates[candidate_index]
    value = {**cand.get("value", {}), **(overrides or {})}
    doc = db.get(DocumentRef, run.document_id)
    now = datetime.now(timezone.utc)
    source = cand.get("source") or {}

    if cand["kind"] == "document_type":
        doc_type = value.get("document_type")
        if doc_type not in DOC_TYPES_VALID:
            raise ValueError(f"非法单据类型: {doc_type}")
        doc.document_type = doc_type
        db.commit()
        return {"updated": "document", "field": "document_type", "value": doc.document_type}

    if cand["kind"] == "date":
        doc.document_date = datetime.fromisoformat(value["date"])
        db.commit()
        return {"updated": "document", "field": "document_date", "value": value["date"]}

    if cand["kind"] == "hospital":
        doc.hospital = value.get("hospital")
        db.commit()
        return {"updated": "document", "field": "hospital", "value": doc.hospital}

    if cand["kind"] == "observation":
        validate_observation_values(value.get("value_numeric"), value.get("value_text"),
                                    value.get("reference_low"), value.get("reference_high"))
        name = (value.get("name") or "").strip()
        if not name:
            raise ValueError("指标名不能为空")
        if not doc.member_id:
            raise ValueError("该单据未指定家庭成员,请先在收件箱中设置后再确认")
        indicator = _match_indicator(db, name)
        if indicator is None:
            indicator = Indicator(canonical_name=name, aliases=[], common_units=[])
            db.add(indicator)
            db.flush()
        obs = Observation(
            member_id=doc.member_id,
            encounter_id=doc.encounter_id,
            indicator_id=indicator.id,
            document_id=doc.id,
            observed_at=doc.document_date or doc.created_at,
            value_numeric=value.get("value_numeric"),
            value_text=value.get("value_text"),
            unit=value.get("unit"),
            reference_low=value.get("reference_low"),
            reference_high=value.get("reference_high"),
            reference_text=value.get("reference_text"),
            hospital_or_lab=doc.hospital,
            source_page=source.get("page"),
            source_snippet=source.get("snippet"),
            source_type=cand.get("provider", "rule"),
            is_confirmed=True,
            confirmed_at=now,
        )
        if obs.value_numeric is None and not obs.value_text:
            raise ValueError("数值与文本结果至少需要一个")
        # 幂等去重:同一单据、同一指标、同一数值已确认过时直接复用,避免"重新分析→全部确认"翻倍
        existing_obs = db.query(Observation).filter(
            Observation.document_id == doc.id,
            Observation.indicator_id == indicator.id,
            Observation.value_numeric == obs.value_numeric,
            Observation.value_text == obs.value_text,
            Observation.unit == obs.unit,
            Observation.is_confirmed.is_(True),
        ).first()
        if existing_obs is not None:
            # Only a fresh, explicit confirmation can apply a changed clinical reference.
            existing_obs.reference_low = obs.reference_low
            existing_obs.reference_high = obs.reference_high
            existing_obs.reference_text = obs.reference_text
            existing_obs.source_snippet = obs.source_snippet
            existing_obs.confirmed_at = now
            db.commit()
            return {"created": "observation", "id": existing_obs.id, "duplicate": True}
        db.add(obs)
        db.commit()
        return {"created": "observation", "id": obs.id}

    if cand["kind"] == "condition_link":
        from ..models import EncounterCondition

        name = (value.get("name") or "").strip()
        if not name:
            raise ValueError("疾病名不能为空")
        condition = _match_condition(db, name)
        if condition is None:
            condition = Condition(name=name, aliases=[])
            db.add(condition)
            db.flush()
        existing_link = db.query(DocumentCondition).filter_by(
            document_id=doc.id, condition_id=condition.id
        ).first()
        if existing_link is not None:
            if doc.encounter_id:
                enc_link = db.query(EncounterCondition).filter_by(
                    encounter_id=doc.encounter_id, condition_id=condition.id
                ).first()
                if enc_link is None:
                    db.add(EncounterCondition(
                        encounter_id=doc.encounter_id,
                        condition_id=condition.id,
                        source_type=cand.get("provider", "rule"),
                        source_document_id=doc.id,
                        source_snippet=source.get("snippet"),
                        is_confirmed=True,
                        confirmed_at=now,
                    ))
                    db.commit()
            return {"created": "document_condition", "id": existing_link.id,
                    "condition_id": condition.id, "duplicate": True}
        link = DocumentCondition(
            document_id=doc.id,
            condition_id=condition.id,
            source_type=cand.get("provider", "rule"),
            source_document_id=doc.id,
            source_snippet=source.get("snippet"),
            is_confirmed=True,
            confirmed_at=now,
        )
        db.add(link)
        if doc.encounter_id:
            enc_exists = db.query(EncounterCondition).filter_by(
                encounter_id=doc.encounter_id, condition_id=condition.id
            ).first()
            if enc_exists is None:
                db.add(EncounterCondition(
                    encounter_id=doc.encounter_id,
                    condition_id=condition.id,
                    source_type=cand.get("provider", "rule"),
                    source_document_id=doc.id,
                    source_snippet=source.get("snippet"),
                    is_confirmed=True,
                    confirmed_at=now,
                ))
        db.commit()
        return {"created": "document_condition", "id": link.id, "condition_id": condition.id}

    if cand["kind"] == "expense":
        from decimal import Decimal, InvalidOperation

        def to_cents(v) -> int | None:
            if v is None or str(v).strip() == "":
                return None
            import re as _re

            raw = str(v).strip()
            if "," in raw:
                if not _re.match(r"^\d{1,3}(?:,\d{3})+(?:\.\d{1,4})?$", raw):
                    raise ValueError(f"金额格式不正确: {v}")
                raw = raw.replace(",", "")
            try:
                if not _re.fullmatch(r"\d+(?:\.\d{1,4})?", raw):
                    raise ValueError("invalid amount")
                cents = (Decimal(raw) * 100).quantize(Decimal("1"))
                if not cents.is_finite() or not 0 <= cents <= 100_000_000_000:
                    raise ValueError("amount out of range")
                return int(cents)
            except (InvalidOperation, ValueError, TypeError):
                raise ValueError(f"金额格式不正确: {v}") from None

        # 元→分用 Decimal,禁止二进制浮点;总费用/自付/医保合并为单条费用记录
        total_cents = to_cents(value.get("amount_yuan"))
        self_pay_cents = to_cents(value.get("self_pay_yuan"))
        insurance_cents = to_cents(value.get("insurance_paid_yuan"))
        existing_exp = db.query(Expense).filter(
            Expense.document_id == doc.id,
            Expense.total_amount_cents == total_cents,
            Expense.is_confirmed.is_(True),
        ).first()
        if existing_exp is not None:
            # 同一单据同额费用已存在:仅补全空缺字段,不重复计入汇总
            if existing_exp.self_pay_amount_cents is None and self_pay_cents is not None:
                existing_exp.self_pay_amount_cents = self_pay_cents
            if existing_exp.insurance_paid_amount_cents is None and insurance_cents is not None:
                existing_exp.insurance_paid_amount_cents = insurance_cents
            db.commit()
            return {"created": "expense", "id": existing_exp.id, "duplicate": True}
        expense = Expense(
            encounter_id=doc.encounter_id,
            document_id=doc.id,
            expense_date=doc.document_date,
            total_amount_cents=total_cents,
            self_pay_amount_cents=self_pay_cents,
            insurance_paid_amount_cents=insurance_cents,
            source_page=source.get("page"),
            source_snippet=source.get("snippet"),
            source_type=cand.get("provider", "rule"),
            is_confirmed=True,
        )
        db.add(expense)
        db.commit()
        return {"created": "expense", "id": expense.id}

    if cand["kind"] == "action_item":
        title = (value.get("title") or "").strip()
        if not title:
            raise ValueError("待办标题不能为空")
        if not doc.member_id:
            raise ValueError("该单据未指定家庭成员,请先设置后再确认待办")
        from ..models import ActionItem

        due_raw = value.get("due_date")
        due_dt = None
        if due_raw:
            try:
                due_dt = datetime.fromisoformat(str(due_raw)[:10])
            except ValueError:
                due_dt = None
        existing_todo = db.query(ActionItem).filter(
            ActionItem.member_id == doc.member_id,
            ActionItem.title == title,
            ActionItem.due_at == due_dt,
        ).first()
        if existing_todo is not None:
            return {"created": "action_item", "id": existing_todo.id, "duplicate": True}
        todo = ActionItem(
            member_id=doc.member_id,
            encounter_id=doc.encounter_id,
            source_document_id=doc.id,
            action_type=normalize_action_type(value.get("action_type"), default="followup"),
            title=title,
            due_at=due_dt,
            source_page=source.get("page"),
            source_snippet=source.get("snippet"),
            source_type=cand.get("provider", "rule"),
            is_confirmed=True,
        )
        db.add(todo)
        db.commit()
        return {"created": "action_item", "id": todo.id}

    if cand["kind"] == "medication":
        if not doc.member_id:
            raise ValueError("该单据未指定家庭成员,请先设置后再确认用药")
        name = (value.get("name") or "").strip()
        if not name or len(name) > 120:
            raise ValueError("药品名称不能为空且不能超过 120 字")
        for field in ("dosage", "frequency", "duration_text"):
            raw = value.get(field)
            if raw is not None and len(str(raw)) > 100:
                raise ValueError("用药剂量或用法字段过长")
        def _clean_part(raw) -> str | None:
            if raw is None:
                return None
            return str(raw).strip() or None

        dosage = _clean_part(value.get("dosage"))
        frequency = _clean_part(value.get("frequency"))
        duration = _clean_part(value.get("duration_text"))
        existing_med = db.query(Medication).filter(
            Medication.document_id == doc.id,
            Medication.drug_name == name,
            Medication.dosage == dosage,
            Medication.frequency == frequency,
            Medication.is_confirmed.is_(True),
        ).first()
        if existing_med is not None:
            return {"created": "medication", "id": existing_med.id, "duplicate": True}
        med = Medication(
            member_id=doc.member_id,
            encounter_id=doc.encounter_id,
            document_id=doc.id,
            drug_name=name,
            dosage=dosage,
            frequency=frequency,
            duration_text=duration,
            start_date=doc.document_date,
            is_active=True,
            source_snippet=source.get("snippet"),
            source_type=cand.get("provider", "rule"),
            is_confirmed=True,
        )
        db.add(med)
        db.commit()
        return {"created": "medication", "id": med.id}

    raise ValueError(f"不支持确认的候选类型: {cand['kind']}")


def _match_indicator(db: Session, name: str) -> Indicator | None:
    """按标准名或别名匹配指标(别名归一,不修改原始报告文本)。

    候选名可能带缩写(如"肌酐 Cr"),按整名与空格分词逐一匹配。
    """
    tokens = [t for t in name.replace("(", " ").replace(")", " ").split() if t]
    candidates = [name.strip(), *tokens]
    for ind in db.query(Indicator).filter(Indicator.is_active.is_(True)):
        names = [ind.canonical_name, *(ind.aliases or [])]
        for cand in candidates:
            for n in names:
                if cand == n or cand.lower() == n.lower():
                    return ind
    return None


def _match_condition(db: Session, name: str) -> Condition | None:
    for cond in db.query(Condition).filter(Condition.is_active.is_(True)):
        if cond.name == name or name in (cond.aliases or []):
            return cond
    return None
