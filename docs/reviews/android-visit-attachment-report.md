# 安卓「把文件添加到一次就诊」实施与验收报告

对应方案：`docs/reviews/android-visit-attachment-plan-9266e99.md`（基线 `9266e99`）
范围：Android 端 `android/`（未改动 `ios/`、`backend/` 及既有备份协议、Room schema 版本）。
说明：代码已按方案完成实现与验证，**尚未 commit / push**（提交划分对应下文「提交 1/2/3」模块）。

## 一、实现总览

核心动作彻底解耦：**保存原件 ≠ 核对指标 ≠ 添加到就诊**。一次就诊能看到并打开原件即算添加完成，不强制核对、不自动新建就诊。

### 提交 1 · 关联、撤销与识别互不覆盖（数据层）

- `data/Daos.kt`（`DocumentDao`）
  - 新增局部列 SQL：`updateRecognitionSuccess`（同时清空随旧 `candidatesJson` 失效的 `confirmedIndices`/`rejectedIndices`）、`updateRecognitionFailure`、`markPending`、`updateCandidatesAndRejected`、`updateCandidatesJson`、`updateManualCandidateJson`、`updateConfirmState`、`updatePickedKind`、`updateStoredFileAndSha`。
  - 新增带归属条件的局部 SQL：`attachUnfiledDoc`（`WHERE id AND memberId AND encounterId IS NULL`）、`detachFromEncounter`（`WHERE id AND memberId AND encounterId`），返回受影响行数。
  - 所有 OCR 成功/失败/重试、草稿保存、忽略、手动补录、类型修改、解锁 PDF 换文件、`confirmAll` 均不再整行覆盖 `DocumentEntity`，不会清掉或复活刚写入/刚撤销的 `encounterId`。
- `data/ArchiveRepository.kt`
  - `attachDocuments(memberId, encounterId, docIds)`：单 Room 事务重查目标与单据、按 ID 去重；已在本次的进 `alreadyDocIds` 跳过；缺失、跨成员、已归其他就诊或目标失效抛异常整批回滚。返回结构化 `AttachResult`（`ADDED / ALREADY_IN_TARGET / FAILED`、`addedDocIds`、`alreadyDocIds`、`token`、`message`），空选择失败、全部已在本次不返回撤销 token。
  - 派生同步：仅对本次新增单据中当前 `encounterId == null` 的指标/费用/用药补设 `encounterId`（不动其他归属与手录无 `documentId` 记录），`documentIds` 含本次单据的疾病标签补 `encounterIds` 并记入 `newConditionIds`；不改报告日期、确认状态。
  - `undoAttach(token)`：事务内只解绑 `addedDocIds` 中当前仍属该成员且仍属该就诊的文件及其派生记录；疾病标签仅对本次新加且本就诊已无其他支撑单据（且 `documentIds` 非空非手录标签）者移除；新建就诊撤销只移出文件并明确提示分组保留。
  - `createAndAttach(...)`：校验成员与单据合法后才在同事务建组并关联，任一失败整批回滚不留空就诊。
  - `moveOutFromEncounter(...)`：支持文件行菜单「从本次就诊移出」，退回待整理、解除本次派生归属、保留原件与确认结果。
  - `confirmAll`：预校验保留，事务内重读最新 `doc` 的 `memberId`/`encounterId`/确认忽略集合，派生指标费用用药挂到最新归属，用 `updateConfirmState` 只写指标相关列。
  - `ingestBytesDetailed(..., encounterId = null)`：先校验目标成员存在（在 SHA 查重之前，避免已删成员走 `Existing`/`CrossMemberConflict` 结算并误删暂存源文件）；事务内校验目标就诊属于该成员，不合法则回退该成员待整理并在 `Added` 标 `targetMissing = true`；检查 `insert` 返回值 `-1L`（并发重复）清理本次独占新文件并复用库中已有记录；异常/取消时删除本次新写文件。只对确认新增的文件启动后台 OCR。

### 提交 2 · 选择器携带同一不可变目标

