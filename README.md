# 本地就诊档案(Local Medical Archive)

部署在个人电脑/家庭服务器上的本地就诊资料管理系统:以可替换归档后端保存唯一原件,
本地就诊助手管理医疗视图,支持就诊归档、疾病与指标筛选、长期趋势、后续待办、
费用报销和统一检索。

> **本系统只做个人医疗资料整理、检索与展示,不提供诊断、治疗或用药建议。**
> 仓库内所有演示数据均为虚构并明确标注。

## 架构

```text
浏览器(桌面/手机)
   │
   ▼
就诊助手(React + FastAPI + SQLite)        ← 唯一入口,默认 127.0.0.1:8088
   ├─ DocumentArchiveAdapter → Paperless-ngx(唯一原件库:原件、OCR、全文索引)
   ├─ MedicalAnalysisAdapter → 规则兜底(默认)/ MedMe parser(可选,桥接子进程)
   └─ AIProvider → NullAIProvider(首版 AI 全部关闭)
   │
   ▼
Paperless-ngx + PostgreSQL + Redis(容器)
```

核心约束:**原件只有一份;结构化数据可追溯到原件;AI 默认关闭;AI/规则/ MedMe
结果必须人工确认。** 架构决策见 `docs/adr/`,M0 验证见 `docs/m0-validation-report.md`。

## 安装与启动

### 1. 容器环境(二选一)

- **自带环境(免 Docker Desktop、免 sudo)**:`scripts/setup_docker_env.sh`
  (Lima + Docker 客户端,全部在项目 `.tools/` 内),之后 `source scripts/env.sh`;
- 或安装 Docker Desktop / OrbStack,直接使用。

### 2. 配置与启动

```bash
cp .env.example .env          # 修改所有 change-me(可用 openssl rand -hex 24 生成)
docker compose up -d
backend/.venv/bin/python scripts/setup_paperless_token.py   # 引导 API Token 写入 .env
docker compose up -d assistant   # 重建助手使 Token 生效(注意:restart 不重载 .env)
```

访问 `http://localhost:8088`,首次打开创建本地管理员密码(至少 8 位,Argon2 哈希)。

### 3. 停止 / 升级

```bash
docker compose stop          # 停止(数据保留在命名卷)
docker compose up -d --build assistant   # 升级助手镜像后重建
```

升级前请先备份(见下)。

## 数据目录与端口

| 内容 | 位置 |
| --- | --- |
| 就诊助手 SQLite | 命名卷 `assistant-data`(`/data/assistant/app.db`) |
| Paperless 原件/归档/索引 | 命名卷 `paperless-data` / `paperless-media` |
| PostgreSQL | 命名卷 `paperless-db` |
| 助手端口 | `APP_PORT`(默认 8088,仅 127.0.0.1) |
| Paperless 管理界面 | `PAPERLESS_HOST_PORT`(默认 8000,仅 127.0.0.1) |

## 备份与恢复

```bash
scripts/backup.sh                    # 生成 backups/<时间戳>/:Paperless 导出 +
                                     # PG 一致性备份 + SQLite 在线快照 + 清单 + 校验和
scripts/restore.sh backups/<时间戳>   # 校验完整性后恢复(会覆盖现有数据)
```

- SQLite 使用在线备份 API,不在写入时直接复制文件;
- 备份不含 `.env` 与任何密钥;密钥请用密码管理器另行保管;
- **本地保存 ≠ 自动加密**:建议启用 FileVault/BitLocker,并把备份复制到加密离线介质;
- 恢复流程已在干净环境实测(`docs/m4/verification-report.md`)。

## 中文 OCR 与医疗分析

- OCR:Paperless + Tesseract `chi_sim+eng`(语言包由 `deploy/paperless/Dockerfile`
  安装);`PAPERLESS_OCR_MODE=force`——实测 skip 模式下部分中文 PDF 归档后文本层
  乱码,原因见 `docs/adr/0003-ocr-path.md`;
- 已知限制:tesseract 对罕用字可能误识(如"肌酐"→"肌梧"),扫描件清晰度直接影响
  识别率;**OCR 文本用于检索,字段级医疗信息必须人工确认**;
- 医疗分析:默认规则兜底(无外部依赖);MedMe parser 为可选增强:
  `scripts/setup_medme.sh` 构建桥接后,设 `MEDICAL_ANALYSIS_PROVIDER=medme`、
  `MEDME_ANALYSIS_ENABLED=true`、`MEDME_ANALYSIS_URL=<桥接二进制路径>`;
