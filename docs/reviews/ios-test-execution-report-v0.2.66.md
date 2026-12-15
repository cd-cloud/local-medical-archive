# iOS 测试执行报告（测试方案首轮执行 · TS-01～TS-04 与 P0 冒烟）

2026-12-15 · 版本 v0.2.66 (build 78) · 代码基线 `1f7d84f` + 本轮工作区改动（iOS v0.2.66，含新增自动化与 1 项修复）
对照方案：[ios-test-plan-v0.2.66.md](ios-test-plan-v0.2.66.md)

**执行环境**

| 项 | 值 |
|---|---|
| macOS / Xcode | macOS 26.x / Xcode 27.2 |
| 模拟器 | iPhone 17（`LMA-Accept-20261203-ebf9c97`，UDID `D33B46E9-279E-4A56-B085-0C108D12E30E`，iOS 27.2） |
| 真机 | **无连接设备**（`xcrun xctrace list devices` 仅列出 Mac 与模拟器）→ 真机专项全部标记 BLOCKED |
| 构建 | Simulator Debug（`CODE_SIGNING_ALLOWED=NO`）；Generic iOS Release（`SWIFT_TREAT_WARNINGS_AS_ERRORS=YES`） |
| 执行日期 | 2026-12-15 |

---

## 1. 执行摘要

- **P0 冒烟基线全部通过**：共享资源校验一致、host 51/51、Pytest 241 项、Swift 单测 165/165（新增 1 项）、XCUITest 28/28（新增 5 项：17 + 6 + 5 三套件全绿）、Release 严格编译零警告。
- **TS-01～TS-04 共 60 条用例**：通过（自动）34 条、部分通过（逻辑/模拟器通过，另有真机/环境路径未执行）19 条、阻塞 3 条、本轮未执行 4 条。
- **发现并修复 1 个产品缺陷（DEF-01）**：无正式成员时清理演示档案，演示成员转为正式成员后内置演示指标/用药未被清理，导致虚构临床数据残留。已修复并补回归单测。
- **新增自动化**：5 条高价值 XCUITest（`TestPlanFunctionalUITests.swift`）+ 1 条 P0 分支单测 + DEBUG 测试场景种子（仅显式启动参数，Release 不编译）。
- **未进入部分**：真机手工专项（相机、Face ID、锁屏快照、微信分享、iCloud、VoiceOver、AX5、温升）、旧版本升级、磁盘满/杀进程/锁屏加密故障注入、500 份大数据性能与旧版本基线对比。原因与解锁条件见第 6 节。

---

## 2. P0 冒烟基线结果

| 检查项 | 命令/用例 | 结果 |
|---|---|---|
| 共享资源一致性 | `bash scripts/sync_shared_resources.sh --check` | ✅ 一致 |
| Host 核心校验 | `bash scripts/verify_ios_core.sh` | ✅ 51/51 |
| 后端回归 | `backend/.venv/bin/python -m pytest backend/tests -q` | ✅ 241 passed |
| Swift Testing 单测 | `TestPlanFunctional` 之前 165 项（`-only-testing:MedArchiveTests`） | ✅ 165/165（含新增 1 项） |
| XCUITest 全量 | `-only-testing:MedArchiveUITests`（23 旧 + 5 新） | ✅ 28/28（`MedArchiveUITests` 17、`NewUserExperienceWalkthroughTests` 6、`TestPlanFunctionalUITests` 5；0 失败，767.9s） |
| Release 严格编译 | `generic/platform=iOS`, Release, `SWIFT_TREAT_WARNINGS_AS_ERRORS=YES` | ✅ 零 Swift 警告 |

### 2.1 本轮新增自动化用例

文件：`ios/MedArchiveUITests/TestPlanFunctionalUITests.swift`（5 条，全部通过）+ `ios/MedArchiveTests/RegressionTests.swift` 新增 1 条单测。

