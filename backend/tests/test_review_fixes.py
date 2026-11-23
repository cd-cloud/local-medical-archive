"""审阅回归测试:覆盖 fresh-eyes 审阅发现的缺陷修复。"""
import io
from datetime import datetime, timedelta

import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.archive.fake import FakeAdapter
from app.db import Base, get_db, make_engine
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


def login(client) -> dict:
    r = client.post("/api/auth/setup", json={"password": PASSWORD})
    return {"X-CSRF-Token": r.json()["csrf_token"]}


def make_member(client, headers) -> str:
    return client.post("/api/members", json={"display_name": "测试甲"}, headers=headers).json()["id"]


def upload(client, headers, member_id, name="检验报告-虚构演示.pdf", content=b"pdf-bytes"):
    r = client.post("/api/documents/upload", params={"member_id": member_id},
                    files=[("files", (name, io.BytesIO(content), "application/pdf"))],
                    headers=headers)
    doc = r.json()["results"][0]["document"]
    client.post("/api/documents/sync", headers=headers)
    return doc


class TestChineseFilenameDownload:
    def test_download_chinese_filename_not_500(self, client):
        """审阅 🔴#1:中文文件名的 Content-Disposition 必须 percent-encode。"""
        headers = login(client)
        member_id = make_member(client, headers)
        doc = upload(client, headers, member_id)
        r = client.get(f"/api/documents/{doc['id']}/download")
        assert r.status_code == 200
        assert "filename*=UTF-8''" in r.headers["content-disposition"]
        assert "%E6%A3%80" in r.headers["content-disposition"]  # percent-encoded 中文


class TestEncounterConditionIntegrity:
    def test_delete_encounter_with_condition_link(self, client):
        """审阅 🔴#2:删除有疾病关联的就诊不再 FK 500。"""
        headers = login(client)
        member_id = make_member(client, headers)
        enc = client.post("/api/encounters", headers=headers, json={
            "member_id": member_id, "encounter_date": "2026-11-01"}).json()
        cond = client.post("/api/conditions", headers=headers, json={"name": "高血压(演示)"}).json()
        client.post(f"/api/conditions/{cond['id']}/link", headers=headers,
                    json={"target": "encounter", "target_id": enc["id"]})
        impact = client.get(f"/api/encounters/{enc['id']}/delete-impact").json()
        assert impact["condition_links_removed"] == 1
        r = client.delete(f"/api/encounters/{enc['id']}", headers=headers)
        assert r.status_code == 200

    def test_merge_transfers_condition_links(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        e1 = client.post("/api/encounters", headers=headers, json={
            "member_id": member_id, "encounter_date": "2026-11-01"}).json()
        e2 = client.post("/api/encounters", headers=headers, json={
            "member_id": member_id, "encounter_date": "2026-11-02"}).json()
        cond = client.post("/api/conditions", headers=headers, json={"name": "高血压(演示)"}).json()
        client.post(f"/api/conditions/{cond['id']}/link", headers=headers,
                    json={"target": "encounter", "target_id": e2["id"]})
        r = client.post(f"/api/encounters/{e1['id']}/merge", headers=headers,
                        json={"source_encounter_id": e2["id"]})
        assert r.status_code == 200
        arch = client.get(f"/api/conditions/{cond['id']}/archive").json()
        assert any(e["id"] == e1["id"] for e in arch["encounters"])


class TestExpensePartialUpdate:
    def test_patch_only_changes_given_fields(self, client):
        """审阅 🟡#4:部分更新不得清空金额。"""
        headers = login(client)
        member_id = make_member(client, headers)
        enc = client.post("/api/encounters", headers=headers, json={
            "member_id": member_id, "encounter_date": "2026-11-01"}).json()
        x = client.post("/api/expenses", headers=headers, json={
            "encounter_id": enc["id"], "expense_date": "2026-11-01",
            "total_amount_cents": 31000, "self_pay_amount_cents": 13000}).json()
        r = client.patch(f"/api/expenses/{x['id']}", headers=headers,
                         json={"reimbursement_status": "processing"})
        assert r.status_code == 200
        assert r.json()["total_amount_cents"] == 31000
        assert r.json()["self_pay_amount_cents"] == 13000
        assert r.json()["reimbursement_status"] == "processing"


class TestSearchZeroHit:
    def test_zero_hit_encounter_filter_empties_todos_and_expenses(self, client):
        """审阅 🟡#12:就诊筛选零命中时,待办/费用不得退化为全表。"""
        headers = login(client)
        member_id = make_member(client, headers)
        enc = client.post("/api/encounters", headers=headers, json={
            "member_id": member_id, "encounter_date": "2026-11-01",
            "hospital": "虚构市第一人民医院"}).json()
        client.post("/api/action-items", headers=headers, json={
            "member_id": member_id, "encounter_id": enc["id"], "title": "复诊"})
        client.post("/api/expenses", headers=headers, json={
            "encounter_id": enc["id"], "total_amount_cents": 100})
        # 用不存在的医院筛选:就诊零命中
        r = client.get("/api/search/structured",
                       params={"hospital": "不存在的医院"}).json()
        assert r["encounters"] == []
        assert r["action_items"] == []
        assert r["expenses"] == []


class TestOverdueLocalDate:
    def test_due_today_is_not_overdue(self, client):
        """审阅 🟡#14:到期日当天不算逾期。"""
        headers = login(client)
        member_id = make_member(client, headers)
        today = datetime.now().date().isoformat()
        t = client.post("/api/action-items", headers=headers, json={
            "member_id": member_id, "title": "今天到期", "due_at": today}).json()
        assert t["overdue"] is False
        yesterday = (datetime.now() - timedelta(days=1)).date().isoformat()
        t2 = client.post("/api/action-items", headers=headers, json={
            "member_id": member_id, "title": "昨天到期", "due_at": yesterday}).json()
        assert t2["overdue"] is True


class TestConfirmWithoutMember:
    def test_observation_confirm_requires_member(self, client):
        """审阅 🟡#6:未指定成员的单据,确认指标候选返回 400 而非 500。"""
        headers = login(client)
        make_member(client, headers)
        # 不指定成员上传
        r = client.post("/api/documents/upload",
                        files=[("files", ("虚构.pdf", io.BytesIO(b"x"), "application/pdf"))],
                        headers=headers)
        doc = r.json()["results"][0]["document"]
        client.post("/api/documents/sync", headers=headers)
        doc = client.get("/api/documents").json()[0]
        client.fake_adapter.set_ocr_text(
            doc["archive_document_id"],
            "虚构市第一人民医院 检验报告单\n报告日期:2026年11月1日\n肌酐 Cr 87 umol/L (57-97)\n")
        run = client.post(f"/api/documents/{doc['id']}/analyze", headers=headers).json()
        idx = next(i for i, c in enumerate(run["output"]["candidates"])
                   if c["kind"] == "observation")
        r = client.post(f"/api/analysis-runs/{run['id']}/confirm",
                        json={"candidate_index": idx}, headers=headers)
        assert r.status_code == 400
        assert "家庭成员" in r.json()["detail"]
