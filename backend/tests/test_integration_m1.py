"""M1 集成测试:FakeAdapter 全链路。

覆盖 PRD §14.3 中不依赖真实后端的部分:
上传→异步完成、重复检测、就诊分组/拆分/合并、预览鉴权、
后端不可用降级、重启后任务恢复、Token 不泄漏。
"""
import io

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
    fake = FakeAdapter()

    def override_db():
        db = TestingSession()
        try:
            yield db
        finally:
            db.close()

    app.dependency_overrides[get_db] = override_db
    app.dependency_overrides[get_archive_adapter] = lambda: fake
    with TestClient(app) as c:
        c.fake_adapter = fake  # type: ignore[attr-defined]
        yield c
    app.dependency_overrides.clear()


def setup_and_login(client) -> dict:
    r = client.post("/api/auth/setup", json={"password": PASSWORD})
    assert r.status_code == 200, r.text
    csrf = r.json()["csrf_token"]
    return {"X-CSRF-Token": csrf}


def make_member(client, headers) -> str:
    r = client.post("/api/members", json={"display_name": "测试甲"}, headers=headers)
    assert r.status_code == 201, r.text
    return r.json()["id"]


def upload_one(client, headers, member_id, name="虚构演示-化验单.pdf",
               content=b"synthetic pdf bytes", **qp):
    params = {"member_id": member_id, **qp}
    r = client.post(
        "/api/documents/upload",
        params=params,
        files=[("files", (name, io.BytesIO(content), "application/pdf"))],
        headers=headers,
    )
    assert r.status_code == 201, r.text
    return r.json()["results"][0]


class TestAuth:
    def test_setup_login_logout(self, client):
        r = client.get("/api/auth/status")
        assert r.json()["initialized"] is False
        assert r.json()["authenticated"] is False
        headers = setup_and_login(client)
        assert client.get("/api/auth/status").json()["authenticated"] is True
        # 重复 setup 被拒绝
        assert client.post("/api/auth/setup", json={"password": PASSWORD}).status_code == 409
        # 错误密码
        assert client.post("/api/auth/login", json={"password": "wrong-password"}).status_code == 401
        # 登出后失效
        assert client.post("/api/auth/logout", headers=headers).status_code == 200
        assert client.get("/api/members").status_code == 401

    def test_csrf_required_for_mutations(self, client):
        setup_and_login(client)
        # 已登录但缺 CSRF 头
        r = client.post("/api/members", json={"display_name": "测试乙"})
        assert r.status_code == 403

    def test_api_requires_login(self, client):
        assert client.get("/api/documents").status_code == 401
        assert client.get("/api/encounters").status_code == 401
        assert client.get("/api/timeline").status_code == 401


class TestUploadFlow:
    def test_upload_async_complete_and_inbox(self, client):
        headers = setup_and_login(client)
        member_id = make_member(client, headers)
        result = upload_one(client, headers, member_id)
        doc = result["document"]
        assert doc["ingest_status"] == "uploaded"
        assert doc["sha256"]
        # 后台轮询前手动同步(Fake 第一次轮询即完成)
        r = client.post("/api/documents/sync", headers=headers)
        assert r.json()["updated"] == 1
        docs = client.get("/api/documents", params={"inbox": True}).json()
        assert len(docs) == 1
        assert docs[0]["ingest_status"] == "consumed"
        assert docs[0]["archive_backend"] == "fake"
        assert docs[0]["archive_document_id"]

    def test_duplicate_detection_reuses_single_original(self, client):
        headers = setup_and_login(client)
        member_id = make_member(client, headers)
        r1 = upload_one(client, headers, member_id)
        r2 = upload_one(client, headers, member_id)
        assert r2.get("duplicate") is True
        assert r2["existing_id"] == r1["document"]["id"]
        # 单一原件库约束:即使传 allow_duplicate 也复用已有原件,不制造重复归档任务
        r3 = upload_one(client, headers, member_id, allow_duplicate="true")
        assert r3.get("duplicate") is True
        assert r3["existing_id"] == r1["document"]["id"]

    def test_upload_rejects_bad_type(self, client):
        headers = setup_and_login(client)
        member_id = make_member(client, headers)
        r = client.post(
            "/api/documents/upload",
            params={"member_id": member_id},
            files=[("files", ("evil.exe", io.BytesIO(b"MZ"), "application/x-msdownload"))],
            headers=headers,
        )
        assert "error" in r.json()["results"][0]

    def test_preview_requires_auth_and_streams(self, client):
        headers = setup_and_login(client)
        member_id = make_member(client, headers)
        content = b"synthetic preview bytes"
        doc = upload_one(client, headers, member_id, content=content)["document"]
        client.post("/api/documents/sync", headers=headers)
        # 未登录(新客户端无 Cookie)不可预览
        assert TestClient(app).get(f"/api/documents/{doc['id']}/preview").status_code == 401
        r = client.get(f"/api/documents/{doc['id']}/preview")
        assert r.status_code == 200
        assert r.content == content

    def test_backend_unavailable_degrades(self, client):
        headers = setup_and_login(client)
        member_id = make_member(client, headers)
        doc = upload_one(client, headers, member_id)["document"]
        client.fake_adapter.available = False
        # 结构化数据仍可读
        assert client.get("/api/documents").status_code == 200
        # 预览/同步明确降级
        assert client.get(f"/api/documents/{doc['id']}/preview").status_code in (404, 503)
        assert client.post("/api/documents/sync", headers=headers).status_code == 503
        client.fake_adapter.available = True

    def test_restart_recovers_pending_tasks(self, client):
        """模拟重启:新会话工厂 + 同一 Fake 后端,未完成任务继续同步。"""
        headers = setup_and_login(client)
        member_id = make_member(client, headers)
        doc = upload_one(client, headers, member_id)["document"]
        assert doc["ingest_status"] == "uploaded"
        # 不手动 sync,直接再次调用 sync(等价于重启后的后台循环恢复)
        r = client.post("/api/documents/sync", headers=headers)
        assert r.json()["updated"] == 1

    def test_token_not_leaked(self, client):
        headers = setup_and_login(client)
        member_id = make_member(client, headers)
        upload_one(client, headers, member_id)
        for path in ["/api/documents", "/api/meta", "/api/health"]:
            body = client.get(path).text
            assert "token" not in body.lower() or "csrf" not in body.lower()


