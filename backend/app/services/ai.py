"""AI 提案服务:生成 → ai_proposals(待审)→ 人工确认 → 正式记录。

任务类型:
- document_structured_extraction:单据类型/日期/医院/指标/用药/费用/待办结构化提取;
- document_classification:单据类型建议;
- encounter_summary:就诊摘要草稿;
- action_item_candidates:医嘱待办候选;
- encounter_organize_draft:已归档就诊批量整理草稿。

铁律:AI 不直接写正式记录;确认时记录 provider/model/prompt_version/确认时间。
"""
from __future__ import annotations

import uuid
from datetime import datetime, timedelta, timezone

from sqlalchemy.orm import Session

from ..adapters.ai import AIProvider, AIUnavailableError
from ..models import (
    ActionItem,
    AIProposal,
    Condition,
    DocumentRef,
    Encounter,
    EncounterCondition,
    Expense,
    Indicator,
    Medication,
    Observation,
)

PROMPT_VERSION = "v1"

_SYSTEM = (
    "你是医疗档案整理助手。只输出 JSON,不输出医疗建议、诊断或结论;"
    "所有内容仅为整理候选,由人工确认后生效。"
)

_DOC_TYPES = (
    "outpatient_record/emergency_record/discharge_summary/prescription/"
    "lab_report/imaging_report/pathology_report/invoice/reimbursement/guidance/other"
)


def _as_float(v) -> float | None:
    if v is None or isinstance(v, bool):
        return None
    try:
        return float(str(v).strip())
    except (ValueError, TypeError):
        return None


def _clean_amount(v) -> str | None:
    from decimal import Decimal, InvalidOperation

    if v is None:
        return None
    s = str(v).strip().replace(",", "").replace("¥", "").replace("￥", "").replace("元", "")
    if not s:
        return None
    try:
        d = Decimal(s)
        if d < 0:
            return None
        return str(d)
    except InvalidOperation:
        return None


def _valid_iso_date(v) -> str | None:
    if not v:
        return None
    try:
        return datetime.fromisoformat(str(v)[:10]).date().isoformat()
    except ValueError:
        return None


def _clean_medication_item(item: object) -> tuple[str, str | None, str | None, str | None] | None:
    if not isinstance(item, dict):
        return None
    name = item.get("name")
    if not isinstance(name, str):
        return None
    name = name.strip()
    if not name or len(name) > 120:
        return None

    def _part(raw: object) -> str | None:
        if not isinstance(raw, str):
            return None
        cleaned = raw.strip()[:100]
        return cleaned or None

    dosage = _part(item.get("dosage"))
    if dosage and dosage.startswith("每次"):
        dosage = dosage[2:].strip() or None
    return name, dosage, _part(item.get("frequency")), _part(item.get("duration_text"))


def _append_desktop_action_items_schema(prompt: str, replace_expense_note: bool = False) -> str:
    """共享提示词聚焦核心单据字段；桌面端保留复查待办提取，作为端侧显式扩展追加，避免 iOS 浪费输出 token。"""
    if replace_expense_note:
        prompt = prompt.replace("没有费用的单据 expense 填 null,没有用药填 []。", "没有费用的单据 expense 填 null,没有待办或用药填 []。")
    schema = '  "action_items": [{"title": "3个月后复查糖化血红蛋白", "action_type": "followup|exam|document|reimbursement|other", "due_date": "YYYY-MM-DD 或 null"}]'
    idx = prompt.rfind("}")
    if idx != -1 and '"medications"' in prompt:
        prompt = prompt[:idx].rstrip()
        if not prompt.endswith(","):
            prompt += ","
        prompt += "\n" + schema + "\n}" + prompt[idx + 1:]
    return prompt


