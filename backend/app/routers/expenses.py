"""费用与报销路由(FR-09)。

- 金额整数分存储与累计,禁止浮点;
- 汇总只含已确认记录;未确认金额不进入正式汇总;
- 汇总维度:成员/疾病/医院/就诊/月/年。
"""

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from sqlalchemy import func
from sqlalchemy.orm import Session

from ..auth import audit, require_auth
from ..db import get_db
from ..models import Encounter, EncounterCondition, Expense
from ..validation import parse_date

router = APIRouter(prefix="/api/expenses", tags=["expenses"])

REIMBURSEMENT_STATUSES = {"not_submitted", "processing", "reimbursed", "partial", "not_required"}


class ExpenseBody(BaseModel):
    encounter_id: str | None = None
    document_id: str | None = None
    expense_date: str | None = None
    currency: str = "CNY"
    total_amount_cents: int | None = None
    self_pay_amount_cents: int | None = None
    insurance_paid_amount_cents: int | None = None
    reimbursed_amount_cents: int | None = None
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
        sub = db.query(Encounter.id).filter(Encounter.member_id == member_id)
        q = q.filter(Expense.encounter_id.in_(sub))
    if year:
        q = q.filter(func.strftime("%Y", Expense.expense_date) == str(year))
    return [to_dict(x) for x in q.order_by(Expense.expense_date.desc().nullslast()).all()]


def _validate_refs(db: Session, encounter_id: str | None, document_id: str | None) -> None:
    from ..models import DocumentRef

    if encounter_id and db.get(Encounter, encounter_id) is None:
        raise HTTPException(status_code=400, detail="关联就诊不存在")
    if document_id and db.get(DocumentRef, document_id) is None:
        raise HTTPException(status_code=400, detail="关联单据不存在")


@router.post("", status_code=201)
def create_expense(body: ExpenseBody, db: Session = Depends(get_db), _=Depends(require_auth)):
    if body.reimbursement_status not in REIMBURSEMENT_STATUSES:
        raise HTTPException(status_code=400, detail="非法报销状态")
    _validate_refs(db, body.encounter_id, body.document_id)
    x = Expense(
        **{k: v for k, v in body.model_dump().items() if k != "expense_date"},
        expense_date=parse_date(body.expense_date, "费用日期"),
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
    # 部分更新:只改请求里显式给出的字段,避免清空金额/日期
    updates = body.model_dump(exclude_unset=True)
    if "reimbursement_status" in updates and updates["reimbursement_status"] not in REIMBURSEMENT_STATUSES:
        raise HTTPException(status_code=400, detail="非法报销状态")
    _validate_refs(db, updates.get("encounter_id"), updates.get("document_id"))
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
    """费用汇总(仅已确认)。返回分组键 + 笔数 + 总额/自付/已报销(整数分)。"""
    q = db.query(Expense).filter(Expense.is_confirmed.is_(True))
    if member_id:
        sub = db.query(Encounter.id).filter(Encounter.member_id == member_id)
        q = q.filter(Expense.encounter_id.in_(sub))
    if year:
        q = q.filter(func.strftime("%Y", Expense.expense_date) == str(year))
    expenses = q.all()

    def key_of(x: Expense) -> str:
        if group_by == "month":
            return x.expense_date.strftime("%Y-%m") if x.expense_date else "(无日期)"
        if group_by == "year":
            return x.expense_date.strftime("%Y") if x.expense_date else "(无日期)"
        if group_by == "encounter":
            return x.encounter_id or "(无就诊)"
        if group_by == "hospital":
            enc = db.get(Encounter, x.encounter_id) if x.encounter_id else None
            return (enc.hospital if enc else None) or "(未知医院)"
        if group_by == "member":
            enc = db.get(Encounter, x.encounter_id) if x.encounter_id else None
            return (enc.member_id if enc else None) or "(未知成员)"
        if group_by == "condition":
            if not x.encounter_id:
                return "(无疾病关联)"
            links = db.query(EncounterCondition).filter(
                EncounterCondition.encounter_id == x.encounter_id).all()
            if not links:
                return "(无疾病关联)"
            from ..models import Condition

            names = []
            for link in links:
                c = db.get(Condition, link.condition_id)
                if c:
                    names.append(c.name)
            return "、".join(names) if names else "(无疾病关联)"
        raise HTTPException(status_code=400, detail="非法汇总维度")

    groups: dict[str, dict] = {}
    for x in expenses:
        k = key_of(x)
        g = groups.setdefault(k, {"key": k, "count": 0, "total_cents": 0,
                                  "self_pay_cents": 0, "reimbursed_cents": 0})
        g["count"] += 1
        g["total_cents"] += x.total_amount_cents or 0
        g["self_pay_cents"] += x.self_pay_amount_cents or 0
        g["reimbursed_cents"] += x.reimbursed_amount_cents or 0
    return {
        "group_by": group_by,
        "groups": sorted(groups.values(), key=lambda g: g["key"], reverse=True),
        "note": "仅含已确认费用;金额单位为分。",
    }
