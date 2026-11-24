#!/usr/bin/env python3
"""M4 端到端验证(AC-10 / AC-11 / AC-12 / AC-16)。

在独立验证实例上运行(需要 docker,先 source scripts/env.sh,
COMPOSE_PROJECT_NAME=lma-verify APP_ENV_FILE=.env.verify):

  backend/.venv/bin/python scripts/verify_m4.py --port 8089 --password <密码>

步骤:造数据 → 备份 → 停栈清空 → 恢复 → 核对一致性(AC-12);
停归档后端验证降级与恢复(AC-11);AI 隔离与单后端核对(AC-10/16)。
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parent.parent
REPORT = ROOT / "docs" / "m4" / "verification.json"
CHECKS: list[dict] = []

COMPOSE_ENV = {
    **os.environ,
    "COMPOSE_PROJECT_NAME": os.environ.get("COMPOSE_PROJECT_NAME", "lma-verify"),
    "APP_ENV_FILE": os.environ.get("APP_ENV_FILE", ".env.verify"),
}


def record(name: str, ok: bool, detail: str = ""):
    CHECKS.append({"check": name, "ok": ok, "detail": detail})
    print(f"{'✅' if ok else '❌'} {name}: {detail}")


def compose(*args: str, check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["docker", "compose", "--env-file", COMPOSE_ENV["APP_ENV_FILE"], *args],
        cwd=ROOT, env=COMPOSE_ENV, capture_output=True, text=True, check=check,
    )


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", default="8089")
    ap.add_argument("--password", required=True)
    args = ap.parse_args()
    base = f"http://localhost:{args.port}"
    c = httpx.Client(base_url=base, timeout=60.0)

    status = c.get("/api/auth/status").json()
    r = c.post("/api/auth/login" if status["initialized"] else "/api/auth/setup",
               json={"password": args.password})
    if r.status_code != 200:
        print("登录/初始化失败", file=sys.stderr)
        return 2
    c.headers["X-CSRF-Token"] = r.json()["csrf_token"]

    # ---- 造数据(记录基线,容忍实例已有数据)----
    def snapshot(client) -> dict:
        return {
            "members": len(client.get("/api/members").json()),
            "encounters": len(client.get("/api/encounters").json()),
            "expenses_total": sum(
                g["total_cents"]
                for g in client.get("/api/expenses/summary",
                                    params={"group_by": "year"}).json()["groups"]
            ),
            "documents": len(client.get("/api/documents").json()),
        }

    baseline = snapshot(c)
    member = c.post("/api/members", json={"display_name": "M4验证成员(虚构)"}).json()
    enc = c.post("/api/encounters", json={
        "member_id": member["id"], "encounter_date": "2026-11-01",
        "hospital": "虚构市第一人民医院"}).json()
    c.post("/api/expenses", json={"encounter_id": enc["id"], "expense_date": "2026-11-01",
                                  "total_amount_cents": 12345})
    sample = ROOT / "samples" / "generated" / "检验报告-虚构演示.pdf"
    doc_id = None
    for attempt in range(3):  # 容忍 token/启动时序竞争
        with sample.open("rb") as fh:
            r = c.post("/api/documents/upload", params={"member_id": member["id"]},
                       files=[("files", (sample.name, fh, "application/pdf"))])
        result = r.json()["results"][0]
        if "document" in result:
            doc_id = result["document"]["id"]
            break
        if result.get("duplicate"):
            doc_id = result["existing_id"]  # 重复文件:复用已有引用
            break
        time.sleep(10)
    if doc_id is None:
        record("准备验证数据", False, f"上传失败: {result}")
        return _finish(1)
    for _ in range(40):
        time.sleep(5)
        docs = c.get("/api/documents", params={"member_id": member["id"]}).json()
        if docs and docs[0]["ingest_status"] == "consumed":
            break
    before = snapshot(c)
    record("准备验证数据",
           before["members"] == baseline["members"] + 1
           and before["expenses_total"] == baseline["expenses_total"] + 12345
           and before["documents"] >= baseline["documents"],
           json.dumps(before, ensure_ascii=False))

    # ---- AC-12 备份 → 清空 → 恢复 ----
    backup_dir = ROOT / "backups" / "m4-drill"
    subprocess.run(["rm", "-rf", str(backup_dir)], check=False)
    env = {**os.environ, "COMPOSE_PROJECT_NAME": COMPOSE_ENV["COMPOSE_PROJECT_NAME"]}
    r = subprocess.run(["bash", "scripts/backup.sh", str(backup_dir)],
                       cwd=ROOT, env=env, capture_output=True, text=True)
    record("AC-12 备份脚本执行", r.returncode == 0 and (backup_dir / "manifest.json").exists(),
           r.stderr.strip()[-200:] if r.returncode else "manifest + checksums 已生成")
    if r.returncode != 0:
        print(r.stdout, r.stderr)
        return _finish(1)

    compose("down", "-v")
    compose("up", "-d")
    # 等 paperless 就绪
    for _ in range(60):
        time.sleep(5)
        try:
            code = httpx.get("http://localhost:8001/api/status/", timeout=5).status_code
            if code in (200, 401):
                break
        except httpx.HTTPError:
            continue
    time.sleep(10)
    r = subprocess.run(["bash", "scripts/restore.sh", str(backup_dir)],
                       cwd=ROOT, env=env, capture_output=True, text=True)
    record("AC-12 恢复脚本执行", r.returncode == 0,
           r.stderr.strip()[-200:] if r.returncode else "恢复完成")
    if r.returncode != 0:
        print(r.stdout[-2000:], r.stderr[-2000:])
        return _finish(1)

    time.sleep(10)
    c2 = httpx.Client(base_url=base, timeout=60.0)
    r = c2.post("/api/auth/login", json={"password": args.password})
    c2.headers["X-CSRF-Token"] = r.json()["csrf_token"]
    after = snapshot(c2)
    record("AC-12 恢复后数据一致", before == after,
           f"before={json.dumps(before)} after={json.dumps(after)}")

    # 原件在 Paperless 中恢复
    docs = c2.get("/api/documents").json()
    if docs and docs[0]["archive_document_id"]:
        try:
            pr = c2.get(f"/api/documents/{docs[0]['id']}/preview")
            record("AC-12 恢复后原件可取", pr.status_code == 200 and len(pr.content) > 1000,
                   f"{len(pr.content)} 字节")
        except httpx.HTTPError as exc:
            record("AC-12 恢复后原件可取", False, str(exc))

    # ---- AC-11 故障降级 ----
    compose("stop", "paperless")
    time.sleep(3)
    degraded = {
        "structured": c2.get("/api/encounters").status_code == 200,
        "home": c2.get("/api/home").status_code == 200,
    }
    try:
        up = c2.post("/api/documents/upload",
                     files=[("files", ("t.pdf", b"x", "application/pdf"))])
        degraded["upload_blocked"] = up.status_code in (200, 201, 503)
        if up.status_code in (200, 201):
            degraded["upload_blocked"] = "error" in up.json()["results"][0]
    except httpx.HTTPError:
        degraded["upload_blocked"] = True
    search = c2.get("/api/search", params={"q": "检验"}).json()
    degraded["fulltext_degraded"] = search["fulltext"]["available"] is False
    record("AC-11 归档后端停止:结构化可用/上传与全文降级",
           all(degraded.values()), json.dumps(degraded))
    compose("start", "paperless")
    time.sleep(20)
    record("AC-11 后端恢复后服务正常", c2.get("/api/health").status_code == 200, "")

    # ---- AC-10 / AC-16 ----
    meta = c2.get("/api/meta").json()
    ai_status = c2.get("/api/ai/status").json()
    # ADR-0004 后:AI 可显式启用;隔离含义 = 状态可见、密钥不泄漏、远程需显式授权
    leaked = "api_key" in str(ai_status).lower() or "api_key" in str(meta).lower()
    record("AC-10 AI 状态可见且密钥不泄漏",
           ai_status.get("enabled") == meta["ai"]["enabled"] and not leaked,
           f"enabled={ai_status.get('enabled')} remote_allowed={ai_status.get('remote_allowed')}")
    if ai_status.get("enabled") and ai_status.get("provider") not in ("none", ""):
        record("AC-10 远程提供方已显式授权", ai_status.get("remote_allowed") is True, "")
    ps = subprocess.run(["docker", "ps", "--format", "{{.Names}}"],
                        capture_output=True, text=True, env=COMPOSE_ENV).stdout
    record("AC-10 无 AI/向量库容器",
           not any(k in ps.lower() for k in ("ollama", "qdrant", "milvus", "weaviate")), "")
    record("AC-16 单一活动归档后端", meta["archive_backend"] == "paperless",
           meta["archive_backend"])
    record("AC-16 FHIR 映射版本可见", meta["fhir_mapping_version"] == "r4-local-v1", "")

    return _finish(0 if all(x["ok"] for x in CHECKS) else 1)


def _finish(code: int) -> int:
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text(json.dumps({"checks": CHECKS, "passed": all(c["ok"] for c in CHECKS)},
                                 ensure_ascii=False, indent=2))
    print(f"\n报告已写入 {REPORT}")
    return code


if __name__ == "__main__":
    sys.exit(main())
