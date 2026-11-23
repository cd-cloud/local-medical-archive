"""M3 测试:待办、费用、摘要来源追溯、首页聚合。"""
import io
from datetime import datetime, timedelta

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
        yield c
    app.dependency_overrides.clear()


def login(client) -> dict:
    r = client.post("/api/auth/setup", json={"password": PASSWORD})
    return {"X-CSRF-Token": r.json()["csrf_token"]}


def make_member(client, headers) -> str:
    return client.post("/api/members", json={"display_name": "测试甲"}, headers=headers).json()["id"]


def make_encounter(client, headers, member_id, date="2026-11-01") -> str:
    return client.post("/api/encounters", headers=headers, json={
        "member_id": member_id, "encounter_date": date,
        "hospital": "虚构市第一人民医院"}).json()["id"]


class TestActionItems:
    def test_overdue_and_complete(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        past = (datetime.now() - timedelta(days=3)).date().isoformat()
        future = (datetime.now() + timedelta(days=7)).date().isoformat()
        t1 = client.post("/api/action-items", headers=headers, json={
            "member_id": member_id, "title": "逾期复诊", "action_type": "followup",
            "due_at": past}).json()
        t2 = client.post("/api/action-items", headers=headers, json={
            "member_id": member_id, "title": "未来检查", "action_type": "exam",
            "due_at": future}).json()
        assert t1["overdue"] is True
        assert t2["overdue"] is False

        overdue = client.get("/api/action-items", params={"overdue_only": True}).json()
        assert len(overdue) == 1 and overdue[0]["id"] == t1["id"]

        r = client.post(f"/api/action-items/{t1['id']}/complete", headers=headers)
        assert r.json()["status"] == "done"
        assert r.json()["completed_at"]
        # 完成后不再逾期
        assert client.get("/api/action-items", params={"overdue_only": True}).json() == []

    def test_filter_by_type_and_status(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        client.post("/api/action-items", headers=headers, json={
            "member_id": member_id, "title": "报销", "action_type": "reimbursement"})
        client.post("/api/action-items", headers=headers, json={
            "member_id": member_id, "title": "复诊", "action_type": "followup"})
        r = client.get("/api/action-items", params={"action_type": "reimbursement"}).json()
        assert len(r) == 1 and r[0]["title"] == "报销"

    def test_invalid_type_rejected(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        r = client.post("/api/action-items", headers=headers, json={
            "member_id": member_id, "title": "x", "action_type": "bogus"})
        assert r.status_code == 400


class TestExpenses:
    def test_cents_precision(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        enc = make_encounter(client, headers, member_id)
        # 0.1 + 0.2 类浮点陷阱:整数分必须精确
        for cents in (10, 20, 5):
            client.post("/api/expenses", headers=headers, json={
                "encounter_id": enc, "expense_date": "2026-11-01",
                "total_amount_cents": cents})
        s = client.get("/api/expenses/summary", params={"group_by": "encounter"}).json()
        assert s["groups"][0]["total_cents"] == 35

    def test_unconfirmed_excluded_from_summary(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        enc = make_encounter(client, headers, member_id)
        client.post("/api/expenses", headers=headers, json={
            "encounter_id": enc, "expense_date": "2026-11-01", "total_amount_cents": 100})
        # 未确认记录(模拟分析候选写入)
        from app.models import Expense
        db = next(client.app.dependency_overrides[get_db]())
        db.add(Expense(encounter_id=enc, total_amount_cents=999,
                       expense_date=datetime(2026, 11, 2), is_confirmed=False))
        db.commit()
        s = client.get("/api/expenses/summary", params={"group_by": "year"}).json()
        assert s["groups"][0]["total_cents"] == 100  # 999 未计入

    def test_summary_by_month_and_reimbursement_filter(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        enc = make_encounter(client, headers, member_id)
        client.post("/api/expenses", headers=headers, json={
            "encounter_id": enc, "expense_date": "2026-01-15", "total_amount_cents": 100,
            "reimbursement_status": "reimbursed", "reimbursed_amount_cents": 80})
        client.post("/api/expenses", headers=headers, json={
            "encounter_id": enc, "expense_date": "2026-11-15", "total_amount_cents": 200})
        s = client.get("/api/expenses/summary", params={"group_by": "month"}).json()
        months = {g["key"]: g["total_cents"] for g in s["groups"]}
        assert months == {"2026-01": 100, "2026-11": 200}
        r = client.get("/api/expenses", params={"reimbursement_status": "reimbursed"}).json()
        assert len(r) == 1 and r[0]["reimbursed_amount_cents"] == 80


class TestSummaryAndHome:
    def test_encounter_summary_source_tracing(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        enc = make_encounter(client, headers, member_id)
        client.patch(f"/api/encounters/{enc}", headers=headers, json={
            "member_id": member_id, "encounter_date": "2026-11-01",
            "hospital": "虚构市第一人民医院", "diagnosis_text": "高血压(用户确认)",
            "summary_text": "用户整理的摘要"})
        client.post("/api/action-items", headers=headers, json={
            "member_id": member_id, "encounter_id": enc, "title": "3个月后复查",
            "action_type": "followup", "due_at": "2027-02-01"})
        client.post("/api/expenses", headers=headers, json={
            "encounter_id": enc, "expense_date": "2026-11-01", "total_amount_cents": 31000})

        s = client.get(f"/api/encounters/{enc}/summary").json()
        assert s["basic"]["hospital"] == "虚构市第一人民医院"
        assert s["diagnosis"]["source_type"] == "manual"
        assert s["summary"]["source_type"] == "manual"
        assert len(s["action_items"]) == 1
        assert s["expense_overview"]["total_cents"] == 31000
        assert "正式摘要只能由用户录入或确认" in s["summary"]["note"]

    def test_home_aggregation(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        enc = make_encounter(client, headers, member_id)
        past = (datetime.now() - timedelta(days=1)).date().isoformat()
        client.post("/api/action-items", headers=headers, json={
            "member_id": member_id, "title": "逾期事项", "due_at": past})
        client.post("/api/expenses", headers=headers, json={
            "encounter_id": enc, "expense_date": datetime.now().date().isoformat(),
            "total_amount_cents": 5000})
        # 待整理单据
        client.post("/api/documents/upload",
                    params={"member_id": member_id},
                    files=[("files", ("虚构.pdf", io.BytesIO(b"x"), "application/pdf"))],
                    headers=headers)
        h = client.get("/api/home").json()
        assert len(h["recent_encounters"]) == 1
        assert len(h["overdue_todos"]) == 1
        assert h["inbox_count"] == 1
        assert h["year_expense"]["total_cents"] == 5000
        assert h["pending_confirmations"]["total"] == 0
