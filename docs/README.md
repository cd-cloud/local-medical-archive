# 文档导航

本仓库包含**当前主线（iOS 独立版）**与**桌面 / 家庭服务器版（早期主线，现作为可选附加端）**两类文档，阅读时请按下方索引区分适用范围。

## 当前有效规范（双端共用）

- [项目总览与安装指南](../README.md)：以 iOS 独立版为主线，桌面 Docker 版为可选附加端。
- [iOS 端功能、架构与验证记录](../ios/README.md)：SwiftUI + SwiftData 独立版的完整功能清单、状态机结构与真机测试说明。
- [Android 端架构、构建与安装指南](../android/README.md)：Kotlin + Jetpack Compose 独立版，内置离线中文 OCR，与 iOS 共用解析契约及加密备份格式。
- [Android 端全面测试方案与现状评估](reviews/android-test-plan.md)：测试环境矩阵、样本设计、L1–L5 分层与自动化策略、A–I 功能/性能/安全/无障碍用例、历史回归清单与当前问题评估。
- [可移植加密备份格式 `.lma-backup`](portable-backup-format.md)：手机与电脑互传的版本化数据规范（AES-256-GCM、清单与校验和）。
- [跨端共享规则与解析契约](../shared/)：
  - `rules.json` / `indicators.json` / `ai_extraction_prompt.json`：由 `scripts/sync_shared_resources.sh --check` 保证不漂移；
  - `parser_cases.json`：Swift 与 Python 规则解析器共同遵守的跨端解析一致性样本。
- [FHIR R4 本地映射边界](fhir-mapping.md) 与 [第三方组件许可证审查](license-review.md)。

## 桌面 / 家庭服务器版架构决策（ADR）

以下 ADR 主要面向根目录的 `backend/` + `frontend/` + Paperless-ngx 桌面端架构；iOS 独立版不依赖 Paperless、PostgreSQL、Redis 或 MedMe 容器。

- [ADR-0001 归档后端适配器（Paperless-ngx）](adr/0001-archive-backend.md)
- [ADR-0002 医疗分析适配器（MedMe / 规则兜底）](adr/0002-medical-analysis.md)
- [ADR-0003 桌面端 OCR 路径](adr/0003-ocr-path.md)
- [ADR-0004 AI 提供方接入与安全护栏](adr/0004-ai-provider.md)

## 历史里程碑与修复档案（仅作演进参考）

以下文档记录的是 2026-11 至 2026-12 月初桌面端 M0–M4 里程碑及早期修复验收，部分功能（如待办与本地复诊通知）后续已在 iOS 版下线，**不作为当前功能承诺**：

- [M0 验证报告](m0-validation-report.md) 及 `m0/` ~ `m4/` 各阶段验收材料
- [早期验收报告](acceptance-report.md)
- [2026-12-03 集中修复记录](remediation-2026-12-03.md)
