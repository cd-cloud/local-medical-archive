# MedMe 复用验证明细(M0)

日期:2026-11-23 · 环境:macOS arm64(Apple Silicon)· Rust 1.100.0(项目内工具链)

## 对象

- 仓库:`github.com/Chesterguan/medme`
- 固定提交:`9c9251d7abb80472b2bfcef51ea8552ae1628e90`(2026-10-16,main)
- 许可证:AGPL-3.0(审查见 `docs/license-review.md`)
- 复用目标 crate:`packages/parser`(及其依赖 core-model/terminology/deid)

## 独立构建

| 项 | 实测 |
| --- | --- |
| 依赖 | regex/chrono/pdf-extract/rusqlite(bundled)等纯 crate;**不需要** ONNX、CMake、模型下载、Node |
| `cargo test -p parser -p terminology`(debug,含首次编译) | 约 85s 完成,全部通过 |
| parser 测试规模 | 单元 218 + 集成 16(corpus/fidelity/overlay/problem_map) |
| terminology 测试 | 42 + 5(overlay) |
| 桥接 release 构建 | 28.8s(增量,依赖已编译) |
| 桥接二进制 | 3.8 MB(strip 后),单文件,无运行时依赖 |

构建不需要 CMake(README 所述 CMake 仅 DICOM 编解码需要,parser 不涉及)。

## 调用方式

`medme-cli` 只有 `import/search/timeline` 三个 vault 语义命令,**不能**脱离保险箱使用;
parser crate 暴露纯函数,因此采用桥接子进程 `bridge/medme-parse`(AGPL-3.0):
输入单个文件(pdf/txt),stdout 输出 JSON 候选;不创建 vault、不写文件、无网络。

## 输出质量(合成样本,全部为虚构演示数据)

### 检验报告(嵌入式字体 PDF → pdf-extract → parser)

5/5 指标全部提取,含 canonical 名、LOINC、数值、印刷单位、参考区间、flag:

| 原文 | analyte_key | LOINC | 值 | 单位 | 参考 |
| --- | --- | --- | --- | --- | --- |
| 肌酐 Cr 87 umol/L (57-97) | creatinine | 14682-9 | 87 | umol/L | 57-97 ✓ |
| 尿素氮 BUN 5.2 mmol/L (2.6-7.5) | urea | 22664-7 | 5.2 | mmol/L | 2.6-7.5 ✓ |
| 尿酸 UA 356 umol/L (208-428) | uric_acid | 14933-6 | 356 | umol/L | 208-428 ✓ |
| 血红蛋白 Hb 138 g/L (130-175) | hgb | 718-7 | 138 | g/L | 130-175 ✓ |
| 糖化血红蛋白 HbA1c 5.6 % (4.0-6.0) | hba1c | 4548-4 | 5.6 | % | 4.0-6.0 ✓ |

文档类型 `lab_report` ✓,日期 2026-11-01 ✓。

### 门诊病历(PDF)

`doc_type=clinical_note` ✓;诊断条目提取:慢性肾脏病 2 期、高血压 ✓。

### 处方(PDF)

`doc_type=prescription` ✓;药品:氨氯地平 5mg qd(每日一次)、
碳酸氢钠 0.5g tid(每日三次),频次归一化 ✓;诊断条目 ✓。

### 发票(PDF)

**误分类为 `lab_report`**:MedMe 的 DocType 面向临床文档,无发票/费用类型。
费用提取仍由本项目规则层/人工负责(MedMe 不覆盖,见"限制")。

## 资源占用(单次解析,检验报告样本)

- 耗时:约 60ms(冷启动含进程创建);
- 峰值内存:13.5 MB(max RSS);
- 无网络访问、无模型下载、无常驻进程。

## 发现的限制(接入时必须处理)

1. **PDF 文本层编码**:pdf-extract 不支持 `UniGB-UCS2-H` 编码(非嵌入式 CID 字体,
   某些医院 PDF 使用)→ 解析优雅失败(不崩溃)。
   缓解:架构上分析输入以 Paperless OCR 文本为主(ADR-0003);
   样本生成器已改用嵌入式字体。
2. **发票/费用类型缺失**:DocType 无 invoice;费用候选由规则层负责。
3. **药品行同时出现在 labs 数组**(剂量行被当作数值行):
   `MedMeAdapter` 转换候选时按 doc_type 与上下文过滤。
4. **数值误报**:如"血压超过 140/90"会产生一条 labs 候选——
   所有候选必须人工确认,与 PRD 约束一致;回归测试应覆盖此类噪声。

## 结论

MedMe parser 满足:独立构建 ✓、可调用(桥接)✓、输出质量高(指标/药品/诊断
结构化显著优于纯正则兜底)✓、资源占用极低 ✓、无第二份原件存储 ✓。
**复用决定成立**,接入方式与义务见 ADR-0002 与 `docs/license-review.md`。
