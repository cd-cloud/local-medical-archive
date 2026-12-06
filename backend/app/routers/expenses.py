"""费用与报销路由(FR-09)。

- 金额整数分存储与累计,禁止浮点;
- 汇总只含已确认记录;未确认金额不进入正式汇总;
- 汇总维度:成员/疾病/医院/就诊/月/年。
"""

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import func, or_
from sqlalchemy.orm import Session

from ..auth import audit, require_auth
from ..db import get_db
from ..models import Condition, DocumentRef, Encounter, EncounterCondition, Expense, FamilyMember
from ..validation import parse_date

router = APIRouter(prefix="/api/expenses", tags=["expenses"])

REIMBURSEMENT_STATUSES = {"not_submitted", "processing", "reimbursed", "partial", "not_required"}


class ExpenseBody(BaseModel):
    encounter_id: str | None = None
    document_id: str | None = None
    expense_date: str | None = None
    currency: str = "CNY"
    total_amount_cents: int | None = Field(default=None, ge=0, le=100_000_000_000)
    self_pay_amount_cents: int | None = Field(default=None, ge=0, le=100_000_000_000)
    insurance_paid_amount_cents: int | None = Field(default=None, ge=0, le=100_000_000_000)
    reimbursed_amount_cents: int | None = Field(default=None, ge=0, le=100_000_000_000)
    reimbursement_status: str = "not_submitted"
    notes: str | None = None
    source_page: int | None = None
    source_snippet: str | None = None


def to_dict(x: Expense) -> dict:
    return {
        "id": x.id,
        "encounter_id": x.encounter_id,
        "document_id": x.document_id,
        "expense_date": x.expense_date.date().isoformat() if x.expense_date else None,
        "currency": x.currency,
        "total_amount_cents": x.total_amount_cents,
        "self_pay_amount_cents": x.self_pay_amount_cents,
        "insurance_paid_amount_cents": x.insurance_paid_amount_cents,
        "reimbursed_amount_cents": x.reimbursed_amount_cents,
        "reimbursement_status": x.reimbursement_status,
        "notes": x.notes,
        "source_page": x.source_page,
        "source_snippet": x.source_snippet,
        "source_type": x.source_type,
        "is_confirmed": x.is_confirmed,
    }


def _member_expense_filter(db: Session, member_id: str):
    """按成员筛选费用:包含归属该成员就诊的费用,也包含尚未归入就诊但来源单据属于该成员的费用。"""
    enc_sub = db.query(Encounter.id).filter(Encounter.member_id == member_id)
    doc_sub = db.query(DocumentRef.id).filter(DocumentRef.member_id == member_id)
    return or_(
        Expense.encounter_id.in_(enc_sub),
        (Expense.encounter_id.is_(None)) & (Expense.document_id.in_(doc_sub)),
    )


@router.get("")
def list_expenses(
    member_id: str | None = None,
    encounter_id: str | None = None,
    reimbursement_status: str | None = None,
    confirmed_only: bool = False,
    confirmed: bool | None = None,
    year: int | None = None,
    db: Session = Depends(get_db),
    _=Depends(require_auth),
):
    q = db.query(Expense)
    if encounter_id:
        q = q.filter(Expense.encounter_id == encounter_id)
    if reimbursement_status:
        q = q.filter(Expense.reimbursement_status == reimbursement_status)
    if confirmed_only or confirmed is True:
        q = q.filter(Expense.is_confirmed.is_(True))
    elif confirmed is False:
        q = q.filter(Expense.is_confirmed.is_(False))
    if member_id:
        q = q.filter(_member_expense_filter(db, member_id))
    if year:
        q = q.filter(func.strftime("%Y", Expense.expense_date) == str(year))
    return [to_dict(x) for x in q.order_by(Expense.expense_date.desc().nullslast()).all()]


