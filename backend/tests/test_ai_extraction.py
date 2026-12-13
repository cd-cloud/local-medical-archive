"""AI 单据结构化提取与已归档就诊批量整理的离线回归测试(不访问真实远程 API)。"""
import io

import httpx
import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.ai import AIProposalDraft, AIUnavailableError
from app.adapters.archive.fake import FakeAdapter
from app.db import Base, get_db, make_engine
from app.deps import get_archive_adapter
from app.main import app
from app.services.ai import extract_document_candidates, merge_ai_and_rule_candidates
from app.services.analysis import candidate_fingerprint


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


class _StubProvider:
    provider_name = "kimi"
    model_name = "stub-model"

    def __init__(self, payload: dict):
        self._payload = payload

    def propose(self, task_type, context, output_schema):
        return AIProposalDraft(
            task_type=task_type,
            payload=self._payload,
            provider="kimi",
            model="stub-model",
            prompt_version="v2",
        )


def test_extract_document_candidates_and_merge_dedup():
    payload = {
        "document_type": "lab_report",
        "document_date": "2026-11-20",
        "hospital": "北京大学医院",
        "diagnoses": ["高脂血症"],
        "observations": [
            {"name": "白细胞计数", "value_numeric": 6.35, "unit": "10^9/L", "reference_low": 4.0, "reference_high": 9.2},
            {"name": "血小板计数", "value_numeric": 271.0, "unit": "10^9/L", "reference_low": 100.0, "reference_high": 320.0},
            {"name": "尿蛋白", "value_text": "阴性(-)"},
            {"name": "", "value_numeric": 1.0},
        ],
        "expense": {"total_yuan": "486.50", "self_pay_yuan": "174.50", "insurance_paid_yuan": "312.00"},
        "action_items": [{"title": "3个月后复查", "action_type": "exam", "due_date": "2027-02-20"}],
    }
    cands = extract_document_candidates(_StubProvider(payload), "北京大学医院检验科报告单")
    kinds = [c["kind"] for c in cands]
    assert kinds.count("observation") == 3
    assert kinds.count("action_item") == 1
    assert kinds.count("expense") == 1

    rule_out = {
        "candidates": [
            {"kind": "document_type", "value": {"document_type": "other"}},
            {"kind": "observation", "value": {"name": "白细胞计数", "value_numeric": 6.35, "unit": "10^9/L"}},
            {"kind": "observation", "value": {"name": "红细胞计数", "value_numeric": 6.99, "unit": "10^12/L"}},
        ]
    }
    merged = merge_ai_and_rule_candidates(rule_out, cands)["candidates"]
    fps = [candidate_fingerprint(c) for c in merged]
    assert len(fps) == len(set(fps)), "AI 与规则重复项应被去重"
    assert merged[0]["value"]["document_type"] == "lab_report"


