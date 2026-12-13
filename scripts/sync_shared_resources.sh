#!/usr/bin/env bash
# 将 shared/ 单一数据源同步到 iOS Resources，并生成完全一致的 Swift 兜底词典，杜绝手工复制漂移。
# 用法:
#   bash scripts/sync_shared_resources.sh          # 同步并重新生成
#   bash scripts/sync_shared_resources.sh --check  # 只校验是否一致（供 CI / verify_ios_core.sh 使用）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK_ONLY=0
if [[ "${1:-}" == "--check" ]]; then
  CHECK_ONLY=1
fi

generate_fallback() {
  local src="$1" dest="$2"
  python3 - "$src" "$dest" <<'PYGEN'
import json, sys
src, dest = sys.argv[1], sys.argv[2]
seeds = json.load(open(src, encoding="utf-8"))

def swift_str(s: str) -> str:
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n') + '"'

lines = [
    "import Foundation",
    "",
    "/// 由 `scripts/sync_shared_resources.sh` 从 `shared/indicators.json` 自动生成，请勿手工编辑。",
    "/// 仅用于无 Bundle 资源的纯命令行校验环境兜底，保证与共享词典 100% 一致。",
    "let indicatorCatalogFallback: [IndicatorSeed] = [",
]
for item in seeds:
    cat = swift_str(item["category"])
    canonical = swift_str(item["canonical"])
    aliases = ", ".join(swift_str(a) for a in item.get("aliases") or [])
    units = ", ".join(swift_str(u) for u in item.get("units") or [])
    loinc = swift_str(item["loinc"]) if item.get("loinc") else "nil"
    lines.append(
        f"    .init(category: {cat}, canonical: {canonical}, "
        f"aliases: [{aliases}], units: [{units}], loinc: {loinc}),"
    )
lines.append("]")
lines.append("")
with open(dest, "w", encoding="utf-8") as f:
    f.write("\n".join(lines))
PYGEN
}

if [[ "$CHECK_ONLY" == "1" ]]; then
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/lma-shared-check.XXXXXX")"
  trap 'rm -rf "$TMP"' EXIT
  generate_fallback "$ROOT/shared/indicators.json" "$TMP/IndicatorCatalogFallback.swift"
  drifted=0
  for name in rules.json indicators.json ai_extraction_prompt.json; do
    if ! cmp -s "$ROOT/shared/$name" "$ROOT/ios/MedArchive/Resources/$name"; then
      echo "DRIFT: ios/MedArchive/Resources/$name 与 shared/$name 不一致" >&2
      drifted=1
    fi
  done
  if ! cmp -s "$ROOT/shared/parser_cases.json" "$ROOT/ios/MedArchiveTests/Fixtures/parser_cases.json"; then
    echo "DRIFT: ios/MedArchiveTests/Fixtures/parser_cases.json 与 shared/parser_cases.json 不一致" >&2
    drifted=1
  fi
  if ! cmp -s "$TMP/IndicatorCatalogFallback.swift" "$ROOT/ios/MedArchive/Services/IndicatorCatalogFallback.swift"; then
    echo "DRIFT: ios/MedArchive/Services/IndicatorCatalogFallback.swift 与 shared/indicators.json 不一致" >&2
    drifted=1
  fi
  if [[ "$drifted" != "0" ]]; then
    echo "请运行 bash scripts/sync_shared_resources.sh 同步共享资源" >&2
    exit 1
  fi
  echo "shared/ 与 iOS 资源、测试契约夹具及兜底词典完全一致"
else
  for name in rules.json indicators.json ai_extraction_prompt.json; do
    cp "$ROOT/shared/$name" "$ROOT/ios/MedArchive/Resources/$name"
  done
  mkdir -p "$ROOT/ios/MedArchiveTests/Fixtures"
  cp "$ROOT/shared/parser_cases.json" "$ROOT/ios/MedArchiveTests/Fixtures/parser_cases.json"
  generate_fallback "$ROOT/shared/indicators.json" "$ROOT/ios/MedArchive/Services/IndicatorCatalogFallback.swift"
  if [[ -d "$ROOT/android" ]]; then
    bash "$ROOT/scripts/sync_android_resources.sh"
  fi
  echo "已同步 shared/ -> ios Resources & Test Fixtures & Android 资源，并重新生成 IndicatorCatalogFallback.swift"
fi
