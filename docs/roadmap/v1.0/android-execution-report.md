# 就诊档案 1.0 · Android 开发执行与验收报告

- **方案资料包**：`MedArchive-1.0-kit.zip`（基线提交 `50296df`，基线版本号 0.2.60 / versionCode 60 与资料包约定一致）
- **执行范围**：仅 Android（`:core`、`:app`、`AGENTS.md` Android 段落）；未改 `ios/`、后端、前端、`shared/` 源文件；**未执行 git commit / push**。工作区同时存在另一并行会话的 iOS 未提交改动，互不混入。
- **记录口径**：严格区分「JVM 自动化测试通过」「模拟器实测通过」「签名 Release 包覆盖/离线实测通过」与「仍需真机/正式渠道签名/新用户人工观察的项目」。模拟器结果**不等同**于真机放行结论。
- **原始模板处理**：未覆盖资料包原始 `tasks.csv` / `checks.csv`；逐项安卓记录另存为同目录 **`checks-android-executed.csv`**（由 `checks.csv` 安卓相关行复制并填入真实执行结果与证据）。

## 一、总体结论

### 1. 代码与自动化交付：已完成

A01–A12 的代码与核心自动化任务全部落地并通过最终候选源码验证；同时按资料包 T 用例要求补齐了规格点名的 **T03 多批连续投递 FIFO 与自动接续、T04 损坏 PDF 预检拦截、T12 合并原语原子性与引用计数保护** 等深层缺口（详见第四节）。

- **最终三时区全量单测**（每轮独立 `--rerun-tasks` 干净重编重跑）：core **96** 项 × 3 + app **85** 项 × 3 = **543 次执行**，全部 0 失败、0 错误、0 跳过，总结果 **全绿通过**。
- **构建与 Lint**：`:app:assembleDebug`、`:app:assembleRelease`、`:app:lintDebug` 均 exit 0；Lint **0 Error / 0 Fatal**（Warning 60、Information 5）。本次改动文件中无新增 Error；唯一 Warning 为 `ArchiveRepository` 空间预检的 `UsableSpace` 提示（刻意使用更保守的立即可用空间 `usableSpace` 而非含可清理缓存的 `getAllocatableBytes`）。
- **共享资源一致性**：`scripts/sync_shared_resources.sh --check` 与 `scripts/sync_android_resources.sh --check` 均 exit 0。
- **模拟器端到端（Debug 最终包）**：8/8 个综合场景通过（每个场景独立清库播种、互不级联；断言同时基于 UI 节点/`dumpsys` 窗口数与 SQLite/磁盘原件哈希铁证）。
- **签名 Release 包验证（本机临时密钥）**：3/3 组通过，含 Release 静态清单/权限/模型核查、基线 `50296df`（versionCode 59）→ 候选（versionCode 60）同密钥真实覆盖升级、全程断网重启/看原件/继续导入/分组预览冒烟。

### 2. 距 1.0 正式放行还差什么（全部不可伪造，如实列出）

代码层面 P0 缺口均已关闭并通过自动化与模拟器验证；距资料包定义的「1.0 正式候选包放行」还差以下**人工/外部资源项**：

1. **正式渠道资质与正式签名包（C01 / A01 / A12）**：本次签名 Release 包使用放在 `/tmp`、不入库的临时自签证书（SHA-256 见下）验证覆盖升级路径，**不是**应用市场/正式分发密钥签出的正式包。正式 keystore 签出后需重跑覆盖安装、首次冷启动与隐私检查。
2. **跨品牌与无 GMS 低内存真机（A02 / A12 / T02 / T20 / T24）**：本次设备为本机 `lma_api34` 模拟器（Android 14 arm64、3GB RAM、Google APIs 镜像）。离线中文识别已在**飞行模式+关闭 Wi-Fi/数据**下用包内 bundled ML Kit 模型实测成功，且 APK 内含全部中文模型资源与 arm64/arm32/x86_64 原生库；但华为/荣耀等无 GMS 真机、另一品牌常用真机、真实相机连拍、真实微信客户端分享链路仍需实机跑。
3. **跨端互通 T21 / X01**：Android 流式包与自身字节包在 JVM 内双向互通已验证；但 **iOS 真机读取 Android 流式包、Android 读取 iOS 导出包（含事项样本）、双向重复恢复幂等尚未在双真机上执行**。在通过前，对外宣传不应声称跨端互通已验证。
4. **新用户可用性观察 A/B/C/D（T05/T06/T13/T16）与 T24 无障碍走查**：资料包要求每端 ≥6 名新用户、四项任务各 ≥5/6 达标（A/B 90s、C 30s、D 60s）。本次记录的场景耗时是**自动化脚本耗时**，不能替代人工观察数据；AX5 大字体、TalkBack 读屏、小屏键盘逐项视觉/操作走查仍需真机人工执行。

## 二、包、版本与构建基线（A01）