- 新增 `ui/AttachModels.kt`：`AttachRequest(requestId, memberId, encounterId, source)` 只含 ID 与来源，支持 `encode/decode`；`AttachUiEvent` 用于 Snackbar 事件流。
- `MainActivity.kt`：用 `rememberSaveable` + 自定义 `Saver` 保存单个未完成 `attachRequest`；打开 `scanLauncher` / `photoPicker` / `filePicker` 前先写入；回调（含取消/空结果）立即消费并清空；启动失败、应用锁触发时清除。首页请求 `encounterId = null`；分享与暂存重试走各自独立来源（不经过 `attachRequest`）。
- `ui/MainViewModel.kt`：`importUris` / `importScannedPages` / `importScannedPages` 显式接收 `AttachRequest?`，开始前在数据库重查目标成员是否存在（已删除则提示重选并中止），绝不回退猜测 `currentMember`。统一入口 `attachDocuments` / `createEncounterAndAttach` / `undoAttach` / `moveOutFromEncounter` 经 `Mutex.tryLock()` 防并发双击，通过 `MutableSharedFlow(replay=0)` 发 Snackbar 事件。
- `data/IngestCoordinator.kt`：`ingestPreparedFiles` 增加可选 `encounterId` 透传；`IngestBatchResult` 新增 `targetEncounterId`、`attachedDocIds`、`targetMissingCount` 及 `attachedCount`、`inboxSavedCount`，区分「已存到档案」与「已添加到本次就诊」。`MedArchiveApp` 增加按实例精确移除结果的 `dismissSpecificIngestResult`（避免消费 A 批时误删 B 批队列结果）。

### 提交 3 · 页面、导航与核对解耦

- 新增 `ui/screens/AttachToVisitUI.kt`：
  - `AttachToVisitMenuDialog`：标题 `添加到 妈妈 · 日期 · 医院 · 科室`（缺省省略），含 `拍照扫描`、`从相册或文件选择`（二级 `相册` / `文件（PDF / 图片）`）、`从已存文件选择`；菜单内无新建就诊、无核对指标。
  - `UnfiledDocumentPicker`：只列当前就诊成员且 `encounterId == null` 的单据（保存时间倒序），缩略图+标题+日期+医院+识别状态，支持预览、多选/全选；底部 `添加 N 份到本次就诊`（N=0 禁用），空态 `没有待添加的文件` 可返回。
  - `EncounterPickerSheet`：只列所选成员就诊（日期倒序），多关键词搜索日期/医院/科室/类型，卡片展示 `门诊/急诊` 类型徽标 + `日期 · 医院 · 科室` + 诊断区分同日同院记录；次级 `新建就诊`（无就诊时突出为主按钮）弹 `ManualVisitDialog`（`confirmLabel = "新建并添加"`），点提交才走 `createAndAttach`，取消零写入。
  - `BatchAttachConfirmDialog`：首页多份批次勾选页，已知日期或医院不一致的文件默认不勾选并提示 `可能来自不同就诊，请勾选要一起添加的文件`。
  - `DocumentOwnershipActions`：原件页统一底栏——未归档提供 `添加到就诊`（识别中、识别失败、`PDF_ENCRYPTED` 均可）和 `核对指标`；已关联显示可点 `所属就诊 · 日期 · 医院 · 科室 ›` 并保留 `核对指标`。
  - `DocThumbnail`：后台 IO 解码 PDF 首页/图片缩略图 + `LruCache` 缓存；装饰性 `contentDescription = null` 避免 TalkBack 重复朗读标题。
- `ui/screens/EncounterScreens.kt`
  - 就诊详情文件区移到信息卡下方、指标/费用/用药之前；空列表宽按钮 `＋ 添加文件`，非空标题右侧常驻 `＋ 添加文件`；底栏 `＋ 录入` 在 `SubPage.ENCOUNTER` 下通过 `attachMenuTick` 打开同一菜单（其他页面底栏保持全局录入菜单）。
  - 文件行含缩略图、识别/待核对状态、类型标签、`⋮` 菜单（查看原件 / 核对指标 / 从本次就诊移出带确认弹窗）；支持完成后定位滚动到第一份新增文件。
  - 待整理页文案更新，行按钮 `归入看病` 改为 `添加到就诊` 并接 `EncounterPickerSheet`。
  - 所有列表页打开原件统一走 `openViewer`（修复原先 `navigate(VIEWER)` 残留旧 `viewerBatch` 导致跨页张冠李戴的隐患）。
- `ui/screens/ReviewScreen.kt`
  - 删除 `archiveTarget` / `newVisitType` 选择器与确认后调用 `organizeDocuments` 的分支。
  - 底部显示 `所属就诊：...`（可点查看并保存草稿）或 `尚未添加到就诊` + `添加到就诊`；主按钮改为 `确认指标`（单张）或 `确认并核对下一张（N）`（多张），只调 `confirmAll` 保持原归属。
