"""第二轮审阅回归测试:AI 护栏、配置拒绝路径、组合校验、跨成员一致性。"""
import io

import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.ai import AIUnavailableError
from app.adapters.ai.openai_compat import OpenAICompatProvider, is_local_endpoint
from app.adapters.archive.fake import FakeAdapter
from app.db import Base, get_db, make_engine
from app.deps import get_archive_adapter
from app.main import app
from app.services import ai as ai_svc

PASSWORD = "test-password-123"


@pytest.fixture()
def client():
    engine = make_engine("sqlite:///:memory:", poolclass=StaticPool)
    Base.metadata.create_all(engine)
    TestingSession = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)

    def override_db():
        db = TestingSession()
        try:
            yield db
        finally:
            db.close()

    app.dependency_overrides[get_db] = override_db
    app.dependency_overrides[get_archive_adapter] = lambda: FakeAdapter()
    with TestClient(app) as c:
        yield c
    app.dependency_overrides.clear()


def login(client) -> dict:
    r = client.post("/api/auth/setup", json={"password": PASSWORD})
    return {"X-CSRF-Token": r.json()["csrf_token"]}


class TestLocalEndpointGuard:
    def test_public_172_is_remote(self):
        """🔴 172.16/12 之外(如 172.105.x)是公网,不得误判为内网。"""
        assert is_local_endpoint("http://172.16.0.1/v1")
        assert is_local_endpoint("http://172.31.255.1/v1")
        assert not is_local_endpoint("http://172.105.10.20/v1")
        assert not is_local_endpoint("http://172.15.0.1/v1")
        assert is_local_endpoint("http://192.168.1.2/v1")
        assert is_local_endpoint("http://10.0.0.2/v1")
        assert not is_local_endpoint("https://api.moonshot.cn/v1")

    def test_guard_rejection_gives_503_not_500(self, client, monkeypatch):
        """🔴 护栏拒绝时 status/meta/proposals 不得 500。"""
        from app.config import get_settings

        get_settings.cache_clear()
        monkeypatch.setenv("AI_ENABLED", "true")
        monkeypatch.setenv("AI_PROVIDER", "kimi")
        monkeypatch.setenv("AI_API_KEY", "k")
        monkeypatch.setenv("AI_ALLOW_REMOTE", "false")
        get_settings.cache_clear()
        try:
            headers = login(client)
            r = client.get("/api/ai/status", headers=headers)
            assert r.status_code == 200
            assert r.json()["enabled"] is False
            assert "AI_ALLOW_REMOTE" in r.json()["error"]
            r = client.get("/api/meta")
            assert r.status_code == 200
            r = client.post("/api/ai/proposals", headers=headers, json={
                "task_type": "encounter_summary", "target_type": "encounter",
                "target_id": "x"})
            assert r.status_code == 503
        finally:
            monkeypatch.undo()
            get_settings.cache_clear()


class TestProposalCombos:
    def test_invalid_combo_rejected(self, client):
        """🔴 待办候选不允许 document 目标。"""
        headers = login(client)
        member = client.post("/api/members", json={"display_name": "测试甲"},
                             headers=headers).json()
        r = client.post("/api/documents/upload", params={"member_id": member["id"]},
                        files=[("files", ("虚构.pdf", io.BytesIO(b"x"), "application/pdf"))],
                        headers=headers)
        doc = r.json()["results"][0]["document"]
        # AI 未启用时应先 503;启用状态下组合校验为 400——此处直接测服务层
        db = next(client.app.dependency_overrides[get_db]())
        from app.models import AIProposal
        p = AIProposal(task_type="action_item_candidates", target_type="document",
                       target_id=doc["id"], payload_json={"items": [{"title": "x"}]},
                       provider="fake", status="pending")
        db.add(p)
        db.commit()
        with pytest.raises(ValueError, match="只能关联就诊"):
            ai_svc.accept_proposal(db, p)

    def test_document_type_whitelist(self, client):
        """🟡 AI 输出的单据类型必须在白名单内。"""
        headers = login(client)
        member = client.post("/api/members", json={"display_name": "测试甲"},
                             headers=headers).json()
        r = client.post("/api/documents/upload", params={"member_id": member["id"]},
                        files=[("files", ("虚构.pdf", io.BytesIO(b"x"), "application/pdf"))],
                        headers=headers)
        doc = r.json()["results"][0]["document"]
        db = next(client.app.dependency_overrides[get_db]())
        from app.models import AIProposal
        p = AIProposal(task_type="document_classification", target_type="document",
                       target_id=doc["id"], payload_json={"document_type": "任意字符串"},
                       provider="fake", status="pending")
        db.add(p)
        db.commit()
        with pytest.raises(ValueError, match="非法单据类型"):
            ai_svc.accept_proposal(db, p)