| 用例 | 覆盖测试方案条目 | 结果 |
|---|---|---|
| `testCrossMemberDuplicateDefaultsToOpenAndCorrectionRequiresConfirmation` | TC-02-09/10/11：跨成员重复默认「查看已有原件」；「纠正归属…」次级菜单 + 二次确认（含转移数量与解除就诊关联）；取消不变；确认后切成员、打开原件、进入待整理 | ✅ PASS |
| `testMixedImportOutcomeShowsIssuesFirstAndHonestHeadline` | TC-02-05：1 成功 + 1 失败 + 1 跨成员重复；标题/副标题如实汇总；失败与归属冲突置顶；重试与查看入口存在 | ✅ PASS |
| `testStitchedImportHeadlineReportsCombinedScreenshots` | TC-02-04/06：3 张截图合成 1 份的成功标题；纯成功不含重试入口 | ✅ PASS |
| `testConsecutiveShareBatchesQueueUntilPreviousSheetAndViewerClose` | TC-02-12：两批分享快照入队；阅读器打开期间不弹下一批；关闭后依次展示第 2 批明细 | ✅ PASS |
| `testBatchReviewFourDocumentsConfirmsSequentiallyWithoutCrash` | TC-04-01/02/03：4 张单据批量核对逐张确认（历史 4 张闪退回归点）；最终记为一次看病生成 4 份单据 | ✅ PASS |
| `clearDemoDataWithoutRealMemberPromotesDemoMemberToPreserveRealDocs`（单测） | TC-01-09 P0 分支：无正式成员清理演示档时保留真实单据并转为正式成员（同时抓出 DEF-01） | ✅ PASS（修复后） |

配套 DEBUG 种子（`ios/MedArchive/MedArchiveApp.swift`，`#if DEBUG`）：`-UITestSeedCrossMemberDuplicate`、`-UITestSeedMixedOutcome`、`-UITestSeedStitchedOutcome`、`-UITestSeedQueuedShareBatches`、`-UITestSeedBatchReview4`。Release 构建不编译这些分支，已回归验证零警告。

---

## 3. 发现的缺陷

### DEF-01（P1 · 数据污染/临床误导）演示档无正式成员清理时残留内置演示指标与用药

- **发现方式**：执行 TC-01-09 新增单测 `clearDemoDataWithoutRealMemberPromotesDemoMemberToPreserveRealDocs` 时断言失败（观测记录数量不符）。
- **前置条件**：设备仅有演示成员（`妈妈(演示)`），且演示成员名下存在 1 份来源不明的真实/旧版单据；用户执行「清除示例档案」或退出演示流程，此时无正式成员可迁移数据。
- **实际结果**：`clearDemoData` 删除内置演示单据/就诊/费用后，因无正式成员而把演示成员转为正式成员以保留真实单据；但 `ObservationRecord`/`MedicationRecord` 的内置演示数据仅依赖 `FamilyMember` 删除级联清理，成员未删除时这些虚构指标/用药（例如虚构血糖、肌酐、演示用药）仍留在转为正式的档案中，与真实数据混杂。
- **期望结果**：内置演示指标/用药全部清理，只保留被保留的真实单据与其关联记录。
- **根因**：`ArchiveRepository+DemoData.swift` 的 `clearDemoData` 未显式删除非保留的 `demoObs` / `demoMeds`（`Encounter` 与指标/用药无级联关系，`Member` 级联仅在成员被删除时触发）。
- **修复**：在同一事务中显式删除 `demoObs` 中不属于 `preservedObs` 的记录、以及 `demoMeds` 中不属于 `preservedMeds` 的记录（`ios/MedArchive/Services/ArchiveRepository+DemoData.swift`）。
- **回归验证**：`clearDemoDataWithoutRealMemberPromotesDemoMemberToPreserveRealDocs` 通过；其余演示数据/清理单测（`clearDemoDataPreservesNonSampleDocumentsAndMigratesThemToRealMember`、`demoDataCoexistsWithUserMembersAndClearsSelectively` 等）回归通过；165/165 单测全绿。
- **备注**：自动化适配中发现 iOS 26 `confirmationDialog` 取消按钮在 XCUITest 中不作为普通 `Button` 暴露、二次打开时确认按钮查询出现多个匹配；仅影响测试写法（已用标签匹配 + `.firstMatch` 解决），不是产品缺陷。

---