- 分析候选一律需人工确认;重新分析不会覆盖已确认数据。

## 局域网模式

默认仅本机访问。确需在家庭局域网使用(如手机拍照上传):

```dotenv
ALLOW_LAN=true
BIND_ADDR=0.0.0.0
```

风险须知:局域网内任何人都能访问登录页;请使用强密码(系统有 5 次失败锁定 10 分钟);
确认路由器不暴露端口到公网;不要用端口转发把 8088 映射到公网。**不提供公网部署。**

## 安全与隐私边界

- 密码 Argon2 哈希;会话 HttpOnly + SameSite=Strict Cookie;写操作需 CSRF 头;
- 归档后端 Token 只存在于后端环境变量,不进入前端与日志;
- 日志不记录病历正文、完整 OCR、密码、Token;
- 无任何外部分析、广告、字体、CDN;AI 首版完全关闭(无模型、无向量库、无远程调用);
- 第三方组件及许可证见 `THIRD_PARTY.md` 与 `docs/license-review.md`。

## FHIR 映射边界

本地实体到 FHIR R4 的版本化映射(`r4-local-v1`)见 `docs/fhir-mapping.md`,
设置页可查看版本。**不等同于完整 FHIR 合规**;对接外部系统前须做字段语义验证。

## 归档后端替换

业务层只依赖 `DocumentArchiveAdapter`;当前唯一活动后端为 Paperless-ngx。
未来替换(如 Papra)须实现同一适配器并通过同一契约测试,采用显式
导出-迁移-校验-切换流程,禁止双库长期同步。见 `docs/adr/0001-archive-backend.md`。

## AI 接入(可选,默认关闭)

首版预留的 AI 接口已实装(ADR-0004):支持 **Kimi / OpenAI 及自定义
OpenAI 兼容端点**。启用方式(`.env`):

```dotenv
AI_ENABLED=true
AI_PROVIDER=kimi            # 或 openai / custom
AI_API_KEY=sk-...           # 只存后端,不进前端与日志
AI_MODEL=                   # 留空用预设默认模型
AI_ALLOW_REMOTE=true        # 远程必须显式授权(病历内容将离开本机)
```

- 能力:单据分类建议、就诊摘要草稿、待办候选(指标数值不交给 AI);
- 所有 AI 输出进入 `ai_proposals`,**人工确认后才写入正式记录**,
  记录提供方/模型/提示词版本/确认时间;驳回不留痕于正式数据;
- 未启用或 AI 服务故障时,全部核心功能不受影响;
- 未来接本地 Ollama:`AI_BASE_URL=http://localhost:11434/v1`,
  去掉 `AI_ALLOW_REMOTE` 即可,代码不变。

## 故障排查

| 现象 | 处理 |
| --- | --- |
| 上传提示"归档后端暂不可用" | `docker compose ps` 确认 paperless 健康;Token 失效时重跑 `setup_paperless_token.py` 后 `up -d assistant` |
| OCR 一直是 pending | 查看 `docker compose logs paperless`;chi_sim 大包首次 OCR 较慢 |
| 改了 .env 不生效 | `docker compose up -d`(restart 不重载环境变量) |
| 中文搜索不到 | 适配器已自动加 `*通配*`;OCR 误识字请换关键词或按单据类型筛选 |
| 预览失败 | 用下载回退;确认 Paperless 中对应文档存在 |

## 开发

见 `docs/` 与各 `scripts/verify_m*.py`。测试:

```bash
backend/.venv/bin/python -m pytest            # 单元 + 集成 + 契约(Fake)
backend/.venv/bin/python -m pytest -m medme   # MedMe 适配器回归
backend/.venv/bin/python -m pytest -m live    # Paperless 实机契约(需容器环境)
cd frontend && npm test && npm run build      # 组件测试(vitest + testing-library)

# 端到端(Playwright,跑在独立验证实例 8089,不触碰你的数据)
cd frontend && npm run test:e2e
# 首次需安装浏览器:PLAYWRIGHT_BROWSERS_PATH=../.tools/ms-playwright npx playwright install chromium
```

端到端验证使用独立 Compose 项目(端口 8089/8001,不污染你的数据),步骤见
`docs/m4/verification-report.md` 附录。
