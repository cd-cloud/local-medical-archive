# iOS App 专业多维测试与修复闭环报告（Goal 模式 · 2026-12-22）

- **被测对象**：`local-medical-archive` iOS App（`MedArchive`，SwiftUI + SwiftData + Vision OCR + PDFKit + Share Extension `MedArchiveShare`）。
- **代码基线**：Git `HEAD = 326620e`（v0.2.78, build 92）+ 进入 Goal 前工作区已有的报告改进未提交改动（`ReportImprovement*`、`ShareFileNaming`、`ReviewArchivePlanner` 等），在其之上执行本轮深查、修复与新增回归测试。
- **配套方案**：测试方案见 [`ios-qa-master-plan-20261222.md`](./ios-qa-master-plan-20261222.md)（M1–M10 用例矩阵与门禁定义）。
- **范围与纪律**：
  - 仅修改/新增 iOS 范围文件与 `AGENTS.md` 契约文档、`docs/reviews/` 测试文档；**未修改、stash、checkout 或删除并行 Android 会话的任何文件**（`android/` 下未提交改动与新增文件属并行会话，原样保留）。
  - **全程未执行 `git commit` 或 `git push`**（满足 Goal 判据 5；后续提交/推送须用户明确要求）。
  - 只操作专用模拟器：主模拟器 `D33B46E9-279E-4A56-B085-0C108D12E30E`（iPhone 17，393×852pt）与本轮新建窄屏模拟器 `LMA-QA-SE` `E5C2D2FF-6BDE-41EE-A0AE-30FCDEA4BCCD`（iPhone SE 第三代，375×667pt，iOS 27.2）。其他会话已 Booted 模拟器（`JapaneseLearner-*`、`FrenchLearner-*`）一律未关闭、未注入、未跑测试。
  - 工具链：Xcode 27.2（Swift 6 严格并发），模拟器 runtime iOS 27.2。

---

## 一、总体结论

本轮以专业 App 测试工程师视角执行了「风险驱动静态深读 + 先红后绿复现 + 确定性伪随机属性测试 + 真实 Vision OCR 集成测试 + 真模拟器端到端 XCUITest + 原生截图人工复核」，覆盖事务与回滚、撤销幂等、跨成员隔离、异步竞态、大图/PDF/临时文件内存与磁盘生命周期、搜索与批量选择边界、键盘与输入体验、深色/窄屏/无障碍大字体适配、隐私与安全红线。

- **共确认并修复 16 个真实问题**：**P1（数据安全/用户输入丢失/原子性/并发取消挂起）6 项**、**P2（边界一致性/UX 简洁易用/键盘/无障碍与布局适配）9 项**、**P3（存储卫生）1 项**。
- 其中 **9 个问题（QA-01、02、03、04、06、07、13、15、16）有明确的「先失败（红）后通过（绿）」自动化证据**（含真实 Vision OCR 竞态 4 处红灯、嵌套事务部分提交/误回滚、外层回滚丢物理原件、合并跨归属静默归档、核对草稿覆盖 UI 红灯、搜索重复 ID 红灯、选择分享横向屏外不可达红灯、OCR 取消 20s 超时全量红灯、SE 底栏折行致行点击 3 连败录屏实证）；其余问题均有机制实证（截图、无障碍树 dump 或代码路径实证）及修复后的回归测试通过证据。
- **主动证伪并排除 7 个假设**（含 20 张 12MP 合并内存实测驻留增量仅 6.2MB、EXIF 方向正确、锁屏防重入完备、`UndoManager` 与原生 `ModelContext.transaction` 不适合作 savepoint 等），避免误改健康代码，并保留对应回归防线。
- **最终冻结源码验证**：两段门禁使用同一 SHA 指纹（`7da302d0a14e7d80b4a17720917bc54e63cbba62`）的源码与工程文件，指纹前后一致校验全部通过；**Release 严格编译 0 警告、全量单测 243 执行 0 失败（仅 1 项既有可选跳过）、跨端检查全过、SE 自适应 13/13 全过、主模拟器干净环境单次全量 XCUITest 77/77 全过（0 失败 0 跳过，executed == total，results == ['Passed']）**。

---

## 二、多角度测试矩阵执行映射（M1–M10）

