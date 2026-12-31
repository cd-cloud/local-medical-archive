# iOS 1.0 资料包开发与验收实施报告（`MedArchive-1.0-kit.zip`）

- 对应任务：`C01`、`C02` 与 `I01–I10`（任务详情见用户资料包 `docs/roadmap/v1.0/ios.md`；用户原文件 `docs/roadmap/` 与 `docs/reviews/` 未改动）
- 基线提交：`50296dfa4e5797e0a7d1b446be49c0d47b37e307`（资料包指定基线为 `50296dfa4e5797e0a7d1b446be49c0d47b37e307`，本轮改动基于该提交本地工作区，**未 commit、未 push**）
- 版本与构建号：主程序 `0.2.88 (102)`（`com.cdcloud.localmedicalarchive`）与分享扩展 `0.2.88 (102)`（`com.cdcloud.localmedicalarchive.share`），测试 target 保持 `1.0 (1)`，本轮未递增版本号
- 日期：2026-12-31；工具链：Xcode 27.2（27B52）、Swift 6.0（`SWIFT_VERSION = 6.0`）、部署目标 `IPHONEOS_DEPLOYMENT_TARGET = 17.0`
- App Group：源码与 entitlements 均为 `group.com.cdcloud.localmedicalarchive`（主程序与扩展 `.entitlements` 一致）。模拟器构建 ad-hoc 签名（`TeamIdentifier=not set`）链接 `*-Simulated.xcent` 含 `FAKETEAMID` 与该 App Group；无 Team 非模拟器 `.xcent` 被 ad-hoc 签名剥离为空，故真机签名需配置 Team 与描述文件

## 0. 放行边界与必须如实区分的事项（先读这一节）

1. **真机签名与物理设备测试受阻（BLOCKED，未伪造通过）**：本机 `security find-identity -v -p codesigning` 返回 **0 valid identities**（0 张签名证书），`project.pbxproj` `DEVELOPMENT_TEAM = ""`，本轮检查时 `devicectl` 未确认到已连接可用的物理 iPhone（输出含连接标记=True）。因此：
   - **未执行**：真机签名安装、真机微信客户端连续分享投递与锁屏中断、真机飞行模式与相机权限拒绝后授权连拍重启、真机按电源键锁屏/多任务快照实机检查、上一签名包覆盖安装与离线重启真机、两台物理手机互传备份恢复、低内存物理真机压力测试、VoiceOver 实人听读、签名测试包真机接收分享文件。
   - 这些项在 `docs/v1.0/ios-checks.csv` 中一律标为 `未执行` 或 `部分验证`（模拟器/仓储已证部分明确写出，真机未测部分绝不打勾）。
2. **6 名真人 × A/B/C/D 每项 5/6 线下观察未执行**：本报告中的 A/B/C/D 计时全部来自 XCUITest **自动化模拟走查（非真人观察）**，不作为「5/6 人无提示完成」放行依据；任务 D 在模拟器内验证到「预检取消保留勾选 + 重新预览生成 2 份唯一外发名副本 + 系统分享面板成功拉起且取消后勾选保留」，**外部测试接收端实际接收并打开两份文件**属真机/线下环节，未在模拟器跨 App 伪造。
3. **跨端互通（T21/X01）未执行、不纳入宣传**：备份数据格式未改（JSON `lma-portable-v1`、加密容器 `lma-portable-v2` 兼容），但本轮未做 iOS 与 Android 正式候选包双向真机互恢复，对外不得宣传无损互通。
4. **未触碰用户资料与并行会话文件**：`docs/roadmap/`、`docs/reviews/` 未改；工作区并行安卓会话改动的 `android/` 文件未改；本轮所有新增文档均在 `docs/v1.0/`。

## 1. 总体测试与构建结果（数字现场从结果包与日志提取）

### 1.1 核心脚本与共享资源门禁

- `bash scripts/verify_ios_core.sh`：exit=0，`56/56 checks passed (macOS core logic only)`（新增 `LAUNCH-CAP-01` 锁定首发外部 AI 关闭）
- `bash scripts/sync_shared_resources.sh --check`：exit=0，shared/ 与 iOS 资源、测试契约夹具及兜底词典完全一致
- `bash scripts/sync_android_resources.sh --check`：exit=0，shared/ 与 Android :core / :app 资源完全一致

