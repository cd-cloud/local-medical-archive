"""M4 安全测试:登录限流、修改密码、候选驳回、AI 隔离。"""
import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.archive.fake import FakeAdapter
from app.db import Base, get_db
from app.deps import get_archive_adapter
from app.main import app

PASSWORD = "test-password-123"


@pytest.fixture()
def client():
    engine = create_engine(
        "sqlite:///:memory:",
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
    )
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
        run = client.post(f"/api/documents/{doc['id']}/analyze", headers=headers).json()
        if not run["output"]["candidates"]:
            pytest.skip("空 OCR 无候选")
        r = client.post(f"/api/analysis-runs/{run['id']}/reject",
                        json={"candidate_index": 0}, headers=headers)
        assert r.status_code == 200
        assert r.json()["rejected_indices"] == [0]
        # 驳回不产生任何正式记录
        assert client.get("/api/observations").json() == []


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
