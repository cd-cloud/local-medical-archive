#!/usr/bin/env bash
# 本机解锁登录:连续失败 5 次锁定 10 分钟后,在本机执行此脚本立即解锁。
# 原理:清除最近 10 分钟的 login_failed 审计事件(仅本机可执行,需要容器访问权)。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

COMPOSE="docker compose --env-file ${APP_ENV_FILE:-.env}"
if [ -n "${COMPOSE_PROJECT_NAME:-}" ]; then
  COMPOSE="$COMPOSE -p $COMPOSE_PROJECT_NAME"
fi

$COMPOSE exec -T assistant python - <<'PY'
from datetime import datetime, timedelta, timezone
from app.db import SessionLocal
from app.models import AuditEvent

db = SessionLocal()
since = datetime.now(timezone.utc) - timedelta(minutes=10)
n = db.query(AuditEvent).filter(
    AuditEvent.event_type == "login_failed", AuditEvent.created_at >= since
).delete()
db.commit()
print(f"已清除 {n} 条失败记录,登录已解锁")
PY
