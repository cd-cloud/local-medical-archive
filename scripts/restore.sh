#!/usr/bin/env bash
# 从备份目录恢复。
#
# 用法: scripts/restore.sh <备份目录> [--wipe]
#
# 安全前置:目标环境必须是全新(数据卷为空)。若检测到已有数据,
# 必须显式加 --wipe(先 down -v 清空)才会继续——否则中途失败会留下
# 半恢复状态(PG 已清空但文件未恢复),比不恢复更糟。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SRC="${1:?用法: scripts/restore.sh <备份目录> [--wipe]}"
WIPE="${2:-}"
[ -f "$SRC/manifest.json" ] || { echo "缺少 manifest.json,不是有效备份目录" >&2; exit 2; }

COMPOSE="docker compose --env-file ${APP_ENV_FILE:-.env}"
if [ -n "${COMPOSE_PROJECT_NAME:-}" ]; then
  COMPOSE="$COMPOSE -p $COMPOSE_PROJECT_NAME"
fi

echo "校验备份完整性…"
if command -v shasum >/dev/null 2>&1; then
  ( cd "$SRC" && shasum -a 256 -c checksums.txt --quiet ) || {
    echo "校验和不匹配,备份可能已损坏" >&2; exit 1; }
else
  ( cd "$SRC" && sha256sum -c checksums.txt --quiet ) || {
    echo "校验和不匹配,备份可能已损坏" >&2; exit 1; }
fi

# 检测现有数据:用 alpine 小镜像直接挂 media 卷检查(不触发 paperless 初始化日志)
PROJECT="${COMPOSE_PROJECT_NAME:-local-medical-archive}"
EXISTING=$(docker run --rm -v "${PROJECT}_paperless-media:/data:ro" alpine \
  sh -c 'ls /data/documents/originals/ 2>/dev/null | head -1' 2>/dev/null || true)
if [ -n "$EXISTING" ] && [ "$WIPE" != "--wipe" ]; then
  echo "检测到目标环境已有数据。为避免半恢复状态,已中止。" >&2
  echo "如确认要覆盖,请先备份现有数据,再运行: scripts/restore.sh $SRC --wipe" >&2
  exit 1
fi
if [ "$WIPE" = "--wipe" ]; then
  echo "--wipe:清空现有数据卷…"
  $COMPOSE down -v
fi

echo "启动数据库…"
$COMPOSE up -d db broker
for i in $(seq 1 30); do
  sleep 2
  $COMPOSE exec -T db pg_isready -U paperless >/dev/null 2>&1 && break
done

echo "恢复 PostgreSQL…"
$COMPOSE cp "$SRC/postgres/paperless.pgdump" db:/tmp/paperless.pgdump
$COMPOSE exec -T db sh -c '
  psql -U paperless -d paperless -c "DROP SCHEMA public CASCADE; CREATE SCHEMA public;" >/dev/null
  pg_restore -U paperless -d paperless --no-owner /tmp/paperless.pgdump
  rm /tmp/paperless.pgdump'

echo "恢复 Paperless 文档导出…"
$COMPOSE up -d paperless
for i in $(seq 1 60); do
  sleep 5
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${PAPERLESS_HOST_PORT:-8000}/api/status/" 2>/dev/null || true)
  [ "$code" = "401" ] || [ "$code" = "200" ] && break
done
$COMPOSE exec -T paperless sh -c 'mkdir -p /usr/src/paperless/import && rm -rf /usr/src/paperless/import/*'
$COMPOSE cp "$SRC/paperless-export/." paperless:/usr/src/paperless/import/
$COMPOSE exec -T paperless document_importer /usr/src/paperless/import >/dev/null
$COMPOSE exec -T paperless sh -c 'rm -rf /usr/src/paperless/import/*'

echo "恢复就诊助手 SQLite…"
$COMPOSE up -d assistant
sleep 5
$COMPOSE stop assistant
# 先清 WAL/SHM 残留,避免旧日志帧被重放到新库
$COMPOSE run --rm --no-deps assistant sh -c \
  'rm -f /data/assistant/app.db-wal /data/assistant/app.db-shm'
$COMPOSE cp "$SRC/assistant/app.db" assistant:/data/assistant/app.db
$COMPOSE start assistant

echo "恢复完成。请登录 http://localhost:${APP_PORT:-8088} 核对数据。"