### 1.2 单测（按 `ci.yml` 四组原样参数 `test-without-building` 执行，`assert_xcode_tests_executed.py` 全过）

| 分组 | 结果包路径 | total | executed | passed | failed | skipped | 累计测试耗时 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 单测 core 组（解析/金额/ZIP 编解码，跳过 32×8MiB 重压） | `/tmp/lma-v1-artifacts/ci-unit-core.xcresult` | 17 | 17 | 17 | 0 | 0 | 0.3s |
| 单测 data 组（其余全部 SwiftData/搜索/核对/归档/备份套件） | `/tmp/lma-v1-artifacts/ci-unit-data.xcresult` | 363 | 362 | 362 | 0 | 1 | 12588.3s |
| 单测 OCR 集成组（Vision/PDF） | `/tmp/lma-v1-artifacts/ci-unit-ocr.xcresult` | 2 | 2 | 2 | 0 | 0 | 1.2s |
| 单测 large-backup 组（32×8MiB 加密包往返） | `/tmp/lma-v1-artifacts/ci-large-backup.xcresult` | 1 | 1 | 1 | 0 | 0 | 13.0s |

- 四组非重叠并集：distinct `nodeIdentifier` **383** 项，去重后 Passed **382** 项、去重 Failed **0** 项、去重 Skipped **1** 项。
- 跳过名单与原因：`BackupAndShareTests/importsLiveDesktopExportedBackupWhenProvided()` —— 需要外部桌面实时导出文件 `Fixtures/live-desktop-audit.lma-backup`，基线 `50296df` 即按设计跳过。
- T14 三时区独立进程实测（均经 `assert_xcode_tests_executed.py --min 1 --require-passed-name ...` 核对）：
  - `SIMCTL_CHILD_TZ=UTC`：`1/1` 通过，耗时 0.05s
  - `SIMCTL_CHILD_TZ=Asia/Shanghai`：`1/1` 通过，耗时 0.04s
  - `SIMCTL_CHILD_TZ=America/Los_Angeles`：`1/1` 通过，耗时 0.04s

### 1.3 UI 测试（全量 + SE 小屏/大字/深色批次 + 宿主编排补测，跨结果包按 `nodeIdentifier` 精确去重）

| 批次 | 结果包路径 | total | executed | passed | failed | skipped | 累计测试耗时 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 全量 UI（009FD629，串行干净前置） | `/tmp/lma-v1-artifacts/full-ui-final.xcresult` | 160 | 152 | 151 | 1 | 8 | 4133.6s |
| 自包含与改动用例预检（009FD629，最终包预检） | `/tmp/lma-v1-artifacts/ui-selfcontained-preflight.xcresult` | 10 | 10 | 10 | 0 | 0 | 302.0s |
| SE 小屏/大字/深色批次（最终二进制复跑，SE 375×667） | `/tmp/lma-v1-artifacts/ui-se-final.xcresult` | 17 | 17 | 17 | 0 | 0 | 553.0s |
| host-uat-save10s.xcresult | `/tmp/lma-v1-artifacts/host-uat-save10s.xcresult` | 1 | 1 | 1 | 0 | 0 | 19.1s |
| host-uat-batch20.xcresult | `/tmp/lma-v1-artifacts/host-uat-batch20.xcresult` | 1 | 1 | 1 | 0 | 0 | 46.6s |
| host-phaseA.xcresult | `/tmp/lma-v1-artifacts/host-phaseA.xcresult` | 1 | 1 | 1 | 0 | 0 | 26.2s |
| host-phaseB.xcresult | `/tmp/lma-v1-artifacts/host-phaseB.xcresult` | 1 | 1 | 1 | 0 | 0 | 53.3s |
| xdev-a-source.xcresult | `/tmp/lma-v1-artifacts/xdev-a-source.xcresult` | 1 | 1 | 1 | 0 | 0 | 28.4s |
| xdev-b1-restore.xcresult | `/tmp/lma-v1-artifacts/xdev-b1-restore.xcresult` | 1 | 1 | 1 | 0 | 0 | 49.1s |
| xdev-b2-repeat.xcresult | `/tmp/lma-v1-artifacts/xdev-b2-repeat.xcresult` | 1 | 1 | 1 | 0 | 0 | 38.5s |
| uipicker-pdf.xcresult | `/tmp/lma-v1-artifacts/uipicker-pdf.xcresult` | 1 | 1 | 1 | 0 | 0 | 21.2s |
| uipicker-restore.xcresult | `/tmp/lma-v1-artifacts/uipicker-restore.xcresult` | 1 | 1 | 1 | 0 | 0 | 58.4s |

