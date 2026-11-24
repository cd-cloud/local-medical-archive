"""易用性与部署修复回归:成员隔离、CRUD 补全、运行时 AI 配置、ZIP 备份导出。"""
import hashlib
import io
import json
import zipfile

import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.ai import AIProposalDraft
from app.adapters.archive.fake import FakeAdapter
from app.config import Settings, resolve_medme_bridge_path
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
        c.db_session = TestingSession  # type: ignore[attr-defined]
        yield c
    app.dependency_overrides.clear()


def _upload(client, member_id: str, name: str = "报告.pdf", content: bytes = b"%PDF-demo") -> dict:
    r = client.post(
        "/api/documents/upload",
        params={"member_id": member_id},
        files=[("files", (name, io.BytesIO(content), "application/pdf"))],
    )
    doc = r.json()["results"][0]["document"]
    client.post("/api/documents/sync")
    return doc


class TestHomeMemberIsolation:
    def test_home_counts_filtered_by_member(self, ctx):
        m1 = ctx.post("/api/members", json={"display_name": "甲"}).json()
        m2 = ctx.post("/api/members", json={"display_name": "乙"}).json()
        e1 = ctx.post("/api/encounters", json={
            "member_id": m1["id"], "encounter_date": "2026-05-01"}).json()
        e2 = ctx.post("/api/encounters", json={
            "member_id": m2["id"], "encounter_date": "2026-06-01"}).json()
        ctx.post("/api/expenses", json={
            "encounter_id": e1["id"], "expense_date": "2026-05-01", "total_amount_cents": 1000})
        ctx.post("/api/expenses", json={
            "encounter_id": e2["id"], "expense_date": "2026-06-01", "total_amount_cents": 5000})
        _upload(ctx, m1["id"], content=b"a1")
        _upload(ctx, m2["id"], content=b"b2")
        _upload(ctx, m2["id"], content=b"b3")

        h1 = ctx.get("/api/home", params={"member_id": m1["id"]}).json()
        assert h1["inbox_count"] == 1
        assert h1["year_expense"]["total_cents"] == 1000
        h2 = ctx.get("/api/home", params={"member_id": m2["id"]}).json()
        assert h2["inbox_count"] == 2
        assert h2["year_expense"]["total_cents"] == 5000


class TestDocumentsAndSummary:
    def test_summary_includes_indicator_name_and_link_id(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "甲"}).json()
        enc = ctx.post("/api/encounters", json={
            "member_id": m["id"], "encounter_date": "2026-05-01"}).json()
        ind = ctx.post("/api/indicators", json={"canonical_name": "肌酐"}).json()
        ctx.post("/api/observations", json={
            "member_id": m["id"], "encounter_id": enc["id"], "indicator_id": ind["id"],
            "observed_at": "2026-05-01", "value_numeric": 88, "unit": "umol/L"})
        cond = ctx.post("/api/conditions", json={"name": "高血压"}).json()
        ctx.post(f"/api/conditions/{cond['id']}/link", json={
            "target": "encounter", "target_id": enc["id"]})

        summary = ctx.get(f"/api/encounters/{enc['id']}/summary").json()
        assert summary["observations"][0]["indicator_name"] == "肌酐"
        assert summary["conditions"][0]["link_id"]
        r = ctx.delete(
            f"/api/conditions/links/{summary['conditions'][0]['link_id']}",
            params={"target": "encounter"})
        assert r.status_code == 200
        assert ctx.get(f"/api/encounters/{enc['id']}/summary").json()["conditions"] == []

    def test_document_metadata_update_ocr_and_delete(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "甲"}).json()
        doc = _upload(ctx, m["id"])
        ctx.fake_adapter.set_ocr_text(doc["archive_document_id"], "肌酐 88 umol/L")
        ocr = ctx.get(f"/api/documents/{doc['id']}/ocr").json()
        assert ocr["ocr_text"] == "肌酐 88 umol/L"

        r = ctx.patch(f"/api/documents/{doc['id']}", json={
            "title": "肾功能化验单", "hospital": "市一医院", "document_date": "2026-05-02"})
        assert r.status_code == 200
        assert r.json()["title"] == "肾功能化验单"
        assert r.json()["document_date"] == "2026-05-02"

        r = ctx.delete(f"/api/documents/{doc['id']}")
        assert r.status_code == 200
        assert ctx.get(f"/api/documents/{doc['id']}").status_code == 404

    def test_document_cross_member_assign_rejected(self, ctx):
        m1 = ctx.post("/api/members", json={"display_name": "甲"}).json()
        m2 = ctx.post("/api/members", json={"display_name": "乙"}).json()
        e2 = ctx.post("/api/encounters", json={"member_id": m2["id"]}).json()
        doc = _upload(ctx, m1["id"])
        r = ctx.patch(f"/api/documents/{doc['id']}", json={"encounter_id": e2["id"]})
        assert r.status_code == 400


