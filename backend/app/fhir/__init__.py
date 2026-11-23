"""本地实体 → FHIR R4 的版本化映射。

首版只提供映射与测试,不宣称完整 FHIR 合规。
映射目的:保留本地 ID、来源、确认状态与扩展字段,降低未来迁移成本。
"""
from __future__ import annotations

MAPPING_VERSION = "r4-local-v1"

# 本地实体 → FHIR 候选资源
RESOURCE_MAP: dict[str, str] = {
    "FamilyMember": "Patient",
    "Encounter": "Encounter",
    "Condition": "Condition",
    "Observation": "Observation",
    "DocumentRef": "DocumentReference",
    "ActionItem": "Task",
    "Expense": "Invoice",
}

# 每个实体的核心字段映射(本地字段 → FHIR 路径)。
# 仅覆盖核心字段;本地扩展(确认状态、来源片段、整数分金额等)经 extension 保留。
FIELD_MAPS: dict[str, dict[str, str]] = {
    "FamilyMember": {
        "id": "Patient.id",
        "display_name": "Patient.name[0].text",
        "birth_year": "Patient.birthDate(仅年份)",
        "notes": "Patient.extension:notes",
    },
    "Encounter": {
        "id": "Encounter.id",
        "member_id": "Encounter.subject → Patient",
        "encounter_date": "Encounter.period.start",
        "hospital": "Encounter.serviceProvider.display",
        "department": "Encounter.location[0].location.display",
        "encounter_type": "Encounter.class.code(本地码表)",
        "diagnosis_text": "Encounter.diagnosis[0].condition.display",
        "summary_text": "Encounter.extension:summary",
        "source_type": "Encounter.extension:sourceType",
    },
    "Condition": {
        "id": "Condition.id",
        "name": "Condition.code.text",
        "parent_id": "Condition.category(本地层级,非编码)",
        "aliases": "Condition.code.coding[].display(别名)",
        "is_confirmed(link)": "Condition.verificationStatus",
    },
    "Observation": {
        "id": "Observation.id",
        "member_id": "Observation.subject → Patient",
        "indicator_id": "Observation.code.text(本地指标字典)",
        "observed_at": "Observation.effectiveDateTime",
        "value_numeric": "Observation.valueQuantity.value",
        "unit": "Observation.valueQuantity.unit",
        "value_text": "Observation.valueString",
        "reference_low": "Observation.referenceRange[0].low.value",
        "reference_high": "Observation.referenceRange[0].high.value",
        "reference_text": "Observation.referenceRange[0].text",
        "method": "Observation.method.text",
        "document_id": "Observation.extension:sourceDocument",
        "source_snippet": "Observation.extension:sourceSnippet",
        "is_confirmed": "Observation.extension:confirmed",
    },
    "DocumentRef": {
        "id": "DocumentReference.id",
        "archive_backend+archive_document_id": "DocumentReference.content[0].attachment.url(后端引用)",
        "title": "DocumentReference.description",
        "document_type": "DocumentReference.type.text",
        "document_date": "DocumentReference.date",
        "hospital": "DocumentReference.custodian.display",
        "sha256": "DocumentReference.content[0].attachment.hash",
        "mime_type": "DocumentReference.content[0].attachment.contentType",
        "member_id": "DocumentReference.subject → Patient",
    },
    "ActionItem": {
        "id": "Task.id",
        "member_id": "Task.for → Patient",
        "encounter_id": "Task.encounter",
        "title": "Task.description",
        "action_type": "Task.code.text(本地码表)",
        "due_at": "Task.restriction.period",
        "status": "Task.status(pending/completed/cancelled)",
        "is_confirmed": "Task.extension:confirmed",
    },
    "Expense": {
        "id": "Invoice.id",
        "encounter_id": "Invoice.context → Encounter",
        "document_id": "Invoice.extension:sourceDocument",
        "expense_date": "Invoice.date",
        "currency": "Invoice.totalCurrency",
        "total_amount_cents": "Invoice.totalNet.value(分→元换算在导出时进行)",
        "self_pay_amount_cents": "Invoice.extension:selfPay",
        "reimbursement_status": "Invoice.status(本地码表映射)",
        "is_confirmed": "Invoice.extension:confirmed",
    },
}


def map_entity(entity_name: str) -> dict:
    """返回实体的 FHIR 映射描述;未知实体抛出 KeyError。"""
    return {
        "mapping_version": MAPPING_VERSION,
        "entity": entity_name,
        "fhir_resource": RESOURCE_MAP[entity_name],
        "fields": FIELD_MAPS.get(entity_name, {}),
        "disclaimer": "本地映射,不等同于完整 FHIR 合规;对接外部系统前须做字段语义验证。",
    }
