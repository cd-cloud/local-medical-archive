"""M2 测试:分析流程、候选确认、重新分析保护、指标趋势、疾病档案、统一搜索。"""
import io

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

LAB_OCR = """虚构市第一人民医院 检验报告单
姓名:测试甲  报告日期:2026年11月1日
肌酐 Cr 87 umol/L (57-97)
尿素氮 BUN 5.2 mmol/L (2.6-7.5)
"""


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
        c.fake_adapter = fake  # type: ignore[attr-defined]
        yield c
    app.dependency_overrides.clear()


def login(client) -> dict:
    r = client.post("/api/auth/setup", json={"password": PASSWORD})
    return {"X-CSRF-Token": r.json()["csrf_token"]}


def make_member(client, headers) -> str:
    return client.post("/api/members", json={"display_name": "测试甲"}, headers=headers).json()["id"]


def upload_lab(client, headers, member_id) -> dict:
    r = client.post(
        "/api/documents/upload",
        params={"member_id": member_id, "hospital": "虚构市第一人民医院",
                "document_date": "2026-11-01"},
        files=[("files", ("检验报告.pdf", io.BytesIO(b"fake pdf"), "application/pdf"))],
        headers=headers,
    )
    doc = r.json()["results"][0]["document"]
    client.post("/api/documents/sync", headers=headers)
    # 给 Fake 后端设置 OCR 文本
    doc = client.get(f"/api/documents", params={"member_id": member_id}).json()[0]
    client.fake_adapter.set_ocr_text(doc["archive_document_id"], LAB_OCR)
    return doc


