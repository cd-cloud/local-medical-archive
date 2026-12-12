"""针对本次全项目架构与功能审查修复的回归测试。"""
import io
import json
import sqlite3
import tempfile
import zipfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.archive.fake import FakeAdapter
from app.db import Base, get_db, make_engine
from app.deps import get_archive_adapter
from app.main import app
from app.models import AuthSession
from app.shared_rules import load_ai_prompt_pack, load_shared_indicators, load_shared_rules


@pytest.fixture()
def client_env():
    engine = make_engine("sqlite:///:memory:", poolclass=StaticPool)
    Base.metadata.create_all(engine)
    Session = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)
    fake = FakeAdapter(task_completes_after=0)

    def override_db():
        db = Session()
        try:
            yield db
        finally:
            db.close()

    app.dependency_overrides[get_db] = override_db
    app.dependency_overrides[get_archive_adapter] = lambda: fake
    try:
        with TestClient(app) as client:
            r = client.post("/api/auth/setup", json={"password": "strong-password-123"})
            assert r.status_code == 200
            client.headers["X-CSRF-Token"] = r.json()["csrf_token"]
            yield client, fake, Session
    finally:
        app.dependency_overrides.clear()


def test_shared_rules_and_indicators_match_ios_bundle():
    repo_root = Path(__file__).resolve().parents[2]
    assert (repo_root / "shared" / "rules.json").read_text(encoding="utf-8") == (
        repo_root / "ios" / "MedArchive" / "Resources" / "rules.json"
    ).read_text(encoding="utf-8")
    assert (repo_root / "shared" / "indicators.json").read_text(encoding="utf-8") == (
        repo_root / "ios" / "MedArchive" / "Resources" / "indicators.json"
    ).read_text(encoding="utf-8")
    # AI 提示词单一数据源：shared/ 与 iOS 字节级一致（不含已下线的待办）；桌面端待办提取由后端显式扩展追加
    from app.services.ai import _append_desktop_action_items_schema

    shared_prompt_text = (repo_root / "shared" / "ai_extraction_prompt.json").read_text(encoding="utf-8")
    ios_prompt_text = (repo_root / "ios" / "MedArchive" / "Resources" / "ai_extraction_prompt.json").read_text(encoding="utf-8")
    assert shared_prompt_text == ios_prompt_text
    shared_prompt = load_ai_prompt_pack()
    assert shared_prompt["system"]
    assert "{{OCR_TEXT}}" in shared_prompt["document_prompt_template"]
    assert "{{OCR_TEXT}}" in shared_prompt["encounter_prompt_template"]
    assert '"action_items"' not in shared_prompt["document_prompt_template"]
    assert '"action_items"' not in shared_prompt["encounter_prompt_template"]
    desktop_doc_prompt = _append_desktop_action_items_schema(shared_prompt["document_prompt_template"], replace_expense_note=True)
    desktop_enc_prompt = _append_desktop_action_items_schema(shared_prompt["encounter_prompt_template"])
    assert '"action_items"' in desktop_doc_prompt
    assert '"action_items"' in desktop_enc_prompt
    assert len(load_shared_rules()["doc_type_rules"]) >= 9
    assert len(load_shared_indicators()) >= 30


def test_unassigned_confirmed_expense_included_in_home_list_and_summary(client_env):
    client, fake, _ = client_env
    m = client.post("/api/members", json={"display_name": "妈妈"}).json()
    up = client.post(
        "/api/documents/upload",
        params={"member_id": m["id"]},
        files=[("files", ("receipt.pdf", io.BytesIO(b"%PDF-receipt"), "application/pdf"))],
    ).json()
    doc = up["results"][0]["document"]
    today = datetime.now().strftime("%Y-%m-%d")
    fake.set_ocr_text(
        doc["archive_document_id"],
        f"门诊收费票据\n日期:{today}\n协和医院\n总费用:320.50元 个人自付:120.50元 医保支付:200.00元",
    )
    run = client.post(f"/api/documents/{doc['id']}/analyze").json()
    client.post(f"/api/analysis-runs/{run['id']}/confirm-all")

    home = client.get(f"/api/home?member_id={m['id']}").json()
    assert home["year_expense"]["total_cents"] == 32050
    assert home["year_expense"]["self_pay_cents"] == 12050

    exps = client.get(f"/api/expenses?member_id={m['id']}").json()
    assert len(exps) == 1
    assert exps[0]["total_amount_cents"] == 32050

    summary = client.get(f"/api/expenses/summary?group_by=member&member_id={m['id']}").json()
    assert len(summary["groups"]) == 1
    assert summary["groups"][0]["total_cents"] == 32050
    assert summary["groups"][0]["insurance_paid_cents"] == 20000