def extract_document_candidates(provider: AIProvider, ocr_text: str) -> list[dict]:
    """调用 LLM 将单据 OCR 文本提取为与规则解析器一致的候选结构(仅候选,须人工确认)。"""
    from ..adapters.analysis.rules import match_indicator_seed
    from ..services.analysis import DOC_TYPES_VALID
    from ..shared_rules import load_ai_prompt_pack

    pack = load_ai_prompt_pack()
    prompt = pack["document_prompt_template"].replace("{{OCR_TEXT}}", ocr_text[:8000])
    prompt = _append_desktop_action_items_schema(prompt, replace_expense_note=True)
    draft = provider.propose(
        "document_structured_extraction",
        {"prompt": prompt, "system": pack["system"]},
        {},
    )
    p = draft.payload
    prov = f"ai:{draft.model}"
    out: list[dict] = []

    def add(kind: str, value: dict) -> None:
        out.append({
            "kind": kind,
            "value": value,
            "provider": prov,
            "provider_version": pack.get("version", "v2"),
            "confidence": 0.8,
            "source": {"page": None, "snippet": None},
        })

    dt = p.get("document_type")
    if dt in DOC_TYPES_VALID:
        add("document_type", {"document_type": dt})
    iso = _valid_iso_date(p.get("document_date"))
    if iso:
        add("date", {"date": iso})
    hosp = (p.get("hospital") or "").strip() if isinstance(p.get("hospital"), str) else ""
    if hosp:
        add("hospital", {"hospital": hosp})
    for diag in p.get("diagnoses") or []:
        if isinstance(diag, str) and diag.strip():
            add("condition_link", {"name": diag.strip()})
    for o in p.get("observations") or []:
        if not isinstance(o, dict):
            continue
        name = (o.get("name") or "").strip()
        vnum = _as_float(o.get("value_numeric"))
        vtext = (str(o["value_text"]).strip() if o.get("value_text") is not None else None) or None
        if not name or (vnum is None and not vtext):
            continue
        seed = match_indicator_seed(None, name)
        unit = (o.get("unit") or "").strip() or None
        if not unit and seed and len(seed.get("units") or []) == 1:
            unit = seed["units"][0]
        add("observation", {
            "name": seed["canonical"] if seed else name,
            "raw_name": name,
            "value_numeric": vnum,
            "value_text": vtext,
            "unit": unit,
            "reference_low": _as_float(o.get("reference_low")),
            "reference_high": _as_float(o.get("reference_high")),
            "flag": o.get("flag") if o.get("flag") in ("↑", "↓") else None,
        })
    exp = p.get("expense")
    if isinstance(exp, dict):
        total = _clean_amount(exp.get("total_yuan"))
        if total is not None:
            add("expense", {
                "amount_yuan": total,
                "self_pay_yuan": _clean_amount(exp.get("self_pay_yuan")),
                "insurance_paid_yuan": _clean_amount(exp.get("insurance_paid_yuan")),
            })
    for m in p.get("medications") or []:
        cleaned = _clean_medication_item(m)
        if cleaned is None:
            continue
        name, dosage, frequency, duration = cleaned
        add("medication", {
            "name": name,
            "dosage": dosage,
            "frequency": frequency,
            "duration_text": duration,
        })
    for t in p.get("action_items") or []:
        if not isinstance(t, dict):
            continue
        title = (t.get("title") or "").strip()
        if title:
            from ..services.analysis import normalize_action_type

            add("action_item", {
                "title": title,
                "action_type": normalize_action_type(t.get("action_type"), default="followup"),
                "due_date": _valid_iso_date(t.get("due_date")),
            })
    return out