## 4. TS-01～TS-04 用例执行明细

> 状态：✅ 通过（自动） / 🟡 部分通过（逻辑或模拟器通过，另有真机/环境路径未执行） / ⛔ 阻塞（缺真机、旧安装包或系统环境） / ⬜ 本轮未执行（手工/探索性/下一阶段）

### TS-01 首启与成员管理（12 条）

| ID | 结果 | 证据/说明 |
|---|---|---|
| TC-01-01 | ✅ | `testFreshInstallShowsOnboardingSheetAndEmptyHero`、`testFreshInstallFirstRunJourney`；冷启动无权限弹窗（模拟器观察） |
| TC-01-02 | ⬜ | 空名称禁用/超长名布局未单独自动化，建议下轮补充 |
| TC-01-03 | 🟡 | 同名成员隔离由 `sameNameMembersAndUnlinkedSameDayEncountersNeverAutoMerge`、`r7MemberPairingIsOrderIndependentAndFlagsCompetition`、`memberScopedSummaryFiltersPreserveCrossMemberIsolation` 覆盖；同名成员 UI 切换未专项执行 |
| TC-01-04 | 🟡 | `testSharedFileNeverLandsInDemoArchiveAndImportsAfterRealMemberCreated`（DEBUG 投递箱种子）验证首启提示「收到 1 份分享文件」与演示提示；真实微信分享扩展待真机 |
| TC-01-05 | ✅ | 同上：演示档仅 2 份内置样本，不含真实文件 |
| TC-01-06 | ✅ | 同上：取消建档后演示数据与待接收文件保留 |
| TC-01-07 | ✅ | 同上：建档「本人」后自动接收并弹出「已保存到本人的档案 · 1 份」 |
| TC-01-08 | 🟡 | 逻辑：`reassignDocumentRejectsDemoMemberTarget`、`demoInboxDoesNotDrainIntoDemoMemberAndPreservesPendingFiles`；UI 导入拦截 alert 未自动执行（需真机/文件选择） |
| TC-01-09 | ✅ | `clearDemoDataPreservesNonSampleDocumentsAndMigratesThemToRealMember`、`clearDemoDataWithoutRealMemberPromotesDemoMemberToPreserveRealDocs`（发现 DEF-01，已修复）、`demoDataCoexistsWithUserMembersAndClearsSelectively`；UI `testOnboardingDemoSwitchMemberCardAndConditionTagNavigation` |
| TC-01-10 | ⛔ | 需要旧版本安装包覆盖安装验证，当前环境无法执行；仅有 `schemaV1OnDiskStoreReopensThroughMigrationPlanWithoutDataLoss` 单测通过 |
| TC-01-11 | ✅ | `testFreshInstallFirstRunJourney`（使用指引两页 + 返回/跳过） |
| TC-01-12 | 🟡 | 单测 `deleteMemberCascadesRecordsAndCleansConditionLinks`、`selectedMemberPersistsAndFallsBackWhenDeleted`；UI `testSheetInlineValidationErrorsStayVisible`、`testAddAndSwitchMemberAcrossTabs`；删除唯一成员空态未专项执行 |

### TS-02 采集、导入与分享投递箱（20 条）

