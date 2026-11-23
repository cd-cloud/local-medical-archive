#!/usr/bin/env bash
# 项目内容器环境:source 本文件后即可使用 docker / docker compose。
# 全部组件位于项目 .tools 内,不需要 Docker Desktop,不需要 sudo。
#   source scripts/env.sh
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$ROOT/.tools"
export LIMA_HOME="$TOOLS/lima"
export DOCKER_CONFIG="$TOOLS/docker-config"
export DOCKER_HOST="unix://$LIMA_HOME/docker/sock/docker.sock"
export PATH="$TOOLS/bin:$TOOLS/docker:$PATH"