| 维度 | 执行内容（新增测试 + 既有测试复跑） | 结果与证据 |
|---|---|---|
| **M1 事务与回滚** | 新增重叠 docID 分簇回滚、嵌套 `Persistence.update`/`transaction` 内层吞错/抛错、三层嵌套单次 `save()`、先前未保存属性修改保护、批量改类型中途失败回滚、外层回滚原件保留；复跑既有回滚/迁移测试与 `ArchitectureBaselineTests` | 修复 P1-02、P1-03 后全过；单测日志 `/tmp/lma-final-unit.log` |
| **M2 撤销语义与幂等** | 新增二次撤销幂等、手动移走部分文件后只撤剩余、已确认指标保留不删、目标就诊保留、切成员撤销拒绝；既有 `undo` UI 流程与回执代次校验复跑 | `undoPromptIsIdempotentSkipsMovedDocsAndPreservesConfirmedRecords` 通过；UI 横幅连点防重入源码核查通过 |
| **M3 草稿与用户输入保护** | 核对框标题草稿 → 元数据表单改名 → 返回核对框 → 确认全链路（单测 + XCUITest）；OCR 晚到回写对用户 `user_picked`/`user_cleared`/手动确认项保护；正编辑行跳过 `isReady` 重载 | 修复 P1-01、P1-04；红灯 `/tmp/lma-red-ui.log`、`/tmp/lma-red-unit.log`、`/tmp/lma-ocr-race-red.log` |
| **M4 并发与异步竞态** | OCR 取消后 continuation 即时恢复不挂起（QA-15）；OCR 未完成先按组归档后 OCR 回写归属不丢且不确认指标；OCR 进行中用户修改合并；分享预检任务取消与页面销毁取消；`confirmationDialog` → 查看原图嵌套跳转；按组归档 `isArchivingBatch` 防重入 | QA-04（P1-04）、QA-05（P1-05）、QA-15 修复；嵌套查看原图 20.7s 通过；`unreadyDocGroupArchivedBeforeOCRFinishesKeepsEncounterWhenOCRWritesBack` 通过 |
| **M5 内存与大图/PDF** | `decodePreviewImage` 3000×4500 降采样至 400/1600 像素上限；20×12MP 合并 PDF `phys_footprint` 增量实测与页数/EXIF 方向验证；分享批量逐份流式写盘与临时目录零残留；预览/分享源码审查 | `previewDecodeDownsamplesLargeImageToMaxPixelSize`、PDF 内存增量实测 6.2MB（阈值 <200MB）、分享原子/取消清理测试全过 |
| **M6 搜索与选择边界** | 3000 例 SplitMix64 随机查询/tokenize/分享文件名 fuzz；400 组搜索与筛选代数性质（交换律、AND 单调收窄、空筛选恒等、非空筛选交集分配律）；快照重复 ID 去重；`ArchiveSummary.memberDocuments` 去重；`similarSelectionIDs` 60 池超集/池内 fuzz；待整理搜索范围/选择不越界既有 UI 用例 | 修复 P2-06 后 3000 例与 400 组属性测试全过；既有选择边界 UI 测试复跑（见第八节全量 UI） |
| **M7 UX 简洁与文案一致** | 保存确认页单份假勾选框消除、问题卡与勾选卡层级、默认 detent 高度；分组操作面板去掉纯重复菜单项；「合并上一张」归属一致性；混成员批次不误动且计数不丢；按钮文案与行为契约核对 | 修复 P1-01、P2-07、P2-08、P2-10、P2-14；相关 XCUITest 全过，文案截图复核一致 |
| **M8 键盘与输入焦点** | 核对页名称输入弹键盘 → `keyboard_dismiss_done` 收起 → 原图与底部栏恢复；多行就诊摘要键盘收起；61 字名称超限即时提示与禁用保存、取消返回；`OrganizeSheet`/`IndicatorManageSheet`/`BackupSettingsView`/`ConditionsView` 补齐键盘工具栏；全仓 `.decimalPad`/`.numberPad` 静态扫描 | 修复 P2-11；`AdaptiveQaUITests` 键盘用例在主模拟器与 SE 均通过；全量既有键盘用例复跑 |
| **M9 窄屏 SE + 深色 + AccessibilityM** | 主模拟器与新建 SE（375×667）各跑 `AdaptiveQaUITests` 13 项（覆盖常规、深色、AccessibilityM 及组合）；`phys_footprint`/frame 越界/非重叠/命中断言 + 原生截图逐张人工复核；修复「选择分享」横向屏外问题 | 修复 P2-09、P2-13、P2-14 等；SE 专项结果与截图复核见第六节、第八节 |
| **M10 隐私与安全红线** | `ArchitectureBaselineTests` 静态红线（`#Predicate` 无双跳、禁 `try? context.save()` 等）；锁屏遮罩独立 UIWindow 与快照覆盖核查；全仓通知推送检查（无推送正文泄露面）；`ZipArchive` Zip Slip/zip bomb 防护核查；分享扩展 `.complete` 保护与流式拷贝；外发文件名注入 fuzz；投递箱孤儿 `.bin` 清理 | 架构红线 15/15 通过；`ZipArchive` 已有完整校验；修复 P3 存储卫生问题 |

---

## 三、确认并修复的问题清单（16 项）