| ID | 结果 | 证据/说明 |
|---|---|---|
| TC-02-01 | ⛔ | 相机权限与 VisionKit 多页扫描需真机；本机无真机连接，未执行 |
| TC-02-02 | ⛔ | 系统相册选择（含 iCloud 未下载项）需真机/系统选择器，未执行；拼接核心逻辑单测通过 |
| TC-02-03 | 🟡 | `testMinimalThreeSlotNavigationAndQuickCaptureSheet` 验证文件选择器正常弹出；实际文件选择/中文文件名/未下载失败提示待真机 |
| TC-02-04 | ✅ | `testStitchedImportHeadlineReportsCombinedScreenshots`（纯成功标题/按钮/无重试入口） |
| TC-02-05 | ✅ | `testMixedImportOutcomeShowsIssuesFirstAndHonestHeadline`（混合成功/失败/跨成员重复，异常置顶）+ 单测 `mixedImportOutcomeHeadlinesNeverDisguisePartialFailureOrCrossMemberDuplicates` |
| TC-02-06 | 🟡 | 单测 `screenshotStitcherStitchesOnlyTrueOverlapsAndPreviewDownsamples`；UI 标题 `testStitchedImportHeadline...`；3 张真实选图拼接端到端待真机/系统相册 |
| TC-02-07 | 🟡 | 单测覆盖真重叠检测/预览降采样；12000px 分组、横屏、多组文案未专项执行 |
| TC-02-08 | 🟡 | 单测 `duplicateImportDistinguishesSameMemberFromCrossMemberWithoutAutoMoving`、`duplicateImportWithoutCallbackSurfacesFallbackMessage`；同成员「打开已有原件」UI 未单独执行 |
| TC-02-09 | ✅ | `testCrossMemberDuplicateDefaultsToOpenAndCorrectionRequiresConfirmation`（默认查看已有原件、说明未存到妈妈）+ 单测 |
| TC-02-10 | ✅ | 同上：次级菜单「纠正归属…」+ 二次确认展示转移数量/解除就诊关联；取消无变化；确认后切妈妈、打开原件、进入待整理；单测 `crossMemberTransferValidatesExpectedOwnerAndReportsImpact` |
| TC-02-11 | ✅ | 单测 `crossMemberTransferValidatesExpectedOwnerAndReportsImpact`（原成员不匹配/目标缺失抛错中止，不回退当前成员） |
| TC-02-12 | ✅ | `testConsecutiveShareBatchesQueueUntilPreviousSheetAndViewerClose`（两批 FIFO，阅读器打开期间不弹下一批，关闭后第 2 批完整展示） |
| TC-02-13 | 🟡 | 单测 `shareExtensionDropBoxDrainsIntoInboxAndCleansUp`、`sharedInboxPreservesMultiPageShareOrder`、`sharedInboxPrefersCurrentlySelectedMember`；真实微信/系统分享扩展待真机 |
| TC-02-14 | 🟡 | 单测 `lockScreenProtectionDefersOCRWithoutFalseFailure`；真机锁屏分享与解锁后接收待真机 |
| TC-02-15 | ✅ | 单测 `demoInboxDoesNotDrainIntoDemoMemberAndPreservesPendingFiles` + UI `testSharedFileNeverLandsInDemoArchiveAndImportsAfterRealMemberCreated` |
| TC-02-16 | ✅ | 单测 `auditRound4ZipGateAndInboxPoisonPill`（损坏 JSON 清理一次不重复报错）；投递箱其他损坏组合待补充 |
| TC-02-17 | ⬜ | 快速连点/多弹窗转场（探索性）本轮未执行 |
| TC-02-18 | 🟡 | 单测 `cancelledOCRTaskAlwaysResumesWithoutHanging`、`missingOriginalFailsRecognitionWithAnExplicitRetryState`；真机杀进程/来电中断待真机 |
| TC-02-19 | 🟡 | 单测 `failedActionRollsBackAndDoesNotLeaveAnAutosavePending`、`persistenceUpdateRollsBackMutationsAndInsertsOnFailure`、`sharingRetainsOriginalAndMetadataWhenStorageFails`、`backupImportRollbackRemovesNewlyWrittenOrphanFiles`；磁盘满真实环境未测 |
| TC-02-20 | ⬜ | 确认页切后台/锁屏测试本轮未执行 |

### TS-03 OCR 与解析准确性（14 条）

