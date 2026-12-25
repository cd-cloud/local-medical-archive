# Android 端 Tower 多角色 UX 校验与可视化验收报告

- 验收日期：2026-12-25
- 验收环境：macOS 主机 + Android Emulator（`lma_api34`，API 34，1080×2400，density 3.0），真实 Room 数据库、真实本机 OCR 与文件/PDF 读写链路
- 代码范围：严格限定 Android（`android/`）与本报告。`ios/`、`shared/`、`AGENTS.md` 全程未改动（`git diff` 为空，共享资源同步 `--check` 全部通过）。
- 版本控制状态：所有代码改动均保留在工作区，**未执行 `git commit`、未执行 `git push`**（当前 `HEAD = 32b0010`）。`android/` 下共有 22 个已跟踪修改文件、11 个新增源码/测试文件。

---

## 一、方法与轮次

本次按 Tower 模式分两层推进：角色审计与 Fresh-eyes 复核由多个并行只读代理独立完成；代码修改、Gradle 构建、模拟器安装与逐场景真实交互/截屏/数据库核对由主线程统一执行。

1. **Tower 第 1 轮（5 个并行只读角色）**：分别代入首次上手的中老年家属、多成员照护者（同时管理父母配偶）、时间紧的复诊用户、深色/大字/横屏可用性审查、隐私与安全边界用户，产出交互阻力与断点清单。主线程逐条对照源码核实后完成首轮修订，并在模拟器完成可视化矩阵 **Pass 1–Pass 8**。
2. **Tower 第 2 轮（3 个并行只读 Fresh-eyes 代理）**：在首轮修订后的代码上重新审视数据安全与并发、跨家人归属与搜索跳转、键盘/弹窗/权限/恢复流程，发现一批隐藏极深的 P0 数据安全与状态污染问题。主线程逐条核实修复后，进行端到端可视化回归 **Pass 9（Part 1/2/3）** 与 **Pass 10 最终视觉抽查**。
3. **最终收口自查（主线程替代另起大批代理）**：对最终 diff 做只读自查，并对模拟器截屏逐张肉眼审阅。过程中继续抓出并修掉了「尿常规无空格定性结果漏提」「手录数值搜索不到」「只有基础信息却显示确认指标/指标已核对」「被忽略项露出英文枚举名」「日期框只读输入框弹软键盘」「键盘态弹窗挤压腰斩日期框」「空成员无手录指标入口」「一句话记录标签折行孤字」等真实问题，改完后全部重跑构建、单测与模拟器实测。

AGENTS.md 核心红线已保持：核对指标与文件归档解耦（确认指标不改单据归属）、用户手改/手录优先于 OCR 防噪与重读覆盖、删除原件事务提交后再清理物理文件、未分类不伪装类型、日期未知不默认填今天。

---

## 二、已修复的高价值 P0 问题（数据安全 / 防串档）

### 1. 跨家人转移单据会误清空全库疾病-就诊关联
- 原实现：`reassignDocumentMember` 里遍历当前成员全部疾病并删去与目标成员就诊的交集，导致把 1 张单据转到另一位家人名下时，其他疾病标签的就诊关联也被清空。
- 修复：`ArchiveRepository.kt` 移除该全表交集清理逻辑，只迁移单据本身及单据派生记录。
- 回归锁定：`ArchiveRepositorySafetyFixesTest.reassignDocumentMemberDoesNotWipeOtherMembersConditionLinks`。

### 2. `confirmAll` 部分写入被提交 + 确认/忽略下标错位
- 原实现一：事务内遇到非法项使用 `return@withTransaction "err"`，Room `withTransaction` 正常返回字符串不会回滚，前面已写的项被提交（半确认状态）。
  - 修复：先对事务内待确认集合做全量校验，失败抛 `ConfirmAbortException` 触发整笔回滚（`ArchiveRepository.kt:461` 起）。
- 原实现二：只写 `confirmedIndices` 不写 `rejectedIndices`，当候选列表重排、部分项被忽略或传入部分合成列表时，旧 `rejectedIndices` 下标指向错误候选。
  - 修复：在事务内按候选稳定 `id` 映射库内已确认/已忽略身份到传入列表位置，并通过新增 DAO `updateConfirmFullState`（`Daos.kt:114`）原子写回确认与忽略状态；保留既有单测传入部分列表的契约。
