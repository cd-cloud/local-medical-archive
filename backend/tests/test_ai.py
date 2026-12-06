"""AI 接入测试:护栏、提案生成、确认/驳回、审计。不发起真实网络请求。"""
import io

import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.ai import AIProposalDraft, AIUnavailableError, NullAIProvider, get_ai_provider
from app.adapters.ai.openai_compat import OpenAICompatProvider, is_local_endpoint
from app.adapters.archive.fake import FakeAdapter
from app.config import Settings
from app.db import Base, get_db, make_engine
from app.deps import get_archive_adapter
from app.main import app
from app.services import ai as ai_svc

PASSWORD = "test-password-123"


class FakeAIProvider:
    provider_name = "fake-ai"

    def __init__(self, payload):
        self._payload = payload

    def propose(self, task_type, context, output_schema):
        return AIProposalDraft(task_type=task_type, payload=self._payload,
                               provider=self.provider_name, model="fake-1",
                               prompt_version="v1")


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


class TestPrompts:
    def test_prompts_substitute_text(self):
        """回归:提示词模板必须真正代入 OCR 文本(曾漏 f-string 导致模型收到字面 {text})。"""
        for task in ("document_classification", "encounter_summary",
                     "action_item_candidates"):
            prompt, _ = ai_svc.build_prompt(task, {"ocr_text": "肌酐 87 umol/L"})
            assert "{text}" not in prompt
            assert "肌酐 87" in prompt


class TestRemoteGuard:
    def test_remote_requires_explicit_allow(self):
        with pytest.raises(AIUnavailableError, match="AI_ALLOW_REMOTE"):
            OpenAICompatProvider(provider="kimi", base_url="", api_key="k",
                                 model="kimi-k2-0905-preview", allow_remote=False)

    def test_local_endpoint_no_remote_flag_needed(self):
        assert is_local_endpoint("http://localhost:11434/v1")
        assert is_local_endpoint("http://192.168.1.10:11434/v1")
        assert not is_local_endpoint("https://api.moonshot.cn/v1")
        p = OpenAICompatProvider(provider="custom", base_url="http://localhost:11434/v1",
                                 api_key="", model="qwen3:8b", allow_remote=False)
        assert p.provider_name == "custom"

    def test_kimi_preset_defaults(self):
        p = OpenAICompatProvider(provider="kimi", base_url="", api_key="k",
                                 model="", allow_remote=True)
        assert p._base_url == "https://api.moonshot.cn/v1"
        assert p._model  # 预设默认模型

    def test_disabled_returns_null(self):
        s = Settings(_env_file=None)
        assert isinstance(get_ai_provider(s), NullAIProvider)


