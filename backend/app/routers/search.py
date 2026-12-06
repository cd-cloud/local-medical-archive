"""统一搜索与组合筛选(FR-10 / FR-11)。

- 结构化搜索:就诊、单据、指标、用药、待办、费用,按实体分组返回;
- 全文搜索:经 DocumentArchiveAdapter 查询归档后端;不可用时明确降级;
- 结果标注类型,不混成单一列表。
"""

from fastapi import APIRouter, Depends, Query
from sqlalchemy.orm import Session

from ..adapters.archive.base import ArchiveUnavailableError, DocumentArchiveAdapter
from ..auth import require_auth
from ..db import get_db
from ..deps import get_archive_adapter
from ..models import (
    ActionItem,
    DocumentCondition,
    DocumentRef,
    Encounter,
    EncounterCondition,
    Expense,
    Indicator,
    Medication,
    Observation,
)

router = APIRouter(prefix="/api/search", tags=["search"])


def _escape_like(value: str) -> str:
    """转义 LIKE 通配符,搜索"100%"不会变成全匹配。"""
    return value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _contains(column, value: str):
    return column.contains(_escape_like(value), autoescape=True)


from ..validation import inclusive_end, parse_date as _parse_date


@router.get("/structured")
def structured_search(
    member_id: str | None = None,
    condition_id: str | None = None,
    indicator_id: str | None = None,
    indicator_category_id: str | None = None,
    date_from: str | None = None,
    date_to: str | None = None,
    hospital: str | None = None,
    department: str | None = None,
    encounter_type: str | None = None,
    document_type: str | None = None,
    todo_status: str | None = None,
    reimbursement_status: str | None = None,
    unconfirmed_only: bool = False,
    keyword: str | None = None,
    db: Session = Depends(get_db),
    _=Depends(require_auth),
):
    """组合筛选。结果按实体分组:encounters / documents / observations / action_items / expenses / medications。"""
    df = _parse_date(date_from)
    dt = inclusive_end(_parse_date(date_to))

    # 就诊
    eq = db.query(Encounter)
    if member_id:
        eq = eq.filter(Encounter.member_id == member_id)
    if hospital:
        eq = eq.filter(_contains(Encounter.hospital, hospital))
    if department:
        eq = eq.filter(_contains(Encounter.department, department))
    if encounter_type:
        eq = eq.filter(Encounter.encounter_type == encounter_type)
    if df:
        eq = eq.filter(Encounter.encounter_date >= df)
    if dt:
        eq = eq.filter(Encounter.encounter_date < dt)
    if condition_id:
        sub = db.query(EncounterCondition.encounter_id).filter(
            EncounterCondition.condition_id == condition_id)
        eq = eq.filter(Encounter.id.in_(sub))
    if keyword:
        eq = eq.filter(
            _contains(Encounter.diagnosis_text, keyword)
            | _contains(Encounter.summary_text, keyword)
            | _contains(Encounter.hospital, keyword)
        )
    encounters = eq.order_by(Encounter.encounter_date.desc()).limit(100).all()
    enc_ids = [e.id for e in encounters]

    # 单据
    dq = db.query(DocumentRef)
    if member_id:
        dq = dq.filter(DocumentRef.member_id == member_id)
    if document_type:
        dq = dq.filter(DocumentRef.document_type == document_type)
    if hospital:
        dq = dq.filter(_contains(DocumentRef.hospital, hospital))
    if df:
        dq = dq.filter(DocumentRef.document_date >= df)
    if dt:
        dq = dq.filter(DocumentRef.document_date < dt)
    if condition_id:
        sub = db.query(DocumentCondition.document_id).filter(
            DocumentCondition.condition_id == condition_id)
        dq = dq.filter(DocumentRef.id.in_(sub))
    if keyword:
        dq = dq.filter(
            _contains(DocumentRef.title, keyword)
            | _contains(DocumentRef.original_filename, keyword)
        )
    documents = dq.order_by(DocumentRef.created_at.desc()).limit(100).all()

    # 指标
    oq = db.query(Observation)
    if member_id:
        oq = oq.filter(Observation.member_id == member_id)
    if indicator_id:
        oq = oq.filter(Observation.indicator_id == indicator_id)
    if indicator_category_id:
        sub = db.query(Indicator.id).filter(Indicator.category_id == indicator_category_id)
        oq = oq.filter(Observation.indicator_id.in_(sub))
    if unconfirmed_only:
        oq = oq.filter(Observation.is_confirmed.is_(False))
    if df:
        oq = oq.filter(Observation.observed_at >= df)
    if dt:
        oq = oq.filter(Observation.observed_at < dt)
    observations = oq.order_by(Observation.observed_at.desc()).limit(100).all()
    indicator_names = {
        i.id: i.canonical_name
        for i in db.query(Indicator).filter(
            Indicator.id.in_([o.indicator_id for o in observations] or ["-"])
        )
    }

    # 就诊维度有筛选条件但零命中时,待办/费用应为空而非全表
    encounter_filter_active = bool(
        condition_id or keyword or hospital or department or encounter_type or df or dt
    )
    encounter_empty = encounter_filter_active and not enc_ids

    # 待办
    tq = db.query(ActionItem)
    if member_id:
        tq = tq.filter(ActionItem.member_id == member_id)
    if todo_status:
        tq = tq.filter(ActionItem.status == todo_status)
    if encounter_empty:
        todos = []
    else:
        if enc_ids:
            tq = tq.filter(ActionItem.encounter_id.in_(enc_ids))
        todos = tq.order_by(ActionItem.due_at.asc().nullslast()).limit(100).all()

    # 费用
    xq = db.query(Expense)
    if reimbursement_status:
        xq = xq.filter(Expense.reimbursement_status == reimbursement_status)
    if unconfirmed_only:
        xq = xq.filter(Expense.is_confirmed.is_(False))
    if member_id:
        member_enc_sub = db.query(Encounter.id).filter(Encounter.member_id == member_id)
        member_doc_sub = db.query(DocumentRef.id).filter(DocumentRef.member_id == member_id)
        xq = xq.filter(
            Expense.encounter_id.in_(member_enc_sub)
            | (Expense.encounter_id.is_(None) & Expense.document_id.in_(member_doc_sub))
        )
    if encounter_empty:
        expenses = []
    elif encounter_filter_active:
        xq = xq.filter(Expense.encounter_id.in_(enc_ids))
        expenses = xq.order_by(Expense.expense_date.desc().nullslast()).limit(100).all()
    else:
        expenses = xq.order_by(Expense.expense_date.desc().nullslast()).limit(100).all()

    # 用药:直接检索药名/剂量/频次/备注,不依赖就诊摘要是否包含药名
    mq = db.query(Medication)
    if member_id:
        mq = mq.filter(Medication.member_id == member_id)
    if unconfirmed_only:
        mq = mq.filter(Medication.is_confirmed.is_(False))
    if keyword:
        mq = mq.filter(
            _contains(Medication.drug_name, keyword)
            | _contains(Medication.dosage, keyword)
            | _contains(Medication.frequency, keyword)
            | _contains(Medication.notes, keyword)
        )
    if df:
        mq = mq.filter(Medication.start_date >= df)
    if dt:
        mq = mq.filter(Medication.start_date < dt)
    med_enc_filter_active = bool(condition_id or hospital or department or encounter_type)
    if med_enc_filter_active and not enc_ids:
        medications = []
    elif med_enc_filter_active:
        medications = mq.filter(Medication.encounter_id.in_(enc_ids)).order_by(
            Medication.start_date.desc().nullslast()).limit(100).all()
    else:
        medications = mq.order_by(Medication.start_date.desc().nullslast()).limit(100).all()

    return {
        "encounters": [
            {"id": e.id, "encounter_date": e.encounter_date.date().isoformat() if e.encounter_date else None,
             "hospital": e.hospital, "department": e.department,
             "encounter_type": e.encounter_type, "diagnosis_text": e.diagnosis_text}
            for e in encounters
        ],
        "documents": [
            {"id": d.id, "title": d.title, "document_type": d.document_type,
             "encounter_id": d.encounter_id,
             "document_date": d.document_date.date().isoformat() if d.document_date else None}
            for d in documents
        ],
        "observations": [
            {"id": o.id, "indicator_id": o.indicator_id,
             "indicator_name": indicator_names.get(o.indicator_id),
             "member_id": o.member_id, "encounter_id": o.encounter_id,
             "document_id": o.document_id,
             "observed_at": o.observed_at.isoformat() if o.observed_at else None,
             "value_numeric": float(o.value_numeric) if o.value_numeric is not None else None,
             "value_text": o.value_text, "unit": o.unit, "is_confirmed": o.is_confirmed}
            for o in observations
        ],
        "action_items": [
            {"id": t.id, "title": t.title, "status": t.status,
             "member_id": t.member_id, "encounter_id": t.encounter_id,
             "source_document_id": t.source_document_id,
             "due_at": t.due_at.date().isoformat() if t.due_at else None}
            for t in todos
        ],
        "expenses": [
            {"id": x.id, "total_amount_cents": x.total_amount_cents,
             "encounter_id": x.encounter_id, "document_id": x.document_id,
             "expense_date": x.expense_date.date().isoformat() if x.expense_date else None,
             "reimbursement_status": x.reimbursement_status, "is_confirmed": x.is_confirmed}
            for x in expenses
        ],
        "medications": [
            {"id": m.id, "member_id": m.member_id, "encounter_id": m.encounter_id,
             "document_id": m.document_id, "drug_name": m.drug_name,
             "dosage": m.dosage, "frequency": m.frequency, "is_active": m.is_active,
             "start_date": m.start_date.date().isoformat() if m.start_date else None,
             "is_confirmed": m.is_confirmed}
            for m in medications
        ],
    }


