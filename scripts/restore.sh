#!/usr/bin/env bash
# 从备份目录恢复(在干净环境上演练过,见 docs/m4/verification-report.md)。
#
# 用法: scripts/restore.sh <备份目录>
#
# 流程:停栈 → 恢复 PostgreSQL → 恢复 Paperless 导出 → 恢复助手 SQLite → 启动。
# 恢复前请确认目标环境为全新或可被覆盖;本脚本会覆盖现有数据。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SRC="${1:?用法: scripts/restore.sh <备份目录>}"
[ -f "$SRC/manifest.json" ] || { echo "缺少 manifest.json,不是有效备份目录" >&2; exit 2; }

COMPOSE="docker compose --env-file ${APP_ENV_FILE:-.env}"
if [ -n "${COMPOSE_PROJECT_NAME:-}" ]; then
  COMPOSE="$COMPOSE -p $COMPOSE_PROJECT_NAME"
fi

echo "校验备份完整性…"
( cd "$SRC" && shasum -a 256 -c checksums.txt --quiet ) || {
  echo "校验和不匹配,备份可能已损坏" >&2; exit 1; }

echo "停止服务(保留数据卷以便回滚)…"
$COMPOSE stop assistant paperless db broker 2>/dev/null || true
$COMPOSE up -d db broker
sleep 5

echo "恢复 PostgreSQL…"
$COMPOSE exec -T db sh -c 'pg_isready -U paperless' >/dev/null
$COMPOSE cp "$SRC/postgres/paperless.pgdump" db:/tmp/paperless.pgdump
$COMPOSE exec -T db sh -c '
  pg_dump -U paperless -d paperless --schema-only >/dev/null 2>&1
  psql -U paperless -d paperless -c "DROP SCHEMA public CASCADE; CREATE SCHEMA public;" >/dev/null
  pg_restore -U paperless -d paperless --no-owner /tmp/paperless.pgdump
  rm /tmp/paperless.pgdump'

echo "恢复 Paperless 文档导出…"
$COMPOSE up -d paperless
sleep 15
$COMPOSE exec -T paperless sh -c 'mkdir -p /usr/src/paperless/import'
$COMPOSE cp "$SRC/paperless-export/." paperless:/usr/src/paperless/import/
$COMPOSE exec -T paperless document_importer /usr/src/paperless/import >/dev/null
$COMPOSE exec -T paperless sh -c 'rm -rf /usr/src/paperless/import/*'

echo "恢复就诊助手 SQLite…"
$COMPOSE up -d assistant
sleep 5
$COMPOSE stop assistant
$COMPOSE cp "$SRC/assistant/app.db" assistant:/data/assistant/app.db
$COMPOSE start assistant

echo "恢复完成。请登录 http://localhost:${APP_PORT:-8088} 核对数据。"
