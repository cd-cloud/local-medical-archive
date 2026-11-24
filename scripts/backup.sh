#!/usr/bin/env bash
# 完整备份:Paperless 导出 + PostgreSQL 一致性备份 + 就诊助手 SQLite 在线备份 + 清单。
#
# 用法: scripts/backup.sh [备份目录]   默认 backups/<时间戳>/
#
# 安全:
# - 不打印任何 Token/密码;
# - .env 不纳入备份(密钥请用密码管理器另行保管,见 README);
# - SQLite 使用在线备份 API,不在服务写入时直接复制文件。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

STAMP="$(date +%Y%m%d-%H%M%S)"
DEST="${1:-backups/$STAMP}"
mkdir -p "$DEST/paperless-export" "$DEST/postgres" "$DEST/assistant"

COMPOSE="docker compose --env-file ${APP_ENV_FILE:-.env}"
if [ -n "${COMPOSE_PROJECT_NAME:-}" ]; then
  COMPOSE="$COMPOSE -p $COMPOSE_PROJECT_NAME"
fi

echo "== 0/4 暂停助手写入(保证备份时间点一致)…"
$COMPOSE stop assistant >/dev/null

echo "== 1/4 Paperless 文档导出(document_exporter)"
$COMPOSE exec -T paperless document_exporter /usr/src/paperless/export --no-progress-bar >/dev/null
# 导出到容器卷,再拷贝出来
$COMPOSE cp paperless:/usr/src/paperless/export/. "$DEST/paperless-export/" >/dev/null
$COMPOSE exec -T paperless sh -c 'rm -rf /usr/src/paperless/export/*' >/dev/null

echo "== 2/4 PostgreSQL 一致性备份(pg_dump)"
$COMPOSE exec -T db pg_dump -U paperless -d paperless --format=custom \
  > "$DEST/postgres/paperless.pgdump"

echo "== 3/4 就诊助手 SQLite 在线备份"
# 助手已暂停;用一次性容器挂卷执行快照
$COMPOSE run --rm --no-deps assistant python - <<'PY'
import sqlite3, os
src = os.environ.get("APP_DATABASE_URL", "sqlite:////data/assistant/app.db").replace("sqlite:///", "/")
dst = "/data/assistant/backup-snapshot.db"
if os.path.exists(dst):
    os.remove(dst)
source = sqlite3.connect(src)
target = sqlite3.connect(dst)
source.backup(target)  # 在线一致性备份
target.close()
source.close()
print("snapshot ok")
PY
$COMPOSE run --rm --no-deps assistant sh -c 'cat /data/assistant/backup-snapshot.db' > "$DEST/assistant/app.db"
$COMPOSE run --rm --no-deps assistant rm -f /data/assistant/backup-snapshot.db

echo "== 4/4 备份清单"
ASSISTANT_VERSION=$($COMPOSE run --rm --no-deps assistant python -c "import app.main; print(app.main.app.version)" 2>/dev/null || echo unknown)
PAPERLESS_VERSION=$($COMPOSE exec -T paperless python -c "import paperless.version; print(paperless.version.__version__)" 2>/dev/null || echo unknown)
MEDME_VERSION=$(grep '^MEDME_ANALYSIS_VERSION=' .env 2>/dev/null | cut -d= -f2 || true)
FHIR_VERSION=$(grep '^FHIR_MAPPING_VERSION=' .env 2>/dev/null | cut -d= -f2 || echo r4-local-v1)

# 校验和(不含量纲信息,仅完整性校验;排除自身,manifest 先生成)
cat > "$DEST/manifest.json" <<EOF
{
  "created_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "assistant_version": "$ASSISTANT_VERSION",
  "paperless_version": "$PAPERLESS_VERSION",
  "medme_analysis_version": "${MEDME_VERSION:-not-enabled}",
  "fhir_mapping_version": "$FHIR_VERSION",
  "contents": {
    "paperless-export": "原件 + 归档版 + 缩略图 + manifest.json(可经 document_importer 恢复)",
    "postgres/paperless.pgdump": "Paperless 元数据(pg_restore 恢复)",
    "assistant/app.db": "就诊助手 SQLite 在线一致性快照",
    "checksums.txt": "全部文件 SHA-256"
  },
  "notes": "分析模块派生缓存可重建,不在此备份;.env 与密钥不纳入备份,请另行安全保管。"
}
EOF
if command -v shasum >/dev/null 2>&1; then
  ( cd "$DEST" && find . -type f ! -name checksums.txt -exec shasum -a 256 {} + > checksums.txt )
else
  ( cd "$DEST" && find . -type f ! -name checksums.txt -exec sha256sum {} + > checksums.txt )
fi

echo "== 恢复助手运行"
$COMPOSE start assistant >/dev/null

echo "备份完成: $DEST"
echo "提示: 建议将备份目录复制到加密离线介质;本地保存不等于自动加密。"
