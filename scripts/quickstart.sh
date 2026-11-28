#!/usr/bin/env bash
# 一键本地部署:生成 .env 密钥 → 构建并启动全栈 → 自动引导 Paperless Token → 健康检查。
# 可重复执行(幂等);不会覆盖已有有效配置,不打印任何密钥。
# 可选环境变量:APP_ENV_FILE(默认 .env)、COMPOSE_PROJECT_NAME(用于隔离多实例)。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# shellcheck disable=SC1091
source scripts/_compose.sh
if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  echo "未检测到可用的 Docker Compose。macOS 可先运行:" >&2
  echo "  scripts/setup_docker_env.sh && source scripts/env.sh" >&2
  echo "或安装 Docker Desktop / OrbStack 后重试。" >&2
  exit 1
fi

rand_hex() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 24
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import secrets; print(secrets.token_hex(24))'
  else
    docker run --rm python:3.12-slim python -c 'import secrets; print(secrets.token_hex(24))'
  fi
}

if [ ! -f "$APP_ENV_FILE" ]; then
  echo "== 1/5 创建 $APP_ENV_FILE 并生成随机密钥"
  cp .env.example "$APP_ENV_FILE"
fi

replace_secret() {
  local key="$1"
  local current
  current="$(grep -E "^${key}=" "$APP_ENV_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2- || true)"
  if [ -z "$current" ] || [ "$current" = "change-me" ]; then
    local val
    val="$(rand_hex)"
    if grep -qE "^${key}=" "$APP_ENV_FILE"; then
      sed "s|^${key}=.*|${key}=${val}|" "$APP_ENV_FILE" > "$APP_ENV_FILE.tmp" && mv "$APP_ENV_FILE.tmp" "$APP_ENV_FILE"
    else
      printf '\n%s=%s\n' "$key" "$val" >> "$APP_ENV_FILE"
    fi
  fi
}

echo "== 1/5 检查 $APP_ENV_FILE 密钥(仅替换空值或 change-me)"
existing_pg_pw="$(grep -E '^POSTGRES_PASSWORD=' "$APP_ENV_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2- || true)"
pg_pw_rotated=0
if [ -z "$existing_pg_pw" ] || [ "$existing_pg_pw" = "change-me" ]; then
  pg_pw_rotated=1
fi
replace_secret APP_SECRET_KEY
replace_secret PAPERLESS_ADMIN_PASSWORD
replace_secret PAPERLESS_SECRET_KEY
replace_secret POSTGRES_PASSWORD
persist_setting() {
  local key="$1"
  local val="${!key:-}"
  [ -z "$val" ] && return 0
  if grep -qE "^${key}=" "$APP_ENV_FILE"; then
    sed "s|^${key}=.*|${key}=${val}|" "$APP_ENV_FILE" > "$APP_ENV_FILE.tmp" && mv "$APP_ENV_FILE.tmp" "$APP_ENV_FILE"
  else
    printf '\n%s=%s\n' "$key" "$val" >> "$APP_ENV_FILE"
  fi
}

# 记录部署模式与显式传入的端口/镜像配置,供备份/恢复/双击启动器自动沿用
persist_setting DEPLOY_MODE
persist_setting APP_PORT
persist_setting PAPERLESS_HOST_PORT
persist_setting GHCR_IMAGE_PREFIX
persist_setting IMAGE_TAG
persist_setting BIND_ADDR
chmod 600 "$APP_ENV_FILE" 2>/dev/null || true

# 老环境升级:若已有初始化过的 PostgreSQL 容器,先同步库内密码再启动 Paperless,避免认证失败
# 注意:psql -c 不会对 :'pw' 做变量插值,必须通过标准输入传入 SQL 以安全引用密码
if [ "$pg_pw_rotated" = "1" ] && [ -n "$($COMPOSE ps -aq db 2>/dev/null || true)" ]; then
  echo "== 同步已有 PostgreSQL 数据库密码…"
  $COMPOSE up -d db >/dev/null 2>&1 || true
  new_pg_pw="$(grep -E '^POSTGRES_PASSWORD=' "$APP_ENV_FILE" | tail -n 1 | cut -d= -f2-)"
  pg_synced=0
  for _ in $(seq 1 30); do
    if $COMPOSE exec -T db pg_isready -U paperless >/dev/null 2>&1; then
      if printf "ALTER USER paperless WITH PASSWORD :'pw'\n" | $COMPOSE exec -T db \
        psql -U paperless -d paperless -v ON_ERROR_STOP=1 --set=pw="$new_pg_pw" >/dev/null 2>&1; then
        pg_synced=1
        break
      fi
    fi
    sleep 2
  done
  if [ "$pg_synced" != "1" ]; then
    echo "PostgreSQL 密码同步失败,请检查 db 容器日志: $COMPOSE logs db" >&2
    exit 1
  fi
fi

