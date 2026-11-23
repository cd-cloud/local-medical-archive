"""M4 安全测试:登录限流、修改密码、候选驳回、AI 隔离。"""
import pytest
from fastapi.testclient import TestClient
from app.db import make_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.archive.fake import FakeAdapter
from app.db import Base, get_db
from app.deps import get_archive_adapter
from app.main import app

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
    fake = FakeAdapter()
    app.dependency_overrides[get_archive_adapter] = lambda: fake
    with TestClient(app) as c:
        c.fake_adapter = fake  # type: ignore[attr-defined]
        yield c
    app.dependency_overrides.clear()


def login(client) -> dict:
    r = client.post("/api/auth/setup", json={"password": PASSWORD})
    return {"X-CSRF-Token": r.json()["csrf_token"]}


class TestLoginSecurity:
    def test_lockout_after_failures(self, client):
        login(client)
        for _ in range(5):
            client.post("/api/auth/login", json={"password": "wrong-password"})
        r = client.post("/api/auth/login", json={"password": PASSWORD})
        assert r.status_code == 429  # 锁定后正确密码也暂时拒绝

    def test_change_password(self, client):
        headers = login(client)
        r = client.post("/api/auth/change-password", headers=headers,
                        json={"old_password": PASSWORD, "new_password": "new-password-456"})
        assert r.status_code == 200
        client.post("/api/auth/logout", headers=headers)
        assert client.post("/api/auth/login",
                           json={"password": PASSWORD}).status_code == 401
        assert client.post("/api/auth/login",
                           json={"password": "new-password-456"}).status_code == 200

    def test_change_password_wrong_old(self, client):
        headers = login(client)
        r = client.post("/api/auth/change-password", headers=headers,
                        json={"old_password": "wrong", "new_password": "new-password-456"})
        assert r.status_code == 400


class TestCandidateRejection:
    def test_reject_records_without_writing(self, client):
        headers = login(client)
        member = client.post("/api/members", json={"display_name": "测试甲"},
                             headers=headers).json()
        import io

        r = client.post("/api/documents/upload", params={"member_id": member["id"]},
                        files=[("files", ("虚构.pdf", io.BytesIO(b"x"), "application/pdf"))],
                        headers=headers)
        doc = r.json()["results"][0]["document"]
        client.post("/api/documents/sync", headers=headers)
        # 提供 OCR 文本,确保产生真实候选
        doc = client.get("/api/documents", params={"member_id": member["id"]}).json()[0]
        client.fake_adapter.set_ocr_text(
            doc["archive_document_id"],
            "虚构市第一人民医院 检验报告单\n报告日期:2026年11月1日\n肌酐 Cr 87 umol/L (57-97)\n",
        )
        run = client.post(f"/api/documents/{doc['id']}/analyze", headers=headers).json()
        assert run["output"]["candidates"], "应有候选"
        r = client.post(f"/api/analysis-runs/{run['id']}/reject",
                        json={"candidate_index": 0}, headers=headers)
        assert r.status_code == 200
        assert r.json()["rejected_indices"] == [0]
        # 驳回不产生任何正式记录
        assert client.get("/api/observations").json() == []
        # 已驳回的候选不能再确认
        r = client.post(f"/api/analysis-runs/{run['id']}/confirm",
                        json={"candidate_index": 0}, headers=headers)
        assert r.status_code == 400

    def test_confirm_is_idempotent(self, client):
        headers = login(client)
        member = client.post("/api/members", json={"display_name": "测试甲"},
                             headers=headers).json()
        import io

        r = client.post("/api/documents/upload", params={"member_id": member["id"]},
                        files=[("files", ("虚构.pdf", io.BytesIO(b"x"), "application/pdf"))],
                        headers=headers)
        doc = r.json()["results"][0]["document"]
        client.post("/api/documents/sync", headers=headers)
        doc = client.get("/api/documents", params={"member_id": member["id"]}).json()[0]
        client.fake_adapter.set_ocr_text(
            doc["archive_document_id"],
            "虚构市第一人民医院 检验报告单\n报告日期:2026年11月1日\n肌酐 Cr 87 umol/L (57-97)\n",
        )
        run = client.post(f"/api/documents/{doc['id']}/analyze", headers=headers).json()
        idx = next(i for i, c in enumerate(run["output"]["candidates"])
                   if c["kind"] == "observation")
        r1 = client.post(f"/api/analysis-runs/{run['id']}/confirm",
                         json={"candidate_index": idx}, headers=headers)
        assert r1.status_code == 201
        r2 = client.post(f"/api/analysis-runs/{run['id']}/confirm",
                         json={"candidate_index": idx}, headers=headers)
        assert r2.status_code == 400  # 重复确认被拒绝
        assert len(client.get("/api/observations").json()) == 1


class TestAIIsolation:
    def test_no_ai_network_calls_possible(self):
        """AC-10:AI 提供方只有 Null,任何调用显式失败,无网络路径。"""
        from app.adapters.ai import AIUnavailableError, NullAIProvider, get_ai_provider
        from app.config import Settings

        provider = get_ai_provider(Settings(_env_file=None))
        assert isinstance(provider, NullAIProvider)
        with pytest.raises(AIUnavailableError):
            provider.propose("anything", {}, {})

    def test_single_active_archive_backend(self):
        """AC-16 相关:配置只有一个活动归档后端。"""
        from app.config import Settings

        s = Settings(_env_file=None)
        assert s.archive_backend == "paperless"  # 单值,不存在多后端并行配置