class TestAnalysisFlow:
    def test_analyze_and_confirm_observation(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        doc = upload_lab(client, headers, member_id)

        r = client.post(f"/api/documents/{doc['id']}/analyze", headers=headers)
        assert r.status_code == 201, r.text
        run = r.json()
        assert run["provider"] == "rule"
        assert run["status"] == "success"
        kinds = [c["kind"] for c in run["output"]["candidates"]]
        assert "observation" in kinds and "document_type" in kinds

        # 确认肌酐候选
        idx = next(i for i, c in enumerate(run["output"]["candidates"])
                   if c["kind"] == "observation" and "肌酐" in c["value"]["name"])
        r = client.post(f"/api/analysis-runs/{run['id']}/confirm",
                        json={"candidate_index": idx}, headers=headers)
        assert r.status_code == 201, r.text
        obs_id = r.json()["id"]

        obs = client.get("/api/observations", params={"member_id": member_id}).json()
        assert len(obs) == 1
        assert obs[0]["is_confirmed"] is True
        assert obs[0]["source_type"] == "rule"
        assert obs[0]["source_snippet"]  # 来源片段保留
        assert obs[0]["value_numeric"] == 87.0

    def test_reanalysis_never_overwrites_confirmed(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        doc = upload_lab(client, headers, member_id)
        run = client.post(f"/api/documents/{doc['id']}/analyze", headers=headers).json()
        idx = next(i for i, c in enumerate(run["output"]["candidates"])
                   if c["kind"] == "observation")
        client.post(f"/api/analysis-runs/{run['id']}/confirm",
                    json={"candidate_index": idx, "overrides": {"value_numeric": 88.0}},
                    headers=headers)
        # 重新分析两次
        client.post(f"/api/documents/{doc['id']}/analyze", headers=headers)
        client.post(f"/api/documents/{doc['id']}/analyze", headers=headers)
        obs = client.get("/api/observations", params={"member_id": member_id}).json()
        assert len(obs) == 1  # 没有重复生成
        assert obs[0]["value_numeric"] == 88.0  # 人工修正值未被覆盖

    def test_analysis_failure_does_not_block(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        doc = upload_lab(client, headers, member_id)
        client.fake_adapter.set_ocr_text(doc["archive_document_id"], "")
        run = client.post(f"/api/documents/{doc['id']}/analyze", headers=headers).json()
        assert run["status"] == "failed"
        assert run["error_code"] == "no_ocr_text"
        # 手工整理仍可用
        r = client.post("/api/observations", headers=headers, json={
            "member_id": member_id, "indicator_id": _make_indicator(client, headers),
            "observed_at": "2026-11-01", "value_numeric": 87.0, "unit": "umol/L",
        })
        assert r.status_code == 201


def _make_indicator(client, headers, name="肌酐", aliases=None) -> str:
    r = client.post("/api/indicators", headers=headers, json={
        "canonical_name": name, "aliases": aliases or ["Cr"], "common_units": ["umol/L"],
    })
    return r.json()["id"]


class TestIndicators:
    def test_alias_normalization(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        ind_id = _make_indicator(client, headers, "肌酐", ["Cr", "血肌酐"])
        # 用别名"Cr"确认候选时应归一到同一指标——通过分析确认路径验证
        doc = upload_lab(client, headers, member_id)
        run = client.post(f"/api/documents/{doc['id']}/analyze", headers=headers).json()
        idx = next(i for i, c in enumerate(run["output"]["candidates"])
                   if c["kind"] == "observation" and "肌酐" in c["value"]["name"])
        client.post(f"/api/analysis-runs/{run['id']}/confirm",
                    json={"candidate_index": idx}, headers=headers)
        obs = client.get("/api/observations", params={"member_id": member_id}).json()
        assert obs[0]["indicator_id"] == ind_id

    def test_trend_confirmed_only_and_unit_groups(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        ind_id = _make_indicator(client, headers)
        # 三条已确认(两个单位)+ 一条未确认
        for date, val, unit in [("2026-01-10", 80.0, "umol/L"),
                                ("2026-06-10", 85.0, "umol/L"),
                                ("2026-11-01", 0.96, "mg/dL")]:
            client.post("/api/observations", headers=headers, json={
                "member_id": member_id, "indicator_id": ind_id,
                "observed_at": date, "value_numeric": val, "unit": unit,
            })
        # 未确认记录(直接构造:先创建再取消确认——用手工录入默认确认,
        # 这里通过分析候选生成未确认记录更真实,简化为直接插入)
        from app.models import Observation
        from app.db import get_db as _get_db
        db = next(client.app.dependency_overrides[_get_db]())
        db.add(Observation(member_id=member_id, indicator_id=ind_id,
                           observed_at=__import__("datetime").datetime(2026, 3, 1),
                           value_numeric=999.0, unit="umol/L", is_confirmed=False))
        db.commit()

        trend = client.get(f"/api/indicators/{ind_id}/trend",
                           params={"member_id": member_id}).json()
        assert trend["unit_mixed"] is True
        units = {g["unit"]: len(g["points"]) for g in trend["unit_groups"]}
        assert units == {"umol/L": 2, "mg/dL": 1}  # 未确认(999)不出现;单位不混
        assert trend["note"]

    def test_observation_requires_value(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        ind_id = _make_indicator(client, headers)
        r = client.post("/api/observations", headers=headers, json={
            "member_id": member_id, "indicator_id": ind_id, "observed_at": "2026-11-01",
        })
        assert r.status_code == 400


class TestConditions:
    def test_multi_condition_and_archive(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        c1 = client.post("/api/conditions", headers=headers, json={"name": "高血压(演示)"}).json()
        c2 = client.post("/api/conditions", headers=headers, json={"name": "慢性肾脏病(演示)"}).json()
        enc = client.post("/api/encounters", headers=headers, json={
            "member_id": member_id, "encounter_date": "2026-11-01"}).json()
        # 一次就诊关联两个疾病(AC-05)
        client.post(f"/api/conditions/{c1['id']}/link", headers=headers,
                    json={"target": "encounter", "target_id": enc["id"]})
        client.post(f"/api/conditions/{c2['id']}/link", headers=headers,
                    json={"target": "encounter", "target_id": enc["id"]})
        for c in (c1, c2):
            arch = client.get(f"/api/conditions/{c['id']}/archive").json()
            assert len(arch["encounters"]) == 1
            assert arch["encounters"][0]["id"] == enc["id"]

    def test_unconfirmed_filter(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        doc = upload_lab(client, headers, member_id)
        run = client.post(f"/api/documents/{doc['id']}/analyze", headers=headers).json()
        # 规则分析不产生疾病候选;手工创建未确认关联
        from app.models import Condition, DocumentCondition
        from app.db import get_db as _get_db
        db = next(client.app.dependency_overrides[_get_db]())
        cond = Condition(name="待确认疾病(演示)")
        db.add(cond)
        db.flush()
        db.add(DocumentCondition(document_id=doc["id"], condition_id=cond.id,
                                 source_type="rule", is_confirmed=False))
        db.commit()
        r = client.get("/api/conditions/filters/unconfirmed").json()
        assert len(r["pending_document_links"]) == 1


class TestSearch:
    def test_structured_and_fulltext(self, client):
        headers = login(client)
        member_id = make_member(client, headers)
        doc = upload_lab(client, headers, member_id)
        client.post("/api/encounters", headers=headers, json={
            "member_id": member_id, "encounter_date": "2026-11-01",
            "hospital": "虚构市第一人民医院", "diagnosis_text": "高血压"})

        r = client.get("/api/search", params={"q": "高血压"}).json()
        assert len(r["structured"]["encounters"]) == 1
        assert r["fulltext"]["available"] is True

        # 组合筛选:成员 + 日期范围 + 医院
        r = client.get("/api/search/structured", params={
            "member_id": member_id, "date_from": "2026-01-01", "date_to": "2026-12-31",
            "hospital": "虚构市第一",
        }).json()
        assert len(r["encounters"]) == 1

        # 后端不可用:结构化仍可用,全文明确降级
        client.fake_adapter.available = False
        r = client.get("/api/search", params={"q": "高血压"}).json()
        assert len(r["structured"]["encounters"]) == 1
        assert r["fulltext"]["available"] is False
        assert "暂不可用" in r["fulltext"]["message"]