| 编号 | 严重级别 | 问题摘要 | 证据性质 | 回归测试（均通过） |
|---|---|---|---|---|
| **QA-01**（原 P1-01） | P1 | 核对页标题草稿未落库时打开「修改名称/日期/医院…」拿旧 title 初始化，表单保存后核对框旧草稿又把新标题覆盖回旧值；元数据表单将单据转到其他成员后核对页仍留在原批次继续处理（跨成员混批） | 先红后绿（单测 + UI） | `DeepQATests.reviewDraftTitleThenMetaSheetSaveMustNotBeOverwrittenByStaleDraft`、`reviewSessionDetectsMemberTransferSoViewCanDismissInsteadOfMixingMembers`；`DeepQaUITests.testReviewTitleDraftThenMetaSheetEditKeepsLatestSavedTitle` |
| **QA-02**（原 P1-02） | P1 | 嵌套 `Persistence.transaction`/`update` 内层各自 `context.save()` 提前提交：多步保存（如先转成员再改名，名称 61 字抛错）报「已撤回」但转成员已落库且单据从当前成员列表消失；外层捕获内层吞错后继续提交内层脏写；内层 `rollback()` 误抹外层先前未保存属性修改 | 先红后绿（单测 3 项红 + 原生行为探针） | `nestedPersistenceUpdateFailureRollsBackWholeOuterTransaction`、`nestedPersistenceTransactionFailureRollsBackOuterEditsCleanly`、`nestedSuccessSavesOnceAtOutermostOnly`、`documentMetaEditTransferAndLongNameMustBeAtomic`、`batchKindUpdateRollsBackAllDocsIfOneFails`、`failedUpdateDoesNotRollbackUnrelatedUnsavedForegroundPropertyEdits`；UI `testMetaEditNameLimitDisablesSaveAndDismissesKeyboard` |
| **QA-03**（原 P1-03） | P1 | `deleteDocument`/`mergeDocument`/`deleteMember`/`clearDemoData`/`unlockStoredPDF` 在内层事务返回后立即物理删原件；外层事务随后回滚恢复 DB 记录，物理原件却已永久丢失；另 `mergeDocument` 撞重分支误删按内容寻址属于已存在单据的 `newStoredName`（加固） | 先红后绿（单测 2 项红） | `physicalOriginalDeletedOnlyAfterCommitNotOnOuterRollback`、`mergeInsideOuterFailingTransactionKeepsSourceOriginal`；既有 `mergeDocumentCombinesOriginalsCandidatesAndRecords` |
| **QA-04**（原 P1-04） | P1 | OCR 后台识别完成晚到回写直接 `saveCandidates` 全量替换候选：冲掉识别期间用户改的医院（`user_picked`）、使用户清空的日期（`user_cleared`）复活为活跃候选、冲掉手动补录且已确认的指标候选；且 `.onChange(of: doc.isReady)` 重载会冲掉正展开编辑行未落库内存草稿 | 先红后绿（真实 Apple Vision OCR 集成测试 4 处红灯） | `DeepQATests.lateOCRWritebackMustNotOverwriteUserEditsMadeWhileRecognizing` |
| **QA-05**（原 P1-05） | P1 | 分享预检后台先把所有文件 `Data` 累积进 `payloads` 数组再写盘（N 份大 PDF 同时驻留内存）；准备期间用户取消/滑掉页面时 `.onDisappear` 清理不到未生成的目录，任务完成后仍设置 `tempDir`/`shareBox`（磁盘泄漏 + 幽灵分享面板） | 代码路径实证 + 新机制行为单测 | `shareBatchStreamingPrepareIsAtomicAndLeavesZeroTempDirsOnFailure`、`shareBatchStreamingPrepareHonorsCancellationMidway` |
| **QA-06**（原 P2-06） | P2 | 搜索快照含重复 ID 时 `documentIDs`/`observationIDs` 等结果数组出现重复 UUID（SwiftUI `ForEach` 重复 ID 隐患、计数虚高） | 先红后绿（单测 + 3000 例 fuzz 15 处红） | `searchEngineDeduplicatesRepeatedDocumentIDsAndOtherResultIDs`、`fuzzTokenizeSearchPlannerAndShareNamingInvariants` |
| **QA-07**（原 P2-07） | P2 | 「合并上一张」只判断双方 `encounter` 非空才比较，导致上一张已归档、当前张待整理（或反向）也可合并，把待整理张静默塞进已归档就诊 | 先红后绿（单测红） | `mergeWithPreviousRejectsMixingArchivedAndInboxDocs` |
| **QA-08**（原 P2-08） | P2 | 保存确认页：单份非纯成功勾选框能取消勾选但行为仍强制处理该份（假勾选框）；居中大圆 64pt 头部把已保存行/问题卡挤出首屏；勾选卡与缩略图条重复展示且勾选框被压在下方；`完成/稍后整理` 裸文字贴右缘与带框按钮不齐；大字体下三条提示小字末尾省略号截断 | 截图人工复核 + frame/交互断言 | `AdaptiveQaUITests.testSavedSingleNonPureRowIsNotFakeCheckboxAndOpensPreview`、`testSavedMultiConflictSheetButtonsInWindowAccessibilityM`；既有 `saved_confirm_thumb_*` 契约复跑通过 |
| **QA-09**（原 P2-09） | P2 | 就诊文件行 chevron 与铅笔重命名上下错位、顺序不符合最右 disclosure 习惯；调整中发现 iOS 26 List 忽略 Button 上 `accessibilityHidden(true)`，暴露 `identifier: 'chevron.right', label: '前进'` 无障碍噪音 | 截图 + 无障碍树 dump 实证 | `AdaptiveQaUITests.testEncounterSummaryButtonsAndHeaderNormal`、`testEncounterSummaryButtonsAndHeaderAccessibilityMDark`；既有 `encounter_doc_row_*` 点击与 `label CONTAINS '点击查看原图'` 用例复跑 |
| **QA-10**（原 P2-10） | P2 | 分组操作面板同时出现 `移到：留在待整理` 与 `留在待整理`，而 `reassignDoc` 的 `.inbox` 分支就是 `setChoice(.leaveInInbox)`——完全同参数同函数的两颗重复按钮，加长菜单并挤远底部项 | 截图人工复核 + 源码比对 | 既有 `BatchArchiveFlowUITests`（点精确 `留在待整理` 与 `移到：2026-12-12 · 慈铭体检中心`）与 `AdaptiveQaUITests` 分组用例复跑通过 |
| **QA-11**（原 P2-11） | P2 | `OrganizeSheet`、`IndicatorManageSheet`、`BackupSettingsView`、`ConditionsView` 缺键盘上方统一「收起键盘」按钮与滑动收键盘（其余 `.decimalPad`/`.numberPad` 表单经扫描均已具备） | 全仓键盘静态扫描 + 交互走查 | `AdaptiveQaUITests.testCaptureAndManualVisitKeyboardAccessibilityMDark`、核对页键盘用例（均含多行输入收起断言） |
| **QA-12**（原 P3-12） | P3 | 分享扩展崩溃/写元数据失败或 `save(data:)` 写 `.json` 失败留下无配对 `.json` 的孤儿 `.bin`，`SharedInboxService.drain` 只遍历 `.json` 从不清理，长期累积数 MB 隐形文件 | 源码审查 + 定向单测 | `DeepQATests.sharedInboxCleansOnlyStaleUnpairedBins`（含 5 分钟宽限期保护新写入、配对原件不动） |
| **QA-13**（原 P2-13） | P2 | 就诊文件区 `documentTypeSummaryRow` 把类型胶囊与「选择分享」按钮放进同一个横向 `ScrollView`：2 种以上类型 + AccessibilityM 大字体时「选择分享」被推到右屏外，用户不知右侧藏有入口、纵向滚动也找不到 | XCUITest 失败实证（连续多轮 `isHittable=false`）+ 代码根因定位 | 修复后 `AdaptiveQaUITests.testShareConfirmLayoutAccessibilityMDark`、`testShareConfirmLayoutAndCancelKeepsSelection` 在主模拟器与 SE 通过 |
| **QA-14**（原 P2-14） | P2 | 冲突/多份/含失败或重复的复杂保存结果默认 `.medium` 半屏展开，ScrollView 可视高度只剩窄缝，勾选框、问题卡、缩略图被拆散到窄窗两侧需反复滚动查找 | 多轮 SE/主模拟器截图复核 | 复杂结果默认 `.large`（单份纯成功仍 `.medium`）后上述保存页 UI 测试全过，且截图同屏完整呈现 |
| **QA-15**（本轮并发深查新增） | P1 | `OCRService.recognizeSingleCGImage` 的 `gate` 声明在 continuation 内层闭包，外层 `onCancel` 只能调 `requestBox.cancel()` 而不能恢复 continuation；Vision 取消后跳过回调或在并发推理繁忙时延迟返回，会把上层 `await`/`onFinish` 拖住超过 20 秒（全量并行单测下既有 `cancelledOCRTaskAlwaysResumesWithoutHanging` 两次红灯复现） | 全量单测红灯复现（2 轮）+ 源码根因定位 | `cancelledOCRTaskAlwaysResumesWithoutHanging`（测试内 OCR 改为 `Task.detached` 与生产一致，隔离 MainActor 并行测试排队）；新增 `cancelledOCRResumesContinuationImmediatelyWithoutWaitingVisionReturn`（在 `Task.detached` 内计时、OCR 在途 30ms 后取消，5 次延迟 <5s 断言，实测毫秒级，并验证后续识别不受影响）；另将纯函数模糊测试 `fuzzTokenize...`、`fuzzSearchAndFilter...` 标为 `nonisolated` 移出 MainActor（消除约 10s+ 的 MainActor 同步死循环占用） |
| **QA-16**（SE 录屏复核发现） | P2 | 就诊分享选择态底栏在 SE + AccessibilityM 下「分享原件（N）」按钮折成两行撑成高胖胶囊，「全选」与「已选 N 份」紧挨连读，底栏挤压列表使后续待选行难以点达；另测试侧仅看 `isHittable` 未按 AGENTS 规则核对 `frame.maxY` 在底栏上方导致空点 | SE 375×667 大字体失败录屏逐帧复核（连续 3 次点击第 3 行未生效、录屏画面底栏折行铁证） | 修复后 SE 全量 `AdaptiveQaUITests` **13/13 通过**（`testShareConfirmLayoutAccessibilityMDark` 16.78s、`testShareConfirmLayoutAndCancelKeepsSelection` 38.07s），并新增选择态底栏与三份勾选截图复核通过 |