def test_condition_archive_isolated_by_member(client_env):
    client, _, _ = client_env
    m1 = client.post("/api/members", json={"display_name": "妈妈"}).json()
    m2 = client.post("/api/members", json={"display_name": "爸爸"}).json()
    cond = client.post("/api/conditions", json={"name": "高血压"}).json()

    e1 = client.post(
        "/api/encounters",
        json={"member_id": m1["id"], "hospital": "甲医院", "encounter_date": "2026-10-01"},
    ).json()
    e2 = client.post(
        "/api/encounters",
        json={"member_id": m2["id"], "hospital": "乙医院", "encounter_date": "2026-10-02"},
    ).json()
    client.post(f"/api/conditions/{cond['id']}/link", json={"target": "encounter", "target_id": e1["id"]})
    client.post(f"/api/conditions/{cond['id']}/link", json={"target": "encounter", "target_id": e2["id"]})

    arch1 = client.get(f"/api/conditions/{cond['id']}/archive?member_id={m1['id']}").json()
    assert len(arch1["encounters"]) == 1
    assert arch1["encounters"][0]["hospital"] == "甲医院"

    arch_all = client.get(f"/api/conditions/{cond['id']}/archive").json()
    assert len(arch_all["encounters"]) == 2


def test_encounter_summary_includes_insurance_and_reimbursed(client_env):
    client, _, _ = client_env
    m = client.post("/api/members", json={"display_name": "妈妈"}).json()
    enc = client.post(
        "/api/encounters", json={"member_id": m["id"], "hospital": "协和医院"}
    ).json()
    client.post(
        "/api/expenses",
        json={
            "encounter_id": enc["id"],
            "total_amount_cents": 50000,
            "self_pay_amount_cents": 15000,
            "insurance_paid_amount_cents": 35000,
            "reimbursed_amount_cents": 10000,
            "reimbursement_status": "partial",
        },
    )
    summary = client.get(f"/api/encounters/{enc['id']}/summary").json()
    assert summary["expense_overview"]["insurance_paid_cents"] == 35000
    assert summary["expense_overview"]["reimbursed_cents"] == 10000


def test_member_archive_and_delete(client_env):
    client, _, _ = client_env
    m1 = client.post("/api/members", json={"display_name": "妈妈"}).json()
    m2 = client.post("/api/members", json={"display_name": "误建成员"}).json()
    client.post("/api/encounters", json={"member_id": m2["id"], "hospital": "测试医院"})

    # 归档后默认列表隐藏,include_archived 可见
    client.post(f"/api/members/{m2['id']}/archive")
    assert [m["id"] for m in client.get("/api/members").json()] == [m1["id"]]
    assert len(client.get("/api/members?include_archived=true").json()) == 2

    # 彻底删除并级联清理名下就诊
    r = client.delete(f"/api/members/{m2['id']}")
    assert r.status_code == 200
    assert len(client.get("/api/members?include_archived=true").json()) == 1
    assert client.get(f"/api/encounters?member_id={m2['id']}").json() == []


def test_indicator_trend_returns_text_records_and_counts(client_env):
    client, _, _ = client_env
    m = client.post("/api/members", json={"display_name": "妈妈"}).json()
    ind = client.post("/api/indicators", json={"canonical_name": "乙肝表面抗原"}).json()
    client.post(
        "/api/observations",
        json={
            "member_id": m["id"],
            "indicator_id": ind["id"],
            "observed_at": "2026-10-01",
            "value_text": "阴性",
        },
    )
    inds = client.get(f"/api/indicators?member_id={m['id']}").json()
    matched = [i for i in inds if i["id"] == ind["id"]][0]
    assert matched["confirmed_count"] == 1

    trend = client.get(f"/api/indicators/{ind['id']}/trend?member_id={m['id']}").json()
    assert len(trend["text_records"]) == 1
    assert trend["text_records"][0]["value_text"] == "阴性"


