#!/usr/bin/env bash
# 将 shared/ 单一数据源同步到 Android :core 资源与 :app assets，保证三端（iOS / Android / 桌面）解析规则与词典完全一致。
# 用法:
#   bash scripts/sync_android_resources.sh          # 同步
#   bash scripts/sync_android_resources.sh --check  # 只校验是否一致（供 CI 使用）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK_ONLY=0
if [[ "${1:-}" == "--check" ]]; then
  CHECK_ONLY=1
fi

for name in rules.json indicators.json medical_suggestions.json search_synonyms.json; do
  for dst in "$ROOT/android/core/src/main/resources/$name" "$ROOT/android/app/src/main/assets/$name"; do
    if [[ "$CHECK_ONLY" == "1" ]]; then
      if ! cmp -s "$ROOT/shared/$name" "$dst"; then
        echo "DRIFT: ${dst#$ROOT/} 与 shared/$name 不一致，请运行 bash scripts/sync_android_resources.sh" >&2
        exit 1
      fi
    else
      mkdir -p "$(dirname "$dst")"
      cp "$ROOT/shared/$name" "$dst"
    fi
  done
done

if [[ "$CHECK_ONLY" == "1" ]]; then
  echo "shared/ 与 Android :core / :app 资源完全一致"
else
  echo "已同步 shared/ -> android/core/src/main/resources & android/app/src/main/assets"
fi