- 全量 `MedArchiveUITests`（`full-ui-final.xcresult`）：`total=160`，`executed=152`，`passed=151`，`failed=1`，`skipped=8`。
  - 全量中的跳过项：`testCleanReinstallRestorePhaseBImportAndVerify, testUATBatch20MixedDocumentsGroupAndFind, testUATSaveWithin10SecondsAndImmediateFindWithoutOCR, testV10FilePickerFromDetailImportsRealPDF, testV10FilePickerRestoreB20OnFreshSimulator, testV10B20CrossDeviceDestEmptyRestoreAndSummary, testV10B20CrossDeviceDestWrongPasswordAndSecondRestoreZeroNew, testV10B20CrossDeviceSourceExportAndSummary`（宿主专属样本用例、跨机/文件选择器宿主门控用例按设计 `XCTSkip`）。
  - 其中已通过宿主专项补测在同一最终源码构建二进制上实际 Passed 覆盖的跳过项数：**8 / 8**；仍未被任何结果包 Passed 覆盖的跳过项：**[]**。
- **目标全量 UI 去重覆盖（以 `full-ui-final` 中出现的全部 `nodeIdentifier` 为目标集 160 项）**：
  - `expected = 160`，`passedCovered = 160`，`missing = []`。
- 全量中 CI 指定的 4 个 `--require-passed-name` 门槛用例：
  - `testCaptureTopEntriesAndManualSaveOpensDetailWithAddFiles`：Passed（25.03s）
  - `testMixedBatch20OneClickClusterArchiveAndOverallUndo`：Passed（28.55s）
  - `testReportSixSearchQueriesDirectOpenMemberIsolationAndReturnKeepsQuery`：Passed（64.50s）
  - `testMultiShareSelectionPreviewCancelRetryAndUnreadableBlock`：Passed（26.62s）
- 全量运行前后被测二进制 SHA-256 一致：`True`（Debug 可执行、`MedArchive.debug.dylib`、UITests 包三者比对；明细 `full-ui-binary-sha-before.txt` / `full-ui-binary-sha-after.txt`）。
- 全量 `assert_xcode_tests_executed.py` 单次全量结果：脚本**如实报错 1 个失败项** `testOnboardingDemoSwitchMemberCardAndConditionTagNavigation`（`MedArchiveUITests.swift:734`）。根因：该用例断言设置页存在旧 `AI 辅助识别` 行的状态文案 `未开启（可选）`；首发冻结外部 AI 隐藏该行后此文案消失（属我们漏改的另一处测试旧断言，非 App 功能缺陷）。
- 修正测试断言（改为断言 `未开启（可选）` 不存在）后单独复跑该用例：**Passed（22.34s）**，结果包 `/tmp/lma-v1-artifacts/ui-onboarding-retest.xcresult`；复测时 `MedArchive` 与 `MedArchive.debug.dylib` 的 SHA-256 与上表全量运行时**逐字节相同**（证明只改测试断言、未改 App 二进制）。加上其余 8 个全量跳过项的宿主专项补测全部 Passed，得到上面 `expected=160, passedCovered=160, missing=[]`、`uncoveredSkips=[]` 的跨结果包同二进制去重覆盖。

#### 宿主专项补测实测量化指标（同一最终 App 二进制）
- `[UAT-METRIC] scenario=save10s coldLaunchToSavedConfirmSeconds=2.924 budget=10.0`
- `[UAT-METRIC] scenario=immediateFindBeforeOCR findAndOpenOriginalSeconds=6.808 budget=20.0 userTaps=3`
- `[UAT-METRIC] scenario=batch20Import coldLaunchToSavedConfirmSeconds=3.055`
- `[UAT-METRIC] scenario=batch20GroupArchive actionTaps=2 elapsedSeconds=20.307 budgetSeconds=120.0`
- `[UAT-METRIC] batch20SearchSugarFound=true`

#### T22 模拟器统一运行日志扫描（运行/恢复/导入测试期间）
- 扫描日志行数：`11522135`；测试中使用过的全部密码串命中数：**0**；带文件名/扩展名的 App print 标记行数：**0**。明细 `t22-log-audit.json`。