def merge_ai_and_rule_candidates(rule_out: dict, ai_cands: list[dict]) -> dict:
    """单据类型/日期/医院优先 AI 结果,其余候选按语义指纹去重合并,并重新映射已确认/已驳回索引。"""
    from ..services.analysis import candidate_fingerprint

    old_cands = rule_out.get("candidates") or []
    old_confirmed_fps = {
        candidate_fingerprint(old_cands[i])
        for i in (rule_out.get("confirmed_indices") or [])
        if 0 <= i < len(old_cands)
    }
    old_rejected_fps = {
        candidate_fingerprint(old_cands[i])
        for i in (rule_out.get("rejected_indices") or [])
        if 0 <= i < len(old_cands)
    }

    merged: list[dict] = []
    covered_kinds: set[str] = set()
    seen: set[str] = set()

    confirmed_idx_set = set(rule_out.get("confirmed_indices") or [])
    rejected_idx_set = set(rule_out.get("rejected_indices") or [])
    strong_rule_type = next(
        (
            c for idx, c in enumerate(old_cands)
            if c.get("kind") == "document_type"
            and idx not in rejected_idx_set
            and (idx in confirmed_idx_set or (c.get("provider") == "rule" and (c.get("value") or {}).get("document_type") not in (None, "other")))
        ),
        None,
    )
    ai_doc_type = next((c for c in ai_cands if c["kind"] == "document_type"), None)
    if strong_rule_type is not None:
        refine_to_reimbursement = (
            strong_rule_type.get("provider") == "rule"
            and (strong_rule_type.get("value") or {}).get("document_type") == "invoice"
            and ai_doc_type is not None
            and (ai_doc_type.get("value") or {}).get("document_type") == "reimbursement"
        )
        chosen_type = ai_doc_type if refine_to_reimbursement and ai_doc_type is not None else strong_rule_type
        merged.append(chosen_type)
        covered_kinds.add("document_type")
        seen.add(candidate_fingerprint(chosen_type))

    for kind in ("document_type", "date", "hospital"):
        if kind in covered_kinds:
            continue
        chosen = next((c for c in ai_cands if c["kind"] == kind), None)
        if chosen is not None:
            merged.append(chosen)
            covered_kinds.add(kind)
            seen.add(candidate_fingerprint(chosen))
    for c in old_cands:
        if c["kind"] in covered_kinds:
            continue
        fp = candidate_fingerprint(c)
        if fp not in seen:
            seen.add(fp)
            merged.append(c)
    for c in ai_cands:
        if c["kind"] in covered_kinds:
            continue
        fp = candidate_fingerprint(c)
        if fp not in seen:
            seen.add(fp)
            merged.append(c)

    new_confirmed: list[int] = []
    new_rejected: list[int] = []
    used_c: set[str] = set()
    used_r: set[str] = set()
    for idx, c in enumerate(merged):
        fp = candidate_fingerprint(c)
        if fp in old_confirmed_fps and fp not in used_c:
            new_confirmed.append(idx)
            used_c.add(fp)
        elif fp in old_rejected_fps and fp not in used_r:
            new_rejected.append(idx)
            used_r.add(fp)

    out = {k: v for k, v in rule_out.items() if k not in ("confirmed_indices", "rejected_indices")}
    out["candidates"] = merged
    if new_confirmed:
        out["confirmed_indices"] = new_confirmed
    if new_rejected:
        out["rejected_indices"] = new_rejected
    return out