@router.get("")
def unified_search(
    q: str = Query("", max_length=200),
    member_id: str | None = None,
    date_from: str | None = None,
    date_to: str | None = None,
    hospital: str | None = None,
    condition_id: str | None = None,
    document_type: str | None = None,
    db: Session = Depends(get_db),
    archive: DocumentArchiveAdapter = Depends(get_archive_adapter),
    _=Depends(require_auth),
):
    """统一搜索:结构化 + 归档后端全文,分组展示,后端不可用时明确降级。"""
    structured = structured_search(
        member_id=member_id, date_from=date_from, date_to=date_to,
        hospital=hospital or None, condition_id=condition_id or None,
        document_type=document_type or None, keyword=q or None, db=db, _=_,
    )

    fulltext: dict = {"available": True, "items": []}
    if q:
        try:
            result = archive.search_documents(q)
            # 反查本地引用(按成员隔离),全文结果可跳回受保护预览或所属就诊
            ref_q = db.query(DocumentRef).filter(
                DocumentRef.archive_document_id.in_(
                    [d.archive_document_id for d in result.items] or ["-"]
                )
            )
            if member_id:
                ref_q = ref_q.filter(DocumentRef.member_id == member_id)
            local_refs = {r.archive_document_id: r for r in ref_q}
            cond_doc_ids: set[str] | None = None
            if condition_id:
                cond_doc_ids = {
                    r[0] for r in db.query(DocumentCondition.document_id).filter(
                        DocumentCondition.condition_id == condition_id
                    )
                }
            items = []
            for d in result.items:
                ref = local_refs.get(d.archive_document_id)
                if member_id and ref is None:
                    continue
                if document_type and (ref is None or ref.document_type != document_type):
                    continue
                if cond_doc_ids is not None and (ref is None or ref.id not in cond_doc_ids):
                    continue
                eff_date = (
                    ref.document_date.date().isoformat()
                    if ref is not None and ref.document_date
                    else ((d.document_date or "")[:10] or None)
                )
                if date_from and (not eff_date or eff_date < date_from):
                    continue
                if date_to and (not eff_date or eff_date > date_to):
                    continue
                if ref is not None and hospital and hospital not in (ref.hospital or ""):
                    continue
                items.append({
                    "archive_backend": d.archive_backend,
                    "archive_document_id": d.archive_document_id,
                    "title": d.title,
                    "document_date": eff_date,
                    "local_document_id": ref.id if ref else None,
                    "encounter_id": ref.encounter_id if ref else None,
                })
            fulltext["items"] = items
        except ArchiveUnavailableError:
            fulltext = {"available": False, "items": [],
                        "message": "归档后端暂不可用或查询失败,全文搜索已降级;结构化搜索不受影响。"}
    return {"keyword": q, "structured": structured, "fulltext": fulltext}