### 1.4 Release 严格编译与产物核查

- 命令：`xcodebuild build -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO SWIFT_TREAT_WARNINGS_AS_ERRORS=YES`
- 结果：`BUILD SUCCEEDED = True`，Swift 编译告警数（剔除 AppIntents 元数据工具提示）= **0**；日志 `/tmp/lma-v1-artifacts/final-release-strict.log`。
- 产物核查：`Release-iphoneos/MedArchive.app` 内嵌 `PlugIns/MedArchiveShare.appex`；主/扩 `CFBundleShortVersionString=0.2.88`、`CFBundleVersion=102`；`ITSAppUsesNonExemptEncryption=false`；主程序 `LSApplicationQueriesSchemes` 只剩 `weixin`（`kimi/chatgpt/doubao/deepseek` 均已移除）；`PrivacyInfo.xcprivacy` 主/扩均 `NSPrivacyTracking=false`、`NSPrivacyCollectedDataTypes=[]`。

## 2. C01 / C02 共用任务交付

- **C01 范围与能力冻结**：
  - 单点配置 `ios/MedArchive/Services/AppConfig.swift` 中 `LaunchCapabilities`（`externalAIEnabled=false`、`cloudSyncEnabled=false`、`familyCollaborationEnabled=false`、`membershipEnabled=false`、`adsEnabled=false`，Debug/Release 无差异）；`AppConfig.externalAIEnabled` 同步只读。
  - 一页范围表与渠道已确认/待确认表见 **`docs/v1.0/c01-scope-and-channels.md`**。结论：主体类目书面答复、正式 Team 签名与描述文件、公开隐私/支持页与备案适用性均未落实，**不具备公开提审条件**。
- **C02 固定测试场景与样本**：
  - 资料包 `M20.zip` 的 20 份 PDF 与 `expected.csv` 已放入 `ios/MedArchiveTests/Fixtures/M20/`，20 份 SHA-256、字节数与 `expected.csv` 100% 一致（单测 `c02ManifestByteCountSHA256PDFPagesAndTextParserAllMatch` 锁定），且 PDF 文本层含各自标记、医院、日期与编号；规则测试按 README 注入确定日期/医院。
  - `M20FixtureSupport.swift` 统一构造 M20（含 40 份旧背景、预先关联件、确认/忽略下标）、B20（在恢复测试中按成员与补数据生成）、S2/同名/不相交检索样本与故障注入输入；演示成员/旧库样本单独隔离，不含真实病历。

## 3. I01–I10 逐项实施与验证记录

### I01 重建可安装的 iOS 基线（P0 回归）
- 基线实测（`50296df` 未改动源码时）：`build-for-testing` 成功（40s）；全量 `MedArchiveTests` 基线结果 `total=361, executed=360, passed=360, skipped=1（importsLiveDesktopExportedBackupWhenProvided 外部桌面样本）, failed=0`（`/tmp/lma-v1-artifacts/baseline-unit.xcresult`）；基线 UI 门槛 3 个已匹配过滤器全部通过（`/tmp/lma-v1-artifacts/baseline-ui-gate.xcresult`，第 4 个类名过滤写错已在最终全量中覆盖）。
- 最终二进制重建与签名/版本/App Group：Debug `build-for-testing` 成功；主/扩版本均 `0.2.88 (102)`、App Group `group.com.cdcloud.localmedicalarchive`；模拟器 ad-hoc 签名，真机证书 0 张（如实记录）。
- 最终结果与执行数见第 1 节全部表格；所有指定门槛用例经 `scripts/assert_xcode_tests_executed.py` 核验。
- 剩余限制：签名真机安装、微信真实客户端接收、T24 覆盖升级真机项因 0 证书保留 `BLOCKED`/`NOT_VERIFIED`。

