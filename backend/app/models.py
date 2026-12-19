"""SQLAlchemy 数据模型,对应 PRD 第 8 节逻辑模型。

约束要点:
- 所有来自单据的结构化记录保留 source_document_id / source_page / source_snippet;
- is_confirmed 区分"候选/未确认"与"已确认",趋势与汇总默认只用已确认记录;
- 金额一律使用整数分(amount_cents),禁止二进制浮点累计;
- document_refs 以 (archive_backend, archive_document_id) 唯一,不保存原件二进制。
"""
import uuid
from datetime import datetime, timezone

from sqlalchemy import (
    JSON,
    Boolean,
    DateTime,
    ForeignKey,
    Integer,
    Numeric,
    String,
    Text,
    UniqueConstraint,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship

from .db import Base

ENCOUNTER_TYPES = frozenset({"outpatient", "emergency", "inpatient", "exam", "checkup", "other"})


def new_id() -> str:
    return str(uuid.uuid4())


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


class TimestampMixin:
    created_at: Mapped[datetime] = mapped_column(DateTime, default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime, default=utcnow, onupdate=utcnow)


class FamilyMember(Base, TimestampMixin):
    """FHIR: Patient"""

    __tablename__ = "family_members"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    display_name: Mapped[str] = mapped_column(String(100))
    birth_year: Mapped[int | None] = mapped_column(Integer, nullable=True)
    notes: Mapped[str | None] = mapped_column(Text, nullable=True)
    archived_at: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)


class Encounter(Base, TimestampMixin):
    """就诊事件。FHIR: Encounter"""

    __tablename__ = "encounters"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    member_id: Mapped[str] = mapped_column(ForeignKey("family_members.id"), index=True)
    encounter_date: Mapped[datetime | None] = mapped_column(DateTime, nullable=True, index=True)
    hospital: Mapped[str | None] = mapped_column(String(200), nullable=True)
    department: Mapped[str | None] = mapped_column(String(100), nullable=True)
    encounter_type: Mapped[str] = mapped_column(String(20), default="outpatient")
    # outpatient / emergency / inpatient / exam / checkup / other（取值白名单见 ENCOUNTER_TYPES）
    diagnosis_text: Mapped[str | None] = mapped_column(Text, nullable=True)
    summary_text: Mapped[str | None] = mapped_column(Text, nullable=True)
    source_type: Mapped[str] = mapped_column(String(20), default="manual")
    # manual / rule / medme / ai_confirmed / mixed

    documents: Mapped[list["DocumentRef"]] = relationship(back_populates="encounter")


class DocumentRef(Base, TimestampMixin):
    """归档后端中原件的引用;不保存原件二进制。FHIR: DocumentReference"""

    __tablename__ = "document_refs"
    __table_args__ = (
        UniqueConstraint("archive_backend", "archive_document_id", name="uq_archive_doc"),
    )

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    archive_backend: Mapped[str] = mapped_column(String(50))
    archive_document_id: Mapped[str | None] = mapped_column(String(100), nullable=True)
    archive_task_id: Mapped[str | None] = mapped_column(String(100), nullable=True)
    backend_metadata_json: Mapped[dict | None] = mapped_column(JSON, nullable=True)
    member_id: Mapped[str | None] = mapped_column(
        ForeignKey("family_members.id"), nullable=True, index=True
    )
    encounter_id: Mapped[str | None] = mapped_column(
        ForeignKey("encounters.id"), nullable=True, index=True
    )
    title: Mapped[str | None] = mapped_column(String(300), nullable=True)
    document_type: Mapped[str | None] = mapped_column(String(50), nullable=True)
    document_date: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)
    hospital: Mapped[str | None] = mapped_column(String(200), nullable=True)
    original_filename: Mapped[str | None] = mapped_column(String(300), nullable=True)
    mime_type: Mapped[str | None] = mapped_column(String(100), nullable=True)
    sha256: Mapped[str | None] = mapped_column(String(64), nullable=True, index=True)
    ingest_status: Mapped[str] = mapped_column(String(20), default="pending")
    ocr_status: Mapped[str] = mapped_column(String(20), default="pending")
    analysis_status: Mapped[str] = mapped_column(String(20), default="pending")
    last_synced_at: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)

    encounter: Mapped[Encounter | None] = relationship(back_populates="documents")