- `MainActivity.kt` 首页成功卡与 `issueReport`
  - 成功卡改为 `已保存到XX的档案` + 可点缩略图（进原件）+ 主按钮 `添加到就诊` / `添加到就诊（N 份）` + 次级 `稍后整理`（不再与 `查看原件`/`核对指标` 并列）。多份先出批次勾选页；成功后压入目标详情（已在目标只刷新滚动）；从其他页选目标压入对应详情，系统返回回原来源栈。
  - `issueReport` 提供 `将已保存的 N 份添加到就诊`（已有有效目标不再询问去向）；重复项按四态分别显示：`已在本次就诊`、`把已有文件添加到本次就诊`（复用 ID）、`已在：日期·医院·科室`（仅查看不移动）、跨成员原冲突流程。
  - 反馈统一 `SnackbarDuration.Long`（10 秒）带 `撤销`；成功卡自动隐藏延长至 30 秒且选择器打开时暂停计时。

## 二、自动化验证结果

执行目录：`android/`（JDK 17、SDK 34）。

| 检查项 | 结果 |
| --- | --- |
| `./gradlew :core:test :app:testDebugUnitTest` | 通过：core 24 项、app 15 项，共 **39 项全绿（0 失败、0 错误）** |
| 三时区复跑（`TZ` 与 `-Duser.timezone` 设为 `UTC`、`Asia/Shanghai`、`America/Los_Angeles`） | 三时区均 `BUILD SUCCESSFUL` |
| `:app:assembleDebug`、`:app:assembleRelease` | 均构建成功 |
| `:app:lintDebug` | `BUILD SUCCESSFUL`，0 错误；新增代码无新增 Lint 告警（其余均为原有依赖版本升级提示等历史项） |

新增/扩展测试覆盖：
- `ArchiveRepositoryIngestTest.kt`（7 项）：
  - 原有跨成员冲突/重复/新增区分；
  - 目标就诊透传、目标不存在回退待整理并标 `targetMissing`、目标属他人回退、成员不存在直接失败且不写文件；
  - 12 路并发同内容写入仅 1 个 `Added`、无孤儿文件（目录只净增 1 文件）；跨成员并发仅 1 行落库；
  - 识别成功/失败/重试/草稿/忽略/手动补录、`confirmAll` 与 `undoAttach` 竞态：归属不被覆盖、撤销不被复活、派生指标挂最新归属、不新建就诊；
  - `IngestCoordinator.ingestPreparedFiles` 带目标入库计数与实际落库一致、真实后台 OCR 异步写入后 `encounterId` 不变、目标失效回退计数与提示、目标成员不存在整项进 `failed` 且库不变。
- `ArchiveRepositoryMaintenanceTest.kt`（5 项）：
  - 原有编辑删除不丢原件回归；
  - `attachDocuments` 混入跨成员/不存在/已改放/他人目标/空列表整批失败无部分关联；ID 去重；`ALREADY_IN_TARGET` 无 token；
  - 派生记录同步、共享支撑疾病标签撤销时保留、其他归属派生记录不动、改放后文件撤销不强改、手录记录与确认状态保留、原件保留；
  - `createAndAttach` 非法输入回滚不留空就诊、提交只建一次、撤销后文件退回待整理且分组保留、`moveOutFromEncounter` 行为。
- `CancellationSafeTest.kt`：增加 `AttachRequest` 编解码往返与畸形字符串拒绝测试。

## 三、模拟器 A1–A9 实测结果

环境：AVD `lma_api34`（`sdk_gphone64_arm64`、API 34 `google_apis` arm64、Pixel 1080×2400），全新安装 `-wipe-data`，从首次建档开始操作真实 APK。测试素材：macOS CoreGraphics 生成的中文检验/检查单据 PNG、原生文字 PDF、密码 `123456` 加密的 `encrypted_lab.pdf`（已确认 `isEncrypted = true`）、纯白无字图片（触发真实识别失败）。所有判断同时核对 `uiautomator` 界面与 Room SQLite（含 WAL）实际数据。

截图证据保存在本机持久目录（**不进 Git**）：`/Users/user/Library/Caches/lma-tools/smoke/shots/attach_*.png`（共 69 张）。测试结束后模拟器已 `adb emu kill` 关闭。