### I02 关闭外部 AI 并核对隐私边界（P0 调整）
- 开发动作（前后差异）：原代码外部 AI 仅靠用户开关默认关闭，存在多处入口与旧配置/自动重读/免 Key 接力/深链残留风险。改为 `LaunchCapabilities.externalAIEnabled=false` 单点冻结，四层强制：
  1. 服务边界：`AIService` 默认 `externalAIAllowed=false`，所有网络方法与内层 `chatJSON` 抛 `AIConfigError.launchCapabilityDisabled`；`AISettingsStore.isAPIReady` 恒 false；`ExternalAIBridgeService.installedApps/open` 关闭；`ExternalAIAssistSheet` 复制/分享/导入 guard。
  2. 路由：`RootTabView.morePath` 自动剔除 `.aiOrganize/.aiSettings/.externalAIHandoffGuide` 且目标页条件渲染；`OpenURLRouting` 全部 `lmaarchive://` 只进待整理/收件箱；删除未使用的 `-UITestAIPasteJSON` 桥。
  3. 入口/任务：设置页移除 `AI 辅助识别` 行；`ai_reread_button` 条件关闭；`maybeAutoRunAI/runAIExtraction/startBatch/openExternalAI` guard；`Info.plist` 移除 4 个 AI App 查询 scheme。
  4. 文案与日志：隐私锁 footer 与新手指引欢迎页去掉「使用外部 AI 时发送文本」；清理 `print` 中的成员名/路径/error 详情；单测静态扫描全 App `print` 无敏感字段、`URLSession` 仅在 `AIService.swift`、备份三文件零 `print`。
- 验证：`i02ExternalAIFrozenAcrossLegacyDefaultsServiceBoundaryRoutesAndBridge`（含开启过 AI 的旧配置 + 对照组证明网络层差异）、`testEditEncounterDateToggleAndAISettingsDeepLink`（启动参数模拟旧配置开启 + `lmaarchive://ai-settings` 深链，均无 AI 页与 `ai_reread_button`）、本地规则/OCR/搜索/分享回归通过。
- 锁屏遮罩：`AppLockPrivacyUITests` 在全量 UI 执行（全量结果包统计见第 1 节；其失败日志打印 `debugDescription` 已清理为只打状态码）。

### I03 快速建就诊，直达添加文件（P1 回归）
- 现状核对与修复：`EncounterEditSheet` 已有同容器 `manualVisitInSheet` 切换、`guard !saved` + `.disabled(saved)`、`onSavedEncounter` 与 `onDone` 二选一、取消走 `onCancel` 不落库、失败 `Persistence.update` 回滚保留输入；走查发现**真问题**：`EncounterDetailView` 高亮定位用双 `asyncAfter [0.15, 0.45]` `scrollTo(.center)` 把摘要卡滚出屏外（`encounter_add_files_button` `exists=false`）且把行甩到 y≈51 落在导航栏下误点。
  - 修复：摘要卡加 `.id("encounter_summary_section_top")`，转场稳定 350ms 后单次定位，前 6 行（`firstIndex <= 5`）滚到摘要卡顶部保住「加文件」首屏可点，第 7 行起深位才居中定位；并将 `summaryActionButtons` 移到标题/元数据头块之后、诊断/检查长文本行之前（解决 SE AX3 下主操作按钮被挤出物化区）。
- 验证：`testV10T06DoubleTapSaveOneEncounterCancelNoneAndDetailAddFile`（`doubleTap` 后只 1 条、取消 0 条、详情直接加文件并打开原件）、`testCaptureTopEntriesAndManualSaveOpensDetailWithAddFiles`、自动化 B 内部计时（见第 4 节表）。

### I04 收件、拍照与保存状态统一（P0 调整）
- 核对与修复：
  - 分享扩展本来就只写 App Group 暂存由主 App 入库，文案有「已存入/正在保存到档案」歧义 → 改为「正在接收文件…」「已接收 N 份」「已接收 X 份，Y 份未接收」与「尚未归档，回到 App 完成保存与归档」，保留锁定的 `打开 App 保存归档` 按钮。
  - 损坏 PDF 缺口：`prepareSingleImportOutput` 原先 `.pdf` 不校验格式，损坏 PDF 会进新存 → 新增 `ImportPayloadValidator`（PDF 头+PDFKit 可开+`isLocked||pageCount>0`，加密未解锁可入）放在 UI 导入准备边界与扩展写入前；底层 `drain` 保持原仓储契约。
  - 连续批次同秒交错隐患：原 `createdAt` 秒级 ISO 字符串，同秒两批 `seq=0,1` 会交错 → 扩展 `MonotonicStampClock` 毫秒严格递增 + `drain` 按解析日期 `(date, seq, id)` 排序。
  - 退出提交改名失败仍关页 → `commitTitleDrafts` 改为单事务原子提交（失败恢复内存旧标题），完成/X 与 bottomBar 各提交动作均 `guard commitTitleDrafts()` 留页重试。