| 项 | 实测值 |
|---|---|
| `applicationId` / `namespace` | `com.cdcloud.localmedicalarchive` / `com.cdcloud.medarchive`（注意二者不同） |
| `minSdk` / `targetSdk` / `compileSdk` | 26 / 34 / 34 |
| `versionName` / `versionCode` | `0.2.60` / `60`（本轮未改版本号；正式推送发版按 `AGENTS.md` 版本同步规则处理） |
| Room 数据库版本 | 2（`Migration(1,2)` 单测 `AppDatabaseMigrationTest.migration1To2ConvertsLegacyLocalMidnightDatesToUtcCalendarDates` 通过） |
| Release 混淆 / 资源压缩 | `isMinifyEnabled = false`（保持工程现状，未开 R8 压缩混淆；这是当前 Release 构建配置事实，发布方如改 R8 需重新回归） |
| 签名与安装包 | Debug：`app/build/outputs/apk/debug/app-debug.apk`；Release 原产物：`app-release-unsigned.apk`（~66 MB）；本机验证签名候选包：`/tmp/lma_smoke/candidate-signed-release.apk` |
| 本轮实测 APK SHA-256 | `app-debug.apk` = `6b840fbaff7af197360d771309ee00d9dc54c72c9572c923346a9790a8e498c3`（干净单次 8/8 E2E 运行对应此文件）；`candidate-signed-release.apk` = `be0ec4bce754872e07ce9aba82392a5320b10df4b4bbfee4bf12e3a24d6624a6` |
| 覆盖升级测试基线包 | 用 `git worktree` 从真实提交 `50296df` 临时检出、仅将 versionCode 改为 59（0.2.59）编译的 Release 包 `/tmp/lma_smoke/baseline59-signed-release.apk`，与候选包使用**同一临时密钥**签名（不同签名证书覆盖已被正确排除；临时 worktree 用后已 `git worktree remove` 清理） |
| 本机验证证书（非正式证书） | `Signer #1 certificate SHA-256 digest: 09b0f2b0fecfc376e9c25325dc251a3d8bbea57d7438ae68dd3e996b164f2134`（DN=`CN=LMA Local Verification, O=LocalOnly, C=CN`，私钥仅存 `/tmp/lma_smoke/v10_local_verify.keystore`，未写入仓库） |
| 设备/系统环境 | Mac 本机 Robolectric（`sdk=[34]`）+ 模拟器 `lma_api34`（Android 14 / API 34，`sdk_gphone64_arm64` userdebug，1080×2400，3GB RAM，arm64 原生运行） |

## 三、自动化测试、三时区与压力实测记录

### 1. 三时区全量单测明细（UTC / Asia/Shanghai / America/Los_Angeles）

每轮均独立 `./gradlew <task> --rerun-tasks --no-daemon -I tz_init.gradle -Dtarget.tz=<TZ> -Duser.timezone=<TZ>` 串行执行（core 与 app 分开 Gradle 进程，不混跑）。

| 时区 | 任务 | 执行数 | 失败 | 错误 | 跳过 | Gradle exit | 耗时 |
|---|---|---:|---:|---:|---:|---:|---:|
| UTC | `:core:test` | 96 | 0 | 0 | 0 | 0 | 65.3s |
| UTC | `:app:testDebugUnitTest` | 85 | 0 | 0 | 0 | 0 | 93.2s |
| Asia/Shanghai | `:core:test` | 96 | 0 | 0 | 0 | 0 | 47.8s |
| Asia/Shanghai | `:app:testDebugUnitTest` | 85 | 0 | 0 | 0 | 0 | 88.4s |
| America/Los_Angeles | `:core:test` | 96 | 0 | 0 | 0 | 0 | 50.8s |
| America/Los_Angeles | `:app:testDebugUnitTest` | 85 | 0 | 0 | 0 | 0 | 96.7s |

- **合计**：core `288` 次、app `255` 次，共 `543` 次测试执行。三时区专门验证 T14（报告日/就诊日按 UTC 日历日存取不漂移、保存日按本地时区解释）与 `TenUxAndroidRulesTest` 本地日历转 UTC 断言。
- **测试稳定性修复（本次排障的重要收获）**：排查中发现原先偶发的「全量单测 0 XML 挂死」并非业务代码卡死，而是三个叠加因素：
  - `shadowOf(Looper.getMainLooper()).idle()` 轮询与后台协程同时投递任务，导致 Robolectric NativeRuntime 的原生 `SDK 34 Main Thread` 卡在 native 层无法进入 JVM 安全点，`Test worker` park 等待形成死锁（`sample` 实测 VM Thread 持续停在 `SafepointSynchronize`）。
  - 新测试摄入合法真实 PDF 触发 `recognizeDocumentInBackground`，在 Robolectric JVM 内启动真实 ML Kit 原生后台线程，跨测试类驻留并与后续 NativeRuntime 任务争抢（另有 `MainViewModel.init` 的 `resumePendingRecognition` 也会触发同类后台识别）。
  - C2 JIT 代码在 NativeRuntime 下偶发无法进入安全点（纯 `-Xint` 解释模式验证 85/85 全过且无挂起）。
  对应修复已固化进仓库并写入 `AGENTS.md`：① 两个新测试类改用 `Dispatchers.setMain(UnconfinedTestDispatcher())` 等待协程结果（绝不调原生主 Looper `idle()`）；② `MedArchiveApp` 增加默认 `false` 的 `suppressBackgroundOcrForTest` 内部开关，仅由摄入真实 PDF 但不测 OCR 回写的两个新测试类在 `@Before/@After` 开启与复位（`ArchiveRepositoryIngestTest` 的后台 OCR 失败回写测试默认仍真实执行并通过）；③ `importPendingBatch` 拆出可直接 `suspend` await 的 `internal importPendingBatchNow`（沿用 `commitGroupPlanSession` 模式，`importingBatchIds` 防重入保持）；④ `app/build.gradle.kts` 的 `tasks.withType<Test>` 统一加 `jvmArgs("-Xint")`（仅作用于 JVM 单测，不进入 APK；任何人直接跑 `./gradlew :app:testDebugUnitTest` 或 CI 都默认免疫该 JIT 挂死）。固化后连续多轮全量与三时区 6 轮 `--rerun-tasks` 全部稳定通过，无一次挂死。

### 2. 压力与异常恢复硬指标

