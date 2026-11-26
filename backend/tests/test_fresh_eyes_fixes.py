"""Fresh-eyes 审查修复回归:密钥隔离、FK 清理、派生记录迁移、判重、时区、汇总与解析。"""
import io
from datetime import datetime

import httpx
import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.ai.openai_compat import OpenAICompatProvider
from app.adapters.analysis.base import DocumentReference
from app.adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter
from app.adapters.archive.base import ArchiveUnavailableError
from app.adapters.archive.fake import FakeAdapter
from app.adapters.archive.paperless import PaperlessAdapter, escape_whoosh_query
from app.db import Base, get_db, make_engine
from app.deps import get_archive_adapter
from app.main import app
from app.services import runtime_config
from app.validation import local_now, local_today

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
        c.db_session = TestingSession  # type: ignore[attr-defined]
        yield c
    app.dependency_overrides.clear()


def _upload(ctx, member_id: str, encounter_id: str | None = None, content: bytes = b"%PDF-1") -> dict:
    params = {"member_id": member_id}
    if encounter_id:
        params["encounter_id"] = encounter_id
    r = ctx.post("/api/documents/upload", params=params,
                 files=[("files", ("报告.pdf", io.BytesIO(content), "application/pdf"))])
    doc = r.json()["results"][0]["document"]
    ctx.post("/api/documents/sync")
    return doc


class TestSecurityFixes:
    def test_switching_ai_provider_never_reuses_old_key(self, ctx):
        ctx.put("/api/ai/config", json={
            "enabled": True, "provider": "kimi", "api_key": "sk-kimi-secret-9999",
            "allow_remote": True})
        # 切换到 openai 不填新 Key -> 明确拒绝,不静默沿用旧 Key
        r = ctx.put("/api/ai/config", json={
            "enabled": True, "provider": "openai", "allow_remote": True})
        assert r.status_code == 400
        assert "API Key" in r.json()["detail"]
        # 测试连接也不允许把旧 Key 发往新端点
        captured = {}

        def fake_post(url, headers=None, json=None, timeout=None):
            captured["auth"] = headers.get("Authorization")
            return httpx.Response(401, request=httpx.Request("POST", url))

        import app.adapters.ai.openai_compat as oc
        orig = oc.httpx.post
        oc.httpx.post = fake_post
        try:
            ctx.post("/api/ai/test", json={
                "enabled": True, "provider": "openai", "allow_remote": True})
            assert captured.get("auth") in (None, "Bearer ")
        finally:
            oc.httpx.post = orig

    def test_switching_ai_base_url_clears_key_for_local_endpoint(self, ctx):
        ctx.put("/api/ai/config", json={
            "enabled": True, "provider": "custom",
            "base_url": "http://192.168.1.10:11434/v1",
            "api_key": "local-key-a", "model": "qwen3:8b"})
        ctx.put("/api/ai/config", json={
            "enabled": True, "provider": "custom",
            "base_url": "http://192.168.1.20:11434/v1", "model": "qwen3:8b"})
        db = ctx.db_session()
        assert runtime_config.get_effective_ai_config(db)["api_key"] == ""
        db.close()

    def test_delete_document_detaches_reverse_source_links(self, ctx):
        from app.models import EncounterCondition

        m = ctx.post("/api/members", json={"display_name": "甲"}).json()
        enc = ctx.post("/api/encounters", json={"member_id": m["id"]}).json()
        doc = _upload(ctx, m["id"])
        cond = ctx.post("/api/conditions", json={"name": "高血压"}).json()
        ctx.post(f"/api/conditions/{cond['id']}/link", json={
            "target": "encounter", "target_id": enc["id"], "source_document_id": doc["id"]})
        r = ctx.delete(f"/api/documents/{doc['id']}")
        assert r.status_code == 200
        db = ctx.db_session()
        link = db.query(EncounterCondition).first()
        assert link.source_document_id is None
        db.close()


class TestDerivedRecordsFollowDocument:
    def test_split_and_unassign_move_observations_and_expenses(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "甲"}).json()
        e1 = ctx.post("/api/encounters", json={
            "member_id": m["id"], "encounter_date": "2026-05-01"}).json()
        doc = _upload(ctx, m["id"], e1["id"])
        ind = ctx.post("/api/indicators", json={"canonical_name": "肌酐"}).json()
        ctx.post("/api/observations", json={
            "member_id": m["id"], "encounter_id": e1["id"], "document_id": doc["id"],
            "indicator_id": ind["id"], "observed_at": "2026-05-01", "value_numeric": 88})
        ctx.post("/api/expenses", json={
            "encounter_id": e1["id"], "document_id": doc["id"], "total_amount_cents": 100})

        sp = ctx.post(f"/api/encounters/{e1['id']}/split",
                      json={"document_ids": [doc["id"]]}).json()
        e2 = sp["new_encounter"]["id"]
        assert len(ctx.get(f"/api/encounters/{e1['id']}/summary").json()["observations"]) == 0
        s2 = ctx.get(f"/api/encounters/{e2}/summary").json()
        assert len(s2["observations"]) == 1
        assert s2["expense_overview"]["total_cents"] == 100

        # 移回收件箱时,派生记录一并脱离就诊
        ctx.patch(f"/api/documents/{doc['id']}", json={"encounter_id": None})
        assert len(ctx.get(f"/api/encounters/{e2}/summary").json()["observations"]) == 0