def test_reanalysis_inherits_rejected_and_confirmed_candidates(client_env):
    client, fake, _ = client_env
    m = client.post("/api/members", json={"display_name": "妈妈"}).json()
    doc = client.post(
        "/api/documents/upload",
        params={"member_id": m["id"]},
        files=[("files", ("lab.pdf", io.BytesIO(b"%PDF-reanalyze"), "application/pdf"))],
    ).json()["results"][0]["document"]
    fake.set_ocr_text(doc["archive_document_id"], "检验报告\n2026-11-01\n协和医院\n空腹血糖 6.5 mmol/L (3.9-6.1)")

    r1 = client.post(f"/api/documents/{doc['id']}/analyze").json()
    assert client.post(f"/api/analysis-runs/{r1['id']}/confirm", json={"candidate_index": 0}).status_code == 201
    assert client.post(f"/api/analysis-runs/{r1['id']}/reject", json={"candidate_index": 1}).status_code == 200

    r2 = client.post(f"/api/documents/{doc['id']}/analyze").json()
    assert 0 in r2["output"]["confirmed_indices"]
    assert 1 in r2["output"]["rejected_indices"]


def test_portable_import_restores_analysis_run_and_export_strips_ai_key(client_env):
    client, fake, Session = client_env
    # 写入一个本地 Ollama + 示例 API Key,确认整机备份 ZIP 不带明文 Key
    client.put(
        "/api/ai/config",
        json={
            "enabled": True,
            "provider": "custom",
            "base_url": "http://127.0.0.1:11434/v1",
            "model": "qwen3:8b",
            "api_key": "sk-secret-do-not-leak",
            "allow_remote": False,
        },
    )
    zip_bytes = client.get("/api/system/backup/export").content
    with zipfile.ZipFile(io.BytesIO(zip_bytes)) as zf:
        db_bytes = zf.read("assistant/app.db")
    with tempfile.NamedTemporaryFile(suffix=".db") as tmp:
        tmp.write(db_bytes)
        tmp.flush()
        conn = sqlite3.connect(tmp.name)
        row = conn.execute("SELECT value_json FROM app_settings WHERE key='ai_config'").fetchone()
        conn.close()
        assert json.loads(row[0])["api_key"] == ""

    # 模拟一份带候选的 iOS 备份包导入桌面端,桌面端应能查到 AnalysisRun
    m = client.post("/api/members", json={"display_name": "妈妈"}).json()
    doc = client.post(
        "/api/documents/upload",
        params={"member_id": m["id"]},
        files=[("files", ("ios.pdf", io.BytesIO(b"%PDF-ios-cand"), "application/pdf"))],
    ).json()["results"][0]["document"]
    fake.set_ocr_text(doc["archive_document_id"], "检验报告 2026-11-10 协和医院\n肌酐 75 umol/L (41-81)")
    client.post(f"/api/documents/{doc['id']}/analyze")
    portable = client.post("/api/system/backup/export-portable", json={"password": ""}).content

    # 删除本地记录后再导入,验证 AnalysisRun 被恢复
    client.delete(f"/api/documents/{doc['id']}")
    r = client.post(
        "/api/system/backup/import-portable",
        files={"file": ("ios.lma-backup", io.BytesIO(portable), "application/zip")},
        data={"password": ""},
    )
    assert r.status_code == 200
    runs = client.get(f"/api/documents/{doc['id']}/analysis").json()
    assert len(runs) == 1
    assert len(runs[0]["output"]["candidates"]) >= 1

    # 验证过期会话会在新登录时被自动清理
    with Session() as db:
        db.add(
            AuthSession(
                id="expired-session-id",
                csrf_token="expired-csrf",
                expires_at=datetime.now(timezone.utc) - timedelta(hours=2),
            )
        )
        db.commit()
    client.post("/api/auth/login", json={"password": "strong-password-123"})
    with Session() as db:
        assert db.get(AuthSession, "expired-session-id") is None


def test_unified_search_supports_doc_type_and_condition_filters(client_env):
    client, fake, _ = client_env
    m = client.post("/api/members", json={"display_name": "妈妈"}).json()
    cond = client.post("/api/conditions", json={"name": "糖尿病"}).json()
    enc = client.post(
        "/api/encounters",
        json={"member_id": m["id"], "hospital": "协和医院", "diagnosis_text": "糖尿病复查"},
    ).json()
    client.post(f"/api/conditions/{cond['id']}/link", json={"target": "encounter", "target_id": enc["id"]})

    d1 = client.post(
        "/api/documents/upload",
        params={"member_id": m["id"], "encounter_id": enc["id"], "document_type": "lab_report"},
        files=[("files", ("血糖报告.pdf", io.BytesIO(b"%PDF-sugar"), "application/pdf"))],
    ).json()["results"][0]["document"]
    fake.set_ocr_text(d1["archive_document_id"], "协和医院 糖尿病 血糖报告")
    client.post(f"/api/conditions/{cond['id']}/link", json={"target": "document", "target_id": d1["id"]})

    res = client.get(
        f"/api/search?q=血糖&member_id={m['id']}&document_type=lab_report&condition_id={cond['id']}"
    ).json()
    assert len(res["fulltext"]["items"]) == 1
    assert res["fulltext"]["items"][0]["encounter_id"] == enc["id"]

    res_other = client.get(
        f"/api/search?q=血糖&member_id={m['id']}&document_type=invoice"
    ).json()
    assert res_other["fulltext"]["items"] == []