| ID | 结果 | 证据/说明 |
|---|---|---|
| TC-03-01 | 🟡 | 单测 `docTypeClassifierHandlesShortTitlesOCRTyposDrugBoxAndAIMergeProtection`、`documentKindsMapToClearCategoriesAndIcons`、`paymentReceiptWithPrescriptionNumberClassifiedAsInvoiceNotPrescription`、`guidanceSlipClassifiesAsGuidanceWithoutTodoExtraction`、`inpatientInvoiceClassifiedFirstAndMergesAmounts` 等通过；真实 40+ 份基准包全量导入未执行 |
| TC-03-02 | ✅ | `parsesMultiColumnLabReportWithAliasesAndFlags`、`parsesQualitativeLabsThousandsMoneyChildBirthDateAndTitlePriority`、`parsesRealScreenshotCBCWithoutUnitColumnAndAsteriskNames`、`preservesInequalityAndNormalizesOCRUnits`、`observationAbnormalityExcludesNormalNegationsAcrossAllCallers` 等 |
| TC-03-03 | ✅ | `excludesBloodPressureRatiosAndExtractsDiagnoses`、药盒/药品合并 `drugBoxOverlapDedupAndMergePreserveRichReference` 等 |
| TC-03-04 | 🟡 | 模拟器 Vision 识别单测 `appleVisionRecognizesTiltedCBCPhotoAndExtractsRows`、`reconstructsSkewedPhotoRowsWithoutSplittingRightColumns`、`reconstructsTableRowByRowFromVisionCoordinates` 通过；实拍低质量图待真机 |
| TC-03-05 | 🟡 | `encryptedPDFIsDetectedAndUnlocksWithCorrectPassword`、`encryptedRotatedPDFWithOwnerPasswordPreservesGeometryRotationAndTextLayer`、`pdfkitExtractsNativeTable...`、`columnScrambledNativeLabPDFTriggersVisionFallback` 等通过；31/100 页超限截断未专项测试 |
| TC-03-06 | ✅ | `organizeCorrectsMisreadOCRDateButPreservesOwnDateWhenMergingIntoExisting`、`propagateEncounterMetadataUpdatesInheritedDatesOnly`、`batchReviewConflictDefaultsToSeparateSaveAndMissingDateNeverFallsBackToToday`、`explicitDiagnosisOverrideAndStaticBatchSummaryAreConsistent` |
| TC-03-07 | ✅ | `amountOverflowCannotBecomeAnotherValidAmount`、`exactCentsConversion`、`expandedOCRParserHandlesComplexLabsOneSidedRefsBPExpensesAndTiledMerge`、`inpatientInvoiceClassifiedFirstAndMergesAmounts` |
| TC-03-08 | ✅ | `prescriptionExtractsMedicationsDosageAndDrugFee`、`prescriptionParsesGluedSpecInlineUsageAndConcentrationPrefix`、`realWorldPrescriptionLatinAbbreviationsAndFindingsAutoSummary`、`medicationRecordsSurviveEncryptedBackupRoundTrip` |
| TC-03-09 | 🟡 | `missingOriginalFailsRecognitionWithAnExplicitRetryState`、`quantitativeIndicatorsRejectProseGarbageAcrossAIAndConfirm`；「未读出文字」核对页 UI 路径未专项执行 |
| TC-03-10 | ✅ | `reanalysisPreservesConfirmedAndIgnoredCandidatesWithoutDuplicates`、`changedReferenceRequiresReviewAndUpdatesExistingObservation`、`confirmAllIsIdempotentAcrossReanalysis` |
| TC-03-11 | ✅ | UI `testReviewInlineArchiveAndManualAddRegressions`（手动补指标/用药/诊断 + 忽略/取消）；`reviewViewModelDrivesBatchConfirmMergeAndArchiveFlow` 等 |
| TC-03-12 | ✅ | `redactionCoversEnglishAndLongNamesWithoutClaimingCompleteness`、`redactorHandlesTrailingSpacesAndEmptyLabelLines`、`auditRound5MultilineRedactionAndVersionedSchema`、`externalAIBridgeDeidentifiesPIIAndParsesChattyReplies` |
| TC-03-13 | ✅ | Swift 解析健壮性单测 + host HOST-01～04（含十万字量级解析 `HOST-04 PASS`） |
| TC-03-14 | ✅ | `swiftParserMatchesSharedCrossPlatformContract` + `verify_ios_core.sh` 51/51 全通过 |

### TS-04 核对与归档（14 条）

