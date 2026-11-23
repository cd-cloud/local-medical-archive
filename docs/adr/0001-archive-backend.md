# ADR-0001:归档后端选择 —— Paperless-ngx 作为默认且唯一原件库

- 状态:已接受(2026-11-23 已实测验证)
- 日期:2026-11-23
- 决策门:PRD §6.3

## 背景

首版需要一个原件、归档副本、主 OCR 文本和全文索引的唯一事实来源。
候选:Paperless-ngx(默认)、Papra(轻量替代)、MedMe 核心(事件溯源+CAS)。

## 评估

| 维度 | Paperless-ngx | Papra | MedMe 核心 |
| --- | --- | --- | --- |
| 原件/归档存储 | 成熟,原件+归档副本 | 成熟 | CAS 内容寻址,面向"保险箱"语义 |
| 中文 OCR | Tesseract chi_sim,容器内可配 | 可插拔 extractor | PP-OCRv5(移动端强,Linux 服务端需自带 ONNX) |
| 自定义元数据 | correspondent/tag/custom field/单据日期 | tag + 少量字段 | 面向医疗但耦合其数据模型 |
| 全文搜索 | 成熟(Whoosh/FTS) | SQLite FTS5 | SQLite FTS5(中文分词) |
| 备份 | document_exporter 官方导出 + PG 备份 | 文件+SQLite | 日志+CAS 复制 |
| 许可证 | GPL-3.0(独立服务,HTTP 调用,无衍生) | AGPL-3.0(同上) | AGPL-3.0(作为核心则整体受影响) |
| 接入成本 | REST API,成熟稳定 | REST API,较新 | 需嵌入其事件溯源模型,业务侵入大 |

MedMe 核心不满足"独立满足原件归档+检索+备份且明显降低开发成本"的替换条件:
其存储模型(事件日志+CAS+按设备分段)要求业务层接受其保险箱语义,
与就诊助手 SQLite 事实来源形成双模型,违背"一个事实来源"。

## 决定

1. **默认且首版唯一归档后端为 Paperless-ngx**,封装在 `DocumentArchiveAdapter` 内;
2. Papra 仅作为未来替换候选:其 REST  API(`/api/organizations/:id/documents`、
   `/:documentId/file`、FTS5 搜索、reprocess)与契约接口一一可映射,
   未来实现 `PapraAdapter` 并通过同一契约测试后方可启用(见 docs/papra-boundary 评估,含于本 ADR);
3. 任何时刻只有一个活动归档后端;后端更换走显式导出-迁移-校验-切换,禁止双库长期同步;
4. 业务层只依赖 `archive_backend` + `archive_document_id` 通用引用,
   Paperless 特有概念不得外泄。

## 验证状态(2026-11-23 实测,Lima + Docker 29.10,paperless-ngx 2.18)

`scripts/verify_paperless.py` 全项通过(13/13,明细 `docs/m0/paperless-verification.json`):

- 5 份合成样本(4 PDF + 1 低质量照片)全部上传并经异步任务消费成功;
- 中文 OCR(chi_sim,force 模式)文本可用,低质量照片关键行命中;
- correspondent 元数据写入/读回正常;
- 全文搜索命中(中文需 `*关键词*` 通配,见 ADR-0003);
- 原件下载 sha256 与上传文件一致;
- `document_exporter` 实际导出成功(原件 + 归档版 + 缩略图 + manifest)。

实测中修复的适配问题(已落入 PaperlessAdapter):任务 API 返回 list 而非分页对象、
状态为大写、related_document 为字符串、删除进回收站后重复检测仍命中(需清空回收站)。

## 后果

- 部署含 PostgreSQL + Redis,资源占用高于纯 SQLite 方案,README 需如实说明;
- 归档后端故障时结构化功能必须可降级(契约测试已覆盖不可用分支)。