- 验证：T03/T04/T07 单测（见 `ios-checks.csv` 引用项），`testWeChatSharedInboxBatchLandsOnRenameArchiveSheetNotReview`、`testSavedConfirmation...` 全量 UI 回归，宿主专项 `testV10FilePickerFromDetailImportsRealPDF` 真实系统文件选择器导入 PDF 直达详情。未选正式成员只暂存与查看已有件不重归档由 `drain` 守卫与 `onOpenDuplicate` 纯查看逻辑保证。

### I05 校准分组预览与多组撤销（P0 回归）
- 复用 `ReviewArchivePlanner`、`buildClusterPlan` 与 `attachGroupsAtomically`（未另造分组流程），新增默认 nil 的 `beforeGroupWrite` 测试钩子；确认入口只用 `confirm_cluster_plan_button` 且不确认指标。
- M20 单测全矩阵（`V10M20ArchiveFlowTests`）覆盖 T08–T11：预览零写/放弃零归档、确认 15 写 5 留 1 新就诊、防重入与二次调用幂等、只处理所选 3 份/晚到 OCR 不改手选/同日双科室歧义/40 旧件不动、第 2 组写失败与提交前移走文件整笔回滚保留并发修改可重试、撤销 15/转走 1 撤 14/撤销写失败整笔回滚重试/详情「从这次看病移出」。
- UI：`testMixedBatch20OneClickClusterArchiveAndOverallUndo` 与 A 任务走查通过；`EncounterDetailView` 本身已有左滑「从这次看病移出」（`detachDocumentFromEncounter`）撤销后仍可移出。

### I06 保护草稿与原件，减弱附加项（P0 回归）
- 新增 `willResignActiveNotification` → `saveDraftsOnBackground` 单事务静默落草稿（锁屏/退后台即触发，不再等 sheet `onDisappear`）；`hasUnsavedUserCandidateDrafts` 只比对用户锁定项，晚到 OCR `isReady` 重载在有未落库手改草稿时跳过重载；失败恢复内存字段并保留草稿供重试。
- 保留次级入口与 T23：详情只留 `加文件`/`记费用` 主按钮，既有用药行仍可编辑持久化、既有费用/指标/体检次级入口可查可编辑。新增 `testV10T23RetainedFeaturesEditableAndPersistent` 验证。
- 合并原子化与撤销重试沿用 `e37b819` 已落地的 `MergeAtomicityAndUndoRetryTests`（全量单测通过）。

### I07 复诊检索与阅读连续性（P1 回归）
- `GlobalSearchView.selectMember` 关闭旧查看器/核对/编辑弹窗并清空相关引用，结果子树按成员 `.id` 重建无旧文件/勾选/缩略图残留（保留关键词与筛选的既有契约）。
- 新增 `testV10T15SearchShareSelectionPruneNoResurrectionAndMemberSwitchResets`（搜索侧）与 `t13CombinationSearch...`（仓储/引擎隔离）、`testV10WalkthroughTaskC...`（相似同名血常规中区分医院，返回保留关键词）与 T14 三时区测试。

### I08 发送前校验选择范围与原件（P0 调整）
- 新增 `ShareSelectionPruning`（只在稳定快照裁剪并 toast，加载中不动、放宽不复活）并在 `GlobalSearchMemberResults` 两个 `.onChange` 接线。
- 新增 `SharePrecheck` 冻结快照与双重复查（构建前 + 拉起系统面板前），预览行与份数也改从冻结快照渲染，彻底消除原 `docs` 过滤已删项导致的「预览后暗中少发」；外发项用冻结标题与文件名；跨成员混选阻止。单份查看器 `prepareShare` 增加删除/原件变化预检与回写前复查；临时写出拆为 `prepareBatchCore` 便于写入失败注入，原 `prepareBatchFromStore` 签名不变。
- 验证：`SharePrecheck` 单测（改标题/归属/成员/删除/对调顺序全部拦截，T17 三种失败只清本批不动先前批次和原件）+ T15 UI + 既有 `testMultiShareSelectionPreviewCancelRetryAndUnreadableBlock` + D 走查。