---

## 四、关键修复实现说明（按子系统）

1. **事务内核 `ios/MedArchive/Services/Persistence.swift`**
   - `PersistenceContextState` 记录 `depth`、`pendingError`、`postCommit`，存放在按 `ObjectIdentifier(context)` 索引的静态表（`@MainActor` 隔离，最外层退出时移除条目，无对象复用串扰）。
   - 只有最外层 `transaction` 创建 `ContextChangeGuard` 并在闭包成功后检查 `pendingError == nil` 再 `context.save()` 一次；保存成功后执行并清空 `postCommit`；任一步抛错或存在 `pendingError` 则先清空 `postCommit` 再 `guardState.undo`。
   - 嵌套 `transaction` 只执行闭包、不 `save()`；抛错时写入 `state.pendingError`（仅首个错误）并继续抛出。因此即便嵌套 `Persistence.update` 捕获返回 `false` 或外层闭包捕获后继续返回，最外层也拒绝提交并整体回滚——从机制上根绝部分落库，无需依赖脆弱的调用方自觉。
   - `ContextChangeGuard` 以 `context.hasChanges || inserted/deleted/changedModelsArray 非空` 判定先前未保存修改：原本干净时 `rollback()` 保证 `hasChanges == false`（满足既有 `RegressionTests` 断言）；已有先前修改时不做全局 `rollback()`，只删除本次新插入对象，保住前台未保存输入。
   - 新增 `Persistence.afterCommit` 承载所有物理原件删除副作用，所有删除闭包只捕获值类型（`digest`/`storedFileName` 字符串与 `store`），在执行时按当前库内引用复查，避免捕获模型对象与悬空引用。

2. **OCR 回写合并 `ArchiveRepository.applyOCRWritebackCandidates`（`ArchiveRepository+Candidates.swift`）**
   - 复用 `AIService.isUserLockedCandidate` 与 `AIService.semanticMergeKey`（由 `private` 放宽为模块内 `internal`，规则单一事实源不分叉）。
   - 首次无任何历史候选/确认/忽略时直接走原 `saveCandidates`，保证初始识别零行为差异。
   - 有历史候选时：保留用户锁定项（`user_picked`/`manual_add` 等）、`user_cleared` 标记与全部已确认/已忽略项；`user_cleared` 日期/医院与锁定/已确认的单值 kind 加入 `blockedSingletonKinds`；锁定/已确认的指标/用药/疾病加入 `suppressedSemanticKeys`；费用不参与名称键抑制（遵循 AGENTS 费用契约）；未触碰旧规则候选由新 OCR 替换，最后经 `saveCandidates` 按指纹继承确认/忽略状态。

3. **OCR 取消即时恢复（`OCRService.recognizeSingleCGImage`）**
   - 新增锁保护的 `OCRContinuationBox<T: Sendable>`（`store(_:)` + `resumeOnce(with:)`，内部记录 `finishedResult`）：若 `onCancel` 先于 `withCheckedThrowingContinuation` 的 `store` 到达，`store` 会立即用已记录的 `CancellationError` 恢复传入的 continuation；若 `store` 先到，`resumeOnce` 取出 continuation 清空引用并在**锁外**执行 `resume(with:)` 防重入死锁，后续重复 `resumeOnce` 均为安全空操作。
   - `onCancel` 先 `requestBox.cancel()`（置标志并 `request.cancel()` 尝试中断），随后立即 `contBox.resumeOnce(with: .failure(CancellationError()))`；Vision 回调、`perform` 返回兜底与 catch 四处统一改走 `contBox.resumeOnce`，从结构上保证取消后 continuation 一定及时恢复且只恢复一次。
   - 红灯证据：`/tmp/lma-ocr-cancel-red.log` 等两轮全量单测失败日志。深查发现叠加了两层因素：① 产品层 `onCancel` 未立即恢复 continuation（修复前依赖 Vision 回调或 `perform` 返回）；② 测试层 MainActor 并行拥塞——全量 Swift Testing 并行启动时上百个 `@MainActor` 测试的同步段（含 `ModelContainer` 初始化与两个标在 `@MainActor` 下的纯 CPU 模糊循环，其中一个 3000 例 fuzz 单测同步占 MainActor 约 8.3s）在 MainActor 串行队列上堆出约 30s 积压，日志中大量测试集中报 `after ~31.4s` 同一完成时刻。既有测试用继承 MainActor 的 `Task {}` 启动 OCR，任务本体排在 MainActor 积压之后超过 20s 才被 detached 20s 计时器判负。两层一并修复后：产品取消由 `OCRContinuationBox` 保证立即恢复，测试用 `Task.detached`（与生产 `DocumentIngestService` 一致）并让纯函数 fuzz 脱离 MainActor，消除排队噪声干扰。

4. **分享预检 `ShareTempFileStore.prepareBatchFromStore` + `ShareDocumentsConfirmSheet`**
   - 逐份在 `autoreleasepool` 内 `store.data(for:)` 读取并 `.atomic` + `.completeFileProtection` 写入 `.complete` 目录，内存峰值不超过单份最大文件；循环首尾检查 `isCancelled`，任一不可读收集全部失败标签、写不完整或取消均删除整个目录。
   - 视图层 `SharePrepareToken`（`NSLock` 保护布尔位，`@unchecked Sendable`）与 `prepareTask` 在取消按钮和 `.onDisappear` 时一并取消；后台 `await` 返回后先检查 token 与 `Task.isCancelled` 及 `outcome.cancelled`，若已取消清理目录后直接返回，不触碰 UI 状态。

5. **自适应布局与弹窗高度**
   - `EncounterDetailView.documentTypeSummaryRow`：外层 `HStack(spacing: 8)`，左侧 `ScrollView(.horizontal)` 只装类型胶囊，右侧 `选择分享` 按钮 `.fixedSize()` 固定行尾（有 2 种类型 + 大字体时立即可见可点，由原先横向屏外不可达变为首屏固定可达）。
   - `EncounterDetailView.normalEncounterDocumentRow`：行 Button（缩略图+标题副标题，`accessibilityLabel` 与 `encounter_doc_row_*` 契约不变）+ 32×32 `primarySoft` 圆角铅笔（`doc_rename_*`）+ 最右 chevron 打开小按钮（`查看原件：标题` label + `encounter_open_doc_*` 标识），无外层手势竞争。
   - `SavedFilesConfirmationSheet`：`detent` 状态驱动内部 `.presentationDetents([.medium, .large], selection: $detent)`，复杂结果初始 `.large`、单份纯成功 `.medium`；非纯成功头部改紧凑横向 40pt 图标；卡片顺序为头部 → 失败/重复问题卡 → 勾选/信息卡 → 纯成功缩略图条；单份信息行 `saved_single_file_preview_row` 无勾选框、点按直接预览；`saved_confirm_done` 三等分次按钮样式；三条提示 `.fixedSize(horizontal: false, vertical: true)` 完整换行。
   - `ReviewArchivePlanSheet` 操作面板「移到：」过滤 `inbox` 伪分组，消除重复按钮。
   - `DocumentMetaEditSheet` 增加 `doc_meta_limit_hint` 与 60 字保存禁用。