class TestPaperlessContractFixes:
    def test_whoosh_escaping(self):
        assert escape_whoosh_query('肌酐(血) "Cr" *') == '肌酐\\(血\\) \\"Cr\\" \\*'

    def test_unexpected_400_raises_domain_error_not_raw_http_error(self):
        def handler(request):
            return httpx.Response(400, json={"error": "bad query"})

        adapter = PaperlessAdapter("http://paperless:8000", "t")
        adapter._client = httpx.Client(
            base_url="http://paperless:8000", transport=httpx.MockTransport(handler))
        with pytest.raises(ArchiveUnavailableError):
            adapter.search_documents("(")

    def test_duplicate_failure_parses_existing_pk_and_reconciles(self, ctx):
        def handler(request):
            if request.url.path == "/api/tasks/":
                return httpx.Response(200, json={"results": [{
                    "status": "FAILURE",
                    "result": "x.pdf: Not consuming x.pdf: It is a duplicate of 报告 (#42).",
                }]})
            return httpx.Response(200, json={"id": 42, "content": "ocr", "checksum": "abc"})

        adapter = PaperlessAdapter("http://paperless:8000", "t")
        adapter._client = httpx.Client(
            base_url="http://paperless:8000", transport=httpx.MockTransport(handler))
        st = adapter.get_task_status("task-1")
        assert st.state == "failure" and st.duplicate_of == "42"

        # 本地无该原件引用时,直接认领已有原件,不进入 failed_needs_reupload
        m = ctx.post("/api/members", json={"display_name": "甲"}).json()
        db = ctx.db_session()
        from app.models import DocumentRef
        from app.services import ingest
        ref = DocumentRef(
            archive_backend="paperless", archive_task_id="task-1", member_id=m["id"],
            sha256="abc", ingest_status="uploaded")
        db.add(ref)
        db.commit()
        ingest.sync_pending(db, adapter)
        assert ref.ingest_status == "consumed"
        assert ref.archive_document_id == "42"
        db.close()


class TestTimezoneAndSummary:
    def test_local_today_respects_app_timezone(self, monkeypatch):
        from app.config import get_settings

        monkeypatch.setenv("APP_TIMEZONE", "Asia/Shanghai")
        get_settings.cache_clear()
        try:
            now = local_now()
            assert now.tzinfo is not None
            assert now.utcoffset().total_seconds() == 8 * 3600
            assert local_today() == now.date()
        finally:
            monkeypatch.undo()
            get_settings.cache_clear()

    def test_summary_readable_encounter_and_per_condition_rollup(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "甲"}).json()
        enc = ctx.post("/api/encounters", json={
            "member_id": m["id"], "encounter_date": "2026-05-01",
            "hospital": "市一医院", "department": "肾内科"}).json()
        ctx.post("/api/expenses", json={
            "encounter_id": enc["id"], "total_amount_cents": 500})
        for name in ("高血压", "慢性肾脏病"):
            c = ctx.post("/api/conditions", json={"name": name}).json()
            ctx.post(f"/api/conditions/{c['id']}/link", json={
                "target": "encounter", "target_id": enc["id"]})

        by_enc = ctx.get("/api/expenses/summary", params={"group_by": "encounter"}).json()
        assert by_enc["groups"][0]["key"] == "2026-05-01 市一医院 肾内科"
        by_cond = ctx.get("/api/expenses/summary", params={"group_by": "condition"}).json()
        conds = {g["key"]: g["total_cents"] for g in by_cond["groups"]}
        assert conds == {"高血压": 500, "慢性肾脏病": 500}


class TestRulesAndSearchFixes:
    def test_rules_parse_ref_range_negative_inequality_and_english_name(self):
        text = (
            "检验报告\n"
            "肌酐 Cr 87 umol/L (57-97)\n"
            "WBC 6.5 10^9/L (3.5-9.5)\n"
            "促甲状腺激素 TSH <0.01 mIU/L (0.27-4.2)\n"
            "血红蛋白 Hb -0.5 g/L (130-175)\n"
        )
        res = RuleBasedMedicalAnalysisAdapter().analyze_document(
            DocumentReference(document_id="d", ocr_text=text))
        obs = {c.value["name"]: c.value for c in res.candidates if c.kind == "observation"}
        assert obs["肌酐 Cr"]["reference_low"] == 57.0
        assert obs["肌酐 Cr"]["reference_high"] == 97.0
        assert obs["WBC"]["value_numeric"] == 6.5
        assert obs["促甲状腺激素 TSH"]["value_text"] == "<0.01"
        assert obs["血红蛋白 Hb"]["value_numeric"] == -0.5

    def test_structured_search_filters_document_date_inclusively(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "甲"}).json()
        d1 = _upload(ctx, m["id"], content=b"jan")
        d2 = _upload(ctx, m["id"], content=b"mar")
        ctx.patch(f"/api/documents/{d1['id']}", json={"document_date": "2026-01-15"})
        ctx.patch(f"/api/documents/{d2['id']}", json={"document_date": "2026-03-15"})
        # 指标带时间时,结束日期当天也应包含
        ind = ctx.post("/api/indicators", json={"canonical_name": "尿酸"}).json()
        db = ctx.db_session()
        from app.models import Observation
        db.add(Observation(
            member_id=m["id"], indicator_id=ind["id"],
            observed_at=datetime(2026, 1, 15, 14, 30), value_numeric=300, is_confirmed=True))
        db.commit()
        db.close()

        r = ctx.get("/api/search", params={
            "date_from": "2026-01-01", "date_to": "2026-01-15"}).json()
        docs = r["structured"]["documents"]
        assert len(docs) == 1 and docs[0]["id"] == d1["id"]
        assert len(r["structured"]["observations"]) == 1
