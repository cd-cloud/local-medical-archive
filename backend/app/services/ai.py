"""AI 提案服务:生成 → ai_proposals(待审)→ 人工确认 → 正式记录。

任务类型(首版):
- document_classification:单据类型建议;
- encounter_summary:就诊摘要草稿;
- action_item_candidates:医嘱待办候选。

铁律:AI 不直接写正式记录;确认时记录 provider/model/prompt_version/确认时间。
"""
from __future__ import annotations

import json
import uuid
from datetime import datetime, timezone

from sqlalchemy.orm import Session

from ..adapters.ai import AIProvider, AIUnavailableError
from ..models import (
    AIProposal,
    ActionItem,
    DocumentRef,
    Encounter,
)

PROMPT_VERSION = "v1"

_SYSTEM = (
    "你是医疗档案整理助手。只输出 JSON,不输出医疗建议、诊断或结论;"
    "所有内容仅为整理候选,由人工确认后生效。"
)

_DOC_TYPES = (
    "outpatient_record/emergency_record/discharge_summary/prescription/"
    "lab_report/imaging_report/pathology_report/invoice/reimbursement/other"
)


def build_prompt(task_type: str, context: dict) -> tuple[str, dict]:
    """返回 (prompt, output_schema)。context 含 OCR 文本等,只在后端使用。"""
    text = (context.get("ocr_text") or "")[:6000]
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
    draft = provider.propose(
        task_type,
        {"prompt": prompt, "system": _SYSTEM},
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
                   target_id: str | None = None, status: str | None = None) -> list[AIProposal]:
    q = db.query(AIProposal)
    if target_type:
        q = q.filter(AIProposal.target_type == target_type)
    if target_id:
        q = q.filter(AIProposal.target_id == target_id)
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
                action_type=item.get("action_type") or "other",
                title=title,
                due_at=due,
                source_snippet=item.get("source_snippet"),
                source_type="ai_confirmed",
                is_confirmed=True,
            )
            db.add(t)
            created.append(title)
        result = {"created": "action_items", "titles": created}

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