6. **测试基础设施（仅 DEBUG 生效）**
   - `MedArchiveApp` 新增 `forcedDynamicTypeSizeForUITest`：启动参数含 `-UITestAccessibilityM` 时 `RootTabView().dynamicTypeSize(DynamicTypeSize.accessibility1)`（对应 UIKit `UICTContentSizeCategoryAccessibilityM`，`isAccessibilitySize == true`），不改模拟器全局设置、不影响默认测试与 Release 包（`#if DEBUG` 包裹）。深色沿用既有 `-UITestDarkMode`。
   - 新增 `ios/MedArchiveTests/DeepQATests.swift`（28 个 Swift Testing 测试）、`ios/MedArchiveUITests/DeepQaUITests.swift`（2 个 XCUITest）、`ios/MedArchiveUITests/AdaptiveQaUITests.swift`（13 个跨屏幕尺寸自适应 XCUITest）。
   - 测试工程目录均为文件夹同步组（fileSystemSynchronizedGroups），新文件自动纳入 target，无需改 `project.pbxproj`（工程文件 SHA 全程未变）。

---

## 五、证伪排除的假设与模糊/属性测试规模

### 5.1 证伪排除的假设（避免误改健康实现）

1. **分组操作面板点「查看原图」会被弹窗关闭吞掉** → `DeepQaUITests.testGroupPlanDialogPeekOriginalReliablyOpensAndReturns` 两次独立运行 21.29s / 20.70s 通过（全屏查看器稳定打开、关闭后回到分组总览），保留为回归测试。
2. **`ScannedPDFAssembler` 合并 20 张 12MP 照片驻留近 1GB 位图** → 实测 20×3000×4000 照片合并前后 `task_info` `phys_footprint` 从 253.6MB 到 259.7MB，**驻留增量仅 6.2MB**（输出 PDF 2.74MB），`PDFPage(image:)` 即时序列化页面未驻留位图；保留 `< 200MB` 阈值断言作防线。
3. **相机 EXIF orientation=6 合并后横竖颠倒** → 实测页面 mediaBox 为 `600×1200`（竖版），方向处理正确，已纳入上述测试断言。
4. **`DocumentPreview.decodePreviewImage` 大图不降采样导致预览 OOM** → 实测 3000×4500 PNG 在 `maxPixelSize=400` 与 `1600` 下像素最长边均不超过上限且未过度缩小；保留 `previewDecodeDownsamplesLargeImageToMaxPixelSize` 防线。
5. **`AppLockService` 因 `.onAppear`/`.onChange(scenePhase)`/`.onChange(autoUnlock)` 三重触发重复弹 Face ID 互相取消** → 核查 `unlock()` 已有 `guard isLocked, !bypassForUITesting, !isAuthenticating` 防重入、`authGeneration` 过期回调丢弃、`.userCancel/.systemCancel/.appCancel` 不显示错误文案，提示统一为「上方按钮」（用户截图来自旧版文案，现行代码已正确）。锁定状态机由既有 mock `BiometricContext` 单测覆盖并通过。
6. **`NSUndoManager` 嵌套分组可作 SwiftData savepoint** → 实证探针在 SwiftData 上抛 `NSInternalInconsistencyException`（`undo: NSUndoManager ... is in invalid state, undo was called with too many nested undo groups`）并终止进程；探针测试已移除，改用自研深度合并 + poison 机制。
7. **原生 `ModelContext.transaction` 提供原子回滚** → 实证探针显示其闭包正常返回即自动 `context.save()`（内层抛错被捕获后内层数据仍随外层提交落库），顶层抛错也不清理内存脏修改；因此继续使用并加固自有 `Persistence.transaction`。

### 5.2 确定性伪随机 / 属性测试规模（固定种子可复现）

