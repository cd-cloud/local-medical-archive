#!/usr/bin/env python3
"""M1 端到端验证(AC-01 / AC-02 / AC-04 实测部分)。

前提:docker compose up -d 全栈已启动,assistant 在 APP_PORT(默认 8088)。
步骤:初始化管理员 → 创建成员 → 通过助手上传合成样本 → 等待归档消费 →
在 Paperless 中确认原件存在(AC-02)→ 就诊分组/拆分/合并(AC-04)→
受保护预览 → 助手只保存通用引用(无第二份原件库)。

用法: backend/.venv/bin/python scripts/verify_m1.py [--port 8088]
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
import time
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parent.parent
SAMPLES = ROOT / "samples" / "generated"
REPORT = ROOT / "docs" / "m1" / "verification.json"

CHECKS: list[dict] = []


def record(name: str, ok: bool, detail: str = ""):
    CHECKS.append({"check": name, "ok": ok, "detail": detail})
    print(f"{'✅' if ok else '❌'} {name}: {detail}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", default="8088")
    ap.add_argument("--password", default="m1-verify-password")
    args = ap.parse_args()
    base = f"http://localhost:{args.port}"

    c = httpx.Client(base_url=base, timeout=30.0)

    # 1. 初始化与登录
    status = c.get("/api/auth/status").json()
    if not status["initialized"]:
        r = c.post("/api/auth/setup", json={"password": args.password})
        record("首次启动创建管理员", r.status_code == 200, f"HTTP {r.status_code}")
    else:
        r = c.post("/api/auth/login", json={"password": args.password})
        record("管理员登录", r.status_code == 200, f"HTTP {r.status_code}")
    csrf = r.json()["csrf_token"]
    c.headers["X-CSRF-Token"] = csrf

    # 未登录不可访问
    anon = httpx.Client(base_url=base, timeout=10.0)
    record("API 默认需要登录", anon.get("/api/documents").status_code == 401, "")

    # 2. 家庭成员
    r = c.post("/api/members", json={"display_name": "M1验证成员(虚构)"})
    member_id = r.json()["id"]
    record("创建家庭成员", r.status_code == 201, member_id[:8])

    # 3. 通过助手上传合成样本(AC-02)
    sample = SAMPLES / "检验报告-虚构演示.pdf"
    data = sample.read_bytes()
    sha = hashlib.sha256(data).hexdigest()
    with sample.open("rb") as fh:
        r = c.post(
            "/api/documents/upload",
            params={"member_id": member_id, "hospital": "虚构市第一人民医院"},
            files=[("files", (sample.name, fh, "application/pdf"))],
        )
    result = r.json()["results"][0]
    doc = result.get("document")
    record("助手上传样本", doc is not None, f"sha256={sha[:12]}…")
    if not doc:
        return _finish(1)

    # 4. 等待归档消费(后台同步循环 15s 一轮)
    consumed = False
    for _ in range(40):
        time.sleep(5)
        docs = c.get("/api/documents", params={"member_id": member_id}).json()
        cur = next((d for d in docs if d["id"] == doc["id"]), None)
        if cur and cur["ingest_status"] == "consumed":
            consumed = True
            doc = cur
            break
    record("归档后端消费完成", consumed,
           f"archive_document_id={doc.get('archive_document_id')}")
    if not consumed:
        return _finish(1)

    # 5. AC-02:Paperless 中存在原件;助手只保存通用引用
    env = dict(line.strip().split("=", 1) for line in (ROOT / ".env").read_text().splitlines()
               if "=" in line and not line.startswith("#"))
    ptoken = httpx.post(
        "http://localhost:8000/api/token/",
        json={"username": env["PAPERLESS_ADMIN_USER"], "password": env["PAPERLESS_ADMIN_PASSWORD"]},
    ).json()["token"]
    p = httpx.Client(base_url="http://localhost:8000",
                     headers={"Authorization": f"Token {ptoken}"}, timeout=30.0)
    pd = p.get(f"/api/documents/{doc['archive_document_id']}/")
    record("Paperless 中存在原件", pd.status_code == 200,
           f"title={pd.json().get('title')}")
    record("助手只保存通用引用",
           set(doc.keys()) <= {
               "id", "archive_backend", "archive_document_id", "member_id", "encounter_id",
               "title", "document_type", "document_date", "hospital", "original_filename",
               "mime_type", "sha256", "ingest_status", "ocr_status", "analysis_status",
               "created_at",
           },
           f"backend={doc['archive_backend']}")

    # 6. AC-04:就诊分组/拆分/合并
    r = c.post("/api/encounters", json={
        "member_id": member_id, "encounter_date": "2026-11-01",
        "hospital": "虚构市第一人民医院", "department": "肾内科",
    })
    enc = r.json()
    c.patch(f"/api/documents/{doc['id']}", json={"encounter_id": enc["id"]})
    # 再传一份用于拆分
    sample2 = SAMPLES / "门诊病历-虚构演示.pdf"
    with sample2.open("rb") as fh:
        r2 = c.post("/api/documents/upload",
                    params={"member_id": member_id, "encounter_id": enc["id"]},
                    files=[("files", (sample2.name, fh, "application/pdf"))])
    doc2 = r2.json()["results"][0]["document"]
    detail = c.get(f"/api/encounters/{enc['id']}").json()
    record("就诊关联多份单据", len(detail["documents"]) == 2, f"{len(detail['documents'])} 份")

    r = c.post(f"/api/encounters/{enc['id']}/split", json={"document_ids": [doc2["id"]]})
    new_enc = r.json()["new_encounter"]
    record("拆分就诊", r.json()["moved"] == 1, f"新就诊 {new_enc['id'][:8]}")
    r = c.post(f"/api/encounters/{enc['id']}/merge", json={"source_encounter_id": new_enc["id"]})
    record("合并就诊", r.json()["documents_moved"] == 1, "")

    # 7. 受保护预览
    r = c.get(f"/api/documents/{doc['id']}/preview")
    record("受保护预览(已登录)", r.status_code == 200 and len(r.content) > 1000,
           f"{len(r.content)} 字节")
    record("预览未登录被拒绝", anon.get(f"/api/documents/{doc['id']}/preview").status_code == 401, "")

    # 8. 重启不丢(AC-04 一部分;重启由外部 docker restart 完成时此项在脚本外验证)
    tl = c.get("/api/timeline", params={"member_id": member_id}).json()
    record("时间线可见", len(tl) >= 1, f"{len(tl)} 次就诊")

    return _finish(0 if all(x["ok"] for x in CHECKS) else 1)


def _finish(code: int) -> int:
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text(json.dumps({"checks": CHECKS, "passed": all(c["ok"] for c in CHECKS)},
                                 ensure_ascii=False, indent=2))
    print(f"\n报告已写入 {REPORT}")
    return code


if __name__ == "__main__":
    sys.exit(main())
