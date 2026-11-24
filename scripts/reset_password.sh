#!/usr/bin/env bash
# 本机重置管理员密码(需本机容器访问权限)。重置后吊销全部已登录会话。
# 用法: scripts/reset_password.sh            (交互输入新密码,不回显)
#       scripts/reset_password.sh <新密码>    (仅限本机临时使用,注意 shell 历史)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if ! command -v docker >/dev/null 2>&1 && [ -f scripts/env.sh ]; then
  # shellcheck disable=SC1091
  source scripts/env.sh
fi

COMPOSE="docker compose --env-file ${APP_ENV_FILE:-.env}"
if [ -n "${COMPOSE_PROJECT_NAME:-}" ]; then
  COMPOSE="$COMPOSE -p $COMPOSE_PROJECT_NAME"
fi

if [ $# -ge 1 ]; then
  NEW_PW="$1"
else
  read -r -s -p "请输入新管理员密码(至少 8 位): " NEW_PW
  echo
  read -r -s -p "请再次输入新密码: " NEW_PW2
  echo
  if [ "$NEW_PW" != "$NEW_PW2" ]; then
    echo "两次输入不一致" >&2
    exit 2
  fi
fi

if [ ${#NEW_PW} -lt 8 ]; then
  echo "密码至少需要 8 位" >&2
  exit 2
fi

NEW_PW="$NEW_PW" $COMPOSE exec -T -e NEW_PW="$NEW_PW" assistant python - <<'PY'
import os
from datetime import datetime, timezone
from app.auth import hash_password
from app.db import SessionLocal
from app.models import AdminUser, AuthSession

db = SessionLocal()
admin = db.query(AdminUser).first()
if admin is None:
    admin = AdminUser(password_hash=hash_password(os.environ["NEW_PW"]))
    db.add(admin)
else:
    admin.password_hash = hash_password(os.environ["NEW_PW"])
db.query(AuthSession).filter(AuthSession.revoked_at.is_(None)).update(
    {"revoked_at": datetime.now(timezone.utc)}
)
db.commit()
print("管理员密码已重置,所有旧会话已注销,请重新登录。")
PY