def test_structured_search_does_not_leak_other_member_expenses(client_env):
    """成员 B 无就诊记录时按 member_id 搜索,不得泄露成员 A 的费用。"""
    client, fake, _ = client_env
    m_a = client.post("/api/members", json={"display_name": "妈妈"}).json()
    m_b = client.post("/api/members", json={"display_name": "爸爸"}).json()

    enc_a = client.post("/api/encounters", json={"member_id": m_a["id"], "hospital": "甲医院"}).json()
    client.post(
        "/api/expenses",
        json={"encounter_id": enc_a["id"], "total_amount_cents": 88800, "expense_date": "2026-10-01"},
    )

    # 爸爸没有任何就诊,也不应搜出妈妈的费用
    res_b = client.get(f"/api/search/structured?member_id={m_b['id']}").json()
    assert res_b["expenses"] == []

    # 爸爸有一张未归入就诊的已确认发票,应能被搜出且不含妈妈的费用
    up = client.post(
        "/api/documents/upload",
        params={"member_id": m_b["id"]},
        files=[("files", ("b_inv.pdf", io.BytesIO(b"%PDF-b-inv"), "application/pdf"))],
    ).json()
    doc_b = up["results"][0]["document"]
    fake.set_ocr_text(doc_b["archive_document_id"], "门诊收费票据\n2026-10-05\n总费用:66.00元")
    run = client.post(f"/api/documents/{doc_b['id']}/analyze").json()
    client.post(f"/api/analysis-runs/{run['id']}/confirm-all")

    res_b2 = client.get(f"/api/search/structured?member_id={m_b['id']}").json()
    assert [e["total_amount_cents"] for e in res_b2["expenses"]] == [6600]


def test_delete_member_handles_encounter_attached_doc_with_null_member(client_env):
    """挂在成员就诊下但 member_id 为空的单据也不应阻塞删除成员。"""
    client, _, Session = client_env
    from app.models import DocumentRef

    m = client.post("/api/members", json={"display_name": "临时成员"}).json()
    enc = client.post("/api/encounters", json={"member_id": m["id"], "hospital": "甲医院"}).json()
    with Session() as db:
        db.add(
            DocumentRef(
                archive_backend="fake",
                archive_document_id="orphan-1",
                member_id=None,
                encounter_id=enc["id"],
                title="无成员单据",
                sha256="deadbeef",
            )
        )
        db.commit()
    r = client.delete(f"/api/members/{m['id']}")
    assert r.status_code == 200


