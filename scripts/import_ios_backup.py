#!/usr/bin/env python3
"""在电脑端命令行导入 iOS 独立版导出的 .lma-backup 备份包(需在 Docker 助手容器中运行或本地配置环境)。

网页方式(推荐):登录电脑端 → 设置 → 备份与安全 → 导入手机备份包(.lma-backup)。
CLI 方式:
  source scripts/env.sh
  docker compose cp <备份包.lma-backup> assistant:/tmp/ios.lma-backup
  docker compose exec -it assistant python -c '
import getpass
from app.db import SessionLocal
from app.deps import get_archive_adapter
from app.services.portable_backup import import_portable
pw = getpass.getpass("备份密码(未加密直接回车):")
db = SessionLocal()
print(import_portable(db, get_archive_adapter(), open("/tmp/ios.lma-backup", "rb").read(), pw))
'
"""
from __future__ import annotations

import argparse
import getpass
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "backend"))

from app.db import SessionLocal  # noqa: E402
from app.deps import get_archive_adapter  # noqa: E402
from app.services.portable_backup import import_portable  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser(description="导入 iOS .lma-backup 备份包(幂等合并)")
    ap.add_argument("backup_file", help=".lma-backup 文件路径")
    args = ap.parse_args()
    pw = getpass.getpass("备份密码(未加密直接回车):")
    db = SessionLocal()
    try:
        result = import_portable(db, get_archive_adapter(), Path(args.backup_file).read_bytes(), pw)
        print(result)
        return 0
    except ValueError as exc:
        print(f"导入失败: {exc}", file=sys.stderr)
        return 1
    finally:
        db.close()


if __name__ == "__main__":
    sys.exit(main())