| ID | 结果 | 证据/说明 |
|---|---|---|
| TC-04-01 | ✅ | UI `testReviewInlineArchiveAndManualAddRegressions` + `testBatchReviewFourDocumentsConfirmsSequentiallyWithoutCrash`；单测 `reviewViewModelAccordionEditingAndErrorLocator` |
| TC-04-02 | ✅ | `testBatchReviewFourDocumentsConfirmsSequentiallyWithoutCrash`：4 张逐张确认（1/4→2/4→3/4→4/4）无闪退，进度与按钮文案动态更新 |
| TC-04-03 | ✅ | 同上：最后一张提示「确认并记为一次看病」，仅针对本批 4 张合并，未拉历史单据 |
| TC-04-04 | ✅ | 单测 `batchReviewConflictDefaultsToSeparateSaveAndMissingDateNeverFallsBackToToday`、`organizePreservesConfirmedDiagnosisLinksTagsAndDetectsBatchConflicts` |
| TC-04-05 | ✅ | 单测 `batchReviewConflictDefaultsToSeparateSaveAndMissingDateNeverFallsBackToToday`（含全部缺失、混合有线索/无文字两种批次）、`undatedBatchSummaryStaysNilAndDecodesLegacyCandidatesFaultTolerantly` |
| TC-04-06 | ✅ | 单测 `oneClickOrganizeInfersMetadataAndMigratesDerivedRecords`、`organizeWithCustomDateSyncsConfirmedRecordsAndDocument`；UI 4 张核对生成含 4 份单据的就诊 |
| TC-04-07 | ✅ | 单测 `reviewViewModelDrivesBatchConfirmMergeAndArchiveFlow`、`explicitDiagnosisOverrideAndStaticBatchSummaryAreConsistent`；UI 核对页「修改日期/医院后归档…」进入记为一次看病 |
| TC-04-08 | ✅ | 单测 `mergeDocumentCombinesOriginalsCandidatesAndRecords`、`mergeDocumentKeepsSingleDateCandidateWhenPagesHaveDifferentDates`、`mergeDocumentRejectsCrossMemberCrossEncounterAndLockedPDF`、`scannedMultiPageImagesMergeIntoSingleSearchablePDF` |
| TC-04-09 | 🟡 | 单测/UI 覆盖忽略与取消添加手动项（`testReviewInlineArchiveAndManualAddRegressions`）；「删除最后一张」「已忽略恢复」未专项在 UI 执行 |
| TC-04-10 | ✅ | UI `testDarkModeKeyScreens` 点击「完成，稍后整理」；`reviewViewModelDrivesBatchConfirmMergeAndArchiveFlow` 覆盖草稿/状态保留 |
| TC-04-11 | ⬜ | 核对过程中切后台/锁屏/杀进程重开（需磁盘库场景 + 真机），本轮未执行 |
| TC-04-12 | 🟡 | UI `testInboxBannerEncounterDetailAndSearchOnRecordsTab`、`testReviewInlineArchiveAndManualAddRegressions`、新混合/跨成员/队列测试覆盖待整理入口与提示；批量归档已核对分组未专项执行 |
| TC-04-13 | ✅ | 单测 `organizeWithCustomDateSyncsConfirmedRecordsAndDocument`、`deleteDocumentRemovesUnarchivedRecordsAndDetachesArchivedOnes`、`mergeEncounterMovesAllDerivedRecordsAndUpdatesAutoTitle` |
| TC-04-14 | 🟡 | UI `testSheetInlineValidationErrorsStayVisible`、`testManualEncounterQuickExpenseAndMedicationAppearInSummaries` 验证键盘自动收起/按钮可达；核对页键盘遮挡未专项执行 |

**统计（TS-01～TS-04）**：共 60 条 → ✅ 通过 34 条；🟡 部分通过 19 条；⛔ 阻塞 3 条；⬜ 本轮未执行 4 条。

---

## 5. 故障注入与恢复阶段（本轮已执行部分）