| 编号 | 模拟器实测过程与结果 | 结论 |
| --- | --- | --- |
| A1 | 空 `Endo` 就诊出现 `本次就诊的文件（0）` 与宽按钮 `＋ 添加文件`；菜单标题 `添加到 妈妈 · 2026-12-18 · RenMinHospital · Endo`，三项齐全且无新建/核对项。拍照连拍 2 张点完成直接回到 `Endo`（2 份）；点底栏 `录入` 打开同一菜单（非全局录入菜单）→ 相册导入 1 张后 3 份 → 再经底栏导入 PDF `native_lab3.pdf` 后 4 份，返回详情均有 Snackbar 提示。强杀重启后 `Endo` 仍为 4 份；点进原件显示 `所属就诊 · 2026-12-18 · RenMinHospital · Endo ›`，系统返回回到同一 `Endo` 详情。 | 通过 |
| A2 | 首页从相册导入 1 份，成功卡为 `已保存到妈妈的档案` + 缩略图 + `添加到就诊` + `稍后整理`（无旧并列按钮）。点 `添加到就诊` → 就诊选择页点同日同院 `Eye` 行：直接打开 `Eye` 详情，文件计数与 DB 均为 `Eye` +1，`Endo` 不变、就诊总数不变（仍为 2），OCR 同时识别出报告日期医院。点击 Snackbar `撤销` 后文件退回待整理且库中记录数不变。 | 通过 |
| A3 | 首页导入 `encrypted_lab.pdf`（DB `recognitionError = PDF_ENCRYPTED`）与纯白图 `blank_white.png`（DB `recognitionError = 未识别到文字，请使用清晰照片`），点 `稍后整理` 后均留在待整理且未关联任何就诊。① 待整理页无 `归入看病`，行内 `添加到就诊` 选识别失败件经搜索 `Endo` 过滤（`Eye` 行正确隐藏）挂到 `Endo`，返回回到待整理列表且该项消失；② 从 `全部文件` 进加密 PDF 原件（预览提示 `原件暂时无法打开` 时底部操作条仍在）点 `添加到就诊` 成功挂到 `Eye`；③ 首页搜索 `2026-12-09` 点结果进原件点 `添加到就诊` 成功归档。 | 通过 |
| A4 | 未归档多选器初始 `添加 0 份到本次就诊` 按钮禁用态经无障碍节点确认（`enabled=false`）；选 3 份后按钮为 `添加 3 份到本次就诊`，添加后 `Endo` 由 6→9、`Eye` 不变、留在 `Endo` 详情并自动滚动定位。点 `撤销` 后 `Endo` 回到 6、3 份全部退回待整理、磁盘原件文件数不变、已确认指标数与 `confirmedIndices` 不变。再通过文件行 `⋮ → 从本次就诊移出`（带说明确认弹窗）将 1 份退回待整理。跨成员/缺失/已改放整批失败无部分关联由 Robolectric 确定性事务测试覆盖。 | 通过 |
| A5 | `Eye` 详情发起扫描按系统返回取消：留在 `Eye`、份数不变；随后从首页导入新文件落在 `妈妈` 待整理（`encounterId = null`），不继承旧目标。切到 `BaBa` 后原件页打开选择器只显示 `BaBa` 的就诊，绝不显示 `妈妈` 的 `RenMinHospital`；系统返回只关闭选择弹层留在原件页。在 `Eye` 详情打开 SAF 选择器后将设备转为横屏（真实重建 Activity）再选文件：经 `rememberSaveable` 恢复请求仍准确挂到 `Eye`。开启应用锁（`lock_enabled=true`）后冷启动：界面仅有 `就诊档案已锁定` / `解锁` / `验证身份后查看家人病历`，无任何病历或成员信息泄露。 | 通过 |
| A6 | 已归档原件页同时显示 `所属就诊 · ...` 与 `核对指标`。未归档 `endo_lab1.png`（OCR 识别 3 项指标）从原件页进核对页：无 `本张去向`、无「记为一次新看病」，底部显示 `尚未添加到就诊` + `添加到就诊`，按钮 `确认指标`。确认后 DB 中 `encounterId` 仍为 `null`、就诊数不变，但生成 3 条确认指标（7.8 / 8.1 / 6.2，归属为 `null`）。对已挂到 `Endo` 的单据核对确认后仍留在 `Endo`，新生成指标归属 `Endo`。后台 OCR 写入竞态由单测覆盖。 | 通过 |
| A7 | 实测四种重复状态中的三种 UI 与跨成员冲突：① 导入已属 `Endo` 的 `native_lab3.pdf` → 明细显示 `· native_lab3.pdf（已在本次就诊）`，份数与总行数不增；② 导入属 `妈妈` 其他就诊的文件（`inbox_c` 在 `Eye` 时向 `Endo` 导）→ 显示 `已在：2026-12-18 · RenMinHospital · Eye` 与 `查看`，不移动；③ 导入 `妈妈` 待整理中的重复文件 → 出现 `把已有文件添加到本次就诊`，点击后复用原 ID 挂到 `Endo`（总 `documents` 行数不变）；④ 从 `BaBa` 导入 `妈妈` 已有的 `native_lab3.pdf` → 提示 `其他家人档案已有（未重复保存）`，`BaBa` 份数不变、原单据归属不变。跨页就诊行快速双击仅生效一次。跨应用分享：用 uid 2000 带 `-d` 与 `--grant-read-uri-permission` 向 `ShareInboxActivity` 发送真实内容 URI，文件成功入库到 `妈妈` 待整理（不继承详情目标）并触发 OCR；无 URI 授权时稳定落入 `1 份未读入 · 可重新选择` 明细而不崩溃、不留半截行。成员已删除时不落 `conflicts` 而进 `failed` 保留暂存源文件（单测）。 | 通过 |
| A8 | 首页一次相册多选 3 张不同日期不同医院新图（2026-09-18 / 2026-10-22 / 2026-12-11，南山医院）→ 成功卡显示 `添加到就诊（3 份）` → 点击出勾选页：自动提示 `可能来自不同就诊，请勾选要一起添加的文件` 且默认仅勾选 `(1/3)`；手动勾选至恰好 2 份 → `下一步：选择就诊（2）` → 选 `Endo`，DB 前后快照对比精确新增 2 份关联、0 份误改，未选的第 3 份仍在待整理，就诊数不增。新建成员 `BaBa`（0 就诊）导入单据后从待整理进入 `EncounterPickerSheet`：显示空提示与主按钮 `新建就诊`；点 `新建并添加` 表单后点 `取消` DB 仍为 0 条就诊；再次提交仅创建 1 条就诊并完成关联；点击 `撤销` 后文件退回待整理（`encounterId = null`）且新建分组仍保留（提示明确说明可手动删除）。 | 通过 |
| A9 | 跨页原件：首页导入 2 份批次点缩略图进原件显示 `本批第 1 / 2 份`，点 `下一份 ›` 到第 2 份后点 `添加到就诊` 选 `Eye`：DB 仅第 2 份（`2026-12-14`）关联到 `Eye`，第 1 份（`2026-12-13`）仍在待整理未动。大字体 `font_scale = 1.3` 下详情页 `本次就诊的文件（N）`、`＋ 添加文件`、菜单三项均清晰换行无重叠可点击（见截图 `attach_a9_large_font_detail.png`、`attach_a9_large_font_menu.png`）；选择器列表同时明确展示 `Endo` 与 `Eye` 两行区分同日同院不同科；关键图标按钮均有 `contentDescription`（返回、文件更多操作、清除搜索、稍后整理）。开启系统 TalkBack 服务运行 7 秒界面正常、0 崩溃，关闭后恢复正常。 | 通过 |