def test_analyze_ai_endpoint_and_batch_organize_accept(client_env, monkeypatch):
    client, fake, _ = client_env
    from app.services import runtime_config

    doc_payload = {
        "document_type": "lab_report",
        "document_date": "2026-11-20",
        "hospital": "北京大学医院",
        "diagnoses": ["高脂血症"],
        "observations": [
            {"name": "白细胞计数", "value_numeric": 6.35, "unit": "10^9/L", "reference_low": 4.0, "reference_high": 9.2},
        ],
        "expense": None,
        "action_items": [{"title": "1个月后复查血常规", "action_type": "exam", "due_date": "2026-12-20"}],
    }
    enc_payload = {
        "encounter_date": "2026-11-20",
        "hospital": "北京大学医院",
        "department": "内科",
        "diagnosis_text": "高脂血症",
        "summary_text": "血常规未见明显异常,建议定期复查。",
        "conditions": ["高脂血症"],
        "observations": [
            {"name": "白细胞计数", "value_numeric": 6.35, "unit": "10^9/L", "reference_low": 4.0, "reference_high": 9.2},
        ],
        "expenses": [{"total_yuan": "120.00", "self_pay_yuan": "40.00", "insurance_paid_yuan": "80.00"}],
        "action_items": [{"title": "1个月后复查血常规", "action_type": "exam", "due_date": "2026-12-20"}],
    }

    class _StubOpenAI:
        provider_name = "kimi"
        model_name = "kimi-k2-stub"

        def __init__(self, **kwargs):
            pass

        def propose(self, task_type, context, output_schema):
            payload = enc_payload if task_type == "encounter_organize_draft" else doc_payload
            return AIProposalDraft(
                task_type=task_type, payload=payload, provider="kimi",
                model="kimi-k2-stub", prompt_version="v2",
            )

    monkeypatch.setattr(runtime_config, "OpenAICompatProvider", _StubOpenAI)
    saved = client.put("/api/ai/config", json={
        "enabled": True, "provider": "kimi", "base_url": "https://api.moonshot.cn/v1",
        "model": "kimi-k2-stub", "api_key": "sk-test-stub", "allow_remote": True,
    })
    assert saved.status_code == 200

    m = client.post("/api/members", json={"display_name": "妈妈"}).json()
    enc = client.post("/api/encounters", json={"member_id": m["id"], "encounter_date": "2026-11-20"}).json()
    doc = client.post(
        "/api/documents/upload",
        params={"member_id": m["id"], "encounter_id": enc["id"]},
        files=[("files", ("cbc.pdf", io.BytesIO(b"%PDF-cbc-ai"), "application/pdf"))],
    ).json()["results"][0]["document"]
    fake.set_ocr_text(doc["archive_document_id"], "北京大学医院检验科报告单 2023-03-20\nWBC *白细胞数 6.35 4.00~9.20")

    # 1. 单据级 AI 提取 → 确认全部候选(含后续待办)
    run = client.post(f"/api/documents/{doc['id']}/analyze-ai").json()
    assert "ai" in run["provider"]
    todo_cands = [c for c in run["output"]["candidates"] if c["kind"] == "action_item"]
    assert len(todo_cands) == 1
    r_all = client.post(f"/api/analysis-runs/{run['id']}/confirm-all").json()
    assert r_all["ok"] is True

    # 2. 已归档就诊批量 AI 整理 → 采用草稿
    batch = client.post("/api/ai/batch-organize", json={"member_id": m["id"], "limit": 5}).json()
    assert batch["created_count"] == 1
    prop_id = batch["proposals"][0]["id"]
    acc = client.post(f"/api/ai/proposals/{prop_id}/accept", json={"overrides": None})
    assert acc.status_code == 200

    summary = client.get(f"/api/encounters/{enc['id']}/summary").json()
    assert summary["diagnosis"]["text"] == "高脂血症"
    assert summary["expense_overview"]["total_cents"] == 12000
    assert summary["expense_overview"]["insurance_paid_cents"] == 8000
    # 单据确认时已写入同名同期待办,就诊草稿采用时不得重复
    assert len(summary["action_items"]) == 1


def test_merge_remaps_confirmed_and_rejected_indices():
    rule_out = {
        "candidates": [
            {"kind": "document_type", "value": {"document_type": "other"}},
            {"kind": "observation", "value": {"name": "红细胞计数", "value_numeric": 6.99, "unit": "10^12/L"}},
            {"kind": "observation", "value": {"name": "白细胞计数", "value_numeric": 6.35, "unit": "10^9/L"}},
        ],
        "confirmed_indices": [1],
        "rejected_indices": [2],
    }
    ai_cands = [
        {"kind": "document_type", "value": {"document_type": "lab_report"}},
        {"kind": "date", "value": {"date": "2026-11-20"}},
        {"kind": "hospital", "value": {"hospital": "北京大学医院"}},
        {"kind": "observation", "value": {"name": "白细胞计数", "value_numeric": 6.35, "unit": "10^9/L"}},
    ]
    out = merge_ai_and_rule_candidates(rule_out, ai_cands)
    cands = out["candidates"]
    # AI 把 document_type/date/hospital 放到了前面,原先下标 1/2 对应的观测应顺延到 3/4
    assert [cands[i]["value"]["name"] for i in out["confirmed_indices"]] == ["红细胞计数"]
    assert [cands[i]["value"]["name"] for i in out["rejected_indices"]] == ["白细胞计数"]


