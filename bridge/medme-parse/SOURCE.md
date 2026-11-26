# medme-parse-bridge 许可证与对应源码声明

本镜像 `/opt/medme/medme-parse-bridge` 以 **GNU Affero General Public License v3.0 (AGPL-3.0)** 发布。
许可证全文见同目录 `LICENSE`。

## 对应源码(Corresponding Source)

1. **桥接程序源码**(本仓库 `bridge/medme-parse`,已随附于 `/opt/medme/bridge-src/`):
   - 仓库: https://github.com/cd-cloud/local-medical-archive
   - 构建命令: `cargo build --release --locked --manifest-path bridge/medme-parse/Cargo.toml`
2. **链接的 MedMe parser 源码**:
   - 仓库: https://github.com/Chesterguan/medme
   - 固定提交: `9c9251d7abb80472b2bfcef51ea8552ae1628e90`
   - 涉及 crate: `packages/parser` 及其工作区依赖(`packages/core-model`、`packages/terminology`、`packages/deid`)

就诊助手主程序通过子进程(stdin/stdout JSON)以 arm's length 方式调用本桥接,不静态/动态链接 MedMe 库。
