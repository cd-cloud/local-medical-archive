# 本地就诊档案(Local Medical Archive)

部署在个人电脑/家庭服务器上的本地就诊资料管理系统:以可替换归档后端保存唯一原件,
本地就诊助手管理医疗视图,支持就诊归档、疾病与指标筛选、长期趋势、用药记录、后续待办、
费用报销和统一检索。

> **本系统只做个人医疗资料整理、检索与展示,不提供诊断、治疗或用药建议。**
> 仓库内所有演示数据均为虚构并明确标注。

## 多端形态

- **桌面/家庭服务器版(本仓库根目录)**:Docker 一键部署,Paperless 原件库 + MedMe/规则解析;
- **iOS 独立版(`ios/`)**:原生 SwiftUI + SwiftData,**完全离线、无需电脑**,
  Apple Vision 去倾斜表格 OCR + 自研解析器、Face ID 锁、微信/相册分享扩展、本地复诊通知;
- **手机 ↔ 电脑互传**:通过统一的 `.lma-backup`(AES-256-GCM 可选加密,`docs/portable-backup-format.md`)
  双向导入导出(设置页 → 备份与互传)。

## 架构

```text
浏览器(桌面/手机)
   │
   ▼
就诊助手(React + FastAPI + SQLite)        ← 唯一入口,默认 127.0.0.1:8088
   ├─ DocumentArchiveAdapter → Paperless-ngx(唯一原件库:原件、OCR、全文索引)
   ├─ MedicalAnalysisAdapter → MedMe parser(容器内置,默认)/ 规则兜底(自动降级)
   └─ AIProvider → 默认关闭;支持界面在线配置 Kimi / DeepSeek / OpenAI / 本地 Ollama
   │
   ▼
Paperless-ngx + PostgreSQL + Redis(容器)
```

核心约束:**原件只有一份;结构化数据可追溯到原件;AI 默认关闭;AI/规则/ MedMe
结果必须人工确认。** 架构决策见 `docs/adr/`,M0 验证见 `docs/m0-validation-report.md`。

## 安装与启动

### 1. macOS 双击启动(适合不熟悉命令行的用户)

在项目文件夹中直接双击 **`启动就诊档案.command`**:
- 首次运行会自动在项目内准备容器环境(免 Docker Desktop、免 sudo,支持 Apple Silicon 与 Intel Mac),
  完成构建与密钥引导后**自动在浏览器打开** `http://localhost:8088`;
- **日常双击**直接唤醒已有容器,不重复构建镜像,几秒内打开;
- 需要暂停时双击 **`停止就诊档案.command`**(同时关闭项目内后台虚拟机、释放内存与 CPU;数据完整保留,下次双击启动即可继续)。

> **首次双击被 macOS 拦截时**:如果是从 GitHub 下载 ZIP 解压得到项目,macOS 首次可能提示
> "无法验证开发者"。请在 `启动就诊档案.command` 上**右键 → 打开 → 打开**(仅需操作一次),
> 或在项目目录执行一次 `xattr -dr com.apple.quarantine .`。

### 2. 命令行一键启动(macOS / Linux / NAS)

- **容器环境**:安装 Docker Desktop / OrbStack / Docker Engine + Compose 插件;
  macOS 也可运行 `scripts/setup_docker_env.sh && source scripts/env.sh` 使用项目内置环境;
- **一键启动(本地构建)**:

```bash
scripts/quickstart.sh
```

- **免编译启动(拉取 GHCR 预构建多架构镜像,无需 Rust/Node 构建)**:

```bash
PREBUILT=1 scripts/quickstart.sh
# 如需锁定指定版本而非 latest,可执行: PREBUILT=1 IMAGE_TAG=v0.2.9 scripts/quickstart.sh
# 如 8088 端口被占用,可执行: APP_PORT=9090 PAPERLESS_HOST_PORT=9000 scripts/quickstart.sh
```

脚本自动完成:创建 `.env` 并生成随机密钥 → 构建/拉取并启动全栈 → 等待 Paperless 就绪 →
自动换取 API Token → 重载助手,并**同时验证助手与原件库带 Token 连通**后才宣告完成。
可重复执行,不会覆盖已有有效密钥;首次传入的 `APP_PORT` / `PAPERLESS_HOST_PORT` / `IMAGE_TAG` / `DEPLOY_MODE`
会自动写入 `.env`,后续双击启动器或重跑脚本无需重复指定。启动后按终端提示的地址(默认 `http://localhost:8088`)访问,
按引导创建密码与第一位家庭成员。

### 3. 手动分步启动(可选)

```bash
cp .env.example .env          # 替换所有 change-me(可用 openssl rand -hex 24 生成)
docker compose up -d
# 使用宿主机 Python(需 httpx)或直接容器内引导:
docker compose exec assistant python -c "import httpx,os; print(httpx.post('http://paperless:8000/api/token/', json={'username':os.environ['PAPERLESS_ADMIN_USER'],'password':os.environ['PAPERLESS_ADMIN_PASSWORD']}).json()['token'])"
# 将输出的 token 填入 .env 的 PAPERLESS_API_TOKEN,然后:
docker compose up -d assistant   # 重建助手使 Token 生效(注意:restart 不重载 .env)
```

### 4. 停止 / 升级 / 密码重置

```bash
docker compose stop                # 停止(数据保留在命名卷)
scripts/quickstart.sh              # 升级代码后重新构建并启动(自动保留数据与配置)
scripts/reset_password.sh          # 忘记管理员密码时在本机重置(同时注销旧会话)
scripts/unlock_login.sh            # 登录失败 5 次锁定 10 分钟后在本机立即解锁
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

- **界面一键导出(日常推荐)**:登录后进入「设置 → 备份、手机互传与安全 → 下载整机备份 (.zip)」,
  直接下载包含 SQLite 在线一致性快照、全部原始单据、manifest 与 SHA-256 校验和的 ZIP 包;
- **服务器/定时备份与整机恢复(命令行)**:

```bash
scripts/backup.sh                    # 生成 backups/<时间戳>/:Paperless 导出 +
                                     # PG 一致性备份 + SQLite 在线快照 + 清单 + 校验和