def test_encounter_draft_creates_brand_new_indicator_dedups_and_sanitizes_action_type(client_env, monkeypatch):
    client, fake, _ = client_env
    from app.services import runtime_config

    enc_payload = {
        "encounter_date": "2026-11-21",
        "hospital": "协和医院",
        "diagnosis_text": "亚临床甲减",
        "summary_text": "新增全新指标与重复条目测试。",
        "conditions": ["亚临床甲减", "亚临床甲减"],
        "observations": [
            {"name": "全新未知特种指标X", "value_numeric": 12.3, "unit": "ng/mL"},
            {"name": "全新未知特种指标X", "value_numeric": 12.3, "unit": "ng/mL"},
        ],
        "expenses": [
            {"total_yuan": "88.00", "self_pay_yuan": "20.00", "insurance_paid_yuan": "68.00"},
            {"total_yuan": "88.00", "self_pay_yuan": "20.00", "insurance_paid_yuan": "68.00"},
        ],
        "action_items": [
            {"title": "复查甲功五项", "action_type": "复查(非法中文)", "due_date": "2027-01-10"},
            {"title": "复查甲功五项", "action_type": "exam", "due_date": "2027-01-10"},
        ],
    }

    class _StubOpenAI:
        provider_name = "kimi"
        model_name = "kimi-k2-stub"

        def __init__(self, **kwargs):
            pass

        def propose(self, task_type, context, output_schema):
            return AIProposalDraft(
                task_type=task_type, payload=enc_payload, provider="kimi",
                model="kimi-k2-stub", prompt_version="v2",
            )

    monkeypatch.setattr(runtime_config, "OpenAICompatProvider", _StubOpenAI)
    assert client.put("/api/ai/config", json={
        "enabled": True, "provider": "kimi", "base_url": "https://api.moonshot.cn/v1",
        "model": "kimi-k2-stub", "api_key": "sk-test-stub", "allow_remote": True,
    }).status_code == 200

    m = client.post("/api/members", json={"display_name": "爸爸"}).json()
    enc = client.post("/api/encounters", json={"member_id": m["id"], "encounter_date": "2026-11-21"}).json()
    doc = client.post(
        "/api/documents/upload",
        params={"member_id": m["id"], "encounter_id": enc["id"]},
        files=[("files", ("thyroid.pdf", io.BytesIO(b"%PDF-thyroid"), "application/pdf"))],
    ).json()["results"][0]["document"]
    fake.set_ocr_text(doc["archive_document_id"], "协和医院检验报告 全新未知特种指标X 12.3 ng/mL")

    batch = client.post("/api/ai/batch-organize", json={"member_id": m["id"], "limit": 5}).json()
    assert batch["created_count"] == 1
    # 按 task_type 筛选 pending 草稿应能恢复
    pending = client.get("/api/ai/proposals", params={
        "target_type": "encounter", "task_type": "encounter_organize_draft", "status": "pending",
    }).json()
    assert len(pending) == 1

    acc = client.post(f"/api/ai/proposals/{pending[0]['id']}/accept", json={"overrides": None})
    assert acc.status_code == 200, acc.text

    summary = client.get(f"/api/encounters/{enc['id']}/summary").json()
    assert len(summary["observations"]) == 1
    assert summary["observations"][0]["indicator_name"] == "全新未知特种指标X"
    assert summary["expense_overview"]["total_cents"] == 8800
    assert len(summary["action_items"]) == 1
    assert summary["action_items"][0]["action_type"] == "followup"


def test_encounter_draft_same_day_different_encounters_not_deduped_across_encounters(client_env, monkeypatch):
    """对抗性验证:同一成员同一天两家不同医院、数值恰好相同的指标,在分别采用两次就诊草稿时不得互相吞掉。"""
    client, fake, _ = client_env
    from app.services import runtime_config

    payload = {
        "encounter_date": "2026-11-22",
        "hospital": "医院A",
        "observations": [{"name": "白细胞计数", "value_numeric": 6.35, "unit": "10^9/L"}],
        "expenses": [],
        "action_items": [],
    }

    class _StubOpenAI:
        provider_name = "kimi"
        model_name = "kimi-k2-stub"

        def __init__(self, **kwargs):
            pass

        def propose(self, task_type, context, output_schema):
            return AIProposalDraft(
                task_type=task_type, payload=payload, provider="kimi",
                model="kimi-k2-stub", prompt_version="v2",
            )

    monkeypatch.setattr(runtime_config, "OpenAICompatProvider", _StubOpenAI)
    assert client.put("/api/ai/config", json={
        "enabled": True, "provider": "kimi", "base_url": "https://api.moonshot.cn/v1",
        "model": "kimi-k2-stub", "api_key": "sk-test-stub", "allow_remote": True,
    }).status_code == 200

    m = client.post("/api/members", json={"display_name": "妈妈"}).json()
    e1 = client.post("/api/encounters", json={"member_id": m["id"], "encounter_date": "2026-11-22"}).json()
    e2 = client.post("/api/encounters", json={"member_id": m["id"], "encounter_date": "2026-11-22"}).json()
    for idx, enc in enumerate((e1, e2), start=1):
        doc = client.post(
            "/api/documents/upload",
            params={"member_id": m["id"], "encounter_id": enc["id"]},
            files=[("files", (f"lab{idx}.pdf", io.BytesIO(f"%PDF-lab-{idx}".encode()), "application/pdf"))],
        ).json()["results"][0]["document"]
        fake.set_ocr_text(doc["archive_document_id"], "白细胞计数 6.35 10^9/L")

    batch = client.post("/api/ai/batch-organize", json={"member_id": m["id"], "limit": 5}).json()
    assert batch["created_count"] == 2
    for p in batch["proposals"]:
        r = client.post(f"/api/ai/proposals/{p['id']}/accept", json={"overrides": None})
        assert r.status_code == 200 and r.json()["result"]["added"] == 1

    s1 = client.get(f"/api/encounters/{e1['id']}/summary").json()
    s2 = client.get(f"/api/encounters/{e2['id']}/summary").json()
    assert len(s1["observations"]) == 1
    assert len(s2["observations"]) == 1, "同日不同就诊的同数值指标不应被跨就诊去重吞掉"