| 场景 | 证据 | 结果 |
|---|---|---|
| 数据库损坏/打开失败 → 内存降级 + 禁止写入 | 单测 `memoryFallbackBlocksCaptureAndMemberCreation`；UI `testMemoryFallbackModeBlocksCaptureAndRestore` | ✅ 通过（模拟器） |
| 保存失败事务回滚（不残留未保存修改） | `failedActionRollsBackAndDoesNotLeaveAnAutosavePending`、`persistenceUpdateRollsBackMutationsAndInsertsOnFailure`、`failedBackgroundActionDoesNotRollbackUnsavedForegroundEdits` | ✅ 通过 |
| 原件写入失败不丢旧文件/不吃掉原数据 | `sharingRetainsOriginalAndMetadataWhenStorageFails`、`backupImportRollbackRemovesNewlyWrittenOrphanFiles` | ✅ 通过 |
| OCR 任务取消/缺失原件后的恢复与重试状态 | `cancelledOCRTaskAlwaysResumesWithoutHanging`、`missingOriginalFailsRecognitionWithAnExplicitRetryState` | ✅ 通过 |
| 锁屏数据保护延迟 OCR 不误报失败 | `lockScreenProtectionDefersOCRWithoutFalseFailure` | ✅ 通过（逻辑层） |
| 损坏输入（ZIP 炸弹/损坏 JSON/损坏备份） | `auditRound4ZipGateAndInboxPoisonPill`、`configurableCapacityLimitsDistinguishOversizeFromCorruptionAndKeepLegacyReadable`、`ZIP-DUP/ZIP-PATH/BACKUP-03/04/06/08` host 校验 | ✅ 通过 |
| 模拟器磁盘满 / 真机杀进程 / 锁屏加密保护读取 | — | ⛔ 本轮未执行（需真机/故障注入环境） |

---

## 6. 未执行/阻塞项与解锁条件

### 6.1 真机专项（BLOCKED：当前无连接真机）

- 相机扫描权限弹窗与多页扫描（TC-02-01、TC-03-04 实拍）
- 相册选择 / iCloud 未下载文件读取失败（TC-02-02/03）
- 真实微信/系统 Share Extension 分享（TC-02-13、TC-01-04 真实来源）
- 锁屏分享、后台/多任务快照防偷窥、Face ID/密码解锁、锁屏数据保护（TC-02-14、TC-04-11、TS-10 相关）
- VoiceOver、Dynamic Type AX5、iPhone SE 小屏、温升与长稳（TS-11）
- 解锁条件：接入一台已签名可安装的 iPhone（配置开发团队/描述文件），按方案附录 A 执行并留存录屏/截图。

### 6.2 环境/数据依赖（本轮未执行）

- **旧版本覆盖安装升级**（TC-01-10/TS-01）：需旧版 `.ipa`/Xcode 旧包在同一设备先装并造数据；当前仅有 SchemaV1 单测与 `schemaV1OnDiskStoreReopensThroughMigrationPlanWithoutDataLoss`。
- **40+ 份真实版式虚构建基准包全量导入**（TC-03-01、TS-03）：需先把样本与 expectations 固化为夹具，本轮仅跑规则单测与少量 Vision 样本。
- **31/100 页 PDF 截断验证**（TC-03-05）：需构造大 PDF 样本并记录识别耗时/提示。
- **500 份文件性能基准、磁盘满、杀进程、快速连点探索性测试**：下一轮执行。

---

## 7. 结论与下一步

- **当前结论**：P0 冒烟基线（host 51 + Pytest 241 + Swift 单测 165 + XCUITest 28 + Release 零警告）全部通过；TS-01～TS-04 中可通过自动化的核心路径已大面积验证通过，并新抓出并修复 1 个 P1 演示档清理缺陷（DEF-01）。**因未执行真机专项与升级/故障注入用例，尚不能给出“可发布”结论。**
- **建议下一步（按优先级）**：
  1. 真机执行方案 TS-01/02/04/10/11 的手工项（相机、微信分享、Face ID/快照、iCloud、VoiceOver/AX5、SE 小屏）。
  2. 补基准样本夹具（40+ 份）并把 TS-03 解析回归纳入固定基准对比。
  3. 补 4 条缺口自动化：同成员重复打开原件 UI、删除成员/唯一成员空态 UI、旧版本升级（模拟器覆盖安装脚本）、31 页 PDF/磁盘满/杀进程故障注入脚本。
  4. 完成 TS-05～TS-08 与 TS-11/12 剩余用例执行后再做发布准出评审。
