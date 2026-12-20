# AGENTS.md

本仓库是个人与家庭医疗档案工具，包含 iOS 独立 App（SwiftUI + SwiftData + Share Extension）、Android App（Kotlin + Jetpack Compose）、FastAPI/SQLite 后端与 React/TypeScript Web 前端。核心定位：**病历资料默认只保存在本机，拍照/导入后先保住原件，OCR、核对与归档可稍后完成**。

## 不可破坏的红线

- **隐私与数据安全**：未经授权不得把病历原文、图片或指标发往外部 AI/网络服务；锁屏遮罩与通知正文不得泄露病历细节。删除单据默认保留原件并回待整理（或按界面明确提示执行），批量操作必须可预期、防误触。
- **SwiftData / `#Predicate`（iOS ≤ 26 崩溃红线）**：`#Predicate` 内禁止双跳可选链（如 `$0.encounter?.member?.id` 禁止，单跳 `$0.encounter?.id` 可以），右侧先绑本地常量。`ArchitectureBaselineTests` 会静态扫描。
- **持久化写入**：不要 `try? context.save()` 静默吞错；使用 `Persistence.update` / `Persistence.transaction` 并在失败时回滚、向用户展示错误。
- **底部自定义栏布局**：`RootTabView` 的底部栏与撤销横幅必须作为 `VStack` 末尾兄弟视图停靠（不重叠内容区），禁止改回挂在 `NavigationStack` 外层、跨栈叠加的 `.safeAreaInset(edge: .bottom)`——后者在真机上不会把底栏高度传给内层 `ScrollView`，会挡住最后一张卡片导致滑不上来。弹窗内自己的底部栏直接 `.safeAreaInset` 挂在该弹窗自身的 `Form`/`List` 上则可以。
- **用户录入/改写优先于 OCR 防噪与 AI 重读**：用户明确录入或修改的指标结果（`sourceType`/`provider` 属于 `manual`、`manual_add`、`user_picked`）代表用户意图，不得被 OCR 防噪音 `isPlausibleLabResult` 拦截确认或在指标列表隐藏（统一走 `ObservationValueParser.isUserAssertedProvider` / `isVisibleInIndicatorList`）；原始 OCR 未改动项仍保留防噪过滤。候选行字段被用户改动时必须把 `provider` 标为 `user_picked`（同时防程序化草稿回写误标），`AIService.mergeCandidates` 保护 `user_picked`/`manual_add` 日期、医院与已改多值项不被 AI 覆盖或重复并存。手动编辑已有指标记录后同步把 `sourceType` 标为 `user_picked`。
- **日期与未分类诚实显示**：报告/单据日期未知时不得默认显示或填入今天（用「已知日期」开关控制是否展示 `DatePicker`，与「已知就诊日期」模式一致）；未分类单据类型选择器显示「未分类」（含 `DocumentMetaEditSheet`），不得伪装成选中了「门诊病历」或「其他」。`updateDocumentMetadata` 在 `clearDate/clearHospital = false` 时对应 `nil` 参数视为「未改动该项」（主字段与候选都不动）；明确清空时传 `true`，候选转为 `provider = "user_cleared"` 隐藏标记并移入 `rejectedIndices`（核对页三个索引属性统一过滤该标记，`mergeCandidates` 保留标记防 AI 回填，用户经元数据表单重填值时恢复 `user_picked` 并移出 `rejectedIndices`；用户改走 `addCandidate` 手动补同 kind 项时原位替换该 `user_cleared` 槽位并移出 `rejectedIndices`，不追加第二条同 kind 候选；`mergeCandidates` 日期/医院优先级为 `locked ?? user_cleared ?? AI ?? rule`）。候选数组只原地改值或尾部追加缺失的类型候选（日期/医院候选不存在时不新增，只写主字段并原地更新已有候选，防止内联基础表单拨日期开关时 `visibleCandidateIndices` 突变跳成候选行列表），禁止头部 `insert` 而不重排 `confirmedIndices`/`rejectedIndices`。`DocumentMetaEditSheet` 初值须从主字段回退读取未拒绝候选并在用户真改时才传 clear。`saveDraftsOnDisappear` 仅在 `editingCandidateID != nil` 时回写，防内存旧草稿覆盖库内新快照。
- **成员切换器栈行为**：仅首页顶栏、「我的」根页、AI 批量整理页的全局/批次级 `MemberSwitcher` 传 `resetsNavigationStack: true`（走 `switchSelectedMember` 清 `recordsPath`/`morePath`）；「费用与报销」「疾病档案」等页内工具栏的就地成员筛选保持默认 `false`（只改 `selectedMemberID`、不清栈弹回根页）。`AIService.mergeCandidates` 费用不做全类别键抑制，被用户改掉的旧候选通过 `supersededFingerprints`（加载时按 UUID 记录的原始指纹）定向拦截，防误吞 AI 新补充项或漏防旧值复活。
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
- `List` / `Form` 行内的辅助小按钮必须显式写 `.buttonStyle(.plain)`（或 `.borderless`），且 `.padding` 放在 `Button` 的 `label` 闭包内部并配 `.contentShape(Rectangle())`；禁止把 `.padding` 写在 `Button` 外又不给按钮样式——iOS 26/27 的 `List` 会接管裸 `Button` 手势/命中区域，实测出现点「收起」却先触发同排另一个「忽略」按钮（一次触控两个动作 26ms 内连发）。
- 动态数组列表（如核对页候选 `vm.candidates`）禁止用数组下标 Int 作 `ForEach` id 或在闭包/Binding 中长期捕获下标：统一用候选稳定 UUID 作 id，回调与写入时按 UUID 实时解析当前下标（越界/已移除时安全跳过），防止异步刷新/合并/忽略后越界闪退或「点 A 行改 B 行」。
- 键盘上方工具栏统一用 `KeyboardBarToolbar.dismissItem()` 与 `KeyboardBarToolbar.suggestionItem(model:)`（均在 `SmartSuggestField.swift`），内部可点项用 `KeyboardBarTapItem`（普通 View + `onTapGesture` + `.isButton` trait + `accessibilityAction(.default)` + `accessibilityLabel/Identifier`，保留 `keyboard_dismiss_done` 与 `suggest_*` 标识，可点高度 ≥36pt）。「双层胶囊/灰条套胶囊」的根因是 iOS 26 `.keyboard` 工具栏里的原生 `Button` 被自动套内层玻璃胶囊，改用 `KeyboardBarTapItem` 即只剩单层玻璃。**`.toolbar` 必须挂在 `NavigationStack` 内部的具体 Form/ScrollView 上**（挂在 `NavigationStack` 外层会被丢弃，导致数字键盘无收起按钮）。**禁止再给 Form/List 外加 `KeyboardToolbarClearance` 之类固定底部 padding 收缩视口**：实测系统键盘避让已包含 `.keyboard` 工具栏高度，额外加 52pt padding 只会在工具栏上方制造 52pt 死白边并压缩编辑区（核对页键盘弹起时改为收起底部「保存到」与次要归档按钮来释放高度）。写键盘 UI 测试时不能只看 `app.keyboards.exists` 或 XCUITest 截图（模拟器键盘窗口可能不合成进截图、`app.keyboards` 偶发空壳），应断言 `keyboard_dismiss_done` 存在且点击后消失、输入框 `hasKeyboardFocus` 释放；核像素用 `xcrun simctl io screenshot`。**表单主「保存」按钮统一放导航栏 `.confirmationAction`**（如 `save_manual_observation`），不要只放在 Form 底部 Section 行里：键盘弹出时系统只避让到键盘窗口顶、悬浮的 `.keyboard` 玻璃胶囊会盖在底部行按钮上方，既挡住用户点击也会让 XCUITest 点在胶囊上（CI iOS 26.5 实证 `testIndicatorDeepLink...` 点保存无效）；点导航栏背景不能收起键盘，测试里收键盘必须点 `keyboard_dismiss_done` 或 `.scrollDismissesKeyboard`。
- 系统级选择器（如 `.fileImporter` 拉起的文件选择器）文案跟随**模拟器系统语言**而非 App 语言（英文系统标签为 `Browse`/`Recents`，但取消按钮可能是 `取消`），禁止只硬编码中文 `浏览`；出现/消失判定优先用稳定标识 `DOC.browsingModeTabBar`（或 `label IN {'浏览', 'Browse'}` 兜底）。提交前注意检查本地未提交测试改动是否夹带语言/环境假设。
- Release 发布前检查：`xcodebuild build -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO SWIFT_TREAT_WARNINGS_AS_ERRORS=YES` 必须零 Swift 警告。

## 多会话并行与工具纪律

- 工作区常有并行会话（如 Android 线）未提交改动：提交前先 `git status --short`，**只精确 `git add` 本轮自己改过的文件**，严禁 `git add -A` / `git add .`，绝不 stash 或强 rebase 他人文件；若远端已前进且本地工作区脏，用 `/tmp` 下的临时 `git worktree` 基于 `origin/main` cherry-pick 后推送。
- 代码编辑与依赖它的 `xcodebuild` 必须串行；同一文件的多次 `Edit` 不要并行。改完 `AGENTS.md` 已记录的行为时同步更新本文件。
- 同一台模拟器同一时间只跑一套 UI/单测进程；`test-without-building` 运行期间改源码不影响其已安装二进制，但验证最终交付前必须在最终源码上重新编译并跑绿。