def test_rules_parser_real_world_ocr_enhancements():
    """验证真实日常高频单据:定性报告、千分位发票、2000后生日避让、标题区类型优先、体检中心机构名、双栏长行。"""
    from app.adapters.analysis.base import DocumentReference
    from app.adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter

    adapter = RuleBasedMedicalAnalysisAdapter()

    # 1. 尿常规 + 乙肝定性结果 + 2000后出生日期避让 + 体检中心机构名
    text1 = """爱康国宾健康管理中心 检验报告单
姓名:张小明 出生日期:2018-05-01
采样日期:2026-11-22
尿蛋白 阴性(-) 阴性
尿隐血 +- 阴性
乙肝表面抗原 阴性 阴性
白细胞计数 6.82 10^9/L 3.5-9.5    血红蛋白 128 g/L 115-150    血小板计数 216 10^9/L 125-350
"""
    res1 = adapter.analyze_document(DocumentReference(document_id="d1", ocr_text=text1))
    by_kind = {}
    for c in res1.candidates:
        by_kind.setdefault(c.kind, []).append(c.value)
    assert by_kind["document_type"][0]["document_type"] == "lab_report"
    assert by_kind["date"][0]["date"] == "2026-11-22"
    assert by_kind["hospital"][0]["hospital"] == "爱康国宾健康管理中心"
    obs1 = by_kind["observation"]
    assert any(o["name"] == "尿蛋白" and o["value_text"] == "阴性(-)" and o["value_numeric"] is None for o in obs1)
    assert any(o["name"] == "尿潜血" and o["raw_name"] == "尿隐血" and o["value_text"] == "+-" for o in obs1)
    assert any(o["name"] == "乙肝表面抗原" and o["value_text"] == "阴性" for o in obs1)
    assert any(o["name"] == "白细胞计数" and o["value_numeric"] == 6.82 for o in obs1)
    assert any(o["name"] == "血小板计数" and o["value_numeric"] == 216.0 for o in obs1)

    # 2. 财政医疗电子票据 + 千分位住院金额 + 分院括号
    text2 = """北京协和医院(东院) 医疗门诊收费电子票据
开票日期:2026-11-25
金额合计(小写) ¥12,480.50 元
医保统筹基金支付:9,200.00 元
个人现金支付:3,280.50 元
"""
    res2 = adapter.analyze_document(DocumentReference(document_id="d2", ocr_text=text2))
    c2 = {c.kind: c.value for c in res2.candidates}
    assert c2["document_type"]["document_type"] == "invoice"
    assert c2["hospital"]["hospital"] == "北京协和医院(东院)"
    assert c2["expense"]["amount_yuan"] == "12480.50"
    assert c2["expense"]["insurance_paid_yuan"] == "9200.00"
    assert c2["expense"]["self_pay_yuan"] == "3280.50"

    # 3. 门诊病历正文提到“费用清单”与“处方”,标题区优先应仍识别为门诊病历而非发票
    text3 = """上海瑞金医院 门诊病历
就诊日期:2026-11-26
主诉:咳嗽3天。
处理:已开具处方,费用清单见附页。
"""
    res3 = adapter.analyze_document(DocumentReference(document_id="d3", ocr_text=text3))
    c3 = {c.kind: c.value for c in res3.candidates}
    assert c3["document_type"]["document_type"] == "outpatient_record"

    # 4. 超声检查导引单(含"超声""检查"字样)应识别为导引/申请单而非影像报告,
    #    且单据上的"北京医保患者""血凝管""阿司匹林肠溶片 100mg"不应被误抓为检验指标
    text4 = """北京协和医院 门诊检验检查导引单
姓名:测试甲 北京医保患者 01012345 号
条码号:2603118921
采血管:血凝管 2.0 ml
检查项目:心脏彩色多普勒超声检查
地点:门诊楼 3 层
"""
    res4 = adapter.analyze_document(DocumentReference(document_id="d4", ocr_text=text4))
    assert res4.candidates[0].kind == "document_type"
    assert res4.candidates[0].value["document_type"] == "guidance"
    obs4 = [c.value for c in res4.candidates if c.kind == "observation"]
    assert obs4 == [], f"导引单不应提取出指标,实际:{obs4}"

    text5 = """北京协和医院 门诊处方笺
阿司匹林肠溶片 100 mg × 30片
阿托伐他汀钙片 20 mg 每晚一次
"""
    res5 = adapter.analyze_document(DocumentReference(document_id="d5", ocr_text=text5))
    obs5 = [c.value for c in res5.candidates if c.kind == "observation"]
    assert obs5 == [], f"处方药品剂量不应提取为指标,实际:{obs5}"


