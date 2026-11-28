"""全功能实机审计发现的缺陷回归测试:
1. 血常规照片 OCR(10*12/L / 10°9/L)分析不再抛 AttributeError;
2. 本地 OpenAI 兼容服务留空 API Key 不发送带尾部空格的 Bearer 头;
3. 互通备份密码走 POST 请求体(GET 拒绝);
4. 全文搜索返回本地确认的单据日期而非归档猜测日期;
5. 费用分组汇总包含医保支付合计。
"""
import io

import httpx
import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.ai import AIUnavailableError
from app.adapters.ai.openai_compat import OpenAICompatProvider
from app.adapters.analysis.base import DocumentReference, normalize_ocr_unit
from app.adapters.analysis.combined import CombinedMedicalAnalysisAdapter
from app.adapters.analysis.medme import MedMeAdapter
from app.adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter
from app.adapters.archive.fake import FakeAdapter
from app.db import Base, get_db, make_engine
from app.deps import get_archive_adapter
from app.main import app

PASSWORD = "audit-regress-pw"

PHOTO_CBC_OCR = (
    "虚构市协和第一医院 检验报告单\n\n"
    "姓名:李秀兰 科室:内分泌科 样本:全血\n\n"
    "报告日期:2026-11-20 条码:2603118921\n\n"
    "项目 结果 提示 单位 参考值\n"
    "白细胞计数 WBC 6.82 10°9/L 3,5-9.5\n"
    "中性粒细胞百分比 NEUT%6 64.5 % 40-75\n"
    "淋巴细胞百分比 LYMPH% 27.8 % 20-50\n"
    "红细胞计数 RBC 4.32 10*12/L 3.8-5.1\n"
    "血红蛋白 Hb 128 g/L 115-150\n"
    "红细胞压积 HCT 39.2 % 35-45\n"
    "平均红细胞体积 MCV 90.7 fL 82-100\n"
    "血小板计数 PLT 216 10^9/L 125-350\n"
    "C反应蛋白 CRP <0.50 mg/L 0-8\n"
    "虚构演示样本 ， 手机拍照模拟"
)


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
        yield c
    app.dependency_overrides.clear()


def test_normalize_ocr_unit_rbc_fallback_no_tuple_attribute_error():
    assert normalize_ocr_unit("10*12/L", "红细胞计数 RBC") == "10^12/L"
    assert normalize_ocr_unit("10x12/L", "红细胞计数 RBC") == "10^12/L"
    assert normalize_ocr_unit("10*9/L", "白细胞计数 WBC") == "10^9/L"
    assert normalize_ocr_unit("LE", "红细胞计数 RBC") == "10^12/L"
    assert normalize_ocr_unit("umolML", "肌酐 Cr") == "umol/L"


@pytest.mark.parametrize("analyzer", [
    RuleBasedMedicalAnalysisAdapter(),
    CombinedMedicalAnalysisAdapter(MedMeAdapter(None)),
])
def test_photo_cbc_ocr_analyzes_successfully(analyzer):
    res = analyzer.analyze_document(
        DocumentReference(document_id="d-photo", ocr_text=PHOTO_CBC_OCR, mime_type="image/jpeg"))
    assert res.status == "success"
    obs = [c.value for c in res.candidates if c.kind == "observation"]
    assert len(obs) >= 8
    rbc = next(o for o in obs if "红细胞计数" in o["name"])
    wbc = next(o for o in obs if "白细胞计数" in o["name"])
    assert rbc["unit"] == "10^12/L" and rbc["value_numeric"] == 4.32
    assert wbc["unit"] == "10^9/L" and wbc["value_numeric"] == 6.82


def test_photo_cbc_api_analyze_and_confirm_all(ctx):
    m = ctx.post("/api/members", json={"display_name": "妈妈"}).json()
    r = ctx.post("/api/documents/upload", params={"member_id": m["id"]},
                 files=[("files", ("cbc.jpg", io.BytesIO(b"\xff\xd8\xff"), "image/jpeg"))])
    doc = r.json()["results"][0]["document"]
    ctx.fake_adapter.set_ocr_text(doc["archive_document_id"], PHOTO_CBC_OCR)
    run = ctx.post(f"/api/documents/{doc['id']}/analyze").json()
    assert run["status"] == "success", run
    confirmed = ctx.post(f"/api/analysis-runs/{run['id']}/confirm-all").json()
    assert confirmed["ok"] is True and not confirmed["errors"]
    obs = ctx.get("/api/observations").json()
    assert len(obs) >= 8
    assert any(o["unit"] == "10^12/L" for o in obs)
    assert any(o["unit"] == "10^9/L" for o in obs)