- 原实现三：UI 忽略单项与草稿保存并发时互相覆盖。
  - 修复：候选写操作统一走 `candidateWriteMutex`（`ArchiveRepository.kt:360`）；UI 忽略走 `setCandidateIgnoredById` 只改 `rejectedIndices`（`Daos.kt:102` `updateRejectedOnly`）；`saveDrafts`（`ArchiveRepository.kt:420`）在同锁事务内只合并未确认项，且候选 id 序列不一致时直接丢弃过期草稿，晚到的 OCR/草稿不能覆盖已确认值或新结构。
- 回归锁定：`confirmAllNeverPartiallyCommitsAndMapsRejectedByIdentityOnReorder`、`saveDraftsCannotOverwriteConfirmedValuesOrMisalignedList` 等 Robolectric 测试全部通过。

### 3. 退出演示静默删掉用户手录就诊/指标
- 原实现：演示模式下用户在演示档案里手录了真实就诊/指标或导入了真实单据，点「退出演示」后手录数据被一并清除。
- 修复：`clearDemoAndCreateOwn`（`ArchiveRepository.kt:180`）改为单事务原子迁移：仅识别 `虚构市协和第一医院` / `虚构市美年健康体检中心` 等虚构种子数据删除；用户真实导入单据、手录就诊、手录指标与费用全部迁入新建的正式成员档案；无论是否已有导入单据，退出演示前都先弹说明框讲清什么保留、什么不带入。
- 模拟器实测（Pass 9 Part 1）：演示里手录医院「真实仁和测试医院」+ 医嘱「两周后复诊手录备注」，退出演示建「我本人」后，手录就诊与医嘱完整在「我本人」名下（`isDemo=0`），5 条虚构种子就诊全部清除。

### 4. 核对/搜索/跨成员查看偷改全局家人或把指标记错人
- 修复点：
  - 核对队列 `enqueueReview` 不再调用全局 `selectMember`；核对页底部固定显示 `档案：<单据所属家人>`，删除与分享外发均按单据自身 `memberId` 归属。
  - 搜索页「正在查」只改搜索范围，切成员清空失效类型筛选；从首页进入搜索时彻底重置上次关键词/筛选/滚动位置，避免用户误以为搜不到文件。
  - 搜索结果中无单据的手录指标跳转编码携带 `indicatorId|memberId`，`IndicatorTrendScreen` 按目标成员显示标题、`所属档案：XX` 与记录，编辑弹窗显示 `属于：XX 的指标记录` 与 `XX · 指标名`；「+ 手动记一项」/「记指标」弹窗按目标就诊所属成员解析归属并显示「保存到：XX 的档案」。
  - 跨家人单据手动「转到其他家人…」保留二次确认；微信/外部分享多成员批次先弹「保存给哪位家人？」选人，不随当前浏览成员串档。
- 模拟器实测（Pass 9 Part 2）：分别给「爸爸」和「我本人」录空腹血糖 `6.6` 和 `5.5`；在搜索页切「正在查」到「爸爸」搜 `6.6`，打开趋势页显示 `所属档案：爸爸`（只有 `6.6`，无 `5.5`），编辑弹窗显示 `属于：爸爸 的指标记录`；返回首页后全局家人仍为 `我本人`；核对 `我本人` 待整理单据全程全局家人也保持 `我本人`。

---

## 三、可视化走查中新发现并修复的体验/功能问题

以下问题均是主线程在模拟器真实运行、看图和查库过程中新发现的：

1. **新家人没有「手动记指标」入口（UX 断点）**
   - 现象：新增家人默认 0 就诊 0 单据，首页隐藏 `按次就诊 | 指标趋势` 分段栏，只显示「拍下第一张化验单」卡片，不先造假单据就永远无法手录血压/血糖。
   - 修复：分段栏对空成员常驻显示（`HomeScreens.kt:278-289`）；空成员切到「指标趋势」即可点「+ 手动记一项」，空态提示文案与按钮名对齐。
   - 实测：新成员首页直接显示分段栏并可一键手录成功（截图 `final03_empty_member_home_with_segmented.png`）。