- **32 × 8 MiB（256 MiB）流式备份压力包**（`BackupStreamCodecTest.t20StreamCodecHandles32By8MiBStressPackageWithoutOomAndPreservesEveryByte`）：流式加密导出与流式解密恢复全部通过，逐文件字节与 SHA-256 完全一致，未发生 OOM。
- **JVM GCM 解密陷阱与根治**：实测 SunJCE `AES/GCM/NoPadding` 的 `Cipher.update()` 在解密时会把全部明文缓存在内部直到 `doFinal()`（256 MiB 包直接 OOM）。因此加密用 JCE GCM `update()` 流式写密文；解密用自研 `BackupArchiveCodec.GcmStreamDecryptor`（AES/CTR 初始计数器 `iv||2` + GHASH 认证，末尾 16B tag 用 `MessageDigest.isEqual` 比对通过后才解压到工作目录），已通过 NIST 向量、JCE 14 种长度随机交叉比对与 256 MiB 压力测试。格式与旧 `encode`/`decode` 字节版双向互通（加密包 `lma-portable-v2` 容器结构与 checksums 覆盖范围完全不变）。
- **异常恢复（T19）**：错误密码、截断包、篡改 checksum/哈希、声明长度超限与流式未知长度超限（`copyToFileBounded` 超限即停并删半成品）均提前拒绝；不破坏既有数据库、不覆盖已有原件、不留明文 `workDir`。生产源码 0 条日志输出，密码绝不进日志。
- **备份导入合并幂等（T18）**：`t18B20StreamBackupRestores20ItemsTwiceWithIdempotencyAndFieldFidelity` 验证 B20（甲 01–18、乙 19–20，前 15 归两次就诊、5 份待整理，含费用/用药/手动指标/改名）首次恢复与第二次恢复新增 0、用户改标题不被覆盖、逐件字节一致。

## 四、C01/C02 与 A01–A12 逐项执行明细

### 本轮发现并修复的真实缺陷（在资料包 `tasks.csv` 标「待验证」基础上新发现）

1. **T04 / A03 损坏 PDF 被当新件落库**：原 `readUriDownsampled` / `readStagedFileDownsampled` 只凭 MIME 或 `.pdf` 后缀直接生成 `PreparedFile`，损坏 PDF 会先作为 `added` 入库、随后 OCR 失败，导致 T04「3 新存 / 1 重复 / 1 冲突 / 1 失败」变成「4 新存 / 1 重复 / 1 冲突 / 0 失败」，且暂存批次源文件被当成功件删除。修复：预检 `pdfValidationError`（`%PDF-` 头 + PDFBox 可打开且页数 >0；`InvalidPasswordException` 视为加密有效件放行以支持后续密码解锁），纯损坏件预检返回 `null` 计入 `failed`（未读入），暂存批次源文件保留在 `pending_share` 供重试；同时给单文件导入加 `MAX_IMPORT_FILE_BYTES = 128 MiB` 有界读取（`readBytesBounded`），消除超大文件 `readBytes()` OOM 风险。`DocumentPipelineImportSafetyTest` 4 项测试覆盖纯垃圾、伪 `%PDF-` 头截断、真实 M20 PDF 原字节无损通过、密码保护与仅所有者密码加密 PDF 放行、有界读取边界。
2. **A07 混合结果多份仍走旧「多数票」单目标弹窗**：原只有纯成功卡进 `GroupPlanPreviewDialog`；`INGEST_ISSUE`（含重复/冲突/失败的多份）仍进 `BatchAttachConfirmDialog`（按最多日期/医院组合默认勾选的多数票逻辑，违背 A05 约束），且把多份「添加到就诊」文案写得与目标不符。修复：多份未关联新件统一显示主按钮 **`预览这 N 份分组`** 直接进 `GroupPlanPreviewDialog`，单份保留原目标选择器（取消选择器时结果弹窗可恢复）；删除 `BatchAttachConfirmDialog` 与死分支 `RootDialogKind.ROOT_BATCH`，`RootDialogKind` / `selectRootDialog` 收束为 **12 项**（`TenUxAndroidRulesTest` 同步锁定 12 项优先级全排列）。
3. **T03 / A03 多正式成员连续批次顺序与自动接续**：原 `refreshPendingShares` 在 `promptNewest` 时优先弹 **最新一批** `batches.last()`，且第一批入库结束后 `promptShareBatchId` 置空不再自动提示第二批；若第一批含失败保留件还会立刻重弹自己。修复：按 `(createdAtMillis, id)` 稳定排序，FIFO 提示最早未分配批次；已打开的批次提示不被新到批次抢占；从提示弹窗发起的分配在本批入库后按 `advanceFromBatchId` 自动接续下一批（从批次列表手动分配不抢开提示弹窗；跳过本批残留失败件，残留件保留供重试）；`PROMPT_BATCH` 弹窗文案写明 `第 x/y 批 · HH:mm 收到 · 共 N 份（只影响本批，不改首页家人）`；演示成员不能作为分配目标（`!it.isDemo` 前置拦截）。
4. **T12 合并原语旧快照覆盖与引用清理风险**：`mergeDocument` 在事务里用事务外读取的旧 `target` 全字段 `update()` 覆盖（并发改归属/改文件会被旧快照抹回），物理文件删除无引用计数保护。修复：`candidateWriteMutex` 串行化，事务内重新读取源与目标并校验 `storedFileName`/`encounterId`/`memberId` 与预读快照一致（不一致抛错整笔回滚），仅用事务内新快照 `curTarget.copy(...)` 更新；合并 PDF 落盘后用流式 `sha256Hex(finalFile)` 校验；物理旧文件仅在提交后且全库 `countByStoredFileName(...) == 0` 才删；`sourceFile` 与 `targetFile` 同名保护；跨成员/跨就诊拒绝、提交后重试幂等返回 `null`。补 `MergeAndPendingBatchSafetyTest` 4 项测试。

