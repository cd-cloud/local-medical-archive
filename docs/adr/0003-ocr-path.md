# ADR-0003:OCR 路径 —— 单一主 OCR,默认 Paperless(Tesseract)

- 状态:已接受(与 ADR-0002 联动;v0.2.1 高仿真样本实测后修订)
- 日期:2026-11-23(修订:2026-11-25)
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

1. **同一文档只执行一条主 OCR 路径:Paperless(Tesseract `chi_sim+eng`)**;
2. 医疗分析(规则/MedMe parser)消费主 OCR 文本,不自行 OCR;
3. **OCR 模式采用 `force`(全部页面 OCR)而非 PRD 建议的 `skip`**——
   这是对 PRD §9.5 的偏离,理由见下"实测发现";个人医疗文档量级下
   全量 OCR 的 CPU 开销可接受;
4. 移动端拍照低质量样本若实测识别率不足,优先调整 Paperless OCR 配置
   (dpi、预处理、语言包),仍不足时再评估"仅对图片类单据启用 PP-OCRv5 补充 OCR"
   并重开本 ADR;
5. OCR 文本仅用于检索与候选提取,字段级医疗信息必须人工确认。

## 实测发现(2026-11-23,paperless-ngx 2.18 + tesseract chi_sim)

1. **官方镜像不含中文语言包**(仅 deu/eng/fra/ita/spa),且
   `PAPERLESS_OCR_LANGUAGES` 只是可选列表,默认语言由单数
   `PAPERLESS_OCR_LANGUAGE` 决定——两者都已修正,中文语言包经
   `deploy/paperless/Dockerfile` 安装;
2. **`skip` 模式会破坏部分中文 PDF 的文本层**:归档 PDF/A 经 ghostscript
   重编码后,子集化中文字体(reportlab/STHeiti、Songti 均复现)丢失
   ToUnicode 映射,提取文本变为乱码,全文检索失效;`force` 模式对渲染页
   重新 OCR,不受字体编码影响,故采用;
3. **tesseract chi_sim 对罕用字有误识**("肌酐"→"肌梧/肌栈"),
   关键词检索需容错;字段级数据必须人工确认(与 PRD 一致);
4. **全文搜索按整词匹配**:中文连续文本无空格时召回差
   ("血压"匹配不到"高血压");`*关键词*` 通配可获得子串匹配,
   `PaperlessAdapter.search_documents` 已对中文查询自动加通配。

## v0.2.1 修订:高仿真医院就诊包实测(2026-11-25)

用贴近真实医院排版的多列生化检验 PDF(15 项)、倾斜带光影的手机拍摄血常规(9 项)、
医保分割发票、处方笺实测发现 `force + 默认 psm 3` 存在严重短板:

1. **`force` 把自带完美文字层的电子 PDF 重新 Tesseract 识别**,多列表格被默认 `--psm 3`
   **按列拆散**(英文名、中文名、数值、单位各自成块),且"盐酸二甲双胍"被误识为 `GRR FAA`,
   导致 15 项生化指标 0 提取、药名全文搜索 0 命中;
2. **修订配置**:
   - `PAPERLESS_OCR_MODE=skip_noarchive`(注意 Paperless 2.18 枚举值无第二个下划线):带文字层(>50 字符)的电子 PDF **完全跳过
     OCRmyPDF/Ghostscript**,Paperless 直接用 `pdftotext -layout` 读取原始 PDF(既绕开
     M0 中 Ghostscript 破坏子集化中文字体 ToUnicode 的问题,又 100% 保留表格行与药名);
     无文字层的扫描件与照片仍走 OCRmyPDF + Tesseract;
   - `PAPERLESS_OCR_USER_ARGS='{"tesseract_pagesegmode": 6}'`:图片/扫描件按整块逐行识别,
     不再按列拆散;
   - 医疗分析改为 `medme+rules` 组合解析器(见 ADR-0002),并对常见 OCR 单位误识
     (`O^9/L`→`10^9/L`、`umolML`→`umol/L`)做确定性归一,不做任何数值换算;
3. **修订后同批样本实测**:生化 PDF 15/15 项提取成功、手机拍照血常规 9/9 行提取成功、
   发票总费用/自付/医保金额与医院全部提取成功,"二甲双胍"全文搜索正常命中;
4. **已知边界**:极少数"有 >50 字符水印文字层但主体是扫描图片"的混合 PDF 会被
   `skip_noarchive` 当作纯文本跳过 OCR;遇到此类单据可在 `.env` 改回
   `PAPERLESS_OCR_MODE=force`(PSM 6 仍保持逐行识别)后重新上传。
