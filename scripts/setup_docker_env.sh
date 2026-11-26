#!/usr/bin/env bash
# 一键安装项目内容器环境:Lima(Apple vz)+ Docker 静态客户端 + Compose 插件。
# 不需要 Docker Desktop,不需要 sudo;全部文件位于项目 .tools/(已 gitignore)。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS="$ROOT/.tools"
LIMA_VERSION="2.3.0"
DOCKER_VERSION="28.5.1"
COMPOSE_VERSION="5.8.0"
BUILDX_VERSION="0.29.1"

mkdir -p "$TOOLS"
cd "$TOOLS"

ARCH="$(uname -m)"
case "$ARCH" in
  arm64|aarch64) LIMA_ARCH="arm64"; DOCKER_ARCH="aarch64"; BUILDX_ARCH="arm64" ;;
  x86_64) LIMA_ARCH="x86_64"; DOCKER_ARCH="x86_64"; BUILDX_ARCH="amd64" ;;
  *) echo "不支持的 macOS 架构: $ARCH" >&2; exit 1 ;;
esac

if [ ! -x bin/limactl ]; then
  echo "下载 Lima $LIMA_VERSION($LIMA_ARCH)…"
  curl -sSfL -o lima.tar.gz \
    "https://github.com/lima-vm/lima/releases/download/v$LIMA_VERSION/lima-$LIMA_VERSION-Darwin-$LIMA_ARCH.tar.gz"
  tar xzf lima.tar.gz && rm lima.tar.gz
fi

if [ ! -x docker/docker ]; then
  echo "下载 Docker 客户端 $DOCKER_VERSION…"
  curl -sSfL -o docker-client.tgz \
    "https://download.docker.com/mac/static/stable/$DOCKER_ARCH/docker-$DOCKER_VERSION.tgz"
  tar xzf docker-client.tgz && rm docker-client.tgz
fi

if [ ! -x docker-config/cli-plugins/docker-compose ]; then
  echo "下载 Compose 插件 $COMPOSE_VERSION…"
  mkdir -p docker-config/cli-plugins
  curl -sSfL -o docker-config/cli-plugins/docker-compose \
    "https://github.com/docker/compose/releases/download/v$COMPOSE_VERSION/docker-compose-darwin-$DOCKER_ARCH"
  chmod +x docker-config/cli-plugins/docker-compose
fi

if [ ! -x docker-config/cli-plugins/docker-buildx ]; then
  echo "下载 Buildx 构建插件 $BUILDX_VERSION(启用镜像缓存,大幅缩短后续启动耗时)…"
  mkdir -p docker-config/cli-plugins
  curl -sSfL -o docker-config/cli-plugins/docker-buildx \
    "https://github.com/docker/buildx/releases/download/v$BUILDX_VERSION/buildx-v$BUILDX_VERSION.darwin-$BUILDX_ARCH"
  chmod +x docker-config/cli-plugins/docker-buildx
fi

export LIMA_HOME="$TOOLS/lima"
if ! ./bin/limactl list 2>/dev/null | grep -q '^docker '; then
  echo "创建 Docker 虚拟机(4 CPU / 6GB / 60GB)…"
  ./bin/limactl create --name=docker --cpus=4 --memory=6 --disk=60 template://docker
fi
./bin/limactl start docker

echo
echo "完成。使用: source scripts/env.sh && docker version"