### I09 验证旧库与换机恢复（P0 回归）
- 数据格式未改（`lma-portable-v1` / `lma-portable-v2`）。`importBackupWithReport` 增加可选 `limits`（默认 `.default` 不变）透传 v1/v2 流式解码与入口/提交前 `Task.checkCancellation()`。
- `focusMemberWithRestoredDocumentsIfNeeded` 优化为当前家人为空时切到**恢复单据最多**的非演示成员（并列按创建时间）——双机实测中原逻辑在「甲 18 份、乙 2 份」时因同秒时间戳平局落到了只有 2 份附页的「乙」；已补单测 `i09RestoreAutoFocusPrefersMemberWithMostRestoredDocuments`。
- B20 双机实测：源设备 A（`009FD629`）持久磁盘库导出加密包（72KB），拷入全新第二台模拟器 B（`16862FA5-0769-4903-9AF5-5EF26B0E9100`）经真实密码弹窗恢复：20 件 `diskSHA256 == sha256` 且与源逐字节一致、成员/就诊/费用/用药/手输指标/事项/确认下标/改名一致，二次恢复新增 0；错密码后 20 份不变再重试新增 0；三份摘要跨机归一化比对全部相等（20 件清单：`docs/v1.0/b20-cross-device-originals.csv`）。
- 系统文件选择器实测：在全新第三台模拟器（`F2B13D83-F173-4AA3-985D-9ABDA467F4DB`）通过真实 `.fileImporter` → 系统 Files「我的 iPhone」选 `b20_cross.lma-backup` → 输密码 → 提示新增 20 份、存储卡 `已存 20 份文件`（`uipicker-restore.xcresult`）。注意 iOS 27 文件选择器网格模式需「点行勾选 → 点右上角『打开』确认」，自动化辅助已按此真实交互编写。
- 旧包与异常矩阵：桌面 v1 `data.enc` 加密包（`cross-platform-2026`）与无密码包往返可读、V1 基线 sqlite 迁移无损；T19 七类故障矩阵全部保留原库、不留半成品且正确包重试成功；`lma_last_backup_export_at` 经 `BackupExportShareTracker` 只在 `completed && error==nil` 更新（UI 取消系统分享保持「还没备份过」既有用例全量通过）。

### I10 候选包放行（P0 验收）
- **模拟器与构建侧放行项**：小屏 SE（375×667）+ 常规机 iPhone 17（两种尺寸），大字 AX1/AX3/AX5、深色、键盘展开组合，Release 严格零告警编译，CI 门槛用例与执行数校验，外部 AI 冻结后隐私边界——均已在模拟器侧通过（具体计数见第 1 节）。
- A/B/C/D 自动化计时（**自动化模拟，非 6 名真人观察**）：

| 任务 | 预算 | 自动化内部计时 | 来源日志 | 自动化覆盖到的终点 |
| --- | ---: | ---: | --- | --- |
| A 先拍后归档（放 3 份到 3 月眼科已有就诊） | 90s | 14.02s | full-ui-final.log | 归到目标眼科就诊详情（原有+新增文件数正确）、重开原件、撤销横幅可见 |
| B 先记后加（记一次就诊放 PDF） | 90s | 13.52s | full-ui-final.log | 新增恰好 1 次就诊、PDF 落该次详情；真实 Files 导入 PDF 另测通过 |
| C 复诊找回（妈妈 3 月血常规） | 30s | 9.73s | full-ui-final.log | 相似同名结果中选对家人和医院、不混入乙/爸爸、打开原件返回保留关键词 |
| D 分享前反悔（选 2 份先取消再发） | 60s | 17.15s | full-ui-final.log | 预览 2 份唯一文件名、取消保留勾选、系统面板拉起且无少发、再取消仍保留勾选 |

- **仍属放行阻断（不得绕过）**：① 真机签名包与正式 Team 配置（本机 0 证书）；② 每端 6 名新用户线下无提示观察（每项 5/6，A/B 顺序对半轮换、48 小时回访），测试员不得提交真实病历；③ 真机接收端实际收到 D 的两份文件并打开核对；④ T01/T02/T03/T11/T12/T24 等真机专属场景与 1500 件/跨机恢复的真机复核（1500 件模拟器真清库恢复补测结果见第 1.3 节与下文）；⑤ 主体类目书面答复、公开隐私/支持页、备案适用性与商店素材。
- 1500 件模拟器真清库恢复（`PhaseA` 导出 → 真卸载重装 → `PhaseB` 密码恢复）宿主补测：通过，`{"documents": 1500, "encounters": 300, "expenses": 300, "observations": 0, "medications": 100, "collections": 5, "all_equal_after_clean_reinstall": true}`（`diskSHA256` 逐件实测一致，日期按上海本地日历日比对）。