5. **单份保存卡改名框被后台 OCR 顶成“已修改”状态（模拟器实测抓出的真 bug）**：单份纯成功卡改名框初值用 `remember` 绑定首帧 `singleDoc.title`（常为「新保存的单据」），1–2 秒后后台 OCR 自动预填新标题并落库更新 `singleDoc.title`，输入框草稿仍是旧默认名，导致「保存名称」在用户未输入任何字的情况下自动亮起，误点还会把 OCR 新标题覆盖回旧名。修复：引入 `nameDirty`（仅用户 `onValueChange` 置 true），未脏时随 `singleDoc.title` 同步草稿，保存按钮条件加 `nameDirty`，保存成功后复位 `nameDirty=false`。模拟器首轮补测当场拦截该缺陷，修复后干净 8/8 全量通过。

### A01–A12 明细

| 编号 | 状态 | 本轮工作与验证结论 | 剩余限制 |
|---|---|---|---|
| C01 | 部分完成（代码/构建核查完成） | Android 无任何外部 AI 代码路径与配置项（grep 全源码 0 命中 `api key/openai/HttpURLConnection/okhttp/URLSession/WebSocket` 等）；生产源码 0 条 `Log`/`println`；正式包权限与清单已核查 | 正式渠道主体资质、正式签名 keystore、带历史外部 AI 配置的旧 iOS 升级对照属平台/真机范围 |
| C02 | 已完成 | `M20.zip` 原始字节入 `app/src/test/resources/fixtures/M20.zip`，`expected.csv` 入 `core/src/test/resources/fixtures/M20-expected.csv`；20 份 PDF 字节数与 SHA-256 逐件与 `expected.csv` 完全一致（`m20FixtureBytesAndSha256MatchExpectedCsvExactly`）；规则测试按 README 注入确定日期/医院 | 无 |
| A01 | 代码与自动化完成，正式渠道包待签 | applicationId/version/minSdk/targetSdk/DB v2 已记录；Room 1→2 迁移测试过；Release 包与基线 50296df（59）同临时密钥签名包同机覆盖升级成功 | 正式发行证书签名、正式渠道分发包覆盖安装需正式密钥后重测（禁止用不同签名 Debug 覆盖） |
| A02 | 已完成（模拟器与包级），无 GMS 真机待测 | 权限无相册/存储权限（Photo Picker + SAF）；权限拒绝卡主按钮「从相册选图导入」+ 取景态右下「相册选图」入口，选后复制到 `cache/scan_*.jpg` 走 `importScannedPages` 按原 `attachRequest` 归属入库；设置新增内联「隐私与数据说明」（4 条事实原地展开/收起不弹窗）；飞行模式+关 Wi-Fi/数据下离线保存秒级落库且 bundled 中文 ML Kit OCR 成功；模拟器验证拒绝相机与离线 OCR | 华为/荣耀无 GMS 低内存真机、锁屏/旋转在真机上的组合测试未执行 |
| A03 | 已完成 | `IngestBatchResult` 统一区分 added/existing/conflicts/failed；纯成功卡单份内联改名（`renameDocument`，60 字与空名校验，不改 `originalFilename` 与物理原件）+ 副文案精简 + 主按钮「添加到就诊」（多份「预览这 N 份分组」）+ 次级「稍后整理」；`INGEST_ISSUE` 顶部列出「本次新存 N 份」整行点开单窗口看原件；多份问题单直接进分组预览；损坏 PDF 预检拦截（见上）；目标失效回退与成员删除保护已有测试 + 新增调用方暂存源文件保留测试 | 微信客户端内实测投递未做（用等效暂存批次与 SAF 导入验证） |
| A04 | 现状核对达标 + 补 ViewModel 防连点测试 | `createManualEncounter(encounterId = formId)` 表单 ID 幂等、`submitManualVisit` CAS `saving/savedId` 防连点、取消不建记录、详情常驻「＋ 添加文件」（含待整理来源）均已存在；新增 `VisitSubmissionAndRenameSafetyTest`（连点与改日期重试只 1 条、成员删除后不产生孤儿就诊） | 真人 90 秒观察 B 未做 |
| A05 | 已完成 | 新增 `core/flow/BatchArchivePlanner.kt` 纯函数（`TargetSpec.Existing/NewGroup/Inbox`、`InboxReason`、`Plan`），只处理本批且属于该成员的 ID，同日同院唯一候选才自动命中、无合法日期留待整理不补今天、同日多科歧义不合并、晚到 OCR 不覆盖手调、同 `NewGroup.key` 合并；`BatchArchivePlannerTest` 8 项全过（含 M20 8+7+5、40 背景/他家人不混入、只勾 3 份、全不选不回退） | 无 |
| A06 | 已完成 | `ArchiveRepository.attachGroupsAtomically` 单 `withTransaction` 建全部目标并关联，同 target key 只建一次新就诊，跨组重复 ID/目标失效/跨成员整批回滚（含新建空就诊一并回滚）；`undoGroupAttach` 单事务逆序只撤本次实际新增关系，保留新建空就诊、原件、确认状态与预先关联，已转走跳过计数，中途失败回滚可重试；`ArchiveGroupAttachTest` 6 项故障注入/双击并发测试全过 | 无 |
| A07 | 已完成 | 新增 `GroupPlanScreens.kt` 单全屏 `Dialog`（内联看图/同次就诊/主列表互斥 `when` 切换，不叠 Dialog 不用 DropdownMenu）；会话与手调存 `MainViewModel.GroupPlanSession`（旋转不丢、提交前重查库与 `computePlanFor`、失败保留会话与 `explicitChoices`）；主按钮 `归档 N 份`（0 禁用）+ 全部不选禁用 + 「加到同一次就诊」「取消预览」；成功关闭会话并经根 `SnackbarHost` 发唯一一条 `Long` Snackbar（`preferRootHost=true` 防弹窗销毁后投递丢失）带整体撤销。模拟器实测旋转后手调不变、双击一次生效、撤销精确还原 | 物理真机视觉复核未另做 |
| A08 | 现状核对达标 + 回归全过 | `ReviewScreen` 内联 `ConflictReviewPane` 冲突解决只调 `resolve` + `saveDrafts(resolution=...)` 存草稿不确认指标（`ArchiveRepositoryDraftSaveResultTest` 锁定）；费用/用药/趋势/体检在次级位置、无新增必填；`ReviewDraftCoordinatorTest` 26 项与草稿单测全过；T12 合并原语已加固（见上） | 真机锁屏中断合并手工走查未做 |
| A09 | 现状核对 + 模拟器实测通过 | 组合搜索 `3月 血常规`、粘连词、医院简称、科室、原文件名命中与同家人隔离在 core 测试锁定；模拟器实测搜索查看原件不确认指标、返回关键词与结果保留、他家人同名不混入；未改现有精确日期断言 | 真人 30 秒观察 C 未做 |
| A10 | 已完成 | 新增 `core/flow/ShareSelectionVerifier.kt`；搜索页默认 0 选、按可见有序结果交集裁剪隐藏勾选并提示「已移除 N 份不在当前搜索结果中的选择」、切成员关预览清选择、`previewSnapshot` 冻结预览顺序与发送共用（反向勾选也按列表展示序）；发送前 `verifyLiveSelection` 重查库与原件可读性；`buildShareIntent` 同序写 `EXTRA_STREAM` 与 `ClipData` 并带读权限 flag（单测断言）；`stageOriginalsForShareWithDir` 失败只删本批目录（`ShareSelectionGuardTest` 2 项全过） | 外部测试接收 App 内字节核对与真人观察 D 未做 |
| A11 | 已完成 | `BackupArchiveCodec` 新增流式 `encodeToFile`/`decodeToDirectory`/`sha256Hex(file)`/`copyToFileBounded` 与 `GcmStreamDecryptor`；仓储 `exportBackupToFile`/`importBackupFromFile` 做原件 SHA 预检、声明长度+有界读取、磁盘空间预检、单事务合并写入与失败 `movedFiles` 清理；`MainViewModel` 导出（临时文件再 64KB 拷到 SAF 并校验拷贝字节数）与导入（声明长度预检 2 GiB 容器上限 + 有界拷贝）统一走流式入口，消除 `importBackup` `readBytes()` | 低内存真机峰值内存曲线与双机恢复未做 |
| A12 | 本环境可做的候选验收全部完成 | 全量三时区 543 次测试执行全绿、Debug/Release/Lint 构建过、签名 Release 覆盖升级与离线流程过、模拟器 8 大场景验证 | 正式签名候选冻结、两台跨品牌/低内存无 GMS 真机、4 项新用户任务 6 人观察、跨端互通待正式验收阶段执行 |