class Condition(Base, TimestampMixin):
    """疾病分类(本地自定义目录,非完整医学编码体系)。FHIR: Condition"""

    __tablename__ = "conditions"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    name: Mapped[str] = mapped_column(String(200))
    parent_id: Mapped[str | None] = mapped_column(ForeignKey("conditions.id"), nullable=True)
    aliases: Mapped[list | None] = mapped_column(JSON, nullable=True)
    is_active: Mapped[bool] = mapped_column(Boolean, default=True)


class _LinkMixin:
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    source_type: Mapped[str] = mapped_column(String(20), default="manual")
    source_document_id: Mapped[str | None] = mapped_column(
        ForeignKey("document_refs.id"), nullable=True
    )
    source_snippet: Mapped[str | None] = mapped_column(Text, nullable=True)
    is_confirmed: Mapped[bool] = mapped_column(Boolean, default=False)
    confirmed_at: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)


class EncounterCondition(Base, _LinkMixin):
    __tablename__ = "encounter_conditions"

    encounter_id: Mapped[str] = mapped_column(ForeignKey("encounters.id"), index=True)
    condition_id: Mapped[str] = mapped_column(ForeignKey("conditions.id"), index=True)


class DocumentCondition(Base, _LinkMixin):
    __tablename__ = "document_conditions"

    document_id: Mapped[str] = mapped_column(ForeignKey("document_refs.id"), index=True)
    condition_id: Mapped[str] = mapped_column(ForeignKey("conditions.id"), index=True)


class IndicatorCategory(Base):
    __tablename__ = "indicator_categories"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    name: Mapped[str] = mapped_column(String(100))
    sort_order: Mapped[int] = mapped_column(Integer, default=0)


class Indicator(Base):
    __tablename__ = "indicators"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    category_id: Mapped[str | None] = mapped_column(
        ForeignKey("indicator_categories.id"), nullable=True
    )
    canonical_name: Mapped[str] = mapped_column(String(100))
    aliases: Mapped[list | None] = mapped_column(JSON, nullable=True)
    common_units: Mapped[list | None] = mapped_column(JSON, nullable=True)
    is_active: Mapped[bool] = mapped_column(Boolean, default=True)


class Observation(Base, TimestampMixin):
    """指标记录。FHIR: Observation。趋势图默认仅使用 is_confirmed=True 的记录。"""

    __tablename__ = "observations"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    member_id: Mapped[str] = mapped_column(ForeignKey("family_members.id"), index=True)
    encounter_id: Mapped[str | None] = mapped_column(
        ForeignKey("encounters.id"), nullable=True, index=True
    )
    indicator_id: Mapped[str] = mapped_column(ForeignKey("indicators.id"), index=True)
    document_id: Mapped[str | None] = mapped_column(
        ForeignKey("document_refs.id"), nullable=True, index=True
    )
    observed_at: Mapped[datetime] = mapped_column(DateTime, index=True)
    # 数值结果与文本结果至少存在一个(应用层校验);检验数值允许小数,用 Numeric 精确存储
    value_numeric: Mapped[float | None] = mapped_column(Numeric(18, 6), nullable=True)
    value_text: Mapped[str | None] = mapped_column(String(200), nullable=True)
    unit: Mapped[str | None] = mapped_column(String(50), nullable=True)
    reference_low: Mapped[float | None] = mapped_column(Numeric(18, 6), nullable=True)
    reference_high: Mapped[float | None] = mapped_column(Numeric(18, 6), nullable=True)
    reference_text: Mapped[str | None] = mapped_column(String(200), nullable=True)
    method: Mapped[str | None] = mapped_column(String(100), nullable=True)
    hospital_or_lab: Mapped[str | None] = mapped_column(String(200), nullable=True)
    source_page: Mapped[int | None] = mapped_column(Integer, nullable=True)
    source_snippet: Mapped[str | None] = mapped_column(Text, nullable=True)
    source_type: Mapped[str] = mapped_column(String(20), default="manual")
    is_confirmed: Mapped[bool] = mapped_column(Boolean, default=False)
    confirmed_at: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)