## 四、实现与走查中发现并已修复的问题

1. **重新识别替换 `candidatesJson` 时未重置位置下标 `confirmedIndices`/`rejectedIndices`**（原有隐患，本次单测抓获）：用户忽略若干项后重新识别，新数组同下标项会被误标已忽略/已确认。已在 `updateRecognitionSuccess` SQL 同步清空两列。
2. **已归档文件解耦后丢失「核对指标」入口**（推演与实测发现）：先添加后核对的文件一旦关联就诊，首页/待整理不再显示核对，查看器也隐藏核对——用户永远找不到核对入口。已在原件页已关联态保留 `核对指标`，并在就诊文件行 `⋮` 菜单加入 `核对指标` 与醒目的红色 `指标待核对` 提示。
3. **目标成员已删除时撞上 `bySha` 先返回 `Existing`/`CrossMemberConflict`**（新增单测抓获）：会被 `IngestCoordinator` 当作已结算项触发暂存源文件删除且不提示重选归属。已将成员存在性校验移到查重之前，统一进 `failed` 并保留源文件。
4. **跨批次结果误消费风险**：原先消费成功卡/弹窗用 `dismissIngestResult()` 弹队首，若期间另一批导入完成会误删新批结果。新增 `dismissSpecificIngestResult(target)` 只移除用户实际操作的那一批。
5. **目标就诊在导入期间被删时的静默丢弃**：原 `targetEncounterId != null` 结果在无 `hasIssues` 但全部回退待整理时会被直接吞掉无任何提示。现在明确弹 Snackbar `目标就诊已变动，N 份新文件已先存到「待整理」`。
6. **`navigate(SubPage.VIEWER, id)` 残留旧 `viewerBatch`**：从待整理/搜索打开单份原件可能带上上一批次的「本批第 x/N 份」翻页条。已全部改为 `openViewer(id)` 重置批次上下文。
7. **反馈时长过短**：原 Snackbar `Short`（4 秒）在详情反馈场景下实测用户/测试来不及读清和点撤销就消失；撤销提示改为 `Long`（10 秒）。成功卡自动消失由 15 秒放宽到 30 秒并在打开选择器期间暂停。
8. **加密 PDF 解锁替换原件整行 `update`** 可能覆盖已添加归属：改为局部更新 `storedFileName`/`sha256`。