def _validate_refs(
    db: Session, encounter_id: str | None, document_id: str | None
) -> tuple[Encounter | None, DocumentRef | None]:
    enc = None
    doc = None
    if encounter_id:
        enc = db.get(Encounter, encounter_id)
        if enc is None:
            raise HTTPException(status_code=400, detail="关联就诊不存在")
    if document_id:
        doc = db.get(DocumentRef, document_id)
        if doc is None:
            raise HTTPException(status_code=400, detail="关联单据不存在")
        if enc is not None:
            if doc.member_id is not None and doc.member_id != enc.member_id:
                raise HTTPException(status_code=400, detail="关联单据与就诊属于不同家庭成员")
            if doc.encounter_id and doc.encounter_id != enc.id:
                raise HTTPException(status_code=400, detail="关联单据已归属于其他就诊")
    return enc, doc


@router.post("", status_code=201)
def create_expense(body: ExpenseBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    if body.reimbursement_status not in REIMBURSEMENT_STATUSES:
        raise HTTPException(status_code=400, detail="非法报销状态")
    enc, doc = _validate_refs(db, body.encounter_id, body.document_id)
    values = body.model_dump()
    expense_date = parse_date(body.expense_date, "费用日期")
    if values["encounter_id"] is None and doc is not None and doc.encounter_id is not None:
        values["encounter_id"] = doc.encounter_id
    if expense_date is None:
        if doc is not None and doc.document_date is not None:
            expense_date = doc.document_date
        else:
            linked_enc = enc or (db.get(Encounter, values["encounter_id"]) if values["encounter_id"] else None)
            expense_date = linked_enc.encounter_date if linked_enc is not None else None
    values["expense_date"] = expense_date
    x = Expense(
        **values,
        source_type="manual",
        is_confirmed=True,  # 手工录入即确认
    )
    db.add(x)
    db.commit()
    audit(db, "expense_create", "expense", x.id)
    return to_dict(x)


@router.patch("/{expense_id}")
def update_expense(expense_id: str, body: ExpenseBody, db: Session = Depends(get_db),
                   _=Depends(require_auth)):
    x = db.get(Expense, expense_id)
    if x is None:
        raise HTTPException(status_code=404, detail="费用记录不存在")
    # 部分更新:只改请求里显式给出的字段,避免清空金额/日期;关联校验必须基于合并后的目标引用
    updates = body.model_dump(exclude_unset=True)
    if "reimbursement_status" in updates and updates["reimbursement_status"] not in REIMBURSEMENT_STATUSES:
        raise HTTPException(status_code=400, detail="非法报销状态")
    _validate_refs(
        db,
        updates.get("encounter_id", x.encounter_id),
        updates.get("document_id", x.document_id),
    )
    for k, v in updates.items():
        if k == "expense_date":
            x.expense_date = parse_date(v, "费用日期")
        else:
            setattr(x, k, v)
    db.commit()
    return to_dict(x)


@router.post("/{expense_id}/confirm")
def confirm_expense(expense_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    x = db.get(Expense, expense_id)
    if x is None:
        raise HTTPException(status_code=404, detail="费用记录不存在")
    x.is_confirmed = True
    db.commit()
    audit(db, "expense_confirm", "expense", x.id)
    return to_dict(x)


@router.delete("/{expense_id}")
def delete_expense(expense_id: str, db: Session = Depends(get_db), _=Depends(require_auth)):
    x = db.get(Expense, expense_id)
    if x is None:
        raise HTTPException(status_code=404, detail="费用记录不存在")
    db.delete(x)
    db.commit()
    audit(db, "expense_delete", "expense", expense_id)
    return {"ok": True}


@router.get("/summary")
def summary(
    group_by: str = "month",  # month / year / member / hospital / condition / encounter
    member_id: str | None = None,
    year: int | None = None,
    db: Session = Depends(get_db),
    _=Depends(require_auth),
):
    """费用汇总(仅已确认)。返回可读分组键 + 笔数 + 总额/自付/已报销(整数分)。"""
    valid_dims = {"month", "year", "member", "hospital", "condition", "encounter"}
    if group_by not in valid_dims:
        raise HTTPException(status_code=400, detail="非法汇总维度")
    q = db.query(Expense).filter(Expense.is_confirmed.is_(True))
    if member_id:
        q = q.filter(_member_expense_filter(db, member_id))
    if year:
        q = q.filter(func.strftime("%Y", Expense.expense_date) == str(year))
    expenses = q.all()

    enc_ids = [x.encounter_id for x in expenses if x.encounter_id]
    doc_ids = [x.document_id for x in expenses if x.document_id]
    encounters = {
        e.id: e for e in db.query(Encounter).filter(Encounter.id.in_(enc_ids or ["-"]))
    }
    docs = {
        d.id: d for d in db.query(DocumentRef).filter(DocumentRef.id.in_(doc_ids or ["-"]))
    }
    members = {m.id: m for m in db.query(FamilyMember).all()}

    def encounter_label(enc: Encounter | None) -> str:
        if enc is None:
            return "(无就诊)"
        d = enc.encounter_date.date().isoformat() if enc.encounter_date else "未定日期"
        parts = [d, enc.hospital or "未知医院"]
        if enc.department:
            parts.append(enc.department)
        return " ".join(parts)

    cond_by_enc: dict[str, list[str]] = {}
    if group_by == "condition" and enc_ids:
        cond_names = {c.id: c.name for c in db.query(Condition).all()}
        for link in db.query(EncounterCondition).filter(
            EncounterCondition.encounter_id.in_(enc_ids)
        ):
            name = cond_names.get(link.condition_id)
            if name:
                cond_by_enc.setdefault(link.encounter_id, []).append(name)

    groups: dict[str, dict] = {}

    def add_to(bucket_id: str, label: str, x: Expense) -> None:
        g = groups.setdefault(bucket_id, {
            "key": label, "group_id": bucket_id, "count": 0,
            "total_cents": 0, "self_pay_cents": 0,
            "insurance_paid_cents": 0, "reimbursed_cents": 0,
        })
        g["count"] += 1
        g["total_cents"] += x.total_amount_cents or 0
        g["self_pay_cents"] += x.self_pay_amount_cents or 0
        g["insurance_paid_cents"] += x.insurance_paid_amount_cents or 0
        g["reimbursed_cents"] += x.reimbursed_amount_cents or 0

    for x in expenses:
        enc = encounters.get(x.encounter_id) if x.encounter_id else None
        doc = docs.get(x.document_id) if x.document_id else None
        if group_by == "month":
            k = x.expense_date.strftime("%Y-%m") if x.expense_date else "(无日期)"
            add_to(k, k, x)
        elif group_by == "year":
            k = x.expense_date.strftime("%Y") if x.expense_date else "(无日期)"
            add_to(k, k, x)
        elif group_by == "encounter":
            add_to(x.encounter_id or "-", encounter_label(enc), x)
        elif group_by == "hospital":
            k = (enc.hospital if enc else None) or (doc.hospital if doc else None) or "(未知医院)"
            add_to(k, k, x)
        elif group_by == "member":
            mid = (enc.member_id if enc else None) or (doc.member_id if doc else None) or "-"
            label = members[mid].display_name if mid in members else "(未知成员)"
            add_to(mid, label, x)
        elif group_by == "condition":
            names = sorted(set(cond_by_enc.get(x.encounter_id or "", [])))
            if not names:
                add_to("-", "(无疾病关联)", x)
            for name in names:
                add_to(name, name, x)

    note = "仅含已确认费用。"
    if group_by == "condition":
        note += "一次就诊关联多个疾病时,费用分别计入各疾病分组。"
    return {
        "group_by": group_by,
        "groups": sorted(groups.values(), key=lambda g: g["key"], reverse=True),
        "note": note,
    }
