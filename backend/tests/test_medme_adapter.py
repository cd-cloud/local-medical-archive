"""MedMe 适配器回归测试(合成样本,PRD §14.2)。

需要桥接二进制:scripts/setup_medme.sh 构建。
运行: pytest -m medme
"""
import os
from pathlib import Path

import pytest

from app.adapters.analysis.base import DocumentReference
from app.adapters.analysis.medme import MedMeAdapter

BRIDGE = os.environ.get(
    "MEDME_BRIDGE",
    str(Path(__file__).resolve().parent.parent.parent
        / "bridge" / "medme-parse" / "target" / "release" / "medme-parse-bridge"),
)

pytestmark = pytest.mark.medme

LAB_TEXT = """虚构市第一人民医院 检验报告单
姓名:测试甲  报告日期:2026年11月1日
肌酐 Cr 87 umol/L 57-97
尿素氮 BUN 5.2 mmol/L 2.6-7.5
血红蛋白 Hb 138 g/L 130-175
"""

RX_TEXT = """虚构市第一人民医院 处方笺
就诊日期:2026年11月1日
临床诊断:慢性肾脏病2期;高血压
苯磺酸氨氯地平片 5mg 每日一次
"""


@pytest.fixture()
def adapter():
    a = MedMeAdapter(bridge_path=BRIDGE, version="9c9251d")
    if not a.healthcheck():
        pytest.skip("MedMe 桥接不存在,先运行 scripts/setup_medme.sh")
    return a


class TestMedMeAdapter:
    def test_healthcheck(self, adapter):
        assert adapter.healthcheck() is True

    def test_lab_candidates_with_source(self, adapter):
        result = adapter.analyze_document(DocumentReference(document_id="t", ocr_text=LAB_TEXT))
        assert result.status == "success"
        assert result.provider == "medme"
        obs = [c for c in result.candidates if c.kind == "observation"]
        names = [o.value["name"] for o in obs]
        assert "肌酐" in names
        cr = next(o for o in obs if o.value["name"] == "肌酐")
        assert cr.value["value_numeric"] == 87.0
        assert cr.value["reference_low"] == 57.0
        assert cr.value["loinc"] == "14682-9"
        assert cr.source.snippet  # 来源片段
        # 药品剂量行不得混入指标候选(M0 发现的限制)
        assert all(o.value.get("loinc") or o.value.get("reference_low") is not None
                   for o in obs)

    def test_prescription_conditions(self, adapter):
        result = adapter.analyze_document(DocumentReference(document_id="t", ocr_text=RX_TEXT))
        assert result.status == "success"
        conds = [c for c in result.candidates if c.kind == "condition_link"]
        names = [c.value["name"] for c in conds]
        assert any("慢性肾脏病" in n for n in names)

    def test_no_input_fails_gracefully(self, adapter):
        result = adapter.analyze_document(DocumentReference(document_id="t"))
        assert result.status == "failed"
        assert result.error_code == "no_input"

    def test_missing_bridge_fails_gracefully(self):
        a = MedMeAdapter(bridge_path="/nonexistent/bridge")
        assert a.healthcheck() is False
        result = a.analyze_document(DocumentReference(document_id="t", ocr_text="x"))
        assert result.status == "failed"
        assert result.error_code == "medme_not_available"