## 五、仍需真机补充验证的项与已知边界

以下项模拟器无法等价替代，建议发布前在真机补测（代码路径已在模拟器验证）：

1. **真机相机光学表现**：模拟器用虚拟摄像头场景验证了快门、连拍 2 张、完成回传与 `AttachRequest` 链路；真实纸张对焦、反光、弱光清晰度与 MLKit 实拍识别率需真机拍摄。
2. **微信/相册真实分享授权**：模拟器验证了跨 UID `intent.data` 授权成功读取入库，以及未带系统 ClipData 授权时的失败兜底（进 `未读入 · 可重新选择` 不崩）。微信自身 `FileProvider + ClipData` 双通道与锁屏后分享需真机微信实测。
3. **真实指纹/PIN 解锁回调**：模拟器未录入指纹，本次验证了 `lock_enabled=true` 冷启动只渲染锁定页不泄露病历；生物识别/BiometricPrompt 成功回调与切后台立即重锁建议真机过一遍。
4. **首版业务边界（按方案设计保留）**：一份文件同一时间仍只属一次就诊，不自动跨就诊移动（已归他处的重复件只展示原就诊并允许查看）；跨成员转移不在本次范围。
5. **撤销令牌的归属判定时效**：撤销在事务内检查当前仍属该就诊；若用户在极短时间内先移出又手动挂回同一就诊，再以旧 Snackbar（10 秒内）撤销，会解除当前这次同目标关联（新 Snackbar 顶掉旧 Snackbar 已大幅降低概率，数据不丢，仅退回待整理）。


## 六、第二轮 Fresh-eye 复核与修复记录

在第一轮完成后，脱离实现思路重新审查 diff、并发事务、返回栈和大字体真实像素，额外找出并**全部修复**了以下问题（已复核）：