class TestCrudEndpoints:
    def test_expense_todo_observation_edit_and_delete(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "甲"}).json()
        enc = ctx.post("/api/encounters", json={
            "member_id": m["id"], "encounter_date": "2026-05-01"}).json()
        exp = ctx.post("/api/expenses", json={
            "encounter_id": enc["id"], "total_amount_cents": 100}).json()
        r = ctx.patch(f"/api/expenses/{exp['id']}", json={
            "reimbursement_status": "reimbursed", "reimbursed_amount_cents": 80})
        assert r.json()["reimbursed_amount_cents"] == 80
        assert ctx.delete(f"/api/expenses/{exp['id']}").status_code == 200

        todo = ctx.post("/api/action-items", json={
            "member_id": m["id"], "title": "复查", "encounter_id": enc["id"]}).json()
        r = ctx.patch(f"/api/action-items/{todo['id']}", json={
            "member_id": m["id"], "title": "三个月后复查", "due_at": "2026-08-01"})
        assert r.json()["title"] == "三个月后复查"
        assert ctx.delete(f"/api/action-items/{todo['id']}").status_code == 200

        ind = ctx.post("/api/indicators", json={"canonical_name": "尿酸"}).json()
        obs = ctx.post("/api/observations", json={
            "member_id": m["id"], "indicator_id": ind["id"],
            "observed_at": "2026-05-01", "value_numeric": 350}).json()
        r = ctx.patch(f"/api/observations/{obs['id']}", json={
            "member_id": m["id"], "indicator_id": ind["id"],
            "observed_at": "2026-05-01", "value_numeric": 356, "unit": "umol/L"})
        assert r.json()["value_numeric"] == 356
        # 有记录时删除指标字典被拒
        assert ctx.delete(f"/api/indicators/{ind['id']}").status_code == 400
        assert ctx.delete(f"/api/observations/{obs['id']}").status_code == 200
        assert ctx.delete(f"/api/indicators/{ind['id']}").status_code == 200

    def test_unconfirmed_condition_links_filter_by_member(self, ctx):
        m1 = ctx.post("/api/members", json={"display_name": "甲"}).json()
        m2 = ctx.post("/api/members", json={"display_name": "乙"}).json()
        e1 = ctx.post("/api/encounters", json={"member_id": m1["id"]}).json()
        e2 = ctx.post("/api/encounters", json={"member_id": m2["id"]}).json()
        cond = ctx.post("/api/conditions", json={"name": "糖尿病"}).json()
        db = ctx.db_session()
        from app.models import EncounterCondition
        for eid in (e1["id"], e2["id"]):
            db.add(EncounterCondition(
                encounter_id=eid, condition_id=cond["id"], is_confirmed=False))
        db.commit()
        db.close()

        pending = ctx.get("/api/conditions/filters/unconfirmed",
                          params={"member_id": m1["id"]}).json()
        assert len(pending["pending_encounter_links"]) == 1
        link = pending["pending_encounter_links"][0]
        assert link["condition_name"] == "糖尿病"
        r = ctx.post(f"/api/conditions/links/{link['id']}/confirm",
                     params={"target": "encounter"})
        assert r.status_code == 200