2. **搜数值永远搜不到数值型指标（功能缺陷）**
   - 现象：手录指标 `6.6` 在库中 `valueNumeric=6.6` 而 `valueText=NULL`；`SearchContextRules.observationMatches` 只匹配 `valueText.contains(...)`，导致搜 `6.6` 返回空。
   - 修复：`DocumentUxRules.kt:125` 增加 `valueNumeric` 精确数值匹配（支持 `6.60` 命中 `6.6`，且 `6` 不会误命中 `6.6`），`SearchScreen.kt` 传入 `o.valueNumeric`；单测新增 `observationSearchMatchesValueNumericWhenValueTextIsNull`。
   - 顺修体验：手录指标输入完整指标名（如 `空腹血糖`）且单位为空时自动补常见单位（`EncounterScreens.kt`），实测自动带出 `mmol/L`。

3. **尿常规 OCR 文本清晰却漏提全部明细（解析规则缺陷）**
   - 现象：OCR 正确识别出 `尿蛋白阴性`、`尿糖阴性`、`酸碱度6.0`，但 `candidatesJson` 里只有类型/日期/医院，0 条检验指标。
   - 原因与修复（`MedicalTextParser.kt`）：
     - 定性正则要求值前必须有空白，OCR 吞掉空格后的「尿蛋白阴性」被跳过 → 新增 `gluedQualLineRegex`（`:90`、`:908`），限定「共享指标目录中的定性指标」才识别，普通句子不误提取；`阴性` 判正常、`阳性` 判异常与现有 `ObservationAbnormality` 一致。
     - 数值解析强制要求单位或参考范围 → 对目录里本就无量纲的指标（`units: []`，如尿酸碱度/pH、尿比重、INR、白球比）允许无单位纯数值，同时要求数值后无紧跟 `+`/`-` 定性后缀（`:755`），避免 `尿白细胞 1+ 阴性` 把 `1` 拆成数值 1.0（这一点由共享 `parser_cases.json` 契约测试当场拦截并修正）。
   - 单测新增 `urineGluedQualitativeAndUnitlessCatalogNumbersAreExtracted`；模拟器重新导入尿常规后 `candidatesJson` 确认包含尿蛋白、尿葡萄糖、尿酸碱度。

4. **0 指标明细时仍显示「确认指标」并标成「指标已核对」（误导性状态）**
   - 修复：引入明细候选集合判定（检验/用药/费用/诊断，不含类型/日期/医院元信息）：
     - `ReviewScreen.kt:232`、`:521`：只剩余基础信息未确认时，主按钮明确显示 `确认基础信息（无指标明细）` / `确认基础信息并下一张（N）`；存在指标明细时仍显示原「确认指标」契约文案。
     - `ReviewScreen.kt:765`：只有元信息时显示说明卡「这张单据暂未识别出检验/用药等明细（上方为日期、医院等基础信息）…」。
     - `EncounterScreens.kt:541`、`:822`：`reviewedById` 只有确有明细候选被确认时才为 true；无明细候选的单据在待整理里显示 `未提取到检验明细 · 可补录` 而非「指标待核对/指标已核对」。全忽略且零确认显示 `已忽略识别项 · 未写指标`。

5. **核对草稿与全部忽略后的恢复**
   - `+ 手动补一条`、打开元数据弹窗、重识别前先把当前内存草稿落库；手动补一条后立即按新候选列表恢复本地编辑状态。
   - 全部忽略且零确认时主按钮变 `恢复识别内容并核对（N 项已忽略）`，点击一键恢复被忽略项。
   - 模拟器实测（Pass 9 Part 3）：
     - 展开白细胞把检测结果改为 `9.88` → 点「+ 手动补一条 → 补一条检验指标」→ 数据库 `candidatesJson` 中保留 `9.88`（未被覆盖）；
     - 移除空白手补行后确认本张 → 指标表写入 `9.88`，且该单据 `encounterId` 仍为 `NULL`（归属不变）；
     - 另一份单据逐条全部忽略 → 出现 `恢复识别内容并核对（6 项已忽略）`（截图 `ux100_all_ignored_restore_button_visible.png`）→ 点击恢复 → 主按钮恢复为 `确认指标`，未确认不写指标。