1. **并发/快速连续「忽略」与「手动补录」丢更新**：临时测试实证 30 个并发忽略只剩 1 条、12 个并发补录只剩 1 条。已将 `setCandidateIgnored`、`addManualCandidate`、`saveDrafts`、`updateDocumentKind` 的读-判-写包进单个 `db.withTransaction` 串行化（`ArchiveRepository.kt`）。新增永久回归测试 `concurrentIgnoresManualAddsAndDraftsAreSerializedWithoutLoss`（30 并发忽略 + 15 并发补录 100% 保留）。
2. **「导入结果」弹窗大字体按钮挤压裁字**：1.3 倍字体实测 `dismissButton` 的 `Row` 把「核对指标」压成单字竖排且裁掉末字。已改为明细区（`weight(1f, fill=false)` 限高滚动）与底部按钮区分离、全部按钮全宽竖排（`Button`/`OutlinedButton`/`TextButton`），主按钮用全宽 `Button` 承载 `将已保存的 N 份添加到就诊`。截图 `recheck_issue_report_font13_fixed.png` 实测三项按钮无裁切、无单字竖排。
3. **OCR 完成写入 `title` 与保留的 `documentType` 打架**：`saveRecognition` 改为在 `withTransaction` 内读取最新 `doc`，按最终生效的 `documentType`/`documentDate`/`hospital` 计算 `title`（重试识别也不会让标题退回 OCR 猜错类型）。新增测试 `recognitionTitleAlwaysMatchesEffectiveDocumentTypeEvenAfterUserPickedOrRetry`。
4. **关联/撤销/移出非业务异常闪退**：repo `attachDocuments`/`createAndAttach` 增加非取消异常兜底返回 `FAILED`（`CancellationException` 原样抛出），VM `attachDocuments`/`createEncounterAndAttach`/`undoAttach`/`moveOutFromEncounter` 全部用 `runCancellableCatching` 兜底；`confirmAll` 的 `catch (Exception)` 前也补上 `CancellationException` 透传。
5. **写盘半截孤儿文件**：`ingestBytesDetailed` 的 `file.writeBytes(data)` 移入 `try` 块内，任何写盘或入库失败均删除本次文件；`replaceOriginalBytes` 同步补失败删除新文件。
6. **派生费用空 `memberId` 漏出费用总览**：`attachDocumentsTx` 同步 `memberId = x.memberId ?: memberId`（只补空值不改非空归属）。
7. **原件页误判未归档与悬挂 `encounterId` 死路**：`DocumentOwnershipActions` 改为按 `doc.encounterId == null` 判断是否未归档，未加载到 `encounters` 时显示加载占位不闪假入口；`attachDocumentsTx` 对指向「库中确实已不存在就诊行」的悬挂 `encounterId` 允许重挂（CAS SQL `attachDocIfExpected` 校验原归属值），对真实存在的其他就诊仍拒绝移动。测试 `attachHealsDanglingEncounterAndBackfillsNullExpenseMemberButNeverMovesRealOtherEncounter` 覆盖。删除未使用 DAO `observeUnfiledForMember` 与 `attachUnfiledDoc`。
8. **旋转丢失勾选与弹窗被卸载**：第一轮只给列表加了 `Saver` 还不够，复核实测发现外层 `showAttachMenu` / `mode` / `rootPicker` 等普通 `remember` 在旋转后先把弹窗关掉。已将 `UnfiledDocumentPicker.selectedIds`、`BatchAttachConfirmDialog.checkedIds`（自定义 `Saver<Set<String>, ArrayList<String>>`）与外层可见性（`showAttachMenu`、`mode`、`rootPicker`、`rootBatchIds`、`InboxScreen.attachingDocId`、`DocumentOwnershipActions.showPicker`、`ReviewScreen.showDocEncounterPicker`）统一改为 `rememberSaveable`。
   - 模拟器复核：`UnfiledDocumentPicker` 勾 2 项 → 横屏再转回竖屏 → 弹窗保持打开且仍勾 2 项（`添加 2 份到本次就诊`）；`BatchAttachConfirmDialog` 默认 1 份（日期/医院冲突自动去勾生效）→ 手动勾成 `2/2` → 横竖屏来回后仍为 `选择要一起添加的文件（2/2）`（截图 `recheck_batch_after_rot_kept_2.png`）。
9. **细节收口**：就诊已被删时详情底栏「录入」回退为全局录入菜单（不再无响应）；`issueReport` 对部分关联批次提供真实可点的全宽 `撤销已添加的 N 份` 按钮并去掉虚夸文案（实测点击后新增关联退回待整理、既有项不动、弹窗关闭，截图 `recheck_partial_issue_report_with_undo_btn.png`、`recheck_partial_undo_done.png`）；重复列表改用单据标题（如 `2026-12-09 · 门诊病历`）替代 PhotoPicker 代理数字文件名。

### 第二轮最终验证
- `./gradlew :core:test :app:testDebugUnitTest :app:assembleDebug :app:assembleRelease :app:lintDebug` 全部 `BUILD SUCCESSFUL`。
- 三时区（`UTC`、`Asia/Shanghai`、`America/Los_Angeles`）重跑测试：core 24 + app 15 = **39 项全部通过，0 失败、0 错误**；0 新增编译告警、Lint 0 错误。
- 模拟器复核截图与运行临时文件均在仓库外；复核完成后已恢复 `font_scale=1.0` 并关闭模拟器。代码仍未 commit/push。