- **PRNG**：自实现 `SplitMix64`（`state &+= 0x9E3779B97F4A7C15` 等标准常量），跨运行完全可复现，不依赖系统随机种子。
- **查询与分享命名 fuzz**（`fuzzTokenizeSearchPlannerAndShareNamingInvariants`，seed `0x5EED_2026_1222`，**3000 例**）：字符表混合中文医疗字、月份数字、英文、连字符/冒号、中英文标点、换行、emoji、引号、反斜杠与路径字符，注入科室前缀与 `N月` 前缀、约 1/7 超长串（80 字）及快照重复 ID。断言：token 全部非空、搜索不崩溃、`documentIDs` 无重复 UUID、外发文件名不含 `/`、`\` 且不以 `.` 开头、大小写不敏感唯一。（修复前去重后曾在此抓到 15 处重复 ID 红灯。）
- **搜索与筛选代数性质 fuzz**（`fuzzSearchAndFilterAlgebraicInvariants`，seed `0xA1B2_C3D4_2026`，**400 组随机语料×查询×筛选组合**）：验证结果 ID 唯一且属于快照、原子词任意排列结果集合不变（交换律）、追加约束词结果集合单调不增（AND 收窄）、空筛选恒等、非空筛选满足 `IDs(q,f) == IDs(q,∅) ∩ IDs("",f)`、非空筛选结果唯一。
- **同组扩选 fuzz**（`fuzzSimilarSelectionAlwaysSupersetAndWithinPool`，seed `0xBEEF_1234`，**60 个随机 20 单据池**）：断言结果始终为原选中集合的超集且不超出输入池（输入池含随机缺日期、缺医院组合与重复 `ingest` 防重保护）。

### 5.3 首轮即通过并锁定的安全不变量（无缺陷，补测试加固）

- 撤销幂等/部分跳过/成员切换拒绝/已确认指标保留：`undoPromptIsIdempotentSkipsMovedDocsAndPreservesConfirmedRecords`。
- 跨成员混合批次只归档主成员且其他成员计入待整理：`mixedMemberBatchClusterArchiveNeverTouchesOtherMembersFiles`。
- 多选合并幂等与过期 ID 拒绝：`mergeSelectedDocumentsIsIdempotentAndRejectsStaleIDs`。
- 重叠 docID 分簇事务整批回滚：`attachGroupsWithOverlappingDocIDsRollsBackCompletely`。
- 先归档后完成 OCR 不丢归属、不自动确认指标：`unreadyDocGroupArchivedBeforeOCRFinishesKeepsEncounterWhenOCRWritesBack`。
- 安全与隐私静态核查：`ZipArchive` 拒绝 `..`/前导 `/`/`\`/重名并限制条目数（≤5000）、压缩比（≤200）、单项与总字节；锁屏遮罩用独立高层级 `UIWindow` 覆盖全部 sheet 与多任务快照（`.inactive` 除首次相机权限弹窗外一律遮罩）；全仓无 `UNMutableNotificationContent` 推送正文；分享扩展流式拷贝 PDF + ImageIO 降采样 + `.complete` 文件保护；`ArchitectureBaselineTests` 全过。

---

## 六、窄屏 SE / 深色 / AccessibilityM 适配验证与截图人工复核

### 6.1 验证方式

- **SE 窄屏模拟器**：`LMA-QA-SE`（`E5C2D2FF-6BDE-41EE-A0AE-30FCDEA4BCCD`，iPhone SE 第三代，375×667pt，750×1334 像素 @2x）。
- **深色**：`-UITestDarkMode`（`.preferredColorScheme(.dark)`，App 内环境覆盖）。
- **AccessibilityM**：`-UITestAccessibilityM`（`DynamicTypeSize.accessibility1`）。
- **自适应断言**：所有 frame 断言均相对当前 `app.frame`（屏宽/屏高），检查左右不越出窗口、上下不越出窗口、宽度非零、关键按钮两两 `intersection` 面积 ≤1pt²、按钮 `isHittable` 且可真实点开目标页；键盘断言检查 `keyboard_dismiss_done` 存在、在窗口内、点击后消失且底部/原图恢复；滚动查找使用人类节奏短距拖拽（`press(forDuration: 0.12, thenDragTo:)`）并在 `isHittable` 时立即停止，避免整屏惯性快滑甩过目标；对状态驱动选择行采用「点击后核对选中计数生效再点下一行」。
- **截图采集**：测试内 `XCTAttachment`（`keepAlways`）写入 `.xcresult`，用 `xcrun xcresulttool export attachments` 导出 PNG 后逐张人工目视复核（非仅凭 `exists`/`isHittable`）。

### 6.2 截图人工复核清单与结论

复核过的代表性截图（导出目录与文件名，终验冻结版目录见第八节）：

| 画面 | 复核来源（代表性 PNG 文件名） | 人工复核结论 |
|---|---|---|
| 核对页键盘弹起（常规浅色） | `常规-核对键盘-键盘弹起.png` | 「收起键盘」为单层玻璃胶囊无重影；顶部显示原图图标按钮；候选行清晰可见；无双重胶囊/灰条套胶囊 |
| 核对页键盘收起（大字体深色） | `大字体深色-核对键盘-键盘收起.png` | 原图 200pt 面板恢复；名称草稿与「还原」清晰；底部「保存到…分组归档」与「确认本张指标并继续」无遮挡；深色卡片与青色按钮对比好 |
| 核对页键盘收起（SE 常规） | SE `常规-核对键盘-键盘收起.png`（375pt） | 原图、名称、首条候选与底部主按钮同屏可见无重叠，间距正常 |
| 录入面板（大字体深色） | `大字体深色-录入面板.png` | 「拍照存文件 / 记一次就诊」双主卡并列，标题与副标题均完整无截断；「从相册选图 / 从文件导入」并列可读；微信导入说明两行清晰；深色系无浅色串色块（原件缩略图为白色图像本身属正常内容） |
| 手动保存就诊直达详情（大字体深色） | `大字体深色-保存后直达就诊详情.png` | 保存后直达新就诊详情露出「加文件」等操作，页面无错位 |
| 就诊详情四直出按钮与文件行（常规、大字体深色、SE 常规） | `常规-就诊详情-摘要卡四按钮.png`、`大字体深色-就诊详情-摘要卡四按钮.png`、SE `常规-就诊详情-摘要卡四按钮.png` | 常规与 SE 四按钮单行排列文字完整；AccessibilityM 自动降为 2×2 网格清晰可读；调整后文件行为「缩略图+文字 → 圆角浅底铅笔 → 最右 chevron」，整齐符合平台习惯，不再错位重叠；无「点标签选类型」冗余小字 |
| 多份冲突保存页（大字体，默认 `.large`） | `大字体-多份冲突保存页初始弹窗.png`（main5 版） | 默认大弹窗后两颗勾选框 + 日期·医院 + 预览按钮首屏可见；两条提示完整换行无省略（橙色提示两行完整显示「也可直接按组整理全部」）；缩略图与三颗等宽底栏按钮同屏呈现 |
| 单份非纯成功保存页（大字体/常规，默认 `.large`） | `单份非纯成功保存页.png`（main5 版） | 紧凑头部 + 失败卡（重选入口）+ 跨成员重复卡（查看原件/纠正归属）+ 已保存文件信息行（无假勾选框、点行预览）+ 底部主/次按钮同屏全部可见，无需窄窗翻找 |
| 分组归档总览操作面板（大字体） | `大字体-分组总览-单据操作面板.png`（main5 版） | 去掉重复的 `移到：留在待整理` 后菜单缩短为「查看原图 / 单独新建 / 各组移到 / 留在待整理」，层次清楚；iOS 26 原生锚定气泡样式，点外部遮罩可稳定关闭并恢复底部按钮 |
| 分享预检（常规浅色 & 大字体深色） | `常规-分享预检.png`、`大字体深色-分享预检.png`（main5 版） | 外发文件名 `血常规.png` / `血常规 2.png` 序号清晰；大字体深色下卡片、文字、底部 `分享原件（3）` 对比清晰、无截断 |
| 首页深色滚动与组合搜索 | `深色-首页滚动到底部.png`、`深色-组合搜索结果.png`（含 SE 版） | SE 滚到底部时末尾就诊卡片完整位于自定义底栏上方不被遮挡（底栏与撤销横幅兄弟停靠契约有效）；深色首页卡片、徽标、底栏对比清晰无串色 |


### 6.3 最终冻结源码 SE 终验截图复核（`/tmp/lma-final-se-shots/named/`，共 23 张）

在第一段门禁通过且 `FROZEN_SOURCE_IDENTICAL=YES` 的同一份二进制上导出并逐张复核，补充重点确认：

- `大字体深色-就诊文件区固定选择分享入口.png`：**「选择分享」固定在行尾右侧完整可见**；左侧类型胶囊在独立横向 ScrollView 中可横滑（右缘露出半个胶囊形成自然的可滑动提示），不再把分享入口挤到屏外；2×2 摘要按钮、铅笔+chevron 文件行在深色下清晰无串色。
- `大字体深色-分享选择态底栏与三份勾选.png`：3 行清晰勾选打勾（第 4 行未选空心圈清楚区分）；底栏上排「全选」居左与「已选 3 份」居右分离，下排通栏单行「分享原件（3）」按钮完整醒目不再折行；列表完整止于底栏上方。
- `大字体-多份冲突保存页初始弹窗.png` 与 `单份非纯成功保存页.png`（SE 375pt 大字体版）：两类复杂保存页默认 `.large` 后在窄屏下同屏完整呈现问题卡、勾选/信息行、完整换行提示（两条灰/橙提示均无省略号）与底部等宽按钮，无需在半屏窄缝中翻找。

> 说明：大字体下个别次要副标题（如就诊行尾部的 `点击查看原图` 提示后缀、底栏「保存到」目标预览长字符串）出现省略号截断，但核心信息（单据类型、完整 `YYYY-MM-DD` 日期、主按钮文案、目标类型）均完整可读，且入口可点开查看完整内容；属可接受的窄屏自适应表现。为保留既有测试契约（`label CONTAINS '点击查看原图'` 与按钮文案），未删减这些契约文案。

---

## 七、既有契约与文档同步

- `AGENTS.md` 已同步新增/加固红线与契约：嵌套事务单次 `save` + poison 拒提交 + `afterCommit` 物理删除时机、合并严格 `encounter?.id` 相等、`openDocMetaEdit`/`shouldDismissAfterMetaEdit`、OCR 回写 `applyOCRWritebackCandidates` 与编辑中跳过重载、单份保存信息行无假勾选框与 `.large` 复杂默认弹窗、类型胶囊与固定「选择分享」分离、就诊行尾部顺序与 chevron 显式中文无障碍标签、分组面板「移到：」排除 `inbox` 重复项、`-UITestAccessibilityM` 与自适应滚动/`automationType 14` 无类型查询约定。
- 并行会话同样可能编辑 `AGENTS.md`：本轮所有修改均采用精确唯一字符串替换，未覆盖或回退其他会话段落。

---

## 八、最终冻结源码门禁执行结果（实测终值）

### 8.1 冻结源码指纹一致性证明

- 指纹算法：对仓库 `ios/` 下全部 `*.swift` 文件逐个 `shasum` 并与 `ios/MedArchive.xcodeproj/project.pbxproj` 的 SHA1 汇总排序后再取总 SHA1（`docs/` 报告文档不在指纹内，允许门禁期间撰写报告而不触碰源码）。
- 第一段开始指纹：`7da302d0a14e7d80b4a17720917bc54e63cbba62`
- 第一段结束指纹：`7da302d0a14e7d80b4a17720917bc54e63cbba62`（`FROZEN_SOURCE_IDENTICAL=YES`）
- 第二段（全量 UI）前后指纹：见 8.3（脚本强制校验与第一段指纹完全相等，且全量 UI 结束后再次校验相等）。

### 8.2 第一段门禁实测终值（全部通过，`STAGE5_PART1_PASS`）

| 门禁项 | 实测结果 | 日志 / 结果包证据路径 |
|---|---|---|
| Release 严格编译 | `xcodebuild build -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO SWIFT_TREAT_WARNINGS_AS_ERRORS=YES` → `RC=0`、`BUILD SUCCEEDED`、Swift 警告 **0**（`/tmp/lma-release-swift-warnings.txt` 为空） | `/tmp/lma-final-release.log`；DerivedData `/tmp/lma-dd-release-final` |
| Debug `build-for-testing` | `RC=0`、`TEST BUILD SUCCEEDED`、Swift 警告 **0** | `/tmp/lma-final-debug-build.log`（`/tmp/lma-debug-swift-warnings.txt` 为空） |
| 全量单元测试 `MedArchiveTests` | `RC=0`；`total=244`、`executed(nonSkipped)=243`、`failed=0`、`skipped=1`（唯一跳过为既有显式可选测试 `importsLiveDesktopExportedBackupWhenProvided()`，需环境变量 `LMA_LIVE_DESKTOP_BACKUP`，日志原话：`requires LMA_LIVE_DESKTOP_BACKUP; tracked fixture is tested separately`）；结果集合 `['Passed', 'Skipped']`；`assert_xcode_tests_executed.py --min 200` 通过 | `/tmp/lma-final-unit.log`、`/tmp/lma-final-unit.xcresult` |
| iOS core 规则与备份逻辑 | `bash scripts/verify_ios_core.sh` → `51/51 checks passed` | `/tmp/lma-stage5-part1-summary.log`（第一段完整门禁汇总输出副本） |
| 共享资源单一事实源检查 | `bash scripts/sync_shared_resources.sh --check` → 通过（rc=0，「shared/ 与 iOS 资源、测试契约夹具及兜底词典完全一致」）；附查 `sync_android_resources.sh --check` 本次亦 rc=0（纯信息记录，不属 iOS 判据） | 命令行实测输出 |
| 后端 Ruff | `ruff check backend/app backend/tests --select E9,F63,F7,F82` → `All checks passed!` | 命令行实测输出 |
| 后端 Pytest | `backend/.venv/bin/python -m pytest backend/tests` → **242 passed, 14 deselected**, 4 warnings（既有 Alembic 配置弃用警告，非本次引入） | `/tmp/lma-final-pytest.log` |
| dev-flow preflight | `P0=0  P1=0  P2=2`（2 条 P2 为已知提示：主版本 0.2.78 对应 Git Tag 仍为 v0.2.14、测试 target `CURRENT_PROJECT_VERSION=1` 提示） | preflight stdout |
| **SE 窄屏全量自适应专项 `AdaptiveQaUITests`** | 干净卸载 SE App 与 runner 后单次运行：**`SE_ADAPT_RC=0`，`total=13 executed=13 results=['Passed']`，0 失败、0 跳过**（用例覆盖常规/深色/AccessibilityM 及组合在 375×667 窄屏的布局、键盘、分享、弹窗链路） | `/tmp/lma-final-se-adapt.log`、`/tmp/lma-final-se-adapt.xcresult` |

### 8.3 主模拟器干净环境单次全量 XCUITest 实测终值（`MedArchiveUITests`）

全部通过（`STAGE5_PART2_PASS`）：

- **运行方式**：主模拟器 `D33B46E9-279E-4A56-B085-0C108D12E30E` 先 `terminate` 并 `uninstall` `com.cdcloud.localmedicalarchive` 与 `com.cdcloud.localmedicalarchive.uitests.xctrunner`（两条卸载命令均成功），随后对同一冻结构建执行一次且仅一次：
  `xcodebuild test-without-building -project ios/MedArchive.xcodeproj -scheme MedArchive -destination 'platform=iOS Simulator,id=D33B46E9-279E-4A56-B085-0C108D12E30E' -derivedDataPath /tmp/lma-dd-fresh -only-testing:MedArchiveUITests -resultBundlePath /tmp/lma-final-ui.xcresult`（未使用任何重试参数、未拆分套件拼结果）。
- **退出码与执行数**：`FULL_UI_RC=0`；`xcodebuild` 日志 `Executed 77 tests, with 0 failures (0 unexpected) in 1930.199 seconds`；`assert_xcode_tests_executed.py --min 1` 输出 `OK: /tmp/lma-final-ui.xcresult total=77 executed=77 results=['Passed']`。
- **严格汇总断言**：`FULL_UI_SUMMARY total=77 executed=77 skipped=0 failed=0 results=['Passed']`，`PY_ASSERT_RC=0`（同时断言 `executed == total`、`skipped == 0`、`failed == 0`、`results == ['Passed']`，0 非预期跳过满足且 0 跳过）。
- **覆盖套件**：`AdaptiveQaUITests`（13 项自适应专项）、`BatchArchiveFlowUITests`、`DeepQaUITests`（2 项深查 UI）、`MedArchiveUITests`、`NewUserExperienceWalkthroughTests`（含 `testDarkModeKeyScreens` 深色关键页与 `testDemoModeAllScreensJourney` 全流程）、`ReportImprovementUITests`、`TestPlanFunctionalUITests` 全部单次运行通过。
- **全量前后源码指纹**：`PART1_SHA = PART2_START_SHA = PART2_END_SHA = 7da302d0a14e7d80b4a17720917bc54e63cbba62`（`FROZEN_SOURCE_IDENTICAL=YES`）。即第一段所有门禁与第二段单次全量 UI 全部在同一份冻结源码与工程文件上完成。
- **全量后 preflight 复检**：`P0=0  P1=0  P2=2`（仍为 2 条已知版本 Tag / 测试 target build 提示）。
- **证据路径**：
  - 全量日志 `/tmp/lma-final-ui.log`；结果包 `/tmp/lma-final-ui.xcresult`
  - 第一段汇总输出副本 `/tmp/lma-stage5-part1-summary.log`
  - 全量终验导出附件 `/tmp/lma-final-ui-shots/raw`（按可读名整理的 PNG 113 张位于 `/tmp/lma-final-ui-shots/named/`）
  - SE 终验截图 `/tmp/lma-final-se-shots/named/`（23 张）
- **全量终验截图人工复核补充**（主模拟器 393×852pt，单次全量运行实际产物）：
  - 复核了 `大字体深色-就诊文件区固定选择分享入口.png`、`常规-就诊文件区固定选择分享入口.png`、`大字体深色-分享选择态底栏与三份勾选.png`、`大字体-多份冲突保存页初始弹窗.png`、`单份非纯成功保存页.png`、`大字体深色-核对键盘-键盘收起.png` 及既有 `30-深色-首页`/`31-深色-核对页`/`56-就诊详情四个直出按钮` 等系列截图。
  - 结论：深色对比清晰无串色、无黑白模式突兀跳变；「选择分享」固定行尾完整可见；分享选择底栏在大字体下两行排布整齐、分享按钮单行通栏无折行；复杂保存页勾选框与提示完整同屏呈现；核对页原图、名称与底部主按钮层次清晰无遮挡。
  - 诚实记录一处非阻断视觉现象：在 `大字体深色-分享选择态底栏与三份勾选.png` 的特定滚动停止位置，列表最底部「删除这次就诊」行恰好停在 `.safeAreaInset` 底栏上缘处露出上半截（ScrollView 安全区边界的正常半行停靠态，非底栏叠加遮死）；全量中所有涉及删除就诊/滑到底部的 UI 测试均通过，证明继续上滑即可完整露出并点击，不存在不可达遮挡。

---

## 九、真机专属 `NOT_VERIFIED` 项（未在模拟器/本地环境中验证，不宣称已通过）

1. **真机相机扫描与真实单据 OCR 准确率**：VisionKit 实拍（自动拉直、去阴影、连拍成 PDF）与真实医院处方/检验单/体检报告在真机摄像头下的识别准确率未在真机实测（模拟器使用渲染图与既有虚构样本夹具验证链路）。
2. **真机 Face ID / 设备密码解锁**：真人 Face ID 成功、失败重试、连续失败锁定后转密码、密码解锁全流程未在真机执行（模拟器测试使用 `-DisableAppLock`，状态机由 mock `BiometricContext` 单测覆盖）。
3. **微信 App 内真实分享链路**：微信聊天内「用其他应用打开 / 分享 → 存入就诊档案」扩展名显示、微信单次最多 10 个文件限制下的分两批引导实操、分享扩展在真机系统内存限额下的表现未在微信真机实测。
4. **第三方接收 App 真实接收多份文件**：系统 `UIActivityViewController` 分享到微信/邮件/第三方文件管理 App 后，接收端真实落盘并逐份打开多份原件未验证（模拟器验证了预检文件名/份数、原子临时副本生成与 `UIActivityViewController` 拉起/取消回调）。
5. **真人可用性计时（目标验收标准）**：产品建议的「10 秒内保存一份医院文件、20 秒内找到几个月前一份指定报告」未做真实用户（尤其不熟悉智能手机操作的长辈）计时测试；当前结论基于流程走查、模拟器端到端与截图复核。
6. **远端 CI（Xcode 26.6 等）**：按 Goal 要求未 `commit`/`push`，未触发 GitHub 远端 CI；本轮全部验证在本地 Xcode 27.2 / iOS 27.2 模拟器完成。合并推送前建议在远端 CI 支持的 Xcode/iOS 版本上复跑一次全量单测与 UI。
7. **真机极端存储/断电场景**：磁盘真写满（ENOSPC 真机触发）、设备断电/强杀发生在 SwiftData 提交与物理文件写入交错瞬间的恢复未做真机物理故障注入（已通过模拟写失败/抛错注入验证 `Persistence` 回滚与 `afterCommit` 清理语义）。

---

## 十、交付状态

- 源码与测试修复已落地于工作区并通过上述自动化验证；**未 `git commit`、未 `git push`**。
- 工作区同时存在并行 Android 会话的未提交改动与新增文件（`android/`、`docs/reviews/android-*` 等），本轮**未触碰、未纳入任何提交**；若需提交本轮 iOS 成果，必须按 `AGENTS.md` 纪律只精确 `git add` 本轮相关 iOS/文档文件（并先与用户确认是否连同进入 Goal 前已有的 iOS 报告改进未提交改动一起提交）。