6. **「已忽略 N 项」露出英文枚举名**
   - 原显示：`DOCUMENT_TYPE`、`DATE`、`HOSPITAL`（`candidate.kind.name` 直接渲染）。
   - 修复：`ReviewScreen.kt:862` 改为中文描述（`类型 · 检验报告`、`日期 · 2026-04-19`、`医院 · 社区医院`，指标显示名称）；Pass 10 断言树中无英文枚举文本，截图 `final08_ignored_rows_chinese_labels.png` 实测显示 `医院 · 仁和医院`。全局 grep 确认 UI 无其他枚举 `.name` 外漏。

7. **弹窗与键盘、日期选择无障碍**
   - 只读日期框原来暴露为 `EditText`，TalkBack/焦点动作会在日期框弹软键盘并造成半截光标（`EditDialogs.kt:89` 改为 `clearAndSetSemantics`，对外只暴露一个 `Role.Button` 节点 `选择<标签>` 并附 `stateDescription` 当前值；实测日期框不再进入 `EditText` 列表）。
   - `AppAlertDialog`（新文件 `ui/DialogKeyboard.kt:77`）统一替代气泡式 Material3 `AlertDialog`：底部按钮固定在滚动文本区之外，`ADJUST_RESIZE` + `imePadding`；键盘弹起时自动收紧外层上下留白（`:104-151`）。
   - `ManualVisitDialog`（`EncounterScreens.kt:1569-1610`）：键盘弹起时 3 个大场景卡切换为紧凑单行胶囊（`医院`/`检查`/`体检`），隐藏非必要草稿横幅与压缩间距，保留顶部 `档案家人：XX`；原来键盘一开「就诊日期」被截掉一半、一次只能看到一行输入框，改后日期框完整显示并紧接输入区（截图 `clean_manual_visit_ime_compact.png`）。
   - `ManualVisitDialog` 非键盘态：「一句话记录（可选）」上移至日期之后、医院之前，label 改为单行（`:1637`），消除原来两行折行只剩「选）」的孤字排版（截图 `final05_manual_visit_dialog_clean_v2.png` 对比确认）；场景卡三行/两行标题不省略（`医院\n就诊` 等），草稿恢复提示横幅、「已恢复上次未保存的草稿 / 清空重填」与固定底部保存报错可见。
   - 指标相关弹窗报错红字移到固定保存按钮正上方且输入即清除；`ManualObservationDialog` 去掉重复叠加的 `imePadding`。

8. **核对页键盘态可用性（实测通过）**
   - 聚焦 `检测结果` 后，`指标名称`、`检测结果`、`单位`、`参考下限`、`参考上限`、`忽略此项`、`收起并保存草稿` 以及主按钮 `确认指标` 全部完整显示在软键盘上方（截图 `final07_review_keyboard_above_ime.png`）。
   - 小数逐键输入不吞字符、参考下限大于上限报「参考范围反了」不前进、忽略 Snackbar 可撤销、700ms 翻页防连点（三连击只确认 1 份）、确认中禁返回均已在模拟器矩阵中验证。

9. **拍照、权限、锁屏与相机文件安全（前轮验证通过项保持有效）**
   - 拍照页 `enableEdgeToEdge`（`ScanActivity.kt:54`）与顶部/底部深色半透明底衬、白色状态栏图标，解决白底化验单取景时白字按钮隐形；快门补无障碍标签 `拍照快门`。
   - 相机权限拒绝 → 引导卡 → 再次授权 → 拍照 → 退出放弃保护 → 重拍撤销 → 完成入库 全链路实测通过。
   - 重拍改为软移除（`lastRemovedPath`），撤销恢复原文件；新片写盘成功后才删旧文件；明确放弃才物理删除未保存照片；退出核对/放弃弹窗覆盖所有未保存状态。
   - 应用锁前后台 20 秒宽限计时移到 `MedArchiveApp` 的 `ActivityLifecycleCallbacks`（按全部 Activity `onActivityStarted` 计数），从主界面进自家 `ScanActivity` 不再被误判为「退到后台超时锁定」；相机在开启应用锁时设置 `FLAG_SECURE`。

