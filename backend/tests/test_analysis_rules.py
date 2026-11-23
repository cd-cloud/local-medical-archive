"""规则分析兜底与来源定位测试。"""
from app.adapters.analysis.base import DocumentReference
from app.adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter

LAB_TEXT = """虚构市第一人民医院 检验报告单(虚构演示)
姓名:测试甲  科室:肾内科  报告日期:2026年11月1日
肌酐 Cr 87 umol/L (57-97)
尿素氮 BUN 5.2 mmol/L (2.6-7.5)
"""


def make_adapter():
    return RuleBasedMedicalAnalysisAdapter()


def test_healthcheck():
    assert make_adapter().healthcheck() is True


def test_extracts_document_type_with_source():
    result = make_adapter().analyze_document(
        DocumentReference(document_id="d1", ocr_text=LAB_TEXT)
    )
    assert result.status == "success"
    doc_types = [c for c in result.candidates if c.kind == "document_type"]
    assert doc_types and doc_types[0].value["document_type"] == "lab_report"
    assert doc_types[0].source.snippet  # 必须保留来源片段
    assert doc_types[0].provider == "rule"


def test_extracts_date_and_hospital():
    result = make_adapter().analyze_document(
        DocumentReference(document_id="d1", ocr_text=LAB_TEXT)
    )
    kinds = {c.kind: c for c in result.candidates}
    assert kinds["date"].value["date"] == "2026-11-01"
    assert "虚构市第一人民医院" in kinds["hospital"].value["hospital"]


def test_extracts_observations_as_unconfirmed_candidates():
    result = make_adapter().analyze_document(
        DocumentReference(document_id="d1", ocr_text=LAB_TEXT)
    )
    obs = [c for c in result.candidates if c.kind == "observation"]
    names = [o.value["name"] for o in obs]
    assert any("肌酐" in n for n in names)
    creatinine = next(o for o in obs if "肌酐" in o.value["name"])
    assert creatinine.value["value_numeric"] == 87.0
    assert creatinine.value["unit"] == "umol/L"
    # 候选一律非确认;确认状态由业务层管理
    assert all(c.provider == "rule" for c in obs)


def test_empty_ocr_text_fails_gracefully():
    result = make_adapter().analyze_document(DocumentReference(document_id="d1", ocr_text=""))
    assert result.status == "failed"
    assert result.error_code == "no_ocr_text"
    assert result.warnings  # 提示可手工整理


def test_run_lookup():
    adapter = make_adapter()
    result = adapter.analyze_document(DocumentReference(document_id="d1", ocr_text=LAB_TEXT))
    fetched = adapter.get_analysis_result(result.run_id)
    assert fetched.run_id == result.run_id
    missing = adapter.get_analysis_result("no-such-run")
    assert missing.status == "failed"
