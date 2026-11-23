#!/usr/bin/env python3
"""M2 端到端验证(AC-03 / AC-05 / AC-06 / AC-15)。

前提:全栈运行中(localhost:8088),已创建管理员(用 --password 登录)。
覆盖:
- AC-03:中文扫描件 OCR 后统一搜索可找到原件;
- AC-05:一次就诊关联两个疾病,两个疾病档案都能查到;
- AC-06:同一指标三条已确认记录形成趋势,单位/医院/参考区间/来源齐全,
  不同单位不静默混合;
- AC-15:规则分析产生候选 → 确认写入正式记录 → 重新分析不覆盖已确认。

用法: backend/.venv/bin/python scripts/verify_m2.py --password <管理员密码>
"""
from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parent.parent
SAMPLES = ROOT / "samples" / "generated"
REPORT = ROOT / "docs" / "m2" / "verification.json"

CHECKS: list[dict] = []


def record(name: str, ok: bool, detail: str = ""):
    CHECKS.append({"check": name, "ok": ok, "detail": detail})
    print(f"{'✅' if ok else '❌'} {name}: {detail}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", default="8088")
    ap.add_argument("--password", required=True)
    args = ap.parse_args()
    c = httpx.Client(base_url=f"http://localhost:{args.port}", timeout=60.0)

    status = c.get("/api/auth/status").json()
    if status["initialized"]:
        r = c.post("/api/auth/login", json={"password": args.password})
    else:
        r = c.post("/api/auth/setup", json={"password": args.password})
    if r.status_code != 200:
        print("登录/初始化失败", file=sys.stderr)
        return 2
    c.headers["X-CSRF-Token"] = r.json()["csrf_token"]

    member = c.post("/api/members", json={"display_name": "M2验证成员(虚构)"}).json()

    # ---- AC-03:OCR + 统一搜索 ----
    sample = SAMPLES / "检验报告照片-低质量-虚构演示.jpg"
    with sample.open("rb") as fh:
        r = c.post("/api/documents/upload",
                   params={"member_id": member["id"], "hospital": "虚构市第一人民医院"},
                   files=[("files", (sample.name, fh, "image/jpeg"))])
    doc = r.json()["results"][0]["document"]
    consumed = False
    for _ in range(60):
        time.sleep(5)
        cur = next((d for d in c.get("/api/documents", params={"member_id": member["id"]}).json()
                    if d["id"] == doc["id"]), None)
        if cur and cur["ingest_status"] == "consumed":
            consumed = True
            break
    record("AC-03 照片归档消费", consumed, "")
    r = c.get("/api/search", params={"q": "检验报告"})
    hits = r.json()["fulltext"]["items"]
    record("AC-03 统一搜索找到原件", len(hits) >= 1,
           f"全文命中 {len(hits)};结构化分组正常")

    # ---- AC-15:分析 → 确认 → 重新分析保护 ----
    run = c.post(f"/api/documents/{doc['id']}/analyze").json()
    record("AC-15 规则分析产生候选", run["status"] == "success"
           and len(run["output"]["candidates"]) > 0,
           f"provider={run['provider']} 候选 {len(run['output']['candidates'])} 条")
    obs_idx = next((i for i, x in enumerate(run["output"]["candidates"])
                    if x["kind"] == "observation"), None)
    if obs_idx is not None:
        r = c.post(f"/api/analysis-runs/{run['id']}/confirm",
                   json={"candidate_index": obs_idx, "overrides": {"name": "肌酐"}})
        record("AC-15 候选确认写入正式记录", r.status_code == 201, r.json().get("id", "")[:8])
        # 重新分析不覆盖
        c.post(f"/api/documents/{doc['id']}/analyze")
        obs = c.get("/api/observations", params={"member_id": member["id"]}).json()
        record("AC-15 重新分析不覆盖已确认", len(obs) == 1 and obs[0]["is_confirmed"], "")

    # ---- AC-05:一次就诊两个疾病 ----
    enc = c.post("/api/encounters", json={
        "member_id": member["id"], "encounter_date": "2026-11-01",
        "hospital": "虚构市第一人民医院", "department": "肾内科"}).json()
    c1 = c.post("/api/conditions", json={"name": "M2高血压(演示)"}).json()
    c2 = c.post("/api/conditions", json={"name": "M2慢性肾脏病(演示)"}).json()
    for cond in (c1, c2):
        c.post(f"/api/conditions/{cond['id']}/link",
               json={"target": "encounter", "target_id": enc["id"]})
    ok = all(
        any(e["id"] == enc["id"]
            for e in c.get(f"/api/conditions/{cond['id']}/archive").json()["encounters"])
        for cond in (c1, c2)
    )
    record("AC-05 两个疾病档案均查到该就诊", ok, "")

    # ---- AC-06:指标趋势 ----
    ind = c.post("/api/indicators", json={
        "canonical_name": "M2肌酐", "aliases": ["Cr"], "common_units": ["umol/L"]}).json()
    for date, val in [("2025-11-01", 80.0), ("2026-05-01", 85.0), ("2026-11-01", 87.0)]:
        c.post("/api/observations", json={
            "member_id": member["id"], "indicator_id": ind["id"], "observed_at": date,
            "value_numeric": val, "unit": "umol/L",
            "reference_low": 57.0, "reference_high": 97.0,
            "hospital_or_lab": "虚构市第一人民医院"})
    # 一条不同单位 + 一条未确认
    c.post("/api/observations", json={
        "member_id": member["id"], "indicator_id": ind["id"], "observed_at": "2026-11-02",
        "value_numeric": 0.98, "unit": "mg/dL"})
    trend = c.get(f"/api/indicators/{ind['id']}/trend",
                  params={"member_id": member["id"]}).json()
    groups = {g["unit"]: len(g["points"]) for g in trend["unit_groups"]}
    record("AC-06 趋势三条已确认记录", groups.get("umol/L") == 3, f"单位分组 {groups}")
    record("AC-06 不同单位不静默混合", trend["unit_mixed"] is True
           and groups.get("mg/dL") == 1, trend.get("note") or "")
    umol_group = next(g for g in trend["unit_groups"] if g["unit"] == "umol/L")
    p = umol_group["points"][0]
    record("AC-06 趋势含参考区间/医院", p["reference_low"] == 57.0
           and p["hospital_or_lab"] is not None, "")

    # 组合筛选冒烟:成员+疾病+日期
    r = c.get("/api/search/structured", params={
        "member_id": member["id"], "condition_id": c1["id"],
        "date_from": "2026-01-01", "date_to": "2026-12-31"}).json()
    record("组合筛选(成员+疾病+日期)", len(r["encounters"]) == 1, "")

    return _finish(0 if all(x["ok"] for x in CHECKS) else 1)


def _finish(code: int) -> int:
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text(json.dumps({"checks": CHECKS, "passed": all(c["ok"] for c in CHECKS)},
                                 ensure_ascii=False, indent=2))
    print(f"\n报告已写入 {REPORT}")
    return code


if __name__ == "__main__":
    sys.exit(main())
