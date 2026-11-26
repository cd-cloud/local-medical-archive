#!/usr/bin/env bash
# macOS 双击停止器:停止后台容器与项目内虚拟机,所有病历数据保留在本机数据卷中,下次双击启动即可恢复。
cd "$(dirname "$0")" || exit 1
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

# shellcheck disable=SC1091
source scripts/_compose.sh

echo "正在停止本地就诊档案(数据会完整保留)…"
$COMPOSE stop && echo "容器已停止,所有病历数据完整保留在本机。"

if [ -x .tools/bin/limactl ] && [ -n "${LIMA_HOME:-}" ]; then
  .tools/bin/limactl stop docker >/dev/null 2>&1 && echo "后台虚拟机已关闭,已释放内存与 CPU。"
fi
echo "下次双击「启动就诊档案.command」即可继续使用。"
sleep 3