def build_prompt(task_type: str, context: dict) -> tuple[str, dict]:
    """返回 (prompt, output_schema)。context 含 OCR 文本等,只在后端使用。"""
    text = (context.get("ocr_text") or "")[:6000]
    if task_type == "encounter_organize_draft":
        from ..shared_rules import load_ai_prompt_pack

        pack = load_ai_prompt_pack()
        encounter_prompt = pack["encounter_prompt_template"].replace("{{OCR_TEXT}}", (context.get("ocr_text") or "")[:12000])
        return (
            _append_desktop_action_items_schema(encounter_prompt),
            {"type": "object"},
        )
    if task_type == "document_classification":
        return (
            f"判断以下医疗单据的类型,输出 JSON {{\"document_type\": \"<类型>\", \"reason\": \"<一句话>\"}}。"
            f"类型必须是:{_DOC_TYPES} 之一。\n\n单据内容:\n{text}",
            {"type": "object", "required": ["document_type"]},
        )
    if task_type == "encounter_summary":
        return (
            f"根据以下就诊资料,为用户整理一段就诊摘要草稿(200 字内,客观陈述,"
            f"不做诊断建议),输出 JSON {{\"summary\": \"...\"}}。\n\n资料:\n{text}",
            {"type": "object", "required": ["summary"]},
        )
    if task_type == "action_item_candidates":
        return (
            f"从以下医嘱/病历内容中提取需要后续跟进的事项(复诊、检查、报销、补办等),"
            f"输出 JSON {{\"items\": [{{\"title\": \"...\", \"action_type\": "
            f"\"followup/exam/document/reimbursement/other\", \"due_date\": \"YYYY-MM-DD 或 null\","
            f" \"source_snippet\": \"原文片段\"}}]}}。没有事项就返回空数组。\n\n内容:\n{text}",
            {"type": "object", "required": ["items"]},
        )
    raise AIUnavailableError(f"未知任务类型: {task_type}")


def create_proposal(
    db: Session,
    provider: AIProvider,
    *,
    task_type: str,
    target_type: str,
    target_id: str,
    context: dict,
    source_document_id: str | None = None,
) -> AIProposal:
    prompt, _schema = build_prompt(task_type, context)
    from ..shared_rules import load_ai_prompt_pack

    system = load_ai_prompt_pack()["system"] if task_type == "encounter_organize_draft" else _SYSTEM
    draft = provider.propose(
        task_type,
        {"prompt": prompt, "system": system},
        {},
    )
    proposal = AIProposal(
        id=str(uuid.uuid4()),
        task_type=task_type,
        target_type=target_type,
        target_id=target_id,
        payload_json=draft.payload,
        source_document_id=source_document_id,
        provider=draft.provider,
        model=draft.model,
        prompt_version=draft.prompt_version or PROMPT_VERSION,
        status="pending",
    )
    db.add(proposal)
    db.commit()
    return proposal


def list_proposals(db: Session, *, target_type: str | None = None,
                   target_id: str | None = None, task_type: str | None = None,
                   status: str | None = None) -> list[AIProposal]:
    q = db.query(AIProposal)
    if target_type:
        q = q.filter(AIProposal.target_type == target_type)
    if target_id:
        q = q.filter(AIProposal.target_id == target_id)
    if task_type:
        q = q.filter(AIProposal.task_type == task_type)
    if status:
        q = q.filter(AIProposal.status == status)
    return q.order_by(AIProposal.created_at.desc()).all()


