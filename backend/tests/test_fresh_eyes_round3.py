"""第三轮 fresh-eyes 修复回归:重复确认幂等、批量修改携带、金额容错、规则边界、重识别与元数据。"""
import io

import httpx
import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.analysis.base import DocumentReference
from app.adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter
from app.adapters.archive.base import ArchiveDocumentMeta
from app.adapters.archive.fake import FakeAdapter
from app.adapters.archive.paperless import PaperlessAdapter
from app.db import Base, get_db, make_engine
from app.deps import get_archive_adapter
from app.main import app

PASSWORD = "test-password-123"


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


def _upload_with_ocr(ctx, member_id: str, ocr_text: str) -> dict:
    r = ctx.post("/api/documents/upload", params={"member_id": member_id},
                 files=[("files", ("a.pdf", io.BytesIO(b"%PDF-abc"), "application/pdf"))])
    doc = r.json()["results"][0]["document"]
    ctx.post("/api/documents/sync")
    ctx.fake_adapter.set_ocr_text(doc["archive_document_id"], ocr_text)
    return doc


class TestIdempotentReanalyze:
    def test_reanalyze_and_confirm_all_does_not_duplicate_obs_or_expense(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "妈妈"}).json()
        doc = _upload_with_ocr(ctx, m["id"],
                               "门诊收费票据\n总费用:486.50 元\n个人自付:174.50 元\n肌酐 Cr 68.5 umol/L (41-81)\n")
        for _ in range(2):
            run = ctx.post(f"/api/documents/{doc['id']}/analyze").json()
            r = ctx.post(f"/api/analysis-runs/{run['id']}/confirm-all")
            assert r.status_code == 200
        assert len(ctx.get("/api/observations").json()) == 1
        expenses = ctx.get("/api/expenses").json()
        assert len(expenses) == 1
        assert expenses[0]["total_amount_cents"] == 48650
        assert expenses[0]["self_pay_amount_cents"] == 17450


class TestConfirmAllOverridesAndValidation:
    def test_confirm_all_applies_overrides_and_isolates_invalid_decimal(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "妈妈"}).json()
        doc = _upload_with_ocr(ctx, m["id"], "门诊收费票据\n总费用:486.50 元\n肌酐 Cr 68.5 umol/L (41-81)\n")
        run = ctx.post(f"/api/documents/{doc['id']}/analyze").json()
        cands = run["output"]["candidates"]
        exp_idx = next(i for i, c in enumerate(cands) if c["kind"] == "expense")
        obs_idx = next(i for i, c in enumerate(cands) if c["kind"] == "observation")

        # 单条非法金额返回 400 而非 500
        r = ctx.post(f"/api/analysis-runs/{run['id']}/confirm",
                     json={"candidate_index": exp_idx, "overrides": {"amount_yuan": "48,6"}})
        assert r.status_code == 400

        # 批量确认:携带前端修正后的指标名/数值,同时某条金额非法不影响指标入库
        r = ctx.post(f"/api/analysis-runs/{run['id']}/confirm-all", json={
            "overrides_by_index": {
                str(obs_idx): {"value_numeric": 70.5},
                str(exp_idx): {"amount_yuan": "48,6"},
            }})
        assert r.status_code == 200
        body = r.json()
        assert len(body["errors"]) == 1 and body["errors"][0]["index"] == exp_idx
        obs = ctx.get("/api/observations").json()
        assert len(obs) == 1 and obs[0]["value_numeric"] == 70.5

    def test_invalid_document_type_candidate_rejected(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "妈妈"}).json()
        doc = _upload_with_ocr(ctx, m["id"], "检验报告\n肌酐 Cr 68.5 umol/L (41-81)\n")
        run = ctx.post(f"/api/documents/{doc['id']}/analyze").json()
        idx = next(i for i, c in enumerate(run["output"]["candidates"]) if c["kind"] == "document_type")
        r = ctx.post(f"/api/analysis-runs/{run['id']}/confirm",
                     json={"candidate_index": idx, "overrides": {"document_type": "hacked"}})
        assert r.status_code == 400


class TestRulesBoundaries:
    def test_inpatient_invoice_classified_as_invoice(self):
        res = RuleBasedMedicalAnalysisAdapter().analyze_document(
            DocumentReference(document_id="x", ocr_text="某某医院 住院收费票据\n总费用:1200.00 元"))
        dt = next(c for c in res.candidates if c.kind == "document_type")
        assert dt.value["document_type"] == "invoice"

    def test_blood_pressure_ratio_not_extracted_as_bogus_unit(self):
        res = RuleBasedMedicalAnalysisAdapter().analyze_document(
            DocumentReference(document_id="x",
                              ocr_text="体格检查: BP 138/84mmHg, 血压 138/84mmHg\n血红蛋白 Hb 128 g/L (115-150)"))
        obs = {c.value["canonical_name"]: c.value for c in res.candidates if c.kind == "observation"}
        assert set(obs) == {"收缩压", "舒张压", "血红蛋白"}
        assert obs["收缩压"]["value_numeric"] == 138.0 and obs["收缩压"]["unit"] == "mmHg"
        assert obs["舒张压"]["value_numeric"] == 84.0 and obs["舒张压"]["unit"] == "mmHg"
        assert obs["血红蛋白"]["name"] == "血红蛋白 Hb"


class TestPaperlessReprocessAndMetadata:
    def test_reprocess_and_metadata_sync(self, ctx):
        requests: list[tuple[str, str, object]] = []

        def handler(request: httpx.Request) -> httpx.Response:
            if request.method == "POST":
                body = request.content.decode()
            else:
                body = str(request.url.params)
            requests.append((request.method, request.url.path, body))
            if request.url.path == "/api/correspondents/" and request.method == "GET":
                return httpx.Response(200, json={"results": [{"id": 7, "name": "市一医院"}]})
            if request.url.path == "/api/document_types/" and request.method == "GET":
                return httpx.Response(200, json={"results": []})
            if request.url.path == "/api/document_types/" and request.method == "POST":
                return httpx.Response(201, json={"id": 9})
            if request.url.path == "/api/documents/post_document/":
                return httpx.Response(200, json="task-xyz")
            if request.url.path == "/api/documents/bulk_edit/":
                return httpx.Response(200, json="OK")
            return httpx.Response(200, json={})

        adapter = PaperlessAdapter("http://paperless:8000", "t")
        adapter._client = httpx.Client(
            base_url="http://paperless:8000", transport=httpx.MockTransport(handler))
        adapter.upload_document(io.BytesIO(b"pdf"), "a.pdf", "application/pdf", ArchiveDocumentMeta(
            title="化验单", correspondent="市一医院", document_type="lab_report"))
        post_body = next(b for m, p, b in requests if p == "/api/documents/post_document/")
        assert 'name="correspondent"\r\n\r\n7' in post_body
        assert 'name="document_type"\r\n\r\n9' in post_body

        # 通过路由触发重新识别
        class ReprocessAdapter(FakeAdapter):
            def __init__(self):
                super().__init__()
                self.called = None

            def reprocess_document(self, document_id: str):
                self.called = document_id

        rp = ReprocessAdapter()
        ctx.app.dependency_overrides[get_archive_adapter] = lambda: rp
        m = ctx.post("/api/members", json={"display_name": "妈妈"}).json()
        doc = _upload_with_ocr(ctx, m["id"], "检验报告")
        r = ctx.post(f"/api/documents/{doc['id']}/reprocess-ocr")
        assert r.status_code == 200
        assert rp.called == doc["archive_document_id"]