def test_openai_compat_strips_markdown_code_fences(monkeypatch):
    from app.adapters.ai.openai_compat import OpenAICompatProvider

    class _FakeResp:
        status_code = 200

        def json(self):
            return {"choices": [{"message": {"content": '```json\n{"ok": true}\n```'}}]}

    monkeypatch.setattr(httpx, "post", lambda *a, **kw: _FakeResp())
    provider = OpenAICompatProvider(
        provider="kimi", base_url="https://api.moonshot.cn/v1",
        api_key="sk-test", model="kimi-k2", allow_remote=True,
    )
    draft = provider.propose("document_classification", {"prompt": "hi"}, {})
    assert draft.payload == {"ok": True}


def test_deepseek_preset_config_and_request_adaptation(client_env, monkeypatch):
    from app.adapters.ai.openai_compat import OpenAICompatProvider
    from app.services.ai import _SYSTEM

    client, _, _ = client_env
    saved = client.put("/api/ai/config", json={
        "enabled": True, "provider": "deepseek", "base_url": "",
        "model": "", "api_key": "sk-deepseek-stub", "allow_remote": True,
    })
    assert saved.status_code == 200, saved.text
    body = saved.json()
    assert body["provider"] == "deepseek"
    assert body["base_url"] == "https://api.deepseek.com"
    assert body["model"] == "deepseek-flash"
    assert "sk-deepseek-stub" not in saved.text

    captured = {}

    def fake_post(url, headers=None, json=None, timeout=None):
        captured.update({"url": url, "headers": headers, "json": json})
        return httpx.Response(
            200,
            request=httpx.Request("POST", url),
            json={"choices": [{"finish_reason": "stop", "message": {
                "role": "assistant", "reasoning_content": "思考过程不应混入结果",
                "content": '{"ok": true}',
            }}]},
        )

    monkeypatch.setattr(httpx, "post", fake_post)
    r = client.post("/api/ai/test", json={
        "enabled": True, "provider": "deepseek", "base_url": "",
        "model": "", "allow_remote": True,
    })
    assert r.status_code == 200, r.text
    assert r.json()["ok"] is True and r.json()["provider"] == "deepseek"
    assert captured["url"] == "https://api.deepseek.com/chat/completions"
    assert captured["headers"]["Authorization"] == "Bearer sk-deepseek-stub"
    assert captured["json"]["model"] == "deepseek-flash"
    assert captured["json"]["thinking"] == {"type": "disabled"}
    assert captured["json"]["response_format"] == {"type": "json_object"}

    # Kimi 与旧版 reasoner 不携带 thinking 字段,避免 400
    OpenAICompatProvider(
        provider="kimi", base_url="", api_key="sk-k", model="", allow_remote=True
    ).propose("connection_test", {"prompt": "hi", "system": _SYSTEM}, {})
    assert "thinking" not in captured["json"]
    OpenAICompatProvider(
        provider="deepseek", base_url="", api_key="sk-d", model="deepseek-reasoner", allow_remote=True
    ).propose("connection_test", {"prompt": "hi", "system": _SYSTEM}, {})
    assert "thinking" not in captured["json"]