def accept_proposal(db: Session, proposal: AIProposal,
                    overrides: dict | None = None) -> dict:
    """接受提案:按任务类型写入正式记录,记录来源与确认时间。

    并发幂等:以条件 UPDATE 抢占 pending 状态,抢不到即已处理。
    """
    from sqlalchemy import update as sql_update

    now = datetime.now(timezone.utc)
    claimed = db.execute(
        sql_update(AIProposal)
        .where(AIProposal.id == proposal.id, AIProposal.status == "pending")
        .values(status="accepted", reviewed_at=now)
    ).rowcount
    if not claimed:
        db.rollback()
        raise ValueError("该提案已处理")
    db.refresh(proposal)
    payload = {**(proposal.payload_json or {}), **(overrides or {})}
    now = datetime.now(timezone.utc)

    if proposal.task_type == "document_classification":
        doc = db.get(DocumentRef, proposal.target_id)
        if doc is None:
            raise ValueError("目标单据不存在")
        doc_type = payload.get("document_type")
        from ..services.analysis import DOC_TYPES_VALID

        if doc_type not in DOC_TYPES_VALID:
            raise ValueError(f"非法单据类型: {doc_type}")
        doc.document_type = doc_type
        result = {"updated": "document", "field": "document_type",
                  "value": doc.document_type}

    elif proposal.task_type == "encounter_summary":
        enc = db.get(Encounter, proposal.target_id)
        if enc is None:
            raise ValueError("目标就诊不存在")
        summary = (payload.get("summary") or "").strip()
        if not summary:
            raise ValueError("摘要不能为空")
        enc.summary_text = summary
        # 来源标记:全手工的就诊被 AI 摘要确认后标 mixed,避免手工诊断被误标为 AI
        enc.source_type = "ai_confirmed" if enc.source_type == "ai_confirmed" else (
            "mixed" if enc.source_type == "manual" else enc.source_type
        )
        result = {"updated": "encounter", "field": "summary_text"}

    elif proposal.task_type == "action_item_candidates":
        if proposal.target_type != "encounter":
            raise ValueError("待办候选只能关联就诊")
        enc = db.get(Encounter, proposal.target_id)
        if enc is None:
            raise ValueError("目标就诊不存在")
        from ..services.analysis import normalize_action_type

        created = []
        for item in payload.get("items", []):
            title = (item.get("title") or "").strip()
            if not title:
                continue
            due = None
            if item.get("due_date"):
                try:
                    due = datetime.fromisoformat(str(item["due_date"]))
                except (ValueError, TypeError):
                    due = None  # AI 输出的非法日期不阻塞,留空由用户补
            t = ActionItem(
                member_id=enc.member_id,  # 归属字段只能来自就诊,不取 AI 输出
                encounter_id=enc.id,
                source_document_id=proposal.source_document_id,
                action_type=normalize_action_type(item.get("action_type"), default="other"),
                title=title,
                due_at=due,
                source_snippet=item.get("source_snippet"),
                source_type="ai_confirmed",
                is_confirmed=True,
            )
            db.add(t)
            created.append(title)
        result = {"created": "action_items", "titles": created}

    elif proposal.task_type == "encounter_organize_draft":
        enc = db.get(Encounter, proposal.target_id)
        if enc is None:
            raise ValueError("目标就诊不存在")
        from decimal import Decimal

        from ..services.analysis import _match_condition, _match_indicator, normalize_action_type

        added = 0
        if enc.encounter_date is None and (d := _valid_iso_date(payload.get("encounter_date"))):
            enc.encounter_date = datetime.fromisoformat(d)
        for field, key in (
            ("hospital", "hospital"),
            ("department", "department"),
            ("diagnosis_text", "diagnosis_text"),
            ("summary_text", "summary_text"),
        ):
            val = payload.get(key)
            if not getattr(enc, field) and isinstance(val, str) and val.strip():
                setattr(enc, field, val.strip())

        for cname in payload.get("conditions") or []:
            if not isinstance(cname, str) or not cname.strip():
                continue
            cond = _match_condition(db, cname.strip()) or Condition(name=cname.strip(), aliases=[])
            if cond.id is None:
                db.add(cond)
                db.flush()
            exists = db.query(EncounterCondition).filter_by(
                encounter_id=enc.id, condition_id=cond.id
            ).first()
            if exists is None:
                db.add(EncounterCondition(
                    encounter_id=enc.id, condition_id=cond.id,
                    source_type="ai_confirmed", is_confirmed=True, confirmed_at=now,
                ))
                db.flush()
                added += 1

        obs_date = enc.encounter_date or datetime.now()
        day_start = datetime(obs_date.year, obs_date.month, obs_date.day)
        day_end = day_start + timedelta(days=1)
        for o in payload.get("observations") or []:
            if not isinstance(o, dict):
                continue
            name = (o.get("name") or "").strip()
            vnum = _as_float(o.get("value_numeric"))
            vtext = (str(o["value_text"]).strip() if o.get("value_text") is not None else None) or None
            if not name or (vnum is None and not vtext):
                continue
            ind = _match_indicator(db, name) or Indicator(canonical_name=name, aliases=[], common_units=[])
            if ind.id is None:
                db.add(ind)
                db.flush()
            dup = db.query(Observation).filter(
                Observation.member_id == enc.member_id,
                Observation.encounter_id == enc.id,
                Observation.indicator_id == ind.id,
                Observation.value_numeric == vnum,
                Observation.value_text == vtext,
                Observation.is_confirmed.is_(True),
            ).filter(
                Observation.observed_at >= day_start,
                Observation.observed_at < day_end,
            ).first()
            if dup is None:
                db.add(Observation(
                    member_id=enc.member_id, encounter_id=enc.id, indicator_id=ind.id,
                    observed_at=obs_date, value_numeric=vnum, value_text=vtext,
                    unit=(o.get("unit") or None), reference_low=_as_float(o.get("reference_low")),
                    reference_high=_as_float(o.get("reference_high")),
                    hospital_or_lab=enc.hospital, source_type="ai_confirmed",
                    is_confirmed=True, confirmed_at=now,
                ))
                db.flush()
                added += 1

        for e in payload.get("expenses") or []:
            if not isinstance(e, dict):
                continue
            total = _clean_amount(e.get("total_yuan"))
            if total is None:
                continue
            cents = int((Decimal(total) * 100).quantize(Decimal("1")))
            dup = db.query(Expense).filter(
                Expense.encounter_id == enc.id, Expense.total_amount_cents == cents
            ).first()
            if dup is None:
                def _c(key: str):
                    v = _clean_amount(e.get(key))
                    return int((Decimal(v) * 100).quantize(Decimal("1"))) if v is not None else None

                db.add(Expense(
                    encounter_id=enc.id, expense_date=enc.encounter_date,
                    total_amount_cents=cents, self_pay_amount_cents=_c("self_pay_yuan"),
                    insurance_paid_amount_cents=_c("insurance_paid_yuan"),
                    source_type="ai_confirmed", is_confirmed=True,
                ))
                db.flush()
                added += 1

        for m in payload.get("medications") or []:
            cleaned = _clean_medication_item(m)
            if cleaned is None:
                continue
            name, dosage, frequency, duration = cleaned
            dup = db.query(Medication).filter(
                Medication.member_id == enc.member_id,
                Medication.encounter_id == enc.id,
                Medication.drug_name == name,
                Medication.dosage == dosage,
                Medication.frequency == frequency,
                Medication.is_confirmed.is_(True),
            ).first()
            if dup is None:
                db.add(Medication(
                    member_id=enc.member_id, encounter_id=enc.id, drug_name=name,
                    dosage=dosage, frequency=frequency, duration_text=duration,
                    start_date=enc.encounter_date, is_active=True,
                    source_type="ai_confirmed", is_confirmed=True,
                ))
                db.flush()
                added += 1

        for t in payload.get("action_items") or []:
            if not isinstance(t, dict):
                continue
            title = (t.get("title") or "").strip()
            if not title:
                continue
            due = _valid_iso_date(t.get("due_date"))
            due_dt = datetime.fromisoformat(due) if due else None
            dup = db.query(ActionItem).filter(
                ActionItem.member_id == enc.member_id,
                ActionItem.title == title,
                ActionItem.due_at == due_dt,
            ).first()
            if dup is None:
                db.add(ActionItem(
                    member_id=enc.member_id, encounter_id=enc.id,
                    action_type=normalize_action_type(t.get("action_type"), default="followup"),
                    title=title, due_at=due_dt, source_type="ai_confirmed", is_confirmed=True,
                ))
                db.flush()
                added += 1

        enc.source_type = "mixed" if enc.source_type == "manual" else "ai_confirmed"
        result = {"updated": "encounter", "id": enc.id, "added": added}

    else:
        raise ValueError(f"未知任务类型: {proposal.task_type}")

    db.commit()
    return result


def reject_proposal(db: Session, proposal: AIProposal) -> None:
    if proposal.status != "pending":
        raise ValueError("该提案已处理")
    proposal.status = "rejected"
    proposal.reviewed_at = datetime.now(timezone.utc)
    db.commit()