def test_real_screenshot_cbc_no_unit_asterisk_and_hash_codes():
    """真实设备截图样本:北京大学医院血常规(无单位列、*中文名、#/%缩写、粘连数值、误识↓为1)。"""
    from app.adapters.analysis.base import DocumentReference
    from app.adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter

    ocr = """北京大学医院检验科报告单
姓名：吴奇 门诊/住院号：2101211393 科室：内科 病区： 床号：
性别：男 年龄： 23岁 标本种类：血 标本说明： 标本编号：29
项目 结果 参考值 项目 结果 参考值
WBC *白细胞数 6.35 4.00~9.20 PCT 血小板比积
RBC *红细胞数 6.99 14.09~5.74
HGB *血红蛋白测定 137.0 131.0~172.0
HCT *红细胞比积 46.5 38.0~50.8
MCV *平均红细胞体积 66.5 + 82.6~99.1
MCH *平均红细胞血红蛋白量 19.6 •26.9~33.8 PLT
MCHC *平均红细胞血红蛋白浓度295 1 320～362
PLT# *血小板数 271 100~320
LYMPH%Y 淋巴细胞比值 45.8 120.0~40.0
MONO% 单核细胞比值 6.6 3.0~10.0
NEUT% 中性粒细胞比值 43.4 150.0~70.0
EO% 嗜酸性粒细胞比值 3.60 0.50～5.00
BASO% 嗜碱性粒细胞比值 0.60 0.00～1.00
LYMPH# 淋巴细胞数 2.9 0.8~4.0
MO# 单核细胞数 0.42 0.12~1.01
NEUT# 中性粒细胞数 2.8 2.0~7.0 RBC
EO# 嗜酸性粒细胞数 0.23 0.02~0.50 DIFF
BASO# 嗜碱性粒细胞数 0.04 0.00~1.00
RDW-CV 红细胞体积分布宽度 18.6 1 11.5~14.5
RDW-SD 红细胞体积分布宽度 38.8 37.0～54.0
PDW 血小板体积分布宽度 1 9.0~17.0
MPV 平均血小板体积 9.4~12.5
P-LCR 血小板大细胞率 13.0~43.0
送检医生 崔彦军 检验医笙 刘林林 审核医生 刘林林
标本接收时间：2023-03-20 9:26 报告时间：2023-03-20 9:30
此结果只对本标本负责 如有疑问请两日内复查"""

    res = RuleBasedMedicalAnalysisAdapter().analyze_document(DocumentReference(document_id="cbc", ocr_text=ocr))
    obs = {c.value["canonical_name"]: c.value for c in res.candidates if c.kind == "observation"}
    types = [c.value["document_type"] for c in res.candidates if c.kind == "document_type"]
    dates = [c.value["date"] for c in res.candidates if c.kind == "date"]

    assert types == ["lab_report"]
    assert dates == ["2023-03-20"]
    assert len(obs) >= 18, f"应至少提取 18 项有效指标,实际 {len(obs)} 项: {list(obs)}"
    assert obs["白细胞计数"]["value_numeric"] == 6.35
    assert obs["白细胞计数"]["unit"] == "10^9/L"
    assert obs["血红蛋白"]["value_numeric"] == 137.0
    assert obs["平均红细胞体积"]["flag"] == "↓"
    assert obs["平均红细胞体积"]["unit"] == "fL"
    assert obs["平均红细胞血红蛋白浓度"]["value_numeric"] == 295.0
    assert obs["平均红细胞血红蛋白浓度"]["flag"] == "↓"
    assert obs["血小板计数"]["value_numeric"] == 271.0
    assert obs["淋巴细胞百分比"]["value_numeric"] == 45.8
    assert obs["嗜酸性粒细胞计数"]["value_numeric"] == 0.23
    assert obs["红细胞体积分布宽度CV"]["unit"] == "%"
    assert obs["红细胞体积分布宽度SD"]["unit"] == "fL"
    # MPV / P-LCR 的 OCR 原文缺失结果列,只有参考区间,不应把区间下限误当检测值
    assert "平均血小板体积" not in obs
    assert "血小板大细胞率" not in obs


