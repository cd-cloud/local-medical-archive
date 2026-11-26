#!/usr/bin/env bash
# 供 quickstart / backup / restore / reset_password / unlock_login / 双击启动器共用:
# 自动加载项目内 Docker 环境,并根据 .env 的 DEPLOY_MODE(build|prebuilt) 选择 Compose 文件。
if ! command -v docker >/dev/null 2>&1 && [ -f scripts/env.sh ]; then
  # shellcheck disable=SC1091
  source scripts/env.sh
fi

export APP_ENV_FILE="${APP_ENV_FILE:-.env}"
if [ -f "$APP_ENV_FILE" ]; then
  if [ -z "${APP_PORT:-}" ]; then
    APP_PORT="$(grep -E '^APP_PORT=' "$APP_ENV_FILE" | tail -n 1 | cut -d= -f2- || true)"
    export APP_PORT
  fi
  if [ -z "${PAPERLESS_HOST_PORT:-}" ]; then
    PAPERLESS_HOST_PORT="$(grep -E '^PAPERLESS_HOST_PORT=' "$APP_ENV_FILE" | tail -n 1 | cut -d= -f2- || true)"
    export PAPERLESS_HOST_PORT
  fi
fi
if [ -z "${DEPLOY_MODE:-}" ] && [ -f "$APP_ENV_FILE" ]; then
  DEPLOY_MODE="$(grep -E '^DEPLOY_MODE=' "$APP_ENV_FILE" | tail -n 1 | cut -d= -f2- || true)"
fi
if [ "${PREBUILT:-}" = "1" ]; then
  DEPLOY_MODE="prebuilt"
elif [ "${PREBUILT:-}" = "0" ]; then
  DEPLOY_MODE="build"
fi
export DEPLOY_MODE="${DEPLOY_MODE:-build}"

COMPOSE="docker compose --env-file $APP_ENV_FILE"
if [ "$DEPLOY_MODE" = "prebuilt" ]; then
  COMPOSE="$COMPOSE -f docker-compose.prebuilt.yml"
fi
if [ -n "${COMPOSE_PROJECT_NAME:-}" ]; then
  COMPOSE="$COMPOSE -p $COMPOSE_PROJECT_NAME"
fi
