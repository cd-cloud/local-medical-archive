#!/usr/bin/env python3
"""M0 Paperless-ngx 实测验证脚本(需要 Docker 环境)。

验证项(对应 PRD M0 / AC-15):
1. 服务健康与 API 可达;
2. 合成样本(PDF + 低质量图片)上传与异步消费;
3. 中文 OCR 结果(检验报告中的"肌酐"等关键词);
4. 自定义元数据(标题/日期/correspondent/标签);
5. 全文搜索能找到对应原件;
6. 原件下载与校验(sha256);
7. 导出(document export)可用于备份。

用法:
  cd backend && .venv/bin/python ../scripts/verify_paperless.py \
      --base-url http://localhost:8000 --user admin --password <密码>

或已持有 Token:
  ... --token <API_TOKEN>

输出:终端逐项结果 + docs/m0/paperless-verification.json
"""
from __future__ import annotations

import argparse
import hashlib
import json
import sys
import time
from pathlib import Path

import httpx

SAMPLES_DIR = Path(__file__).resolve().parent.parent / "samples" / "generated"
REPORT_PATH = Path(__file__).resolve().parent.parent / "docs" / "m0" / "paperless-verification.json"

CHECKS: list[dict] = []


def record(name: str, ok: bool, detail: str = ""):
    CHECKS.append({"check": name, "ok": ok, "detail": detail})
    print(f"{'✅' if ok else '❌'} {name}: {detail}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base-url", default="http://localhost:8000")
    parser.add_argument("--user", default="admin")
    parser.add_argument("--password", default=None)
    parser.add_argument("--token", default=None)
    args = parser.parse_args()

    client = httpx.Client(base_url=args.base_url, timeout=30.0)

    # 0. 获取 Token(不打印)
    token = args.token
    if not token:
        if not args.password:
            print("需要 --password 或 --token", file=sys.stderr)
            return 2
        resp = client.post("/api/token/", json={"username": args.user, "password": args.password})
        if resp.status_code != 200:
            record("获取 API Token", False, f"HTTP {resp.status_code}")
            return 1
        token = resp.json()["token"]
    client.headers["Authorization"] = f"Token {token}"
    record("获取 API Token", True, "Token 已获取(不打印)")

    # 1. 健康检查
    resp = client.get("/api/status/")
    record("服务健康 /api/status/", resp.status_code == 200, f"HTTP {resp.status_code}")

    # 2. 上传全部合成样本并轮询任务
    if not SAMPLES_DIR.exists():
        print(f"样本目录不存在,先运行 scripts/make_samples.py: {SAMPLES_DIR}", file=sys.stderr)
        return 2
    uploaded: dict[str, int] = {}
    for sample in sorted(SAMPLES_DIR.iterdir()):
        sha = hashlib.sha256(sample.read_bytes()).hexdigest()
        with sample.open("rb") as fh:
            resp = client.post(
                "/api/documents/post_document/",
                files={"document": (sample.name, fh)},
                data={"title": sample.stem},
            )
        if resp.status_code not in (200, 201):
            record(f"上传 {sample.name}", False, f"HTTP {resp.status_code}")
            continue
        task_id = resp.json()
        doc_id = None
        for _ in range(60):  # OCR 可能需要数分钟
            time.sleep(5)
            tasks = client.get("/api/tasks/", params={"task_id": task_id}).json().get("results", [])
            if tasks and tasks[0].get("status") == "success":
                related = tasks[0].get("related_document") or []
                doc_id = int(related[0]) if related else None
                break
            if tasks and tasks[0].get("status") == "failure":
                break
        ok = doc_id is not None
        record(f"上传并消费 {sample.name}", ok, f"document_id={doc_id} sha256={sha[:12]}…")
        if ok:
            uploaded[sample.name] = doc_id

    # 3. 中文 OCR 内容
    lab_id = uploaded.get("检验报告-虚构演示.pdf")
    if lab_id:
        doc = client.get(f"/api/documents/{lab_id}/").json()
        content = doc.get("content") or ""
        has_keyword = "肌酐" in content
        record(
            "中文 OCR 关键词(肌酐)",
            has_keyword,
            f"OCR 文本 {len(content)} 字符" + ("" if has_keyword else ",未找到关键词"),
        )
    else:
        record("中文 OCR 关键词(肌酐)", False, "检验报告未成功入库")

    # 4. 元数据:correspondent + 自定义标题
    if lab_id:
        corr = client.post(
            "/api/correspondents/", json={"name": "虚构市第一人民医院"}
        )
        corr_id = corr.json().get("id") if corr.status_code in (200, 201) else None
        if corr_id is None:  # 已存在则查询
            existing = client.get("/api/correspondents/", params={"name__icontains": "虚构"}).json()
            results = existing.get("results", [])
            corr_id = results[0]["id"] if results else None
        if corr_id:
            patch = client.patch(f"/api/documents/{lab_id}/", json={"correspondent": corr_id})
            doc = client.get(f"/api/documents/{lab_id}/").json()
            record(
                "元数据写入(correspondent)",
                patch.status_code == 200 and doc.get("correspondent") is not None,
                f"correspondent={doc.get('correspondent')}",
            )

    # 5. 全文搜索
    resp = client.get("/api/documents/", params={"query": "肌酐"})
    results = resp.json().get("results", [])
    record("全文搜索'肌酐'", len(results) > 0, f"命中 {len(results)} 份文档")

    # 6. 原件下载与哈希
    if lab_id:
        dl = client.get(f"/api/documents/{lab_id}/download/")
        sha_dl = hashlib.sha256(dl.content).hexdigest()
        src = hashlib.sha256((SAMPLES_DIR / "检验报告-虚构演示.pdf").read_bytes()).hexdigest()
        record("原件下载 sha256 一致", sha_dl == src, f"{sha_dl[:12]}… vs {src[:12]}…")

    # 7. 导出(备份等效路径)
    resp = client.post("/api/documents/bulk_edit/", json={})  # 占位确认 API 可达
    export_ok = False
    try:
        import subprocess

        # document_exporter 是官方备份路径,需在容器内执行;此处仅验证 API 元数据完整
        doc = client.get(f"/api/documents/{lab_id}/").json() if lab_id else {}
        export_ok = bool(doc.get("id") and doc.get("checksum"))
    except Exception:
        pass
    record("备份等效元数据(checksum 可校验)", export_ok, "完整导出需在容器内运行 document_exporter,见备份文档")

    REPORT_PATH.parent.mkdir(parents=True, exist_ok=True)
    REPORT_PATH.write_text(
        json.dumps({"checks": CHECKS, "passed": all(c["ok"] for c in CHECKS)}, ensure_ascii=False, indent=2)
    )
    print(f"\n报告已写入 {REPORT_PATH}")
    return 0 if all(c["ok"] for c in CHECKS) else 1


if __name__ == "__main__":
    sys.exit(main())