def test_expanded_ocr_rules_complex_labs_one_sided_refs_bp_expenses_and_todos():
    from app.adapters.analysis.base import DocumentReference
    from app.adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter

    # 1. 复杂生化/凝血/肿瘤标志物/单边参考区间/带括号与希腊字母名称/血压
    lab_ocr = """北京协和医院临床检验报告单
报告日期：20261110
γ-谷氨酰转肽酶 68.0 U/L ↑ 7~45
总胆固醇(TC) 5.82 mmol/L 偏高 <5.20
低密度脂蛋白胆固醇 3.85 mmol/L <3.40
高密度脂蛋白胆固醇 0.95 mmol/L ≥1.04
C反应蛋白 14.2 mq/L <10.0
25-羟维生素D 18.5 ng/mL 30.0~100.0
D-二聚体 0.62 mg/L <0.50
癌胚抗原(CEA) 6.4 ng/mL <=5.0
糖类抗原125 22.1 U/mL <35.0
PT 凝血酶原时间 12.4 s 9.8~12.1
血压：146/92 mmHg"""

    res = RuleBasedMedicalAnalysisAdapter().analyze_document(DocumentReference(document_id="lab2", ocr_text=lab_ocr))
    obs = {c.value["canonical_name"]: c.value for c in res.candidates if c.kind == "observation"}
    dates = [c.value["date"] for c in res.candidates if c.kind == "date"]
    assert dates == ["2026-11-10"]
    assert obs["γ-谷氨酰转肽酶"]["value_numeric"] == 68.0 and obs["γ-谷氨酰转肽酶"]["flag"] == "↑"
    assert obs["总胆固醇"]["value_numeric"] == 5.82 and obs["总胆固醇"]["flag"] == "↑"
    assert obs["低密度脂蛋白胆固醇"]["reference_high"] == 3.4 and obs["低密度脂蛋白胆固醇"]["flag"] == "↑"
    assert obs["高密度脂蛋白胆固醇"]["reference_low"] == 1.04 and obs["高密度脂蛋白胆固醇"]["flag"] == "↓"
    assert obs["C反应蛋白"]["unit"] == "mg/L" and obs["C反应蛋白"]["flag"] == "↑"
    assert obs["25-羟维生素D"]["value_numeric"] == 18.5 and obs["25-羟维生素D"]["flag"] == "↓"
    assert obs["D-二聚体"]["flag"] == "↑"
    assert obs["癌胚抗原"]["flag"] == "↑"
    assert obs["糖类抗原125"]["value_numeric"] == 22.1 and obs["糖类抗原125"].get("flag") is None
    assert obs["凝血酶原时间"]["unit"] == "s" and obs["凝血酶原时间"]["flag"] == "↑"
    assert obs["收缩压"]["value_numeric"] == 146.0 and obs["收缩压"]["flag"] == "↑"
    assert obs["舒张压"]["value_numeric"] == 92.0 and obs["舒张压"]["flag"] == "↑"

    # 2. 超声报告印象/提示 + 复查待办自动算截止日期
    us_ocr = """首都医科大学附属北京天坛医院超声检查报告
检查日期：2026-11-01
超声提示：1. 甲状腺右叶结节(TI-RADS 3类)；2. 轻度脂肪肝。
建议3个月后复查甲状腺彩超，2027-01-15门诊复诊。"""
    us_res = RuleBasedMedicalAnalysisAdapter().analyze_document(DocumentReference(document_id="us1", ocr_text=us_ocr))
    conds = [c.value["name"] for c in us_res.candidates if c.kind == "condition_link"]
    todos = [c.value for c in us_res.candidates if c.kind == "action_item"]
    assert any("甲状腺右叶结节" in x for x in conds)
    assert any("脂肪肝" in x for x in conds)
    assert any(t["due_date"] == "2027-01-30" and "复查甲状腺彩超" in t["title"] for t in todos)
    assert any(t["due_date"] == "2027-01-15" and "复诊" in t["title"] for t in todos)

    # 3. 医疗电子票据：高权重总额不被小计抢占；无总计词时自付+医保自动推断
    inv_ocr = """北京市医疗门诊收费票据(电子)
开票日期：2026-11-12
西药费小计：80.00
检查费小计：120.00
医疗费总额：528.40
医保统筹基金支付：340.00
个人现金支付：188.40"""
    inv_res = RuleBasedMedicalAnalysisAdapter().analyze_document(DocumentReference(document_id="inv1", ocr_text=inv_ocr))
    exps = [c.value for c in inv_res.candidates if c.kind == "expense"]
    assert len(exps) == 1
    assert exps[0]["amount_yuan"] == "528.40"
    assert exps[0]["insurance_paid_yuan"] == "340.00"
    assert exps[0]["self_pay_yuan"] == "188.40"

    infer_ocr = """医保结算单
医保统筹支付：210.50元
个人现金支付：89.50元"""
    infer_res = RuleBasedMedicalAnalysisAdapter().analyze_document(DocumentReference(document_id="inv2", ocr_text=infer_ocr))
    infer_exps = [c.value for c in infer_res.candidates if c.kind == "expense"]
    assert len(infer_exps) == 1 and infer_exps[0]["amount_yuan"] == "300.00"

    # 4. 多义缩写(PCT 降钙素原 vs 血小板比积、Tg 甲状腺球蛋白 vs 甘油三酯)消歧 + 化验单页脚免责声明不得误抓待办
    disambig_ocr = """北京大学医院检验科报告单
标本接收时间：2023-03-20
PCT 降钙素原 0.85 ng/mL <0.5
Tg 甲状腺球蛋白 12.5 ng/mL 1.4~78
PCT 0.90 ng/mL <0.5
TG 2.40 mmol/L <1.7
此结果只对本标本负责 如有疑问请两日内复查"""
    dis_res = RuleBasedMedicalAnalysisAdapter().analyze_document(DocumentReference(document_id="dis1", ocr_text=disambig_ocr))
    dis_obs = [c.value for c in dis_res.candidates if c.kind == "observation"]
    dis_todos = [c.value for c in dis_res.candidates if c.kind == "action_item"]
    assert any(o["canonical_name"] == "降钙素原" and o["value_numeric"] == 0.85 for o in dis_obs)
    assert any(o["canonical_name"] == "降钙素原" and o["value_numeric"] == 0.90 for o in dis_obs)
    assert any(o["canonical_name"] == "甲状腺球蛋白" and o["value_numeric"] == 12.5 for o in dis_obs)
    assert any(o["canonical_name"] == "甘油三酯" and o["value_numeric"] == 2.40 for o in dis_obs)
    assert dis_todos == [], f"页脚免责声明不应误抓待办,实际: {dis_todos}"


