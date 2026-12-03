#!/usr/bin/env bash
# 克隆固定提交的 MedMe 源码到 .tools/medme-src 并构建 medme-parse-bridge。
# 不污染系统环境:使用项目内 Rust 工具链(若无则提示先安装)。
set -euo pipefail

MEDME_COMMIT="9c9251d7abb80472b2bfcef51ea8552ae1628e90"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS="$ROOT/.tools"
SRC="$TOOLS/medme-src"

if [ ! -d "$SRC/.git" ]; then
  echo "克隆 MedMe(固定提交 $MEDME_COMMIT)…"
  git clone https://github.com/Chesterguan/medme.git "$SRC"
  git -C "$SRC" checkout "$MEDME_COMMIT"
fi

if [ "$(git -C "$SRC" rev-parse HEAD)" != "$MEDME_COMMIT" ] ||
   [ -n "$(git -C "$SRC" status --porcelain)" ]; then
  echo "MedMe 源码与固定提交不一致或工作区有修改，已停止构建。请保留本地修改后恢复到 $MEDME_COMMIT。" >&2
  exit 1
fi

export RUSTUP_HOME="$TOOLS/rustup" CARGO_HOME="$TOOLS/cargo"
export PATH="$CARGO_HOME/bin:$PATH"
if ! command -v cargo >/dev/null; then
  echo "未找到项目内 Rust 工具链,请先安装:" >&2
  echo "  RUSTUP_HOME=$TOOLS/rustup CARGO_HOME=$TOOLS/cargo sh -c 'curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal'" >&2
  exit 1
fi

echo "构建 medme-parse-bridge…"
cargo build --locked --release --manifest-path "$ROOT/bridge/medme-parse/Cargo.toml"
echo "完成: $ROOT/bridge/medme-parse/target/release/medme-parse-bridge"
