#!/usr/bin/env bash
# macOS 双击停止器:停止后台容器,所有病历数据保留在本机数据卷中,下次双击启动即可恢复。
cd "$(dirname "$0")" || exit 1
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

if ! command -v docker >/dev/null 2>&1 && [ -f scripts/env.sh ]; then
  # shellcheck disable=SC1091
  source scripts/env.sh
fi

echo "正在停止本地就诊档案(数据会完整保留)…"
docker compose --env-file .env stop && echo "已停止。下次双击「启动就诊档案.command」即可继续使用。"
sleep 2