def test_cross_member_reference_guards_and_condition_link_encounter_sync(client_env):
    """对抗性验证:禁止跨成员挂载指标/费用;单据确认疾病关联后,所属就诊必须同步出现在疾病档案(AC-05)。"""
    client, fake, _ = client_env
    m1 = client.post("/api/members", json={"display_name": "妈妈"}).json()
    m2 = client.post("/api/members", json={"display_name": "爸爸"}).json()
    enc1 = client.post("/api/encounters", json={
        "member_id": m1["id"], "encounter_date": "2026-11-20", "hospital": "虚构市第一医院",
    }).json()
    enc2 = client.post("/api/encounters", json={
        "member_id": m2["id"], "encounter_date": "2026-11-20", "hospital": "虚构市第二医院",
    }).json()
    ind = client.post("/api/indicators", json={"canonical_name": "白细胞计数"}).json()

    # 1. 跨成员创建指标记录(妈妈的指标挂到爸爸的就诊)必须返回 400
    r_bad_obs = client.post("/api/observations", json={
        "member_id": m1["id"], "indicator_id": ind["id"], "encounter_id": enc2["id"],
        "observed_at": "2026-11-20", "value_numeric": 6.5,
    })
    assert r_bad_obs.status_code == 400 and "成员不一致" in r_bad_obs.json()["detail"]

    # 2. 跨成员费用关联(爸爸就诊的费用挂到妈妈的单据)必须返回 400
    doc1 = client.post(
        "/api/documents/upload",
        params={"member_id": m1["id"], "encounter_id": enc1["id"]},
        files=[("files", ("cbc.pdf", io.BytesIO(b"%PDF-cbc-cross"), "application/pdf"))],
    ).json()["results"][0]["document"]
    r_bad_exp = client.post("/api/expenses", json={
        "encounter_id": enc2["id"], "document_id": doc1["id"], "total_amount_cents": 10000,
    })
    assert r_bad_exp.status_code == 400 and "不同家庭成员" in r_bad_exp.json()["detail"]

    # 3. 单据归入就诊后,确认诊断候选应同时写入 DocumentCondition 与 EncounterCondition
    fake.set_ocr_text(doc1["archive_document_id"], "虚构市第一医院检验报告 临床诊断：高脂血症 WBC 6.35 4.0~9.2")
    run = client.post(f"/api/documents/{doc1['id']}/analyze").json()
    r_all = client.post(f"/api/analysis-runs/{run['id']}/confirm-all").json()
    assert r_all["ok"] is True, r_all

    conds = client.get("/api/conditions").json()
    hyper = next(c for c in conds if "高脂血症" in c["name"])
    archive = client.get(f"/api/conditions/{hyper['id']}/archive").json()
    linked_enc_ids = [e["id"] for e in archive["encounters"]]
    assert enc1["id"] in linked_enc_ids, "确认单据疾病候选后,其所属就诊也应出现在疾病档案中"


def test_orphan_label_line_pairing_and_glued_cn_en_names():
    """真实 Vision 错行兜底:孤儿项目名与下一行同单位数值行安全合并;中英文无空格连写归一化。"""
    from app.adapters.analysis.base import DocumentReference
    from app.adapters.analysis.rules import RuleBasedMedicalAnalysisAdapter

    misaligned_ocr = """检验报告单
报告日期：2026年11月1日
项目 结果 单位 参考区间
肌酐Cr
87 umol/L 57-97
尿素氮 BUN
5.2 mmol/L 2.6-7.5
血红蛋白Hb
138g/L 130-175
白细胞计数
5.2 mmol/L 3.5-9.5"""
    res = RuleBasedMedicalAnalysisAdapter().analyze_document(DocumentReference(document_id="orphan", ocr_text=misaligned_ocr))
    obs = {c.value["canonical_name"]: c.value for c in res.candidates if c.kind == "observation"}
    assert obs["肌酐"]["value_numeric"] == 87.0
    assert obs["尿素氮"]["value_numeric"] == 5.2
    assert obs["血红蛋白"]["value_numeric"] == 138.0
    # 白细胞计数与下一行 mmol/L 单位不兼容,严禁跨指标错配
    assert "白细胞计数" not in obs



