# ADR-0003:OCR 路径 —— 单一主 OCR,默认 Paperless(Tesseract)

- 状态:已接受(与 ADR-0002 联动)
- 日期:2026-11-23
- 决策门:PRD §6.3 第 5 条、§9.5

## 背景

候选 OCR 路径:
1. Paperless-ngx 内置 Tesseract(`chi_sim+eng`),归档即 OCR,全文索引同源;
2. MedMe OCR:macOS 走 Apple Vision,Linux/服务端走 PP-OCRv5(ONNX Runtime,模型约 21MB);
3. 两者并行(双重 OCR)。

## 评估

- 部署目标是 Docker/Linux 服务器与家庭服务器,Apple Vision 不可用;
  MedMe OCR 在 Linux 需要 ONNX Runtime + 模型分发,显著增加容器体积与构建成本。
- Paperless 归档流程本身必须产出 OCR 文本(全文检索依赖它),
  再跑一次 MedMe OCR 属于重复计算,且无证据表明对发票/病历照片有决定性质量差。
- 双重 OCR 只在"全文索引质量"与"结构化输入质量"都需要且单一路径无法满足时才合理;
  M0 合成样本上,规则/MedMe parser 均直接消费 OCR 文本,质量瓶颈在 Tesseract 本身,
  双重 OCR 不解决该瓶颈。
- 对已有文本层的 PDF,Paperless `OCR_MODE=skip` 避免重复 OCR。

## 决定

1. **同一文档只执行一条主 OCR 路径:默认 Paperless(Tesseract `chi_sim+eng`)**;
2. 医疗分析(规则/MedMe parser)消费主 OCR 文本,不自行 OCR;
3. 移动端拍照低质量样本若实测识别率不足,优先调整 Paperless OCR 配置
   (dpi、预处理、语言包),仍不足时再评估"仅对图片类单据启用 PP-OCRv5 补充 OCR"
   并重开本 ADR;
4. OCR 文本仅用于检索与候选提取,字段级医疗信息必须人工确认。

## 验证状态

- 合成样本已生成(含低质量照片样本);
- Tesseract chi_sim 对合成样本的实际识别率随 `scripts/verify_paperless.py`
  在 Docker 就绪后补验(关键词命中检查)。