### 共用/跨端任务

- **C01**：见上表（Android 侧满足「首发无外部 AI 与未授权外发」；渠道上架资质属外部事项）。
- **X01 / T21**：**未执行**。本环境无双端正式候选真机组合；按方案要求「涉及备份互通宣传需额外通过 X01」，在双真机测试通过前不得对外宣称跨端互通已验证。

## 五、模拟器端到端实测明细（Debug 最终包 `app-debug.apk`）

模拟器：`lma_api34`（Android 14 / API 34 arm64，1080×2400），动画比例设为 0，截图存于本机 `/tmp/lma_smoke/v10_shots/`（全为合成或 M20 虚构样本画面，未提交入仓库，避免图片膨胀）。窗口数通过 `dumpsys window windows` 统计本包可见且 `isOnScreen=true` 窗口；数据断言通过 `run-as` 拉取真实 Room SQLite（含 WAL）用 SQL 校验。

1. **[PASS] T01 新用户无账号预设一键本人建档（模拟器真实包）**（场景耗时 12.4s）
   - members=[('本人', 0)]，无账号/验证码门槛，演示入口并列可达
2. **[PASS] A03 单份纯成功卡内联改名落库、不改原文件名与物理原件、稍后整理可关**（场景耗时 111.7s）
   - db title=M20-01-renamed, originalFilename=M20-01.pdf
3. **[PASS] T02/A02 拒绝相机后飞行模式从相册选图秒存原件+离线中文OCR成功+缓存清理**（场景耗时 57.6s）
   - 从点「完成(1)」到落库可见耗时 2.83s（不等待 OCR）；保存卡片出现=True；离线 OCR (isReady,engine,textLen,err)=(1, 'mlkit_chinese', 118, '')；新增临时 scan_ 残留=[]
4. **[PASS] T04/A03/A07 混合导入3新1旧1冲突1坏件精确分流、坏件不入库、已存行单窗看原件、问题单多份直接进分组预览**（场景耗时 208.4s）
   - summary=本人 · 已保存 3 份，已有 1 份，1 份未读入；另 1 份已在「乙」的档案中，未保存到本人；DB (新存,坏件,自身旧件sha行数,乙冲突sha行数)=(3, 0, 1, 1)；点已存行→「档案家人：本人」原件页且窗口数=1；mix2 预览这 2 份分组→归档预览（2 窗口）→取消后 0 归档且问题单不重弹
5. **[PASS] T03/A03 多成员连续暂存批次 FIFO 归属：先弹最早批「第 1/2 批」→分给甲→自动接续下批→分给乙、演示档案不出现且0入库、.tmp不混入、暂存文件清空**（场景耗时 44.1s）
   - 批次1标签「第 1/2 批 · 15:03 收到 · 共 1 份（只影响本批，不改首页家人）」→ 批次2自动接续标签「第 1/1 批 · 15:04 收到 · 共 2 份（只影响本批，不改首页家人）」；甲分得 1 份（7ecd334e）、乙分得 2 份、演示 0 份，暂存目录无残留