class ActionItem(Base, TimestampMixin):
    """后续待办。FHIR: Task(仅未来交换映射)。"""

    __tablename__ = "action_items"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    member_id: Mapped[str] = mapped_column(ForeignKey("family_members.id"), index=True)
    encounter_id: Mapped[str | None] = mapped_column(
        ForeignKey("encounters.id"), nullable=True, index=True
    )
    source_document_id: Mapped[str | None] = mapped_column(
        ForeignKey("document_refs.id"), nullable=True
    )
    action_type: Mapped[str] = mapped_column(String(30), default="other")
    # followup / exam / document / reimbursement / other
    title: Mapped[str] = mapped_column(String(300))
    instructions_text: Mapped[str | None] = mapped_column(Text, nullable=True)
    due_at: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)
    due_end: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)
    status: Mapped[str] = mapped_column(String(20), default="pending")
    # pending / done / cancelled
    source_page: Mapped[int | None] = mapped_column(Integer, nullable=True)
    source_snippet: Mapped[str | None] = mapped_column(Text, nullable=True)
    source_type: Mapped[str] = mapped_column(String(20), default="manual")
    is_confirmed: Mapped[bool] = mapped_column(Boolean, default=False)
    completed_at: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)


class Medication(Base, TimestampMixin):
    """用药记录。与 iOS MedicationRecord / 可移植备份 medications 对齐。"""

    __tablename__ = "medications"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    member_id: Mapped[str] = mapped_column(ForeignKey("family_members.id"), index=True)
    encounter_id: Mapped[str | None] = mapped_column(
        ForeignKey("encounters.id"), nullable=True, index=True
    )
    document_id: Mapped[str | None] = mapped_column(
        ForeignKey("document_refs.id"), nullable=True, index=True
    )
    drug_name: Mapped[str] = mapped_column(String(120))
    dosage: Mapped[str | None] = mapped_column(String(100), nullable=True)
    frequency: Mapped[str | None] = mapped_column(String(100), nullable=True)
    duration_text: Mapped[str | None] = mapped_column(String(100), nullable=True)
    start_date: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)
    is_active: Mapped[bool] = mapped_column(Boolean, default=True)
    notes: Mapped[str | None] = mapped_column(Text, nullable=True)
    source_snippet: Mapped[str | None] = mapped_column(Text, nullable=True)
    source_type: Mapped[str] = mapped_column(String(20), default="manual")
    is_confirmed: Mapped[bool] = mapped_column(Boolean, default=True)


class Expense(Base, TimestampMixin):
    """费用记录。金额一律整数分。FHIR: Invoice(候选)。"""

    __tablename__ = "expenses"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    encounter_id: Mapped[str | None] = mapped_column(
        ForeignKey("encounters.id"), nullable=True, index=True
    )
    document_id: Mapped[str | None] = mapped_column(
        ForeignKey("document_refs.id"), nullable=True, index=True
    )
    expense_date: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)
    currency: Mapped[str] = mapped_column(String(10), default="CNY")
    total_amount_cents: Mapped[int | None] = mapped_column(Integer, nullable=True)
    self_pay_amount_cents: Mapped[int | None] = mapped_column(Integer, nullable=True)
    insurance_paid_amount_cents: Mapped[int | None] = mapped_column(Integer, nullable=True)
    reimbursed_amount_cents: Mapped[int | None] = mapped_column(Integer, nullable=True)
    reimbursement_status: Mapped[str] = mapped_column(String(20), default="not_submitted")
    # not_submitted / processing / reimbursed / partial / not_required
    notes: Mapped[str | None] = mapped_column(Text, nullable=True)
    source_page: Mapped[int | None] = mapped_column(Integer, nullable=True)
    source_snippet: Mapped[str | None] = mapped_column(Text, nullable=True)
    source_type: Mapped[str] = mapped_column(String(20), default="manual")
    is_confirmed: Mapped[bool] = mapped_column(Boolean, default=False)