def test_local_ai_without_api_key_omits_authorization_header(monkeypatch):
    captured = {}

    def fake_post(url, headers, json, timeout):
        captured["headers"] = headers
        return httpx.Response(200, json={
            "choices": [{"message": {"content": '{"ok": true}'}}],
        })

    monkeypatch.setattr(httpx, "post", fake_post)
    p = OpenAICompatProvider(provider="custom", base_url="http://localhost:11434/v1",
                             api_key="", model="qwen3:8b", allow_remote=False)
    draft = p.propose("encounter_summary", {"prompt": "测试"}, {})
    assert draft.payload == {"ok": True}
    assert "Authorization" not in captured["headers"]

    p_with_key = OpenAICompatProvider(provider="custom", base_url="http://localhost:11434/v1",
                                      api_key="sk-local", model="qwen3:8b", allow_remote=False)
    p_with_key.propose("encounter_summary", {"prompt": "测试"}, {})
    assert captured["headers"]["Authorization"] == "Bearer sk-local"


def test_local_ai_connect_error_gives_friendly_message(monkeypatch):
    def raise_connect(*args, **kwargs):
        raise httpx.ConnectError("connection refused")

    monkeypatch.setattr(httpx, "post", raise_connect)
    p = OpenAICompatProvider(provider="custom", base_url="http://localhost:11434/v1",
                             api_key="", model="qwen3:8b", allow_remote=False)
    with pytest.raises(AIUnavailableError, match="无法连接到 AI 服务"):
        p.propose("encounter_summary", {"prompt": "测试"}, {})


def test_portable_export_requires_post_and_keeps_password_out_of_url(ctx):
    assert ctx.get("/api/system/backup/export-portable", params={"password": "pw-2026"}).status_code == 405
    r = ctx.post("/api/system/backup/export-portable", json={"password": "pw-2026"})
    assert r.status_code == 200
    assert "pw-2026" not in str(r.url)
    assert r.content[:2] == b"PK"


def test_fulltext_search_prefers_confirmed_local_document_date(ctx):
    m = ctx.post("/api/members", json={"display_name": "妈妈"}).json()
    r = ctx.post("/api/documents/upload", params={"member_id": m["id"]},
                 files=[("files", ("协和-检验报告.pdf", io.BytesIO(b"%PDF-1"), "application/pdf"))])
    doc = r.json()["results"][0]["document"]
    # 归档端记录的是上传/猜测日期 2026-11-26,本地确认为真实单据日期 2026-11-20
    ctx.fake_adapter.get_document(doc["archive_document_id"]).document_date = "2026-11-26"
    patch = ctx.patch(f"/api/documents/{doc['id']}", json={"document_date": "2026-11-20"})
    assert patch.status_code == 200

    res = ctx.get("/api/search", params={"q": "协和", "date_from": "2026-11-01", "date_to": "2026-11-25"}).json()
    assert len(res["fulltext"]["items"]) == 1
    assert res["fulltext"]["items"][0]["document_date"] == "2026-11-20"


def test_expense_summary_includes_insurance_paid_cents(ctx):
    m = ctx.post("/api/members", json={"display_name": "妈妈"}).json()
    enc = ctx.post("/api/encounters", json={"member_id": m["id"], "encounter_date": "2026-11-20"}).json()
    ctx.post("/api/expenses", json={
        "encounter_id": enc["id"], "expense_date": "2026-11-20",
        "total_amount_cents": 48650, "self_pay_amount_cents": 17450,
        "insurance_paid_amount_cents": 31200, "is_confirmed": True,
    })
    s = ctx.get("/api/expenses/summary", params={"group_by": "month"}).json()
    assert s["groups"][0]["insurance_paid_cents"] == 31200
    assert s["groups"][0]["total_cents"] == 48650


def test_payment_receipt_with_prescription_number_classified_as_invoice():
    text = (
        "虚构市协和第一医院 门诊缴费凭条\n"
        "处方号:2603118921 医嘱执行\n"
        "实收金额:128.50 元\n个人账户支付:100.00 元\n医保基金支付:28.50 元"
    )
    res = RuleBasedMedicalAnalysisAdapter().analyze_document(
        DocumentReference(document_id="d-receipt", ocr_text=text))
    doc_type = next(c.value["document_type"] for c in res.candidates if c.kind == "document_type")
    assert doc_type == "invoice"
    exp = next(c.value for c in res.candidates if c.kind == "expense")
    assert exp["amount_yuan"] == "128.50"
    assert exp["self_pay_yuan"] == "100.00"
    assert exp["insurance_paid_yuan"] == "28.50"
