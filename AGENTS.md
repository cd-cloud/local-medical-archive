# AGENTS.md

本仓库是个人与家庭医疗档案工具，包含 iOS 独立 App（SwiftUI + SwiftData + Share Extension）、Android App（Kotlin + Jetpack Compose）、FastAPI/SQLite 后端与 React/TypeScript Web 前端。核心定位：**病历资料默认只保存在本机，拍照/导入后先保住原件，OCR、核对与归档可稍后完成**。

## 不可破坏的红线

- **隐私与数据安全**：未经授权不得把病历原文、图片或指标发往外部 AI/网络服务；锁屏遮罩与通知正文不得泄露病历细节。删除单据默认保留原件并回待整理（或按界面明确提示执行），批量操作必须可预期、防误触。
- **SwiftData / `#Predicate`（iOS ≤ 26 崩溃红线）**：`#Predicate` 内禁止双跳可选链（如 `$0.encounter?.member?.id` 禁止，单跳 `$0.encounter?.id` 可以），右侧先绑本地常量。`ArchitectureBaselineTests` 会静态扫描。
- **持久化写入**：不要 `try? context.save()` 静默吞错；使用 `Persistence.update` / `Persistence.transaction` 并在失败时回滚、向用户展示错误。
- **共享资源单一事实源**：OCR 规则、指标目录等跨端共享文件只改仓库 `shared/` 下的源文件，再运行同步脚本；不要直接手改生成到各端的副本。
- **单据命名与类型**：`renameDocument` 只改显示/搜索用 `title`，不改 `originalFileName` / `storedFileName` 与物理原件；自动刷新标题只认「ISO 日期 ·」或「类型名 ·」前缀。未分类单据（`kindRaw == nil`）仅改名称/日期保存时不得被静默写成 `.other`。
- **就诊类型跨端契约**：`outpatient` / `emergency` / `inpatient` / `exam`（检查检验）/ `checkup`（体检）/ `other` 六类必须与后端 `ENCOUNTER_TYPES`、便携备份恢复及 Web 标签/下拉保持一致；未知未来类型恢复时回退 `other` 而非制造不可编辑脏值。

## 版本号同步

每次推送递增版本时同步修改：

- `ios/MedArchive.xcodeproj/project.pbxproj`：`com.cdcloud.localmedicalarchive`（主 App）与 `com.cdcloud.localmedicalarchive.share`（Share Extension）的 `MARKETING_VERSION` 与 `CURRENT_PROJECT_VERSION` 四处保持一致；测试 target（`.tests` / `.uitests`）保持 `1.0 (1)`，体检脚本对 `CURRENT_PROJECT_VERSION = 1` 的提示属正常误报。
- `backend/app/__init__.py` 的 `APP_VERSION` 与 `MARKETING_VERSION` 同步。

## 常用验证命令（提交前按需执行）

```bash
# 核心解析/备份规则（macOS 直接编译运行，不占模拟器，含共享资源一致性检查）
bash scripts/verify_ios_core.sh
bash scripts/sync_shared_resources.sh --check
bash scripts/sync_android_resources.sh --check

# 后端（在仓库根目录或 backend 下，使用 backend/.venv）
backend/.venv/bin/ruff check backend/app backend/tests --select E9,F63,F7,F82
backend/.venv/bin/python -m pytest backend/tests

# 前端（在 frontend/ 下）
npm run test -- --run   # 或 node node_modules/vitest/vitest.mjs run
npm run build           # tsc -b && vite build

# iOS 测试：先 build-for-testing，再 test-without-building
xcodebuild build-for-testing -project ios/MedArchive.xcodeproj -scheme MedArchive \
  -destination 'platform=iOS Simulator,id=<SIM_UDID>' -derivedDataPath /tmp/lma-dd
# 过滤方法必须带 () 且整体加引号，否则匹配 0 个测试也会退出码 0
xcodebuild test-without-building -project ios/MedArchive.xcodeproj -scheme MedArchive \
  -destination 'platform=iOS Simulator,id=<SIM_UDID>' -derivedDataPath /tmp/lma-dd \
  "-only-testing:MedArchiveTests/SomeSuite/someTest()" -resultBundlePath /tmp/result.xcresult
# 每次过滤跑完必须确认真实执行数 > 0
python3 scripts/assert_xcode_tests_executed.py /tmp/result.xcresult --min 1
```

- iOS UI 测试启动参数统一带 `-InMemoryStore -DisableAppLock -DisableCoachMark -UITestDisableAnimations`；全量 UI 前卸载模拟器上的 App 与 `*.xctrunner`。
- iOS 26/27 的 SwiftUI `Menu` 项自动化类型可能是 `Button` 或 `PopUpButton`/`MenuButton`（automationType 14），`app.buttons[...]` 会报 `Automation type mismatch`；保留菜单处（如单据类型徽标、查看器菜单）测试用 `ios/MedArchiveUITests/MedArchiveUITests.swift` 末尾的 `popoverItem`。就诊详情常用操作已按产品要求改为摘要卡片内直出按钮（不做弹出菜单），测试直接按 `encounter_*_button` 标识断言与点击。
- 系统级选择器（如 `.fileImporter` 拉起的文件选择器）文案跟随**模拟器系统语言**而非 App 语言（英文系统标签为 `Browse`/`Recents`，但取消按钮可能是 `取消`），禁止只硬编码中文 `浏览`；出现/消失判定优先用稳定标识 `DOC.browsingModeTabBar`（或 `label IN {'浏览', 'Browse'}` 兜底）。提交前注意检查本地未提交测试改动是否夹带语言/环境假设。
- Release 发布前检查：`xcodebuild build -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO SWIFT_TREAT_WARNINGS_AS_ERRORS=YES` 必须零 Swift 警告。

## 多会话并行与工具纪律

- 工作区常有并行会话（如 Android 线）未提交改动：提交前先 `git status --short`，**只精确 `git add` 本轮自己改过的文件**，严禁 `git add -A` / `git add .`，绝不 stash 或强 rebase 他人文件；若远端已前进且本地工作区脏，用 `/tmp` 下的临时 `git worktree` 基于 `origin/main` cherry-pick 后推送。
- 代码编辑与依赖它的 `xcodebuild` 必须串行；同一文件的多次 `Edit` 不要并行。改完 `AGENTS.md` 已记录的行为时同步更新本文件。
- 同一台模拟器同一时间只跑一套 UI/单测进程；`test-without-building` 运行期间改源码不影响其已安装二进制，但验证最终交付前必须在最终源码上重新编译并跑绿。