10. **搜索、查看器、外发分享与视觉一致性**
    - 组合搜索实测：导入 `仁和医院血常规检验报告`（报告日 `2026-04-18`）后，组合搜索 `仁和 血常规` 命中并展示 `2026-04-18`、`仁和医院血常规检验报告`、`检验报告 · 仁和医院`（截图 `final09_combo_search_results.png`）；前轮还验证了 `4月血常规`、`3月` 等日期分词与跨报告/就诊/保存日期召回。
    - 多页 PDF 翻页/跳页（跳页弹窗按钮在键盘上方）/横屏保留页码、加密 PDF 核对页真实解锁（错密码内联红字、小眼睛明文、正确密码解密并 OCR 出空腹血糖 7.2）、长图默认按宽铺满与切换整页、双击缩放复位均已实测。
    - 多选外发分享（选择 → 预检外发文件名 → 合并 PDF 仅在 ≥2 份出现 → 横屏旋转保留勾选）实测通过；`ShareExportPlanner` 去重外发名（不重复日期前缀、不拼「未标日期」、防 `.pdf.pdf`）。
    - `Theme.kt` 补全品牌青绿与中性 surface 色板，消除 Material 默认紫灰漏色；根 `Scaffold` 加 `imePadding`、Snackbar 补 `navigationBarsPadding`；设置备份、深色 + 1.3x 字体下按钮对比与排布已验证。

---

## 四、最终硬数据回归结果（全部在最终源码上实跑）

### 1. 单元测试（74 项，三时区全量 `--rerun-tasks`）
通过临时 init 脚本 `/tmp/lma_smoke/tz_init.gradle` 将 `systemProperty 'user.timezone', ...` 显式注入 fork 的测试 JVM（不改动仓库构建文件）：

| 时区（`TZ` 与 `-Duser.timezone` 均设置） | `:core` 测试 | `:app` 单测 | 总计 | 失败 | 错误 | 跳过 | 耗时 |
|---|---:|---:|---:|---:|---:|---:|---:|
| `UTC` | 40 | 34 | 74 | 0 | 0 | 0 | 59.8s |
| `Asia/Shanghai` | 40 | 34 | 74 | 0 | 0 | 0 | 58.4s |
| `America/Los_Angeles` | 40 | 34 | 74 | 0 | 0 | 0 | 57.3s |

包含共享契约测试 `ParserContractTest.sharedParserCasesMatchSwiftAndPythonContract`（直接读取仓库 `shared/parser_cases.json` 逐字段比对），以及 4 个 P0 安全回归测试类。

### 2. 构建与 Lint
- `./gradlew :app:assembleDebug :app:assembleRelease :app:lintDebug --no-daemon` → **BUILD SUCCESSFUL（EXIT=0，57s）**。
- 最后一处 label 文案微调后再跑 `assembleDebug + lintDebug + core:test + app:testDebugUnitTest` → **BUILD SUCCESSFUL（EXIT=0）**，74 项单测全绿，装机实测标签单行显示。

### 3. 共享资源一致性检查（只读 `--check`）
- `bash scripts/sync_shared_resources.sh --check` → 退出码 0（`shared/` 与 iOS 资源、测试契约夹具及兜底词典完全一致）。
- `bash scripts/sync_android_resources.sh --check` → 退出码 0（`shared/` 与 Android `:core` / `:app` 资源完全一致）。

### 4. 崩溃检查与测试环境清理
- `adb logcat -d -b crash` 与主缓冲区检查：本 App 进程（`com.cdcloud.localmedicalarchive`）无 `FATAL EXCEPTION`（缓冲区里仅有测试过程自建的 `DiagX` 工具与自身 `UiDaemon` 争用无障碍连接产生的记录，非 App 代码）。
- 测试完成后已恢复模拟器 `font_scale=1.0`、`user_rotation=0`、自动旋转开启、浅色模式，清理设备端测试守护进程/临时 dex 与 `adb forward`，并正常执行 `adb emu kill` 关闭模拟器。
- 工作区未改 `ios/`、`shared/`、`AGENTS.md`；未执行任何 `git commit` 或 `git push`。

---

## 五、模拟器可视化验证矩阵摘要与代表性截图

截图保存在 Mac 本地目录：`/Users/user/Library/Caches/lma-tools/smoke/shots/`（仅用于本次审阅佐证，未写入仓库）。