scripts/restore.sh backups/<时间戳>   # 校验完整性后恢复(已有数据时需显式 --wipe)
```

- SQLite 使用在线备份 API,不在写入时直接复制文件;
- 命令行备份不含 `.env` 与密钥,密钥请用密码管理器另行保管;界面导出的整机 ZIP 会在快照中
  **自动剔除已保存的 AI API Key** 后再打包,仍请妥善保管备份文件;
- **本地保存 ≠ 自动加密**:建议启用 FileVault/BitLocker,并把备份复制到加密离线介质;
- 恢复流程已在干净环境实测(`docs/m4/verification-report.md`)。

## 中文 OCR 与医疗分析

- OCR:Paperless + Tesseract `chi_sim+eng`。默认 `PAPERLESS_OCR_MODE=skip_noarchive`:
  电子 PDF 直接读取原生文字层(保留表格行与药名,不经 Ghostscript 重编码);
  手机照片/扫描件走 Tesseract `--psm 6` 逐行识别(避免多列表格按列拆散),
  详见 `docs/adr/0003-ocr-path.md`;
- 已知限制:tesseract 对罕用字可能误识,扫描件清晰度直接影响识别率;
  **OCR 文本用于检索与候选提取,字段级医疗信息必须人工确认**;
- 医疗分析:镜像内置 `medme-parse-bridge`,默认启用 **MedMe + 规则组合解析**
  (MedMe 负责指标标准名/LOINC,规则补全医院、发票总费用/自付/医保金额与漏提指标);
  桥接不可用时自动回退纯规则解析。配置键为 `MEDME_BRIDGE_PATH`(兼容 `MEDME_ANALYSIS_URL`);
- 单据分析面板支持**左侧原件预览 / OCR 全文与右侧候选并排对照**,可修正指标名、数值、
  单位、参考区间后再确认;重新分析不会覆盖已确认数据。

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
- 无任何外部分析、广告、字体、CDN;AI 默认关闭(无模型、无向量库、无远程调用),
  启用远程 AI 必须在设置页显式勾选授权;
- 第三方组件及许可证见 `THIRD_PARTY.md` 与 `docs/license-review.md`。

## FHIR 映射边界

本地实体到 FHIR R4 的版本化映射(`r4-local-v1`)见 `docs/fhir-mapping.md`,
设置页可查看版本。**不等同于完整 FHIR 合规**;对接外部系统前须做字段语义验证。

## 归档后端替换

业务层只依赖 `DocumentArchiveAdapter`;当前唯一活动后端为 Paperless-ngx。
未来替换(如 Papra)须实现同一适配器并通过同一契约测试,采用显式
导出-迁移-校验-切换流程,禁止双库长期同步。见 `docs/adr/0001-archive-backend.md`。

## AI 接入(可选,默认关闭)

支持 **Kimi / DeepSeek / OpenAI 及自定义 OpenAI 兼容端点(含本地 Ollama)**(ADR-0004)。

- **DeepSeek 接入**:提供方选择 `DeepSeek`,自动填入官方地址 `https://api.deepseek.com` 与模型
  `deepseek-flash`(也可改为 `deepseek-v4-pro`);旧模型 `deepseek-chat` / `deepseek-reasoner`
  已被官方下线,请勿沿用。结构化提取默认对 DeepSeek 官方端点关闭思考模式以降低延迟与费用;
  账户需有余额(`HTTP 402` 表示余额不足,`429` 表示触发限流);
- **界面配置(推荐,免重启)**:登录后进入「设置 → AI 接入」,选择提供方、填写模型与
  API Key,点击「测试连接」确认可用后保存即可,**无需修改 `.env` 或重建容器**。
  配置保存在后端本地 SQLite,API Key 仅以脱敏形式回显,不进入前端状态或日志;
  界面修改优先于 `.env` 中的同名变量;
- **环境变量配置(初始默认)**:仍可在 `.env` 中设置 `AI_ENABLED` / `AI_PROVIDER` /
  `AI_BASE_URL` / `AI_API_KEY` / `AI_MODEL` / `AI_ALLOW_REMOTE`;
- **本地 Ollama**:选择「本地 Ollama / 自定义」,容器内访问宿主机可填
  `http://host.docker.internal:11434/v1`(Mac/Windows)或宿主机局域网 IP(Linux),
  本机/内网端点无需勾选远程授权;
- **安全护栏**:支持单据类型/日期/医院/指标/用药/费用/待办结构化提取、就诊摘要草稿、待办候选与已归档就诊批量整理;
  所有 AI 输出进入 `ai_proposals` 或 `analysis_runs` 候选区,**人工确认后才写入正式记录**并记录提供方/模型/确认时间;
  未启用或 AI 服务故障时,全部核心功能不受影响。

## 故障排查

| 现象 | 处理 |
| --- | --- |
| 上传提示"归档后端暂不可用" | 查看「设置 → 运行状态」中的归档后端健康度;或重跑 `scripts/quickstart.sh` 自动修复 Token |
| 忘记管理员密码 / 登录被锁定 | 本机执行 `scripts/reset_password.sh` / `scripts/unlock_login.sh` |
| OCR 一直是 pending | 查看 `docker compose logs paperless`;chi_sim 大包首次 OCR 较慢 |
| 改了 .env 不生效 | `docker compose up -d`(restart 不重载环境变量;AI 设置直接在网页保存即可) |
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
