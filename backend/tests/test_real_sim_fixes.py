"""高仿真模拟修复回归:组合解析、OCR 单位归一、一键整理成就诊、字典防重。"""
import io

import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.analysis.base import DocumentReference, normalize_ocr_unit
from app.adapters.analysis.combined import CombinedMedicalAnalysisAdapter
from app.adapters.analysis.medme import MedMeAdapter
from app.adapters.archive.fake import FakeAdapter
from app.db import Base, get_db, make_engine
from app.deps import get_archive_adapter
from app.main import app

PASSWORD = "test-password-123"

LAB_LAYOUT_TEXT = """虚构市协和第一医院 检验报告单
报告日期:2026-11-20
序号 英文名称 中文名称 结果 提示 单位 参考范围
1 GLU 空腹血糖 8.72 ↑ mmol/L 3.9-6.1
2 HbA1c 糖化血红蛋白 7.8 ↑ % 4.0-6.0
14 Na 钠 140.2 mmol/L 137-147
"""
PHOTO_OCR_TEXT = """虚构市协和第一医院 检验报告单
报告日期:2026-11-20
白细胞计数 WBC 6.82 O^9/L 3.5-9.5
血红蛋白 Hb 128 g/L 115-150
"""
INVOICE_TEXT = """虚构市医疗门诊收费票据(电子)
开票日期:2026-11-20
医疗机构:虚构市协和第一医院
总费用:486.50 元
医保统筹支付:312.00 元
个人自付:174.50 元
"""


@pytest.fixture()
def ctx():
    engine = make_engine("sqlite:///:memory:", poolclass=StaticPool)
    Base.metadata.create_all(engine)
    TestingSession = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)

    def override_db():
        db = TestingSession()
        try:
            yield db
        finally:
            db.close()

    fake = FakeAdapter()
    app.dependency_overrides[get_db] = override_db
    app.dependency_overrides[get_archive_adapter] = lambda: fake
    with TestClient(app) as c:
        r = c.post("/api/auth/setup", json={"password": PASSWORD})
        c.headers["X-CSRF-Token"] = r.json()["csrf_token"]
        c.fake_adapter = fake  # type: ignore[attr-defined]
        yield c
    app.dependency_overrides.clear()


def _upload(ctx, member_id: str, content: bytes) -> dict:
    r = ctx.post("/api/documents/upload", params={"member_id": member_id},
                 files=[("files", ("a.pdf", io.BytesIO(content), "application/pdf"))])
    doc = r.json()["results"][0]["document"]
    ctx.post("/api/documents/sync")
    return doc


class TestCombinedAnalysis:
    def test_medme_plus_rules_extracts_labs_hospital_and_fills_units(self):
        from pathlib import Path

        bridge = Path("bridge/medme-parse/target/release/medme-parse-bridge")
        if not bridge.is_file():
            bridge = Path("../bridge/medme-parse/target/release/medme-parse-bridge")
        bridge_arg = str(bridge) if bridge.is_file() else None

        comb = CombinedMedicalAnalysisAdapter(MedMeAdapter(bridge_path=bridge_arg))
        res = comb.analyze_document(DocumentReference(document_id="d", ocr_text=LAB_LAYOUT_TEXT))
        assert res.provider == "medme+rules"
        kinds = [c.kind for c in res.candidates]
        assert "hospital" in kinds  # MedMe 不产医院,由规则补齐
        obs = [c for c in res.candidates if c.kind == "observation"]
        # 有 MedMe 桥接时归一为「糖化血红蛋白」,无桥接(CI)回退规则时为「HbA1c 糖化血红蛋白」
        hba1c = next((c.value for c in obs if "糖化血红蛋白" in c.value["name"]), None)
        assert hba1c is not None and hba1c["value_numeric"] == 7.8 and hba1c["unit"] == "%"
        na = next((c.value for c in obs if "钠" in c.value["name"]), None)
        if na is not None:
            assert na["unit"] == "mmol/L"

    def test_invoice_combines_total_self_pay_and_insurance_into_one_candidate(self, ctx, monkeypatch):
        ctx.fake_adapter.set_ocr_text  # noqa: B018
        m = ctx.post("/api/members", json={"display_name": "妈妈"}).json()
        doc = _upload(ctx, m["id"], b"inv")
        ctx.fake_adapter.set_ocr_text(doc["archive_document_id"], INVOICE_TEXT)
        # 强制走规则(组合解析器中的规则部分同样生效)
        from app.adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter
        from app.services import analysis as svc
        db = next(ctx.app.dependency_overrides[get_db]())
        from app.models import DocumentRef
        ref = db.get(DocumentRef, doc["id"])
        run = svc.run_analysis(db, ctx.fake_adapter, RuleBasedMedicalAnalysisAdapter(), ref)
        expenses = [i for i, c in enumerate(run.output_json["candidates"]) if c["kind"] == "expense"]
        assert len(expenses) == 1
        svc.confirm_candidate(db, run, expenses[0])
        type_idx = next(i for i, c in enumerate(run.output_json["candidates"]) if c["kind"] == "document_type")
        svc.confirm_candidate(db, run, type_idx)
        db.refresh(ref)
        exp = ctx.get("/api/expenses").json()[0]
        assert exp["total_amount_cents"] == 48650
        assert exp["self_pay_amount_cents"] == 17450
        assert exp["insurance_paid_amount_cents"] == 31200
        assert ref.document_type == "invoice"

    def test_ocr_unit_normalization(self):
        assert normalize_ocr_unit("O^9/L") == "10^9/L"
        assert normalize_ocr_unit("10°9/L") == "10^9/L"
        assert normalize_ocr_unit("1049/L") == "10^9/L"
        assert normalize_ocr_unit("umolML") == "umol/L"
        assert normalize_ocr_unit("LE", "红细胞计数") == "10^12/L"
        assert normalize_ocr_unit("12/L", "红细胞计数") == "10^12/L"
        assert normalize_ocr_unit("g/L") == "g/L"

    def test_rules_match_english_prefix_single_char_chinese_name(self):
        from app.adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter

        res = RuleBasedMedicalAnalysisAdapter().analyze_document(
            DocumentReference(document_id="d", ocr_text="14 Na 钠 140.2 mmol/L 137-147"))
        obs = [c for c in res.candidates if c.kind == "observation"]
        assert any(c.value["name"] == "Na 钠" and c.value["unit"] == "mmol/L" for c in obs)