class TestRuntimeAIConfig:
    def test_save_masks_key_and_rejects_unauthorized_remote(self, ctx):
        r = ctx.put("/api/ai/config", json={
            "enabled": True, "provider": "kimi", "api_key": "sk-secret-1234",
            "allow_remote": False})
        assert r.status_code == 400
        r = ctx.put("/api/ai/config", json={
            "enabled": True, "provider": "kimi", "api_key": "sk-secret-1234",
            "allow_remote": True})
        assert r.status_code == 200
        body = r.json()
        assert body["has_api_key"] is True
        assert "sk-secret-1234" not in json.dumps(body)
        assert ctx.get("/api/ai/status").json()["enabled"] is True
        assert ctx.get("/api/meta").json()["ai"]["enabled"] is True

    def test_test_connection_uses_provider_without_leaking_key(self, ctx, monkeypatch):
        ctx.put("/api/ai/config", json={
            "enabled": True, "provider": "custom",
            "base_url": "http://localhost:11434/v1", "model": "qwen3:8b"})
        from app.adapters.ai import openai_compat

        def fake_propose(self, task_type, context, output_schema):
            return AIProposalDraft(task_type=task_type, payload={"ok": True},
                                   provider=self.provider_name, model=self._model)

        monkeypatch.setattr(openai_compat.OpenAICompatProvider, "propose", fake_propose)
        r = ctx.post("/api/ai/test", json={
            "enabled": True, "provider": "custom",
            "base_url": "http://localhost:11434/v1", "model": "qwen3:8b"})
        assert r.status_code == 200
        assert r.json()["ok"] is True
        assert r.json()["model"] == "qwen3:8b"


class TestSystemAndBackup:
    def test_demo_seed_and_clear_with_foreign_keys(self, ctx):
        r = ctx.post("/api/system/demo", json={"action": "load"})
        assert r.json()["changed"] is True
        assert len(ctx.get("/api/indicators").json()) >= 20
        info = ctx.get("/api/system/info").json()
        assert info["demo_loaded"] is True
        r = ctx.post("/api/system/demo", json={"action": "clear"})
        assert r.json()["changed"] is True
        assert ctx.get("/api/system/info").json()["demo_loaded"] is False

    def test_zip_backup_contains_snapshot_originals_and_valid_checksums(self, ctx):
        m = ctx.post("/api/members", json={"display_name": "甲"}).json()
        payload = b"%PDF-unique-original-bytes"
        _upload(ctx, m["id"], name="检验单.pdf", content=payload)
        resp = ctx.get("/api/system/backup/export")
        assert resp.status_code == 200
        zf = zipfile.ZipFile(io.BytesIO(resp.content))
        names = zf.namelist()
        assert "assistant/app.db" in names
        assert "manifest.json" in names
        doc_entries = [n for n in names if n.startswith("documents/")]
        assert len(doc_entries) == 1
        assert zf.read(doc_entries[0]) == payload

        for line in zf.read("checksums.txt").decode().strip().splitlines():
            digest, rel = line.split("  ", 1)
            assert hashlib.sha256(zf.read(rel)).hexdigest() == digest


def test_medme_analysis_url_alias():
    s = Settings(_env_file=None, medme_bridge_path="", medme_analysis_url="/custom/bridge")
    assert resolve_medme_bridge_path(s) == "/custom/bridge"
    s2 = Settings(_env_file=None, medme_bridge_path="/explicit/bridge",
                  medme_analysis_url="/custom/bridge")
    assert resolve_medme_bridge_path(s2) == "/explicit/bridge"