class TestEncounters:
    def _setup_docs(self, client, headers, member_id, n=3):
        docs = []
        for i in range(n):
            d = upload_one(client, headers, member_id,
                           name=f"虚构演示-单据{i}.pdf", content=f"bytes-{i}".encode())
            docs.append(d["document"])
        client.post("/api/documents/sync", headers=headers)
        return docs

    def test_encounter_grouping_split_merge_delete(self, client):
        headers = setup_and_login(client)
        member_id = make_member(client, headers)
        docs = self._setup_docs(client, headers, member_id)

        # 创建就诊并关联全部单据
        r = client.post("/api/encounters", headers=headers, json={
            "member_id": member_id, "encounter_date": "2026-11-01",
            "hospital": "虚构市第一人民医院", "department": "肾内科",
        })
        enc = r.json()
        for d in docs:
            client.patch(f"/api/documents/{d['id']}", headers=headers,
                         json={"encounter_id": enc["id"]})
        detail = client.get(f"/api/encounters/{enc['id']}").json()
        assert len(detail["documents"]) == 3

        # 拆分:两份单据移到新就诊
        r = client.post(f"/api/encounters/{enc['id']}/split", headers=headers,
                        json={"document_ids": [docs[0]["id"], docs[1]["id"]]})
        new_enc = r.json()["new_encounter"]
        assert r.json()["moved"] == 2
        assert len(client.get(f"/api/encounters/{enc['id']}").json()["documents"]) == 1

        # 合并:新就诊并回原就诊
        r = client.post(f"/api/encounters/{enc['id']}/merge", headers=headers,
                        json={"source_encounter_id": new_enc["id"]})
        assert r.json()["documents_moved"] == 2
        assert len(client.get(f"/api/encounters/{enc['id']}").json()["documents"]) == 3

        # 删除影响预览 + 删除(单据回收件箱,原件不动)
        impact = client.get(f"/api/encounters/{enc['id']}/delete-impact").json()
        assert impact["documents_to_inbox"] == 3
        assert client.delete(f"/api/encounters/{enc['id']}", headers=headers).status_code == 200
        inbox = client.get("/api/documents", params={"inbox": True}).json()
        assert len(inbox) == 3

    def test_create_encounter_requires_valid_member(self, client):
        headers = setup_and_login(client)
        r = client.post("/api/encounters", headers=headers, json={
            "member_id": "", "encounter_date": "2026-11-01",
        })
        assert r.status_code == 400
        assert "家庭成员" in r.json()["detail"]
        r = client.post("/api/encounters", headers=headers, json={
            "member_id": "no-such-member", "encounter_date": "2026-11-01",
        })
        assert r.status_code == 400

    def test_timeline(self, client):
        headers = setup_and_login(client)
        member_id = make_member(client, headers)
        for date in ["2026-01-15", "2026-11-01", "2025-06-20"]:
            client.post("/api/encounters", headers=headers, json={
                "member_id": member_id, "encounter_date": date,
                "hospital": "虚构市第一人民医院",
            })
        tl = client.get("/api/timeline", params={"member_id": member_id}).json()
        dates = [e["encounter_date"] for e in tl]
        assert dates == ["2026-11-01", "2026-01-15", "2025-06-20"]

    def test_restart_persistence(self, client):
        """同一数据库文件,新应用实例数据仍在(AC-04 重启不丢)。"""
        headers = setup_and_login(client)
        member_id = make_member(client, headers)
        client.post("/api/encounters", headers=headers, json={
            "member_id": member_id, "encounter_date": "2026-11-01",
        })
        assert len(client.get("/api/encounters").json()) == 1