6. **[PASS] T08/T09/T11/A05-A07 分组预览全链路：全不选禁用/手调/旋转/内联看图/双击归档/Snackbar精确撤销（模拟器+SQL铁证）**（场景耗时 196.2s）
   - OCR自然线索初始分组摘要「已选 20 份 · 归档 15 份 · 暂留 5 份」→ 手调(去勾1份+首组改归3/18示例医院眼科)后「已选 19 份 · 归档 14 份 · 暂留 5 份」；旋转横屏后仍「已选 19 份 · 归档 14 份 · 暂留 5 份」；内联原件预览全程窗口数=2；双击提交主按钮「归档 14 份」→ 落库归档 14、待整理 6、就诊总数 2（原 1）、Snackbar「已添加 14 份 · 6 份待整理」单窗口显示；点撤销后 20 份全部回待整理，原已关联文件/指标确认状态/observations/40 背景件全部原样保留，61 份物理原件 0 丢失
7. **[PASS] T13/T15/T16/A09/A10 组合查找隔离与看原件返回保词不确认指标、A→B→A隐藏勾选剔除不复活、同名反向勾选按列表序预览与外发名唯一、取消保留勾选**（场景耗时 127.8s）
   - 甲下 s2tag 精确命中 2 份（乙同名不混入）；查看原件后返回关键词 s2tag 与 2 行结果保留且 confirmedIndices 未变；勾选 qalpha 后切到不相交 qbeta 出现「已移除 1 份不在当前搜索结果中的选择」且已选归零，切回 qalpha 不复活；反向勾选 2 份同名件预览按列表顺序展示「同名报告.pdf」「同名报告 (2).pdf」且属「所属家人：甲」，取消后仍保留已勾选 2 份
8. **[PASS] A02 设置内「隐私与数据说明」原地展开/收起且窗口数恒为 1**（场景耗时 32.7s）
   - 4 条隐私事实内联展示、不弹 Dialog，窗口数恒为 1

> **视觉走查补充观察（非阻塞）**：① 归档预览等全屏 `Dialog`（`decorFitsSystemWindows=false`）顶部系统状态栏区域透出底层暗色蒙层，时间/图标对比度略受影响，不影响内容与按钮操作，后续可将 Dialog 窗口状态栏背景设为透明或 `Surface` 延伸至状态栏底色提升精致度；② `导入结果` 弹窗明细区限高 `320.dp` 内部滚动，全部数量已在顶部摘要一次性写明，冲突/未读入清单向下滚动查看，不会漏看份数。

## 六、签名 Release 候选包实测（覆盖升级与离线）

- **[PASS] A01/A02/A12 Release 候选包静态核查：签名/版本/权限白名单/allowBackup/非调试包/内置中文模型**：versionCode=60 versionName=0.2.60 minSdk=26 targetSdk=34；候选与基线59签名一致(09b0f2b0fecfc376…，本机临时验证证书非渠道正式证书)；无 READ/WRITE_EXTERNAL_STORAGE、READ_MEDIA_*、QUERY_ALL_PACKAGES 权限；合并权限含 CAMERA/USE_BIOMETRIC/USE_FINGERPRINT/自身签名权限/ACCESS_NETWORK_STATE/INTERNET（后两项 ML Kit 传递）；allowBackup=false；包内 Hani 中文 OCR 模型文件 4 个，原生库 ABI=['arm64-v8a', 'armeabi-v7a', 'x86_64']
- **[PASS] T22/T24/A01/A02 签名 Release 基线59→候选60覆盖升级+离线重启保留数据/原件可读/离线继续导入/离线分组预览**：versionCode 59→60 同签名覆盖安装 Success；全程飞行模式+关WiFi/数据下：升级后本人成员与全部文件(1)保留、原件正常打开；离线继续导入 M20-03 变全部文件(2)；离线导入 3 份新件打开「归档预览 已选 3 份」（窗口数=2）并取消退出正常
- **[PASS] T22 Release 运行期被测 App 崩溃核查（与 uiautomator 工具自身崩溃区分）**：被测 App 进程 0 崩溃：系统 crash 缓冲中 com.cdcloud 包名/类名出现次数 = 0（实测断言通过）；缓冲内 4 条 FATAL 块经逐块栈顶归因全部属于 shell 测试工具自身（UiAutomationShellWrapper 重复注册 / AOSP AccessibilityNodeInfoDumper.childNafCheck 在 UI 变化时的 NPE），非被测应用崩溃

## 七、T01–T24 逐项验收结论与剩余限制（与 `checks-android-executed.csv` 一致）

