"""FHIR 映射测试:版本一致、核心实体齐全、映射不丢本地字段。"""
import pytest

from app.fhir import FIELD_MAPS, MAPPING_VERSION, RESOURCE_MAP, map_entity

EXPECTED = {
    "FamilyMember": "Patient",
    "Encounter": "Encounter",
    "Condition": "Condition",
    "Observation": "Observation",
    "DocumentRef": "DocumentReference",
    "ActionItem": "Task",
    "Expense": "Invoice",
}


def test_mapping_version_format():
    assert MAPPING_VERSION == "r4-local-v1"


@pytest.mark.parametrize("entity,resource", EXPECTED.items())
def test_core_entities_mapped(entity, resource):
    assert RESOURCE_MAP[entity] == resource
    result = map_entity(entity)
    assert result["mapping_version"] == MAPPING_VERSION
    assert result["disclaimer"]  # 必须声明不等同完整 FHIR 合规


def test_observation_mapping_preserves_source_and_confirmation():
    fields = FIELD_MAPS["Observation"]
    assert any("sourceSnippet" in v for v in fields.values())
    assert any("confirmed" in v for v in fields.values())


def test_expense_amount_uses_cents():
    fields = FIELD_MAPS["Expense"]
    assert "total_amount_cents" in fields  # 整数分存储,导出时才换算


def test_unknown_entity_raises():
    with pytest.raises(KeyError):
        map_entity("NotAnEntity")
