#!/usr/bin/env python3
"""引导 Paperless API Token 并写入 .env(不打印 Token)。

用法: backend/.venv/bin/python scripts/setup_paperless_token.py [--base-url http://localhost:8000]
从 .env 读取 PAPERLESS_ADMIN_USER / PAPERLESS_ADMIN_PASSWORD,调用 /api/token/
获取 Token,更新 .env 的 PAPERLESS_API_TOKEN。Token 只写入 .env,不输出到终端。
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parent.parent


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://localhost:8000")
    ap.add_argument("--env-file", default=str(ROOT / ".env"),
                    help="要更新的 env 文件(默认 .env;验证实例用 .env.verify)")
    args = ap.parse_args()
    env_path = Path(args.env_file)

    if not env_path.exists():
        print(f"缺少 {env_path},先复制 .env.example", file=sys.stderr)
        return 2
    env = dict(
        line.strip().split("=", 1)
        for line in env_path.read_text().splitlines()
        if "=" in line and not line.startswith("#")
    )
    user, password = env.get("PAPERLESS_ADMIN_USER"), env.get("PAPERLESS_ADMIN_PASSWORD")
    if not user or not password:
        print(".env 缺少 PAPERLESS_ADMIN_USER / PAPERLESS_ADMIN_PASSWORD", file=sys.stderr)
        return 2

    resp = httpx.post(
        f"{args.base_url}/api/token/", json={"username": user, "password": password}, timeout=30
    )
    if resp.status_code != 200:
        print(f"获取 Token 失败: HTTP {resp.status_code}(Paperless 是否已启动?)", file=sys.stderr)
        return 1
    token = resp.json()["token"]

    content = env_path.read_text()
    content = re.sub(r"^PAPERLESS_API_TOKEN=.*$", f"PAPERLESS_API_TOKEN={token}",
                     content, flags=re.M)
    env_path.write_text(content)
    print("PAPERLESS_API_TOKEN 已写入 .env(未打印)。重启助手容器生效: docker compose restart assistant")
    return 0


if __name__ == "__main__":
    sys.exit(main())