## 4. T20 容量与峰值记录摘要

- 实测日志提取（`ci-unit-data.log`）：
- `B20 restore peakDeltaMB=8.00`
- `32x8MiB(256MB) stream exportPeakDeltaMB=594.5 importPeakDeltaMB=512.5`
- 说明：流式外层 `openStreaming` 当前会先把外层 `payload.enc` 读入内存做 AES-GCM 一次性解密得到内层 ZIP `clear` Data（约 256MB）再写临时文件并 mmap 分件读取，因此 256MB 包恢复峰值物理内存增量约 500MB 量级，仍低于 700MB 预算且全程未降默认上限；真机低内存机型压力测试仍需真机复核后再放行 T20。

## 5. 交付物索引

- 逐用例验收表（25 行 iOS 相关项，保留 kit 原准备/步骤/通过条件列）：`docs/v1.0/ios-checks.csv`（所有标「通过/部分验证」的引用用例均已由脚本在结果包中核实 `Passed` 才写出）
- C01 范围与渠道一页表：`docs/v1.0/c01-scope-and-channels.md`
- B20 跨机恢复 20 件原件 SHA-256 对照 CSV：`docs/v1.0/b20-cross-device-originals.csv`
- M20 夹具：`ios/MedArchiveTests/Fixtures/M20/`（来自 kit 原包，字节未改）
- 新增单测套件：`M20FixtureSupport.swift`、`V10M20ArchiveFlowTests.swift`、`V10ImportInboxDraftAndAIPrivacyTests.swift`、`V10SearchAndSharePrecheckTests.swift`、`V10BackupAndRestoreTests.swift`
- 新增 UI 测试套件：`V10LaunchAcceptanceUITests.swift`、`V10FilePickerHostUITests.swift`（宿主门控用例默认全量明确 `XCTSkip` 并已单独编排跑绿）
- 行为契约同步：`AGENTS.md`（新增「1.0 首发冻结与验收批次契约」并同步规则 52、恢复聚焦与高亮定位）；`ios/README.md`（新增 1.0 批次小节）


## 附：桌面模拟器覆盖升级冒烟与后台清理

- 用户桌面模拟器 `LMA-Accept-20261203-ebf9c97`（UDID `D33B46E9-279E-4A56-B085-0C108D12E30E`）原装有旧版构建且含「妈妈」与 `2026-12-26 体检` 记录。执行 **只覆盖 `simctl install`（绝不卸载）** 安装最终验证过的同一 App 二进制（`MedArchive.debug.dylib` SHA-256 `535ddce1fa60232a7812d11f57d9ddd6dad5f32026a2a51b1a37481cb6dac3db`，与全量 UI 运行二进制一致）后正常启动，截图 `/tmp/user-sim-after-1.0.png` 确认左上角仍为「妈妈」、`2026-12-26 体检` 就诊卡完整保留、界面正常无崩溃（模拟器层面旧库覆盖升级冒烟通过；签名真机覆盖安装仍待真机签名包验证）。
- 收尾清理：自建的 `LMA-V10-Restore-B` 与 `LMA-V10-FilePicker-Dest` 临时模拟器已删除；测试用 `LMA-UX-Review`、`LMA-QA-SE` 已关机；只保留用户桌面机运行（本机新版 Xcode 无独立 `Simulator.app`，已打开 DeviceHub 设备管理窗口）。未 commit、未 push。
- 提交推送版本说明：本报告与 `ios-checks.csv` 中全部实测证据均来自 `0.2.88 (102)` 构建的二进制（主程序 `MedArchive` SHA-256 `ed88527555414b7d0f9f22396eac75f141fc91a654a552bf500e8978468d2fac`）；按用户「提交推送」指令与仓库版本同步规则，提交时将主 App、分享扩展递增为 `0.2.89 (103)`（测试 target 保持 `1.0 (1)`）、`backend/app/__init__.py` `APP_VERSION` 同步为 `0.2.89`，生产 Swift 源码与 `Info.plist` 零改动。
