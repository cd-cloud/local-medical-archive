# ADR-0002:医疗分析模块 —— 复用 MedMe parser(桥接子进程)+ 规则兜底

- 状态:已接受
- 日期:2026-11-23
- 决策门:PRD §6.3 第 2/3/4/6 条、§FR-14、§9.4

## 背景

PRD 要求 M0 验证 MedMe OCR/parser 的独立构建、调用方式、输出质量与资源占用,
决定首版是否复用,且不得产生第二份原件库。

验证对象:MedMe(`github.com/Chesterguan/medme`),
固定提交 `9c9251d7abb80472b2bfcef51ea8552ae1628e90`(2026-10-16),AGPL-3.0。

## 验证结果(本机实测,macOS arm64,Rust 1.100)

### 独立构建

- MedMe 是 Rust workspace;`parser` crate 依赖 `core-model`/`terminology`/`deid`
  及 regex/chrono/pdf-extract 等常规 crate,**不依赖** ONNX、Tauri、Flutter 或模型下载;
- `cargo test -p parser -p terminology` 在本机编译并通过(实测数字见
  `docs/m0/medme-verification.md`):编译时间、测试规模均记录于该文件;
- `medme-cli` 只有 vault 语义的 `import/search/timeline`,
  **不提供**脱离保险箱的单文档解析命令 → 不能直接作为接入方式。

### 调用方式选择(PRD §9.4 四选一)

| 方式 | 结论 |
| --- | --- |
| 直接链接本地库进后端 | 否:Python 后端无法直接链接 Rust crate;且链接使衍生作品受 AGPL 约束 |
| medme-cli | 否:仅支持 vault 导入,会创建第二份存储,违反"原件唯一" |
| **桥接子进程(采用)** | `bridge/medme-parse`:约百行 Rust,调用 parser 纯函数,JSON 输出;无 vault、无文件写入 |
| 不采用 | 不必要:parser 纯函数(`extract`/`classify`/`extract_labs`/`extract_meds`/`extract_conditions`)恰好覆盖所需候选提取 |

桥接本身以 AGPL-3.0 发布(链接 MedMe 的合规要求),主程序仅以子进程调用,
不构成衍生作品(见 docs/license-review.md)。

### 输出质量(合成样本)

桥接对合成检验报告/病历/处方文本的解析结果(指标 canonical 名、LOINC 候选、
单位、参考区间、药品剂量频次、诊断条目)记录于 `docs/m0/medme-verification.md`。
parser 的输出模型(印刷单位 vs 规范单位分离、unverified 标记、
不可读行单独上报)与本项目"候选必须人工确认"的约束天然一致。

### 资源占用

- 桥接二进制体积、单次解析耗时/内存:见 `docs/m0/medme-verification.md` 实测;
- 按需子进程,非常驻;无模型下载、无网络访问(parser 为纯正则/词典确定性解析)。

## 决定

1. **首版复用 MedMe parser**,经 `bridge/medme-parse` 子进程接入
   `MedicalAnalysisAdapter`(M1 实现 `MedMeAdapter` 调用桥接并转换为统一候选模型);
2. **规则兜底(`RuleBasedMedicalAnalysisAdapter`)为默认提供方**,
   未构建桥接的环境(无 Rust)仍可完成全部核心流程;
3. MedMe 仅提供识别/解析结果;**禁止**启动其保险箱、事件日志或 CAS
   作为本项目存储;分析输入为 OCR 文本或受控临时副本;
4. 固定提交哈希写入 `scripts/setup_medme.sh`,升级需重跑回归测试并更新本 ADR;
5. MedMe 的 OCR(PP-OCRv5/Apple Vision)首版**不接入**,OCR 走 ADR-0003 单一主路径。

## 对 PRD §6.3 第 6 条的回答

MedMe 核心(保险箱/事件溯源)不能满足"独立承担原件归档、全文检索、完整备份
且明显降低整体开发成本"——其存储语义与就诊助手 SQLite 事实来源冲突,
且 AGPL 作为核心组件的影响面更大。因此**维持"Paperless + 选择性 MedMe 模块"
默认路线**,不切换为"MedMe 核心"。
