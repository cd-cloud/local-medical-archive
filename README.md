# 就诊档案（Local Medical Archive）

把化验单、门诊病历、处方和缴费票据，整理成**只存在你自己设备上**的家庭健康时间线。

> **本系统只做个人医疗资料整理、检索与展示，不提供诊断、治疗或用药建议。**
> 仓库内所有演示数据均为虚构并明确标注。

## 产品形态

| 形态 | 定位 | 说明 |
| --- | --- | --- |
| **iOS 独立版（主线，`ios/`）** | iPhone 纯手机离线使用，无需电脑 | SwiftUI + SwiftData，拍照/连拍扫描、微信/相册一键分享导入、连续截图自动拼接、本机 OCR、核对归档、指标趋势、体检对比、Face ID 锁、纯本地加密备份 |
| **Android 独立版（`android/`）** | 安卓手机纯手机离线使用，无需谷歌服务 | Kotlin + Jetpack Compose + Room，内置离线中文 OCR、微信/小程序一键分享导入、连续截图自动拼接、指纹/密码锁与防截屏，与 iOS 共用解析契约及 `.lma-backup` 加密备份格式 |
| **桌面 / 家庭服务器版（可选附加端）** | 电脑或 NAS 集中管理 | React + FastAPI + SQLite + Paperless-ngx（Docker 一键部署），通过 `.lma-backup` 与手机互传 |

核心原则：**原件唯一可追溯；默认完全离线、AI 默认关闭；OCR / AI 提取结果必须经人工核对确认后才入库。**

---

## 一、iOS 独立版（主线）

源码与详细说明见 [`ios/`](ios/) 与 [`ios/README.md`](ios/README.md)。

### 核心能力

- **顺畅收集纸质与电子单据**：
  - 手机连拍扫描、相册选图、文件导入（图片 / PDF），连拍默认逐张独立成单、整批一次归档，同一份多页报告可一键「与上一张合并」；
  - **微信 / 医院小程序一键导入**：在微信里点「分享 → 就诊档案」或「用其他应用打开」，回到 App 自动按顺序入库识别；
  - 加密 PDF 支持输入密码本机解锁，完整保留原生文字层、页面尺寸与旋转方向。
- **本机 OCR 与医疗结构化提取**：
  - Apple Vision 坐标重建表格行列 + 自研中文医疗解析器（检验数值、不等号、定性 `++/阳性/检出`、参考区间、费用、用药、日期、医院、单据类型）；
  - 电子 PDF 优先读取原生文字层，表格错位时自动回退 Vision 坐标识别并按指标提取量择优。
- **清晰的核对与归档流程**：
  - 异常项置顶、正常项折叠，支持原图对照、手动补录、单张修改日期/医院/归属成员；
  - 核对完成一步「新建看病」或「并入已有看病」，也可先放回收件箱稍后整理。
- **家庭健康时间线与趋势**：
  - 支持多位家庭成员切换隔离；按看病时间线查看附件分类汇总、指标、费用与诊断；
  - 指标趋势图（含双侧/单侧参考界限）、跨医院别名合并、两次体检/检查前后对比、全局统一搜索。
- **隐私与安全**：
  - 原件与数据库启用 iOS 完整数据保护（锁屏即加密）；离开前台自动盖防偷窥遮罩，支持 Face ID / 密码应用锁；
  - **纯手机本地加密备份与换机恢复**（AES-256-GCM，格式见 [`docs/portable-backup-format.md`](docs/portable-backup-format.md)）；
  - 可选接入 Kimi / DeepSeek / OpenAI / 本地 Ollama：API Key 仅存本机钥匙串，远程发送前自动脱敏姓名、证件号、电话与编号。

### 编译与安装到 iPhone

1. 使用 macOS + Xcode 打开 `ios/MedArchive.xcodeproj`，选择 `MedArchive` Scheme；
2. 在 Signing & Capabilities 中选择你的 Apple ID 开发团队（免费开发者账号即可安装到自己的 iPhone，7 天有效）；
3. 连接 iPhone 点击 Run 即可。真机测试方案与版本记录见 [`ios/README.md`](ios/README.md)。

---

### Android 独立版（`android/`）

