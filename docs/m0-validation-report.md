# M0 技术验证报告

日期:2026-11-23 · 执行:Kimi Code · 状态:**全部完成(含 Paperless 实测)**

本报告汇总 M0 全部验证活动、结果与遗留项。关联文档:

- ADR:`docs/adr/0001-archive-backend.md`、`0002-medical-analysis.md`、`0003-ocr-path.md`
- 许可证审查:`docs/license-review.md`
- FHIR 映射:`docs/fhir-mapping.md`
- MedMe 实测明细:`docs/m0/medme-verification.md`
- Paperless 实测明细:`docs/m0/paperless-verification.json`(Docker 就绪后生成)

## 1. 工程骨架(AC-14 基础)

- 后端:FastAPI + SQLAlchemy + Alembic,Python 3.12;SQLite(WAL);
  初始迁移 `4dd7773d1710_initial_schema` 覆盖 PRD §8 全部实体
  (15 张表),金额整数分、来源定位、确认状态、`archive_backend+archive_document_id`
  唯一约束均已落库;
- 前端:React + TS + Vite + Tailwind v4 骨架,构建通过,`GET /api/meta` 联调可用;
- Compose:assistant + paperless + postgres + redis,默认仅绑定 127.0.0.1;
- `.env.example` 覆盖 PRD §12.2 全部键,AI 全部默认关闭。

## 2. 适配器与契约测试(AC-14)

- `DocumentArchiveAdapter` 契约:healthcheck / 上传(异步任务)/ 任务状态 /
  元数据读写 / 搜索 / 原件流式读取 / 重复上传 / 不可用降级 / 导出迁移;
- 同一契约运行于 FakeAdapter(默认)与 PaperlessAdapter(`live` 标记,Docker 就绪后启用);
- 实测:**34 项后端测试全部通过**(含契约、规则分析、FHIR 映射、AI 隔离、模型约束);
  前端 vitest 通过;
- `MedicalAnalysisAdapter` 统一候选模型(提供方/版本/置信/来源页码与片段);
  规则兜底实现并对合成检验报告文本验证通过;
- `AIProvider` + `NullAIProvider`:任何调用显式失败,测试证明
  即使误开开关 M0 也只返回 NullAIProvider。

## 3. 合成样本集

`scripts/make_samples.py` 生成:门诊病历、检验报告、处方、发票 PDF
(中文,每页"虚构演示"水印)+ 低质量检验报告照片(倾斜/噪声/模糊/低质量压缩)。
全部虚构人物/医院/数值。样本供 Paperless OCR 验证与 MedMe parser 回归测试复用。

## 4. Paperless-ngx 验证(决策门 1)——已实测通过

环境:Lima 2.3(Apple vz)+ Docker 29.10,paperless-ngx 2.18(自建镜像含 chi_sim)。
`scripts/verify_paperless.py` **13/13 全项通过**(明细 `docs/m0/paperless-verification.json`):

- 5 份合成样本全部上传并经异步任务消费成功;
- 中文 OCR:低质量照片关键行命中;文本层 PDF 在 force 模式下 OCR 正常;
- correspondent 元数据写入/读回正常;
- 全文搜索命中(中文需 `*关键词*` 通配,已落入 PaperlessAdapter);
- 原件下载 sha256 与上传一致;
- `document_exporter` 实际导出成功(原件+归档版+缩略图+manifest)。

实测发现并已处理的问题:

1. 官方镜像无中文语言包,且默认 OCR 语言由单数 `PAPERLESS_OCR_LANGUAGE` 决定
   → `deploy/paperless/Dockerfile` 安装 chi_sim,compose 修正变量;
2. `skip` 模式下 ghostscript 重编码破坏子集化中文字体 ToUnicode,归档文本层乱码
   → 改用 `force` 模式(对 PRD §9.5 的偏离,理由记录于 ADR-0003);
3. tesseract chi_sim 罕用字误识("肌酐"→"肌梧")→ 检索容错 + 人工确认兜底;
4. 全文搜索整词匹配,中文召回差 → 适配器自动 `*关键词*` 通配;
5. 任务 API 返回 list、状态大写、related_document 为字符串、回收站重复检测
   → PaperlessAdapter 与验证脚本均已修正。

## 5. MedMe 复用验证(决策门 2/3/4/6)

实测(明细见 `docs/m0/medme-verification.md`):

- 独立构建 ✓:parser 及依赖纯 Rust,`cargo test` 281 项全部通过;
- 桥接 `bridge/medme-parse`(AGPL-3.0):release 二进制 3.8MB,
  单次解析约 60ms / 峰值内存 13.5MB,无网络、无模型、非常驻;
- 输出质量:合成检验报告 5/5 指标含 canonical 名 + LOINC + 参考区间;
  处方药品剂量频次归一化;病历诊断条目提取;
- 已记录限制:非嵌入 CID 字体 PDF 文本层不支持、发票类型缺失、
  药品行混入 labs 数组、数值噪声候选(接入时过滤 + 人工确认兜底);
- 结论:**复用 parser(桥接子进程),规则兜底为默认**(ADR-0002);
  MedMe OCR 不接入,OCR 单一主路径(ADR-0003);
  MedMe 核心不满足替换条件,维持 Paperless 默认(决策门 6);
  AGPL-3.0 义务已审查,桥接以 AGPL 发布、主程序不链接(license-review)。

## 6. Papra 适配边界(决策门 1 附属)

- AGPL-3.0,TypeScript;REST API 经源码核实:
  `POST /api/organizations/:id/documents`(上传)、`GET .../documents`(列表/搜索,
  SQLite FTS5)、`GET .../documents/:id/file`(原件)、`POST .../:id/reprocess`;
- 与 `DocumentArchiveAdapter` 映射直接:organizationId 收敛进适配器配置,
  tag/自定义字段在适配器内部转换;
- 首版不实现 `PapraAdapter`,不伪造可用状态;未来实现必须通过同一契约测试。

## 7. OCR 路径比较(决策门 5)

采用单一主 OCR(Paperless/Tesseract `chi_sim+eng`,force 模式),理由、
实测发现(字体乱码、罕用字误识、搜索整词匹配)与重开条件见 ADR-0003。
中文识别率已实测:印刷体 PDF 与低质量照片均可检索,个别罕用字误识。

## 8. 测试体系与演示数据

- pytest(单元+契约,live 标记隔离真实服务)、vitest(前端)、
  Playwright E2E 在 M1 引入;
- `scripts/seed_demo.py load|clear` 一键加载/清除虚构演示数据(已实测);
- 全部测试与演示数据不含真实病历/个人信息(AC-13)。

## 9. 遗留项(进入 M1 前必须关闭)

| 项 | 状态 |
| --- | --- |
| Paperless 实机验证 | ✅ 已关闭(13/13 通过,含 document_exporter 实测) |
| 中文 OCR 实测识别率 | ✅ 已关闭(可检索;罕用字误识已记录,人工确认兜底) |
| MedMeAdapter 业务接入 | M1 任务:按 ADR-0002 实现并补合成样本回归测试 |
| 备份/恢复脚本 | M4 任务:基于 document_exporter + SQLite 在线备份 |