class TestProposalFlow:
    def _setup(self, client):
        headers = login(client)
        member = client.post("/api/members", json={"display_name": "测试甲"},
                             headers=headers).json()
        enc = client.post("/api/encounters", headers=headers, json={
            "member_id": member["id"], "encounter_date": "2026-11-01"}).json()
        return headers, member, enc

    def test_summary_accept_writes_ai_confirmed(self, client):
        _, member, enc = self._setup(client)
        db = next(client.app.dependency_overrides[get_db]())
        provider = FakeAIProvider({"summary": "患者因高血压复诊,血压控制平稳。"})
        p = ai_svc.create_proposal(db, provider, task_type="encounter_summary",
                                   target_type="encounter", target_id=enc["id"],
                                   context={"ocr_text": "..."})
        assert p.status == "pending"
        assert p.provider == "fake-ai" and p.model == "fake-1"

        result = ai_svc.accept_proposal(db, p)
        assert result["updated"] == "encounter"
        from app.models import Encounter
        e = db.get(Encounter, enc["id"])
        assert e.summary_text == "患者因高血压复诊,血压控制平稳。"
        assert e.source_type == "mixed"  # 手工就诊 + AI 摘要 → mixed(见二轮审阅 #7)
        assert p.status == "accepted" and p.reviewed_at

        # 重复处理被拒
        with pytest.raises(ValueError):
            ai_svc.accept_proposal(db, p)

    def test_action_items_accept(self, client):
        _, member, enc = self._setup(client)
        db = next(client.app.dependency_overrides[get_db]())
        provider = FakeAIProvider({"items": [
            {"title": "3个月后复查肾功能", "action_type": "followup",
             "due_date": "2027-02-01", "source_snippet": "3个月后复查"},
            {"title": "", "action_type": "other"},  # 空标题被跳过
        ]})
        p = ai_svc.create_proposal(db, provider, task_type="action_item_candidates",
                                   target_type="encounter", target_id=enc["id"],
                                   context={"ocr_text": "..."})
        result = ai_svc.accept_proposal(db, p)
        assert result["titles"] == ["3个月后复查肾功能"]
        from app.models import ActionItem
        items = db.query(ActionItem).all()
        assert len(items) == 1
        assert items[0].source_type == "ai_confirmed"
        assert items[0].source_snippet == "3个月后复查"

    def test_reject(self, client):
        _, member, enc = self._setup(client)
        db = next(client.app.dependency_overrides[get_db]())
        provider = FakeAIProvider({"summary": "x"})
        p = ai_svc.create_proposal(db, provider, task_type="encounter_summary",
                                   target_type="encounter", target_id=enc["id"],
                                   context={"ocr_text": "..."})
        ai_svc.reject_proposal(db, p)
        assert p.status == "rejected"
        from app.models import Encounter
        assert db.get(Encounter, enc["id"]).summary_text is None  # 未写入

    def test_routes_require_enabled_ai(self, client):
        headers = login(client)
        member = client.post("/api/members", json={"display_name": "测试甲"},
                             headers=headers).json()
        r = client.post("/api/ai/proposals", headers=headers, json={
            "task_type": "encounter_summary", "target_type": "encounter",
            "target_id": "whatever"})
        assert r.status_code == 503  # AI 未启用

    def test_status_endpoint(self, client):
        headers = login(client)
        r = client.get("/api/ai/status", headers=headers)
        assert r.status_code == 200
        body = r.json()
        assert body["enabled"] is False
        assert "api_key" not in str(body).lower()

    def test_medication_extraction_and_encounter_draft_accept_idempotent(self, client):
        from app.models import Medication

        _, member, enc = self._setup(client)
        db = next(client.app.dependency_overrides[get_db]())
        doc_provider = FakeAIProvider({
            "document_type": "prescription",
            "medications": [
                {"name": " 阿莫西林胶囊 ", "dosage": "每次0.5g", "frequency": "每日3次 口服", "duration_text": "7天"},
                {"name": "   ", "dosage": "1片"},
                "not-a-dict",
            ],
        })
        cands = ai_svc.extract_document_candidates(doc_provider, "处方 OCR")
        meds = [c for c in cands if c["kind"] == "medication"]
        assert len(meds) == 1
        assert meds[0]["value"] == {
            "name": "阿莫西林胶囊", "dosage": "0.5g", "frequency": "每日3次 口服", "duration_text": "7天"
        }

        enc_provider = FakeAIProvider({
            "medications": [
                {"name": "盐酸二甲双胍缓释片", "dosage": "每次0.5g", "frequency": "每日2次 口服", "duration_text": "长期"},
                {"name": "盐酸二甲双胍缓释片", "dosage": "0.5g", "frequency": "每日2次 口服", "duration_text": "长期"},
            ],
        })
        p = ai_svc.create_proposal(
            db, enc_provider, task_type="encounter_organize_draft",
            target_type="encounter", target_id=enc["id"], context={"ocr_text": "处方"},
        )
        res = ai_svc.accept_proposal(db, p)
        assert res["added"] == 1
        rows = db.query(Medication).filter(Medication.encounter_id == enc["id"]).all()
        assert len(rows) == 1
        assert rows[0].member_id == member["id"] and rows[0].dosage == "0.5g"
        assert rows[0].source_type == "ai_confirmed" and rows[0].is_active is True

        p2 = ai_svc.create_proposal(
            db, enc_provider, task_type="encounter_organize_draft",
            target_type="encounter", target_id=enc["id"], context={"ocr_text": "处方"},
        )
        assert ai_svc.accept_proposal(db, p2)["added"] == 0
        assert db.query(Medication).count() == 1
        db.close()