| 用例 | 场景（方式） | 本轮结论 | 剩余限制 |
|---|---|---|---|
| T01 | 新用户开始（安卓 · 真机＋界面） | 部分通过（自动化+模拟器全过，真机/真人部分待测） | 需真机与 6 名新用户计时；微信路径未在微信客户端内实测（仅等效暂存/批次队列） |
| T02 | 相机与断网（安卓 · 真机） | 部分通过（自动化+模拟器全过，真机/真人部分待测） | 需真机（尤其无 GMS 低内存机）连拍 3 张及重启顺序人工核对；本次模拟器验证了拒相机后选图+离线 OCR+秒存 |
| T03 | 微信连续投递（安卓 · 真机＋仓储） | 部分通过（自动化+模拟器全过，真机/真人部分待测） | 未在微信客户端内连续投递与锁屏解锁实机操作；模拟器验证了等效暂存批次队列、FIFO、重启重读（单测）、演示隔离与失败件保留 |
| T04 | 混合结果（安卓 · 仓储＋界面） | 通过（自动化测试全过） | 真机观察 A 非必需（仓储+界面用例）；模拟器已验证混合结果卡与单窗原件查看 |
| T05 | 先拍再加（安卓 · 观察 A） | 部分通过（自动化+模拟器全过，真机/真人部分待测） | 方式要求观察 A（真人 90 秒计时 6 人样本未做） |
| T06 | 先记再加（安卓 · 观察 B） | 通过（自动化测试全过） | 方式要求观察 B（真人 90 秒计时 6 人样本未做） |
| T07 | 目标失效（安卓 · 故障注入） | 通过（自动化测试全过） | 仓储故障注入全过；未在真机上手工打开系统选择器时杀成员进程 |
| T08 | 20 份分组（安卓 · 仓储＋界面） | 部分通过（自动化+模拟器全过，真机/真人部分待测） | 双端界面与仓储自动化已过；真机视觉复核未另做 |
| T09 | 范围与歧义（安卓 · 规则＋界面） | 通过（自动化测试全过） | 规则与模拟器已过；真机界面抽验未另做 |
| T10 | 归档失败（安卓 · 故障注入） | 通过（自动化测试全过） | 仓储与 ViewModel 故障注入已过；真机未另做（非必需要求） |
| T11 | 整体撤销（安卓 · 仓储＋真机） | 部分通过（自动化+模拟器全过，真机/真人部分待测） | 方式要求真机：模拟器整体撤销+SQL 铁证已过，物理真机待复核 |
| T12 | 草稿与合并（安卓 · 仓储＋真机） | 通过（自动化测试全过） | 单测覆盖草稿冲突与合并；未在真机上做锁屏中断与合并重试手工走查（Android 当前 UI 无破坏性合并按钮，合并发送走只读副本） |
| T13 | 组合查找（安卓 · 观察 C） | 部分通过（自动化+模拟器全过，真机/真人部分待测） | 方式要求观察 C（真人 30 秒计时 6 人样本未做）；自动化与模拟器均过 |
| T14 | 日期来源（安卓 · 规则） | 通过（自动化三时区全过） | 纯规则测试，三时区全过，无真机遗留项 |
| T15 | 分享范围（安卓 · 界面＋真机） | 部分通过（自动化+模拟器全过，真机/真人部分待测） | 方式要求界面+真机：模拟器已过，物理真机未另做 |
| T16 | 分享取消重试（安卓 · 观察 D） | 部分通过（自动化+模拟器全过，真机/真人部分待测） | 方式要求观察 D（真人 60 秒计时 6 人样本与外部接收应用未做）：预览、顺序、唯一名、取消保留勾选已自动化与模拟器验证；真实拉起系统分享面板后对方接收字节未在模拟器外部 App 内逐一核对 |
| T17 | 分享失败清理（安卓 · 故障注入） | 通过（自动化测试全过） | 故障注入单测全过（含临时目录清理） |
| T18 | 真实恢复（安卓 · 双设备） | 部分通过（自动化与签名包模拟器验证全过，真机/正式签名渠道部分待测） | 方式要求双设备真机：B20 流式包两次幂等恢复单测全过，Android 签名包覆盖升级已过；两台独立真机互导未执行 |
| T19 | 异常恢复（安卓 · 故障注入） | 通过（自动化测试全过） | 故障注入单测全过；未做真机磁盘真实写满压力（单测覆盖空间预检/超限拦截逻辑） |
| T20 | 备份容量（安卓 · 真机压力） | 部分通过（自动化+模拟器全过，真机/真人部分待测） | 256 MiB 压力包 JVM 流式测试已过；低内存真机峰值内存曲线未测 |
| T21 | 备份互通（iOS → 安卓 · 双设备） | 未执行（需跨端双真机与正式包） | 需 iOS 与 Android 两台正式候选包真机双向互通（含 iOS 事项样本），本次未执行 |
| T21 | 备份互通（安卓 → iOS · 双设备） | 未执行（需跨端双真机与正式包） | 需 iOS 与 Android 两台正式候选包真机双向互通（含 iOS 事项样本），本次未执行 |
| T22 | 首发隐私（安卓 · 正式包核查） | 部分通过（自动化与签名包模拟器验证全过，真机/正式签名渠道部分待测） | 正式渠道签名包与历史 AI 配置升级样本未测（Android 本身无外部 AI 代码路径与配置项）；生物识别锁屏录入需真机；多任务快照遮挡需真机目视复核 |
| T23 | 保留功能（安卓 · 回归） | 部分通过（自动化+模拟器全过，真机/真人部分待测） | 单测回归已过；真机次级页面逐项视觉走查未另做 |
| T24 | 升级与可访问性（安卓 · 正式包真机） | 部分通过（自动化与签名包模拟器验证全过，真机/正式签名渠道部分待测） | 本地临时密钥 Release 59→60 覆盖升级与模拟器旋转已过；正式签名渠道包、AX5/TalkBack 读屏、小屏/键盘逐项人工走查未做 |

## 八、T22 隐私与权限核查清单（Android）

1. **外部 AI 与网络路径**：`app/src/main` 与 `core/src/main` grep 无任何 `HttpURLConnection`、`okhttp`、`Retrofit`、`java.net.URL`、`Socket` 调用，无任何 AI Key/模型服务商 SDK 或 AI 设置页；Android 侧外部 AI **根本不存在代码路径**（区别于 iOS 需要 `LaunchCapabilities` 冻结）。`MedArchiveApp.onCreate` 只做锁屏生命周期注册与本地种子指标初始化，无启动联网或第三方数据收集初始化。
2. **日志零泄露**：`app/src/main` 与 `core/src/main` 的 `android.util.Log`/`println` 调用为 **0 条**，密码、文件名、OCR 正文无任何写入 logcat 的代码路径。
3. **合并后 Release 权限**（`aapt dump permissions` 实测）：
   - 源码声明：`CAMERA`、`USE_BIOMETRIC`（系统依赖另带 `USE_FINGERPRINT` 兼容声明）。
   - 传递合并：应用自身签名的 `DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION`（AndroidX 动态广播保护，非普通权限），以及 ML Kit 组件清单合并带入的 `ACCESS_NETWORK_STATE` 与 `INTERNET`。
   - **无** `READ_EXTERNAL_STORAGE`、`WRITE_EXTERNAL_STORAGE`、`READ_MEDIA_IMAGES`、`READ_MEDIA_VIDEO`、`MANAGE_EXTERNAL_STORAGE`、`QUERY_ALL_PACKAGES`；图片选择走系统 Photo Picker（实测系统选择器顶部横幅 `This app can only access the photos you select`，进一步证明无需相册完整权限），文件选择走 SAF。
   - `INTERNET` 权限存在是 ML Kit 清单合并事实，但代码无任何网络上传调用；targetSdk 34 默认禁止明文 HTTP。内联「隐私与数据说明」如实写明「识别模型内置、断网可用、App 不会把病历内容发到网络」，未对权限做虚假声称。