class TestOneClickOrganize:
    def test_organize_creates_encounter_infers_fields_and_moves_derived(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "妈妈"}).json()
        d1 = _upload(ctx, m["id"], b"1")
        d2 = _upload(ctx, m["id"], b"2")
        ctx.patch(f"/api/documents/{d1['id']}", json={
            "document_date": "2026-11-20", "hospital": "虚构市协和第一医院"})
        ind = ctx.post("/api/indicators", json={"canonical_name": "糖化血红蛋白"}).json()
        ctx.post("/api/observations", json={
            "member_id": m["id"], "document_id": d2["id"], "indicator_id": ind["id"],
            "observed_at": "2026-11-20", "value_numeric": 7.8})

        r = ctx.post("/api/encounters/organize", json={
            "member_id": m["id"], "document_ids": [d1["id"], d2["id"]],
            "department": "内分泌科"})
        assert r.status_code == 201
        enc = r.json()["encounter"]
        assert enc["encounter_date"] == "2026-11-20"
        assert enc["hospital"] == "虚构市协和第一医院"
        summary = ctx.get(f"/api/encounters/{enc['id']}/summary").json()
        assert len(summary["documents"]) == 2
        assert len(summary["observations"]) == 1

    def test_organize_rejects_cross_member_docs(self, ctx):
        m1 = ctx.post("/api/members", json={"display_name": "甲"}).json()
        m2 = ctx.post("/api/members", json={"display_name": "乙"}).json()
        d1 = _upload(ctx, m2["id"], b"x")
        r = ctx.post("/api/encounters/organize", json={
            "member_id": m1["id"], "document_ids": [d1["id"]]})
        assert r.status_code == 400


class TestConfirmAll:
    def test_confirm_all_processes_valid_candidates_atomically(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "妈妈"}).json()
        doc = _upload(ctx, m["id"], b"lab-all")
        ctx.fake_adapter.set_ocr_text(
            doc["archive_document_id"],
            "虚构市协和第一医院 检验报告单\n报告日期:2026年11月20日\n肌酐 Cr 68.5 umol/L (41-81)\n")
        run = ctx.post(f"/api/documents/{doc['id']}/analyze").json()
        r = ctx.post(f"/api/analysis-runs/{run['id']}/confirm-all")
        assert r.status_code == 200
        body = r.json()
        assert body["ok"] is True
        assert body["confirmed_count"] >= 3
        assert len(ctx.get("/api/observations").json()) == 1
        # 幂等:再次全部确认不重复生成记录
        ctx.post(f"/api/analysis-runs/{run['id']}/confirm-all")
        assert len(ctx.get("/api/observations").json()) == 1


class TestDictionaryDeduplication:
    def test_duplicate_condition_indicator_and_category_reuse_existing(self, ctx):
        c1 = ctx.post("/api/conditions", json={"name": "2型糖尿病"}).json()
        c2 = ctx.post("/api/conditions", json={"name": " 2型糖尿病 "}).json()
        assert c1["id"] == c2["id"]
        assert len(ctx.get("/api/conditions").json()) == 1

        cat1 = ctx.post("/api/indicator-categories", json={"name": "血糖"}).json()
        cat2 = ctx.post("/api/indicator-categories", json={"name": "血糖"}).json()
        assert cat1["id"] == cat2["id"]

        i1 = ctx.post("/api/indicators", json={
            "canonical_name": "糖化血红蛋白", "aliases": ["HbA1c"]}).json()
        i2 = ctx.post("/api/indicators", json={
            "canonical_name": "糖化血红蛋白", "aliases": ["糖化"]}).json()
        assert i1["id"] == i2["id"]
        ind = next(i for i in ctx.get("/api/indicators").json() if i["id"] == i1["id"])
        assert ind["aliases"] == ["HbA1c", "糖化"]