if [ "$DEPLOY_MODE" = "prebuilt" ]; then
  echo "== 2/5 拉取预构建镜像并启动容器(免本地编译)"
  $COMPOSE pull
  $COMPOSE up -d
else
  echo "== 2/5 构建并启动容器(首次构建包含中文 OCR 与 MedMe 解析器,耗时较长)"
  $COMPOSE up -d --build
fi

echo "== 3/5 等待 Paperless 就绪…"
ready=0
for _ in $(seq 1 90); do
  if $COMPOSE exec -T paperless python -c '
import urllib.error, urllib.request
try:
    urllib.request.urlopen("http://localhost:8000/api/status/", timeout=3)
except urllib.error.HTTPError as e:
    if e.code not in (401, 403):
        raise
' >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 3
done
if [ "$ready" != "1" ]; then
  echo "Paperless 启动超时,请查看日志: $COMPOSE logs paperless" >&2
  exit 1
fi

echo "== 4/5 引导 Paperless API Token"
existing_token="$(grep -E '^PAPERLESS_API_TOKEN=' "$APP_ENV_FILE" | tail -n 1 | cut -d= -f2- || true)"
token_ok=0
if [ -n "$existing_token" ] && [ "$existing_token" != "change-me" ]; then
  if $COMPOSE exec -T paperless python -c \
    "import urllib.request; req=urllib.request.Request('http://localhost:8000/api/status/', headers={'Authorization':'Token $existing_token'}); urllib.request.urlopen(req, timeout=5)" \
    >/dev/null 2>&1; then
    token_ok=1
  fi
fi

if [ "$token_ok" != "1" ]; then
  new_token=""
  for _ in $(seq 1 10); do
    new_token="$($COMPOSE exec -T assistant python -c '
import json, os, urllib.request
req = urllib.request.Request(
    "http://paperless:8000/api/token/",
    data=json.dumps({
        "username": os.environ.get("PAPERLESS_ADMIN_USER", "admin"),
        "password": os.environ["PAPERLESS_ADMIN_PASSWORD"],
    }).encode(),
    headers={"Content-Type": "application/json"},
)
print(json.loads(urllib.request.urlopen(req, timeout=10).read())["token"])
' 2>/dev/null || true)"
    [ -n "$new_token" ] && break
    sleep 5
  done
  if [ -z "$new_token" ]; then
    echo "自动获取 Token 失败(若数据卷已存在且改过管理员密码,请手工运行 scripts/setup_paperless_token.py)。" >&2
    exit 1
  fi
  if grep -qE '^PAPERLESS_API_TOKEN=' "$APP_ENV_FILE"; then
    sed "s|^PAPERLESS_API_TOKEN=.*|PAPERLESS_API_TOKEN=${new_token}|" "$APP_ENV_FILE" > "$APP_ENV_FILE.tmp" && mv "$APP_ENV_FILE.tmp" "$APP_ENV_FILE"
  else
    printf '\nPAPERLESS_API_TOKEN=%s\n' "$new_token" >> "$APP_ENV_FILE"
  fi
  $COMPOSE up -d assistant >/dev/null
fi

echo "== 5/5 等待就诊助手与原件库全部就绪…"
app_port="$(grep -E '^APP_PORT=' "$APP_ENV_FILE" | tail -n 1 | cut -d= -f2- || true)"
app_port="${app_port:-8088}"
consecutive_ok=0
for _ in $(seq 1 100); do
  paperless_cid="$($COMPOSE ps -q paperless 2>/dev/null || true)"
  paperless_running="$(docker inspect -f '{{.State.Running}}' "$paperless_cid" 2>/dev/null || echo false)"
  # 连续 3 次同时满足:Paperless 容器运行中 + 助手 HTTP 就绪 + 助手带 Token 访问归档库正常
  # (防止 Paperless 启动自检失败退出前的短暂响应被误判为就绪)
  if [ "$paperless_running" = "true" ] && $COMPOSE exec -T assistant python -c '
import urllib.request
from app.deps import get_archive_adapter
urllib.request.urlopen("http://localhost:8088/api/health", timeout=3)
h = get_archive_adapter().healthcheck()
if not h.ok:
    raise SystemExit(h.detail or "archive not ready")
' >/dev/null 2>&1; then
    consecutive_ok=$((consecutive_ok + 1))
    [ "$consecutive_ok" -ge 3 ] && break
  else
    consecutive_ok=0
  fi
  sleep 3
done
if [ "$consecutive_ok" -lt 3 ]; then
  echo "服务未完全就绪,请查看日志: $COMPOSE logs assistant paperless" >&2
  exit 1
fi

echo
echo "启动完成!请在浏览器访问: http://localhost:${app_port}"
echo "首次打开请创建本地管理员密码(至少 8 位),随后按引导添加第一位家庭成员。"
echo "可选 AI 接入:登录后进入「设置 → AI 接入」即可在线填写并测试连接。"
