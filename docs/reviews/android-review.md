# 就诊档案 Android 审阅报告与修复方案

2026-12-13 · [审阅版本 cb073cd](https://github.com/cd-cloud/local-medical-archive/commit/cb073cdf7c38a3f622e50d9fc36990726dabd574) · Kotlin / Compose / Room

**发布建议**　先保证原件完整、成员隔离和跨端可恢复性。修复前建议保留相册、文件和旧设备上的原始资料，避免依赖自动拼图或多页合并生成的唯一副本。

## 结论与证据

| 编号 | 优先级 | 用户影响 | 证据 |
|---|---|---|---|
| A-01 | P0 | 含原件的 Android 备份无法按现有路径在 iOS、桌面端恢复 | 代码与合成包验证 |
| A-02 | P0 | 原件丢失或内容不一致时仍可能报告备份或恢复成功 | 源码审阅 |
| A-03 | P0 | 截图拼接覆盖上图并留下空白，多页合并可能缺页 | 坐标模拟与源码审阅 |
| A-04 | P0 | 同名成员或同哈希原件可能关联到另一位家人 | 源码审阅 |
| A-05 | P1 | 外部分享可能卡住，后续 OCR 任务可能被取消 | 源码审阅 |
| A-06 | P1 | 锁屏时独立弹窗可能仍显示病历 | 待真机验证 |
| A-07 | P1 | 手动就诊丢字段，独立记指标生成空就诊 | 源码审阅 |
| A-08 | P1 | 明文包可能被提示为已加密，输出失败也可能提示成功 | 源码审阅 |
| A-09 | P1 | 纯扫描 PDF 第 13 页起缺少识别结果 | 源码审阅 |
| A-10 | P1 | CI 未进入 APK 编译和核心测试 | GitHub Actions |

P0 建议阻断涉及原件处理和迁移的发布。P1 建议在相应功能对外承诺可用前解决。共享资源一致性检查已通过。本机未配置可用 JDK，没有构建 APK 或运行设备测试。下文的模拟只验证指定逻辑。

## 一、先修原件与数据归属

### A-01　按约定写入原件，保留旧版兼容

[Android 导出](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L514-L550) · [iOS 预检](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/BackupService.swift#L170-L177) · [桌面预检](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/backend/app/services/portable_backup.py#L439-L448)

Android 同时将 ZIP 条目和 `archiveFile` 写成 `documents/文件名`。另外两端会在前面补 `originals/`，最终查找不存在的 `originals/documents/文件名`。用同一模拟 PDF 构造两份带正确校验和的样本，标准路径在桌面导入成功，Android 路径报“备份缺少原始单据”。Swift 路径查找结果一致。

**修复**　新包统一写 `originals/`，逐件保证清单和 ZIP 路径一致。三端读取时兼容旧 `documents/`、标准路径和旧裸文件名。只接受明确支持的格式。多路径冲突、摘要冲突必须停止。既有 Android 备份应可直接迁移。

另一个兼容点是桌面导出的 `action_item` 候选。[Android 枚举](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/core/src/main/kotlin/com/cdcloud/medarchive/core/model/Models.kt#L26-L49)未声明该值。忽略未知 JSON 字段无法解决所有未知枚举值问题。建议按条解析、保留未知项并重映射核对下标，加入桌面复查待办样本。

**验收**　用真实 APK 分别导出加密包与明文包，在 iOS 和桌面空库中恢复，再反向导入 Android。核对附件数量、SHA-256、成员归属及确认和忽略状态。重复恢复不得产生新记录。

### A-02　拒绝生成和导入缺少原件的备份

[导出缺件分支](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L516-L527) · [导入缺件分支](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L595-L629)

导出时文件不存在仍生成单据条目。导入时取不到文件就 `continue`，且未把实际文件摘要与单据声明的 `sha256` 逐一比较。即使 ZIP 内已有文件的校验和都正确，清单引用的文件仍可能缺失。

**修复**　导出前核对每条单据的文件可读性与摘要。导入前完成格式、条目、原件、摘要与外键检查，再进入 Room 事务。文件先写入临时目录，登记待清理路径并在提交前验证落盘，失败时回滚并清理新增文件。原件实际缺失时返回受影响单据清单，避免提示成功。

**验收**　分别模拟原件缺失、原件内容变更、清单摘要不符、写入中断、磁盘空间不足。每种失败后原库数量、原件摘要保持不变，无半成品或孤立附件。

### A-03　修正自动拼图和多页合并

[拼接绘制](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/ocr/DocumentPipeline.kt#L167-L176) · [导入入口](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L107-L122) · [多页合并](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L349-L436)

**自动拼图**　下图绘制起点是 `-overlapPx`。用两张各高 1000 像素、重叠 200 像素的逐行编号数据模拟，1800 行结果中前 800 行被覆盖，末尾 800 行为空白。相册导入会直接保存拼图结果。这里验证了坐标计算，尚未运行 Android Canvas。

**修复**　用源矩形裁掉下图顶部重叠区，将剩余部分从 `top.height` 开始绘制。测试宽度差异并保留原图，无法可靠对齐时让用户选择独立保存。等用户核对完成后再决定是否清理源图。

**多页合并**　源文件不存在或图片解码失败会跳过该输入，只要输出有一页就可能继续替换目标、删除源记录和文件。现有路径还会将 PDF 页面栅格化，原生文字层无法保留。

**修复**　先校验全部输入及归属，统计预期页数。任一输入失败立即取消。优先保留 PDF 原生页，输出后重新打开核对页数、顺序和可读性，完成关联迁移与事务提交后才清理旧文件。

**验收**　拼图样本逐行应为 0 到 1799，接缝不重复、末尾无空白。多页测试覆盖图片、原生 PDF、混合输入、缺件和损坏图片。失败后源文件、记录和关联全部保留。

### A-04　分开处理文件去重和记录归属

[成员及单据映射](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L565-L615) · [后续关联](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L646-L677) · [Room 唯一索引](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/data/Entities.kt#L32-L35)

Android 在姓名和出生年都相同时复用成员，两者出生年都为空也能匹配。相同哈希命中已有单据时，代码直接复用原单据 ID，未确认已有成员与导入成员相同。此后指标、用药可能引用他人单据。

**修复**　优先按稳定 ID 识别成员，其他匹配进入预览。按哈希复用前检查成员和就诊归属。当前哈希有唯一索引，短期遇到跨成员冲突应停止并提示。长期如需共享底层文件，分离文件实体与成员的业务关联。归档、合并及恢复都使用相同归属校验。

**验收**　同名且出生年为空的两个不同 ID 保持独立。甲已有文件、乙导入同一文件时，甲的记录不被改写，乙的指标及用药不引用甲的单据。重复导入同一成员同一包保持幂等。

## 二、修复日常录入和隐私问题

### A-05　让外部分享完成一次导入

[分享入口](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/ShareInboxActivity.kt#L26-L70) · [成员查询](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/data/Daos.kt#L13-L17)

Room 的持续数据流使用 `collect`。`return@collect` 只结束本次回调，后续文件处理会等待整个流结束。此外，当前 OCR 任务挂在即将关闭的 Activity 生命周期上。

**修复**　使用 `first()` 或 DAO 一次性查询。没有成员时引导建档或选择成员，避免真实单据落入演示档案。分享权限有效期内先复制到应用私有暂存区，再由可恢复的后台任务执行 OCR，维护待处理、成功和失败状态。

**验收**　冷启动、已在前台、无成员、锁定、单图、多图和 PDF 各测试一次。分享页关闭或进程重启后仍可继续，重复进入不会重复归档。

### A-06　锁定状态统一控制所有敏感窗口

[主界面](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L241-L291) · [核对弹窗](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L100-L109)

遮罩位于主界面内，核对弹窗由独立的 `Dialog` 展示。需要确认后台返回和外部分享唤起时，弹窗是否仍可见或可操作。

**修复**　锁定时只渲染解锁界面，暂停所有敏感对话框、底部面板和原件预览。保留待核对记录 ID，验证成功后恢复流程。锁定前保护未保存草稿。

**验收**　在真机上分别打开原图、核对、手动录入和设置弹窗，切后台再返回，测试取消验证、旋转与分享唤起。解锁前不得显示或操作病历内容。

### A-07　独立保存手动就诊与手动指标

[手动录入](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L176-L201) · [创建就诊](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L309-L321)

科室和摘要未传给仓储层，手工就诊被标为 `scan`。独立录指标时，空就诊 ID 触发新建就诊，返回值被忽略，指标仍未关联该就诊。

**修复与验收**　新增明确的手工保存方法，持久化所有表单字段及 `manual` 来源。独立指标直接入库，选定就诊时校验归属。重启后科室、摘要仍在。新增一条独立指标时就诊数增量为 0，指标数增量为 1。

### A-08　导出提示必须反映实际结果

[导出操作](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L205-L214) · [加密条件](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/core/src/main/kotlin/com/cdcloud/medarchive/core/backup/BackupArchiveCodec.kt#L94-L118)

空密码生成明文包，提示仍称“加密备份已导出”。输出流为空时也可能走到成功提示。

**修复与验收**　空密码先弹出明文风险确认，根据实际包类型提示。输出流为空、写入或关闭失败均提示失败。分别验证明文、加密、取消保存和存储提供方失败。

### A-09　明确扫描 PDF 的识别范围

[PDF 识别](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/android/app/src/main/java/com/cdcloud/medarchive/ocr/DocumentPipeline.kt#L238-L285)

原生文字层不受这里的 12 页限制。回退到图片 OCR 时只读取前 12 页，部分成功没有区分状态。

**修复与验收**　分批处理并记录进度，若保留上限就显示“已识别 12/13 页”并允许继续。用第 13 页含唯一编号的纯扫描 PDF 测试，编号应可检索，或界面明确标记未完成。

## 三、恢复构建与回归验证

### A-10　先获得可运行的 APK

[本次 Android CI](https://github.com/cd-cloud/local-medical-archive/actions/runs/49112529858/job/151075403533) 在 `android-actions/setup-android@v3` 失败，尚未执行 Gradle 测试。当前提交已包含 Room 数据层，早期忽略该目录的问题已修复。

1. 查看 SDK 配置步骤的首条错误，确认 JDK 17、SDK 路径及项目所需平台。保留诊断输出，分别报告环境、测试和编译结果。
2. 从干净检出执行 `bash scripts/sync_android_resources.sh --check`，再在 `android/` 执行 `./gradlew --no-daemon :core:test :app:assembleDebug`。
3. 核心测试增加旧路径、未知候选和哈希冲突样本。设备测试覆盖 Room 回滚、Canvas 像素、分享生命周期、应用锁与保存失败。仅有 APK 构建成功仍不足以证明跨端恢复可用。

**推荐顺序**　从 A-10 获取可复验构建，同时处理 A-01 至 A-04。随后修复 A-05 至 A-09。发布前保存真实 APK 生成的全虚构样本，在 Android、iOS、桌面分别恢复并记录结果。

---

## 附：修复落实情况（2026-12-13）

| 编号 | 状态 | 主要改动与验证 |
|---|---|---|
| A-01 | Android 已修复 | `:core` 新增 `OriginalPathResolver` 与 `CandidateListCodec`。Android 导出统一写 `originals/<file>` 并使清单与 ZIP 条目一致；Android 读取兼容 `originals/`、旧 Android `documents/` 与裸文件名，多路径内容不一致即中止（桌面端原本已兼容三种路径；iOS 读取侧同步补齐中）。`CandidateKind` 增加 `ACTION_ITEM`/`UNKNOWN` 容错序列化，导入旧桌面含 `action_item` 的候选时自动过滤未支持项并重映射 `confirmedIndices`/`rejectedIndices`。已补 JVM 单测。 |
| A-02 | 已修复 | 导出逐件核对文件可读性与 SHA-256，异常时汇总受影响单据标题并中止；导入先校验 `format` 与全部原件路径/摘要，写入 `cacheDir/lma_import_*` 暂存后落盘并复核 SHA-256，全部包裹在 Room 事务中，失败回滚并清理暂存与已移动文件。 |
| A-03 | 已修复 | `renderStitched` 改用源/目标矩形绘制：上图 `[0, top.height)`，下图裁去顶部 `overlapPx` 后从 `top.height` 起绘制；`:core` `VerticalStitchPlanner` 单测验证两张 1000px（重叠 200px）逐行输出 `0..1799`。多页合并改用 PDFBox 原生追加 PDF 页（保留文字层）、图片转 PDF 页，先校验全部输入与归属并统计预期页数，输出后重开核对页数，事务提交前验证落盘，成功后才清理旧文件。 |
| A-04 | 已修复 | 恢复备份时成员仅按稳定 UUID 或「同名且双方出生年非空一致」匹配；同 SHA-256 单据若成员或就诊归属不同立即中止回滚。归档与多页合并同样校验成员/就诊归属一致。 |
| A-05 | 已修复 | `ShareInboxActivity` 改用一次性 `memberDao().all()` 替代永不结束的 `flow.collect`；OCR 挂到 `Application.appScope`；无成员时先复制到 `filesDir/pending_share` 并打开主界面建档，建成真实档案后自动导入（不落入演示档）；进程重启后 `resumePendingRecognition()` 自动续跑未完成识别。 |
| A-06 | 已修复 | `MainActivity` 锁定状态下直接提前返回、只渲染解锁页，所有业务 `Dialog`/`ModalBottomSheet` 均不挂载；核对弹窗设置 `SecureFlagPolicy.SecureOn`，并在 `ON_STOP` 时自动保存草稿，解锁后凭 `reviewDocIds` 恢复。 |
| A-07 | 已修复 | 新增 `createManualEncounter`（持久化全部表单字段，`sourceType = "manual"`）与 `addManualObservation`（校验归属，直接入库，不再触发空就诊）。 |
| A-08 | 已修复 | 设置页空密码点导出时先弹明文风险确认；`exportBackup` 检查 `openOutputStream` 非空并在 `use` 内完成写入与 flush，失败提示错误，成功按是否设密码分别提示「加密备份已导出」或「明文备份已导出（未设置密码）」。 |
| A-09 | 已修复 | 扫描版 PDF 移除静默 12 页截断，分批识别最多 100 页（每 4 页 `yield()`）；超过 100 页时在识别文本中明确标注「共 N 页，本次已识别前 100 页」并以 `mlkit_chinese_pdf_partial` 标记。 |
| A-10 | 已修复 | 移除 GitHub Actions 中与 runner 预装 SDK 冲突的 `android-actions/setup-android@v3`，改为检测预装 Platform 34 / Build-Tools 34.0.0，缺失时在 `$RUNNER_TEMP/android-sdk` 用户目录安装并写入 `android/local.properties`。本机已用 JDK 17 + SDK 34 跑通 `./gradlew --no-daemon :core:test :app:assembleDebug`（0 编译告警，生成 70 MB Debug APK）。 |

**仍待真机复验**：Android 真机上的 Canvas 拼接渲染、锁屏/外部分享唤起生命周期、SAF 导出失败分支，以及真实 APK 与 iPhone / 桌面端的三端互导回归。
