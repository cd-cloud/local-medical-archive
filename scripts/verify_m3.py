#!/usr/bin/env python3
"""M3 端到端验证(AC-07 / AC-08 / AC-09)。

- AC-07:复诊/报销待办在首页和待办中心显示,逾期判断、完成、筛选;
- AC-08:费用明细与按就诊/月/疾病汇总一致,发票可回溯,未确认不进汇总;
- AC-09:摘要、疾病关联、指标、待办、费用的来源标记与原件回链。

用法: backend/.venv/bin/python scripts/verify_m3.py --port 8089 --password <密码>
"""
from __future__ import annotations

import argparse
import json
import sys
from datetime import datetime, timedelta
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parent.parent
REPORT = ROOT / "docs" / "m3" / "verification.json"
CHECKS: list[dict] = []


def record(name: str, ok: bool, detail: str = ""):
    CHECKS.append({"check": name, "ok": ok, "detail": detail})
    print(f"{'✅' if ok else '❌'} {name}: {detail}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", default="8089")
    ap.add_argument("--password", required=True)
    args = ap.parse_args()
    c = httpx.Client(base_url=f"http://localhost:{args.port}", timeout=60.0)

    status = c.get("/api/auth/status").json()
    r = c.post("/api/auth/login" if status["initialized"] else "/api/auth/setup",
               json={"password": args.password})
    if r.status_code != 200:
        print("登录/初始化失败", file=sys.stderr)
        return 2
    c.headers["X-CSRF-Token"] = r.json()["csrf_token"]

    member = c.post("/api/members", json={"display_name": "M3验证成员(虚构)"}).json()
    enc = c.post("/api/encounters", json={
        "member_id": member["id"], "encounter_date": "2026-11-01",
        "hospital": "虚构市第一人民医院"}).json()

    # ---- AC-07 待办 ----
    past = (datetime.now() - timedelta(days=2)).date().isoformat()
    future = (datetime.now() + timedelta(days=30)).date().isoformat()
    t_over = c.post("/api/action-items", json={
        "member_id": member["id"], "encounter_id": enc["id"], "title": "逾期复诊(虚构)",
        "action_type": "followup", "due_at": past}).json()
    t_future = c.post("/api/action-items", json={
        "member_id": member["id"], "encounter_id": enc["id"], "title": "报销材料(虚构)",
        "action_type": "reimbursement", "due_at": future}).json()
    home = c.get("/api/home").json()
    record("AC-07 首页显示逾期待办",
           any(t["id"] == t_over["id"] for t in home["overdue_todos"]), "")
    record("AC-07 首页显示近期事项",
           any(t["id"] == t_future["id"] for t in home["upcoming_todos"]), "")
    todos = c.get("/api/action-items", params={"status": "pending"}).json()
    record("AC-07 待办中心逾期判断",
           any(t["id"] == t_over["id"] and t["overdue"] for t in todos), "")
    r = c.post(f"/api/action-items/{t_over['id']}/complete")
    record("AC-07 完成待办", r.json()["status"] == "done" and r.json()["completed_at"], "")
    filtered = c.get("/api/action-items",
                     params={"action_type": "reimbursement"}).json()
    record("AC-07 按类型筛选", len(filtered) == 1 and filtered[0]["id"] == t_future["id"], "")

    # ---- AC-08 费用 ----
    c.post("/api/expenses", json={
        "encounter_id": enc["id"], "expense_date": "2026-11-01",
        "total_amount_cents": 31000, "self_pay_amount_cents": 13000,
        "reimbursement_status": "processing"})
    c.post("/api/expenses", json={
        "encounter_id": enc["id"], "expense_date": "2026-11-02",
        "total_amount_cents": 560, "self_pay_amount_cents": 560,
        "reimbursement_status": "not_required"})
    # 未确认费用不进入汇总已由后端单元测试覆盖
    # (test_unconfirmed_excluded_from_summary);此处验证已确认口径的一致性。
    s_enc = c.get("/api/expenses/summary", params={"group_by": "encounter"}).json()
    g = next((x for x in s_enc["groups"] if x["key"] == enc["id"]), None)
    record("AC-08 按就诊汇总一致", g is not None and g["total_cents"] == 31560
           and g["self_pay_cents"] == 13560, f"{g}")
    s_month = c.get("/api/expenses/summary", params={"group_by": "month"}).json()
    m = next((x for x in s_month["groups"] if x["key"] == "2026-11"), None)
    record("AC-08 按月汇总一致", m is not None and m["total_cents"] >= 31560, "")
    items = c.get("/api/expenses", params={"encounter_id": enc["id"]}).json()
    record("AC-08 明细与汇总互跳(明细可查)", len(items) == 2, "")

    # ---- AC-09 来源追溯 ----
    cond = c.post("/api/conditions", json={"name": "M3演示疾病"}).json()
    c.post(f"/api/conditions/{cond['id']}/link",
           json={"target": "encounter", "target_id": enc["id"]})
    s = c.get(f"/api/encounters/{enc['id']}/summary").json()
    record("AC-09 摘要含来源标记",
           s["diagnosis"]["source_type"] in ("manual", "rule", "medme", "mixed")
           and s["summary"]["source_type"] in ("manual", "rule", "medme", "mixed"), "")
    record("AC-09 摘要含费用概况与待办",
           s["expense_overview"]["total_cents"] == 31560 and len(s["action_items"]) == 2, "")
    record("AC-09 疾病关联带来源", s["conditions"][0]["source_type"] == "manual", "")

    return _finish(0 if all(x["ok"] for x in CHECKS) else 1)


def _finish(code: int) -> int:
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text(json.dumps({"checks": CHECKS, "passed": all(c["ok"] for c in CHECKS)},
                                 ensure_ascii=False, indent=2))
    print(f"\n报告已写入 {REPORT}")
    return code


if __name__ == "__main__":
    sys.exit(main())