def test_deepseek_error_codes_and_response_guards(monkeypatch):
    from app.adapters.ai.openai_compat import OpenAICompatProvider

    provider = OpenAICompatProvider(
        provider="deepseek", base_url="", api_key="sk-d",
        model="deepseek-flash", allow_remote=True,
    )
    secret_body = "患者张三 肌酐 87 病历原文不应出现在错误信息中"

    for code, expected in ((402, "余额不足"), (429, "过于频繁"), (503, "过载")):
        monkeypatch.setattr(httpx, "post", lambda *a, _c=code, **kw: httpx.Response(
            _c, request=httpx.Request("POST", "https://api.deepseek.com/chat/completions"),
            text=secret_body,
        ))
        with pytest.raises(AIUnavailableError) as exc_info:
            provider.propose("connection_test", {"prompt": "hi"}, {})
        assert expected in str(exc_info.value)
        assert secret_body not in str(exc_info.value)

    legacy = OpenAICompatProvider(
        provider="deepseek", base_url="", api_key="sk-d", model="deepseek-chat", allow_remote=True,
    )
    monkeypatch.setattr(httpx, "post", lambda *a, **kw: httpx.Response(
        400, request=httpx.Request("POST", "https://api.deepseek.com/chat/completions"),
        json={"error": {"message": "Model Not Exist"}},
    ))
    with pytest.raises(AIUnavailableError, match="已从 DeepSeek 官方下线"):
        legacy.propose("connection_test", {"prompt": "hi"}, {})

    # JSON 模式未命中指令时 DeepSeek 可能返回纯空白字符
    monkeypatch.setattr(httpx, "post", lambda *a, **kw: httpx.Response(
        200, request=httpx.Request("POST", "https://api.deepseek.com/chat/completions"),
        json={"choices": [{"finish_reason": "stop", "message": {"content": "   \n  "}}]},
    ))
    with pytest.raises(AIUnavailableError, match="返回内容为空"):
        provider.propose("connection_test", {"prompt": "hi"}, {})

    # 输出达到 max_tokens 被截断
    monkeypatch.setattr(httpx, "post", lambda *a, **kw: httpx.Response(
        200, request=httpx.Request("POST", "https://api.deepseek.com/chat/completions"),
        json={"choices": [{"finish_reason": "length", "message": {"content": '{"observations": ['}}]},
    ))
    with pytest.raises(AIUnavailableError, match="被截断"):
        provider.propose("connection_test", {"prompt": "hi"}, {})


def test_merge_ai_and_rule_preserves_printed_title_but_allows_ai_on_body_fallback():
    ai_cands = [{"kind": "document_type", "value": {"document_type": "imaging_report"}, "provider": "ai"}]

    strong_rule = {
        "candidates": [
            {"kind": "document_type", "value": {"document_type": "guidance"}, "provider": "rule"},
        ]
    }
    merged = merge_ai_and_rule_candidates(strong_rule, ai_cands)["candidates"]
    assert merged[0]["value"]["document_type"] == "guidance"

    weak_body = {
        "candidates": [
            {"kind": "document_type", "value": {"document_type": "lab_report"}, "provider": "rule_body"},
        ]
    }
    merged_weak = merge_ai_and_rule_candidates(weak_body, ai_cands)["candidates"]
    assert merged_weak[0]["value"]["document_type"] == "imaging_report"

    confirmed_other = {
        "candidates": [
            {"kind": "document_type", "value": {"document_type": "invoice"}, "provider": "rule"},
        ],
        "confirmed_indices": [0],
    }
    confirmed_result = merge_ai_and_rule_candidates(confirmed_other, ai_cands)
    assert confirmed_result["candidates"][0]["value"]["document_type"] == "invoice"
    assert confirmed_result["confirmed_indices"] == [0]


def test_merge_ai_refines_invoice_to_reimbursement_and_respects_rejected_type():
    ai_reimb = [{"kind": "document_type", "value": {"document_type": "reimbursement"}, "provider": "ai"}]
    rule_invoice = {"candidates": [{"kind": "document_type", "value": {"document_type": "invoice"}, "provider": "rule"}]}
    assert merge_ai_and_rule_candidates(rule_invoice, ai_reimb)["candidates"][0]["value"]["document_type"] == "reimbursement"

    rejected_guidance = {
        "candidates": [{"kind": "document_type", "value": {"document_type": "guidance"}, "provider": "rule"}],
        "rejected_indices": [0],
    }
    merged = merge_ai_and_rule_candidates(rejected_guidance, ai_reimb)["candidates"]
    assert merged[0]["value"]["document_type"] == "reimbursement"


def test_shared_doc_type_regexes_compile_in_python_re():
    import re
    from app.shared_rules import load_shared_rules

    shared = load_shared_rules()
    for key in ("doc_type_rules", "header_short_rules"):
        assert shared.get(key), f"{key} 不应为空"
        for item in shared[key]:
            re.compile(item["pattern"])