4. **组件导出与备份防护**：`allowBackup="false"`（`0x0`），Release 非 debuggable；`ScanActivity` 与 `FileProvider` `exported=false`（模拟器实测绕过首页直接 `am start` 非导出 `ScanActivity` 且无 `attachRequest` 时，App 拒绝静默入库并提示未确认归属——防串号保护生效）；`MainActivity`（LAUNCHER 与备份包 `VIEW`）和 `ShareInboxActivity`（`SEND`/`SEND_MULTIPLE`/`VIEW`）按业务需要 `exported=true`；FileProvider 仅暴露 `files/documents/` 与 `cache/share_exports/`；`mlkitinitprovider` `exported=false`。
5. **锁屏与截屏**：`ScanActivity` 与 `GroupPlanPreviewDialog`（`SecureFlagPolicy.SecureOn`）在开启应用锁时设置 `FLAG_SECURE`；`MainActivity` 锁定时卸载所有业务 Dialog/BottomSheet 只显示解锁层；`AppLockManager` 行为已有测试与既有实现覆盖（生物识别录入与系统快照目视检查需真机）。

## 九、变更文件清单与提交建议（本轮未 commit/push）

### 修改的源码与测试文件（Android + AGENTS Android 段）

- `AGENTS.md`（**注意**：`AGENTS.md` 工作区同时含并行 iOS 会话追加的段落；若只提交本轮改动需用 `git add -p` 或先确认两边都要提交）
- `android/core/src/main/kotlin/com/cdcloud/medarchive/core/backup/BackupArchiveCodec.kt`
- `android/core/src/main/kotlin/com/cdcloud/medarchive/core/backup/OriginalPathResolver.kt`
- `android/core/src/main/kotlin/com/cdcloud/medarchive/core/flow/BatchArchivePlanner.kt`（新）
- `android/core/src/main/kotlin/com/cdcloud/medarchive/core/flow/ShareSelectionVerifier.kt`（新）
- `android/app/build.gradle.kts`（单测 `-Xint` 稳定配置）
- `android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt`
- `android/app/src/main/java/com/cdcloud/medarchive/MedArchiveApp.kt`
- `android/app/src/main/java/com/cdcloud/medarchive/capture/ScanActivity.kt`
- `android/app/src/main/java/com/cdcloud/medarchive/ocr/DocumentPipeline.kt`
- `android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt`
- `android/app/src/main/java/com/cdcloud/medarchive/data/Daos.kt`
- `android/app/src/main/java/com/cdcloud/medarchive/ui/AttachModels.kt`
- `android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt`
- `android/app/src/main/java/com/cdcloud/medarchive/ui/screens/AttachToVisitUI.kt`
- `android/app/src/main/java/com/cdcloud/medarchive/ui/screens/GroupPlanScreens.kt`（新）
- `android/app/src/main/java/com/cdcloud/medarchive/ui/screens/SearchScreen.kt`
- `android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ShareFilesUI.kt`
- `android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ToolsScreens.kt`

### 新增测试与夹具

- `android/core/src/test/kotlin/com/cdcloud/medarchive/core/BatchArchivePlannerTest.kt`（8 项）
- `android/core/src/test/kotlin/com/cdcloud/medarchive/core/ShareSelectionVerifierTest.kt`（3 项）
- `android/core/src/test/kotlin/com/cdcloud/medarchive/core/BackupStreamCodecTest.kt`（5 项，含 256 MiB 压力与 GCM 交叉验证）
- `android/core/src/test/resources/fixtures/M20-expected.csv`
- `android/app/src/test/resources/fixtures/M20.zip`
- `android/app/src/test/java/com/cdcloud/medarchive/data/ArchiveGroupAttachTest.kt`（6 项）
- `android/app/src/test/java/com/cdcloud/medarchive/data/ArchiveBackupStreamFlowTest.kt`（2 项）
- `android/app/src/test/java/com/cdcloud/medarchive/data/ShareSelectionGuardTest.kt`（2 项，含 ClipData 断言补强）
- `android/app/src/test/java/com/cdcloud/medarchive/data/VisitSubmissionAndRenameSafetyTest.kt`（4 项）
- `android/app/src/test/java/com/cdcloud/medarchive/ocr/DocumentPipelineImportSafetyTest.kt`（4 项）
- `android/app/src/test/java/com/cdcloud/medarchive/data/MergeAndPendingBatchSafetyTest.kt`（4 项）

修改的既有测试：`android/app/src/test/java/com/cdcloud/medarchive/ui/TenUxAndroidRulesTest.kt`（`RootDialogKind` 12 项契约同步）。

### 验收产物

- `docs/roadmap/v1.0/android-execution-report.md`（本报告）
- `docs/roadmap/v1.0/checks-android-executed.csv`（安卓逐项执行记录副本，原 `checks.csv` 未动）

> 提交时请按 `AGENTS.md` 多会话纪律只精确 `git add` 上述 Android 文件与本报告/CSV，勿用 `git add .` 带入 `ios/`、并行会话 `docs/reviews/` 或 `docs/roadmap/` 下用户放入的原始资料包文件。