| 场景 | 验证方式 | 结果 | 代表性最终截图 |
|---|---|---|---|
| 引导页/首次建档/演示进入 | 真实点击与输入 | 通过 | `final01_onboarding.png`、`final02_onboarding_filled.png` |
| 空成员首页分段栏与手动记指标可达 | 真实点击 + DB 校验 | 通过 | `final03_empty_member_home_with_segmented.png` |
| 导入文件原件先存好 + 确认卡不自动消失 | SAF 选 `cbc_apr18.png` | 通过 | `final04_saved_confirmation_card.png` |
| 记一次就诊弹窗（场景卡/日期/一句话记录/医院） | 键盘收起与弹起两态截屏 | 通过 | `final05_manual_visit_dialog_clean_v2.png`、`clean_manual_visit_ime_compact.png` |
| 待整理页（带家人名、无未分类、核对计数、核对状态） | 真实导入两份报告核对后观察 | 通过 | `ux99_after_confirm_review_result.png`、`final06_inbox_clean.png` |
| 核对键盘态聚焦字段与主按钮在键盘上方 | 聚焦 `检测结果` 断言 `y2 <= ime_top` | 通过 | `final07_review_keyboard_above_ime.png` |
| 改值后手动补一条草稿保留 / 确认不改归属 | 改 `9.88` → 手补 → 查库 → 确认查库 | 通过 | `ux98_review_after_manual_add.png` |
| 全部忽略 → 一键恢复 / 被忽略行中文标签 | 逐项忽略 6 项 → 恢复 → 忽略 1 项看标签 | 通过 | `ux100_all_ignored_restore_button_visible.png`、`final08_ignored_rows_chinese_labels.png` |
| 退出演示保留手录数据、剔除虚构种子 | 手录医嘱后退出演示 → DB 校验 | 通过 | `ux91_exit_demo_honest_dialog.png`、`ux92_after_exit_demo_real_home.png` |
| 跨家人手录指标/搜索/趋势查看不污染全局家人 | 爸爸 6.6 vs 我本人 5.5 交叉验证 | 通过 | `ux93_manual_obs_to_baba_target_clear.png`、`ux95_trend_shows_baba_records_not_global.png` |
| 组合搜索 `仁和 血常规` | 剪贴板输入关键词查结果 | 通过 | `final09_combo_search_results.png` |
| 前轮 Pass 1–8 矩阵（多页 PDF、加密 PDF、长图、外发分享横屏、深色大字、拍照权限与放弃保护、防连点等） | 真实交互 + 截屏 | 均通过，且最终代码未回退相关逻辑 | 目录内 `ux*` / `pass*` 对应截图 |

---

## 六、仍需真机人工确认的边界（模拟器无法完全替代）

以下项在逻辑与代码层面已处理，但本次只在 API 34 模拟器上验证，公开分发前建议在实体 Android 手机上人工抽查一遍：

1. **第三方 App 混发与微信导入**：微信自身多选分享上限（微信一次最多分享 10 个文件，指引已写明）、微信「其他应用打开」对 PDF/图片的拉起行为、不同文件管理器 SAF 根目录显示差异。
2. **实体相机硬件表现**：真机摄像头成像分辨率/对焦/闪光灯/弱光反光纸质感光，以及拍照后大分辨率图片的解码内存峰值。
3. **生物识别与厂商 ROM 差异**：指纹/人脸解锁真传感器交互；部分国产 ROM（MIUI/OriginOS/ColorOS/HarmonyOS 安卓兼容层）的三键导航高度、悬浮窗/自启动权限提示、后台相册/PDF 读取权限弹窗差异。
4. **极端字号与无障碍服务实读**：`font_scale` ≥ 1.5x 或系统无障碍超大字体、TalkBack 真语音朗读顺序（本次以节点树角色、标签与布局断言为主）。

---

## 七、后续提交建议（本次未执行）

当前工作区除本轮 `android/` 33 个改动文件与本报告外，还有并行审阅会话留下的若干未跟踪审阅报告（如 `docs/reviews/*326620e*`、`*72eb520*` 等）。若之后需要提交 Android 这批改动，请只精确 `git add android/ docs/reviews/android-ux-tower-visual-report.md`（或按需精确列出 `android/` 内文件），**不要使用 `git add -A` / `git add .`**，以免把其他会话未审阅的临时文件一并带入。