源码、构建与 APK 安装说明见 [`android/README.md`](android/README.md)。Android 端采用 `Kotlin + Jetpack Compose + Room`，内置离线中文 OCR（无 Google Play 服务的国产手机同样可用），解析器通过全部 `shared/parser_cases.json` 跨端契约测试，加密备份包与 iPhone / 电脑版双向互通。

---

## 二、共享规则与多端互传

- **单一数据源 [`shared/`](shared/)**：`rules.json`、`indicators.json`、`ai_extraction_prompt.json` 为跨端共享定义；
  - 修改 `shared/` 后运行 `bash scripts/sync_shared_resources.sh` 同步至 `ios/MedArchive/Resources/` 并重新生成同源 Swift 兜底词典；
  - CI 与 `scripts/verify_ios_core.sh` 会执行 `--check`，不一致直接失败，杜绝手工复制漂移。
- **互传格式 [`.lma-backup`](docs/portable-backup-format.md)**：外层清单 + 校验和，设置密码时整包 AES-256-GCM 加密，支持双向去重恢复。

---

## 三、桌面 / 家庭服务器版（可选附加端）

适合希望在电脑浏览器或家庭 NAS 上集中管理的用户。业务层为 `React + FastAPI + SQLite`，原件库默认使用容器内的 `Paperless-ngx + PostgreSQL + Redis`，医疗解析默认启用容器内置 `MedMe + 规则组合解析`（不可用时自动回退纯规则）。

### 1. macOS 双击启动（适合不熟悉命令行的用户）

在项目文件夹中双击 **`启动就诊档案.command`**：
- 首次运行自动准备容器环境（免 Docker Desktop、免 sudo，支持 Apple Silicon 与 Intel Mac），构建完成后自动打开 `http://localhost:8088`；
- 日常双击几秒内唤醒已有容器；双击 **`停止就诊档案.command`** 停止后台容器并释放资源（数据完整保留）。
- 若从 ZIP 解压首次被 Gatekeeper 拦截，右键 `启动就诊档案.command` →「打开」即可。

### 2. 命令行一键启动（macOS / Linux / NAS）

```bash
# 本地构建启动（需 Docker / OrbStack / Docker Engine + Compose）
scripts/quickstart.sh

# 拉取 GHCR 预构建多架构镜像（免 Rust/Node 编译）
PREBUILT=1 scripts/quickstart.sh
# 自定义端口或版本：APP_PORT=9090 IMAGE_TAG=v0.2.9 PREBUILT=1 scripts/quickstart.sh
```

脚本自动创建 `.env` 随机密钥、启动全栈、换取 Paperless Token 并验证连通性。启动后按提示访问 `http://localhost:8088` 创建密码与家庭成员。

### 3. 常用运维命令

```bash
docker compose stop                    # 停止（数据保留在命名卷）
scripts/quickstart.sh                  # 升级代码后重新构建并启动
scripts/backup.sh                      # 命令行一致性备份到 backups/<时间戳>/
scripts/restore.sh backups/<时间戳>     # 校验后恢复（已有数据需 --wipe）
scripts/reset_password.sh              # 重置管理员密码
scripts/unlock_login.sh                # 解除登录失败锁定
```

网页端也支持「设置 → 备份」一键导出 / 导入整机备份 ZIP（自动剔除已保存的 AI API Key）。

### 4. 局域网与安全边界

- 默认仅监听 `127.0.0.1:8088`。确需家庭局域网访问时在 `.env` 设置 `ALLOW_LAN=true`、`BIND_ADDR=0.0.0.0`（请勿映射到公网）；
- 密码 Argon2 哈希、HttpOnly + SameSite=Strict Cookie、写操作 CSRF 校验，日志不记录病历正文与密钥；
- 桌面端 OCR 与架构决策详见 [`docs/adr/`](docs/adr/)。

---

## 四、开发与验证

```bash
# 共享资源一致性 + iOS 核心逻辑校验（无需模拟器）
bash scripts/verify_ios_core.sh

# iOS 原生单元测试与 UI 走查（Xcode，Scheme: MedArchive）
cd ios && xcodebuild test -project MedArchive.xcodeproj -scheme MedArchive \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO

# 桌面端后端与前端测试
backend/.venv/bin/python -m pytest
cd frontend && npm test && npm run build
```

第三方组件及许可证见 [`THIRD_PARTY.md`](THIRD_PARTY.md) 与 [`docs/license-review.md`](docs/license-review.md)。