class AIProposal(Base):
    """AI 建议。首版建表但不调用任何 AI。FHIR: 无(内部审计实体)。"""

    __tablename__ = "ai_proposals"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    task_type: Mapped[str] = mapped_column(String(50))
    target_type: Mapped[str | None] = mapped_column(String(50), nullable=True)
    target_id: Mapped[str | None] = mapped_column(String(36), nullable=True)
    payload_json: Mapped[dict | None] = mapped_column(JSON, nullable=True)
    source_document_id: Mapped[str | None] = mapped_column(
        ForeignKey("document_refs.id"), nullable=True
    )
    source_page: Mapped[int | None] = mapped_column(Integer, nullable=True)
    source_snippet: Mapped[str | None] = mapped_column(Text, nullable=True)
    provider: Mapped[str | None] = mapped_column(String(50), nullable=True)
    model: Mapped[str | None] = mapped_column(String(100), nullable=True)
    prompt_version: Mapped[str | None] = mapped_column(String(20), nullable=True)
    status: Mapped[str] = mapped_column(String(20), default="pending")
    # pending / accepted / rejected
    created_at: Mapped[datetime] = mapped_column(DateTime, default=utcnow)
    reviewed_at: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)


class AnalysisRun(Base):
    """确定性医疗分析(规则 / MedMe)的执行记录,与 AI 提案分开。"""

    __tablename__ = "analysis_runs"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    document_id: Mapped[str] = mapped_column(ForeignKey("document_refs.id"), index=True)
    provider: Mapped[str] = mapped_column(String(20))  # rule / medme / other
    provider_version: Mapped[str | None] = mapped_column(String(100), nullable=True)
    analysis_profile: Mapped[str | None] = mapped_column(String(50), nullable=True)
    status: Mapped[str] = mapped_column(String(20), default="pending")
    output_json: Mapped[dict | None] = mapped_column(JSON, nullable=True)
    warnings_json: Mapped[list | None] = mapped_column(JSON, nullable=True)
    error_code: Mapped[str | None] = mapped_column(String(50), nullable=True)
    started_at: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)
    completed_at: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=utcnow)


class AuditEvent(Base):
    """最小审计事件;默认不记录病历正文、Token、密码。"""

    __tablename__ = "audit_events"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    event_type: Mapped[str] = mapped_column(String(50), index=True)
    target_type: Mapped[str | None] = mapped_column(String(50), nullable=True)
    target_id: Mapped[str | None] = mapped_column(String(36), nullable=True)
    detail_json: Mapped[dict | None] = mapped_column(JSON, nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=utcnow)


class AdminUser(Base):
    """本地管理员(单用户,不开放注册)。密码只存 Argon2 哈希。"""

    __tablename__ = "admin_users"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    password_hash: Mapped[str] = mapped_column(String(200))
    created_at: Mapped[datetime] = mapped_column(DateTime, default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime, default=utcnow, onupdate=utcnow)


class AuthSession(Base):
    """登录会话。Cookie 只存会话 ID;CSRF Token 与会话绑定。"""

    __tablename__ = "auth_sessions"

    id: Mapped[str] = mapped_column(String(64), primary_key=True)  # 随机 256bit
    csrf_token: Mapped[str] = mapped_column(String(64))
    created_at: Mapped[datetime] = mapped_column(DateTime, default=utcnow)
    expires_at: Mapped[datetime] = mapped_column(DateTime, index=True)
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)


class AppSetting(Base):
    """界面可修改的运行时配置(如 AI 接入);密钥仅存后端 SQLite,不返回前端明文。"""

    __tablename__ = "app_settings"

    key: Mapped[str] = mapped_column(String(50), primary_key=True)
    value_json: Mapped[dict] = mapped_column(JSON)
    updated_at: Mapped[datetime] = mapped_column(DateTime, default=utcnow, onupdate=utcnow)