class TestCrossMemberConsistency:
    def _two_members(self, client, headers):
        m1 = client.post("/api/members", json={"display_name": "甲"}, headers=headers).json()
        m2 = client.post("/api/members", json={"display_name": "乙"}, headers=headers).json()
        return m1, m2

    def test_merge_cross_member_rejected(self, client):
        headers = login(client)
        m1, m2 = self._two_members(client, headers)
        e1 = client.post("/api/encounters", headers=headers, json={
            "member_id": m1["id"], "encounter_date": "2026-11-01"}).json()
        e2 = client.post("/api/encounters", headers=headers, json={
            "member_id": m2["id"], "encounter_date": "2026-11-02"}).json()
        r = client.post(f"/api/encounters/{e1['id']}/merge", headers=headers,
                        json={"source_encounter_id": e2["id"]})
        assert r.status_code == 400
        assert "不同成员" in r.json()["detail"]

    def test_move_encounter_syncs_all_member_fields(self, client):
        headers = login(client)
        m1, m2 = self._two_members(client, headers)
        enc = client.post("/api/encounters", headers=headers, json={
            "member_id": m1["id"], "encounter_date": "2026-11-01"}).json()
        client.post("/api/action-items", headers=headers, json={
            "member_id": m1["id"], "encounter_id": enc["id"], "title": "复诊"})
        # 移动到乙
        client.patch(f"/api/encounters/{enc['id']}", headers=headers, json={
            "member_id": m2["id"], "encounter_date": "2026-11-01"})
        todos = client.get("/api/action-items", params={"member_id": m2["id"]}).json()
        assert len(todos) == 1
        assert client.get("/api/action-items", params={"member_id": m1["id"]}).json() == []

    def test_assign_doc_to_nonexistent_encounter_400(self, client):
        headers = login(client)
        member = client.post("/api/members", json={"display_name": "甲"}, headers=headers).json()
        r = client.post("/api/documents/upload", params={"member_id": member["id"]},
                        files=[("files", ("虚构.pdf", io.BytesIO(b"x"), "application/pdf"))],
                        headers=headers)
        doc = r.json()["results"][0]["document"]
        r = client.patch(f"/api/documents/{doc['id']}", headers=headers,
                         json={"encounter_id": "no-such-encounter"})
        assert r.status_code == 400

    def test_unassigned_doc_backfills_member(self, client):
        headers = login(client)
        member = client.post("/api/members", json={"display_name": "甲"}, headers=headers).json()
        enc = client.post("/api/encounters", headers=headers, json={
            "member_id": member["id"], "encounter_date": "2026-11-01"}).json()
        # 无成员上传
        r = client.post("/api/documents/upload",
                        files=[("files", ("虚构.pdf", io.BytesIO(b"x"), "application/pdf"))],
                        headers=headers)
        doc = r.json()["results"][0]["document"]
        assert doc["member_id"] is None
        r = client.patch(f"/api/documents/{doc['id']}", headers=headers,
                         json={"encounter_id": enc["id"]})
        assert r.json()["member_id"] == member["id"]


class TestSummarySourceType:
    def test_manual_encounter_becomes_mixed_after_ai_summary(self, client):
        """🟡 手工就诊被 AI 摘要确认后标 mixed,手工诊断不被误标为 AI。"""
        headers = login(client)
        member = client.post("/api/members", json={"display_name": "甲"}, headers=headers).json()
        enc = client.post("/api/encounters", headers=headers, json={
            "member_id": member["id"], "encounter_date": "2026-11-01",
            "diagnosis_text": "手工诊断"}).json()
        db = next(client.app.dependency_overrides[get_db]())
        from app.models import AIProposal
        p = AIProposal(task_type="encounter_summary", target_type="encounter",
                       target_id=enc["id"], payload_json={"summary": "AI 摘要"},
                       provider="fake", status="pending")
        db.add(p)
        db.commit()
        ai_svc.accept_proposal(db, p)
        from app.models import Encounter
        e = db.get(Encounter, enc["id"])
        assert e.source_type == "mixed"
        assert e.summary_text == "AI 摘要"
