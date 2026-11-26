#!/usr/bin/env bash
# macOS 双击启动器:
# - 首次运行:准备环境并执行完整构建/拉取与密钥引导;
# - 日常启动:直接唤醒已有容器(不重复构建镜像),就绪后自动打开浏览器。
cd "$(dirname "$0")" || exit 1
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

echo "=========================================="
echo "   本地就诊档案 · 正在为您启动…"
echo "=========================================="

if ! command -v docker >/dev/null 2>&1 && [ ! -x .tools/bin/limactl ]; then
  echo "首次使用,正在准备本地运行环境(仅需一次,无需安装 Docker Desktop)…"
  if ! bash scripts/setup_docker_env.sh; then
    echo "环境准备失败,请检查网络后重试。" >&2
    read -r -p "按回车键退出…" _
    exit 1
  fi
elif [ -x .tools/bin/limactl ] && [ ! -x .tools/docker-config/cli-plugins/docker-buildx ]; then
  echo "正在补齐镜像缓存构建插件(仅需一次)…"
  bash scripts/setup_docker_env.sh >/dev/null 2>&1 || true
fi

# shellcheck disable=SC1091
source scripts/_compose.sh
if [ -x .tools/bin/limactl ]; then
  .tools/bin/limactl start docker >/dev/null 2>&1 || true
fi

app_port="$(grep -E '^APP_PORT=' "$APP_ENV_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2- || true)"
app_port="${app_port:-8088}"

if [ -f "$APP_ENV_FILE" ] && [ -n "$($COMPOSE ps -q assistant 2>/dev/null || true)" ]; then
  echo "正在唤醒已有服务(数据保持不变)…"
  $COMPOSE up -d >/dev/null
  ready=0
  for _ in $(seq 1 40); do
    if $COMPOSE exec -T assistant python -c \
      "import urllib.request; urllib.request.urlopen('http://localhost:8088/api/health', timeout=3)" \
      >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 2
  done
  if [ "$ready" = "1" ]; then
    open "http://localhost:${app_port}"
    echo "已在浏览器打开就诊档案。可以直接关闭本窗口。"
    exit 0
  fi
fi

# 首次部署或容器尚未创建时,走完整一键初始化
if bash scripts/quickstart.sh; then
  open "http://localhost:${app_port}"
  echo
  echo "已在浏览器打开就诊档案。现在可以直接关闭本窗口,服务会在后台继续运行。"
else
  echo
  echo "启动未完成,请把上方提示截图发给技术人员查看。" >&2
  read -r -p "按回车键退出…" _
  exit 1
fi
