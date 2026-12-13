# 就诊档案 Android 第二轮复审与修复方案

2026-12-13 · [基线 cb073cd 至 6db69a7 的差异](https://github.com/cd-cloud/local-medical-archive/compare/cb073cd...6db69a7) · [第一轮报告](android-review.md)

**结论**　优先阻止真实单据进入演示档案，并修复已有库误合并成员、同一单据多次检测被过滤的问题。恢复演练应同时覆盖空库与已有档案。

## 第一轮问题复核

| 项目 | 复核结论 |
|---|---|
| A-01 | Kotlin 明文与加密样本均可由桌面导入、Swift 解码，尚未覆盖完整设备换机。 |
| A-02 | 已补导入导出原件校验、暂存和失败清理。已有同 ID 异内容见 R6。 |
| A-03 | 拼接绘制坐标及多页合并预检已改，核心规划测试通过。实际 Canvas 和 PDFBox 仍需设备验收。 |
| A-04 | 增加归属校验，但已有库的同名同年配对仍有 R2，指标恢复另见 R3。 |
| A-05 | 已改用单次查询和应用级 OCR。演示成员及失败暂存文件见 R1。 |
| A-06 | 锁定时提前返回，不再挂载业务弹窗。需真机验证后台切换、取消解锁和草稿恢复。 |
| A-07 | 手动就诊已写科室、摘要和手工来源，独立指标不再创建空就诊。 |
| A-08 | 明文和加密提示已区分，写入失败会报错。需补存储提供方失败测试。 |
| A-09 | [扫描 OCR](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/ocr/DocumentPipeline.kt#L294-L320)上限从 12 页提高到 100 页。超限仅写入 OCR 文本和引擎标志，核对页缺少明显提示及续扫入口。 |
| A-10 | Android CI 已完成核心测试和 Debug APK 构建。 |

## Android 端待修复问题

沿用第二轮问题编号。P0 涉及档案丢失或归属错误，建议在迁移前修复。P1 需在跨端交付前验证。

### R1 · P0 · Android 分享到演示成员后，退出演示会删除真实单据

**证据为源码路径。** [分享入口](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/ShareInboxActivity.kt#L33-L62)直接选中当前成员或第一位成员，没有排除 `isDemo`。只存在演示成员时，分享的真实 PDF 因此会入演示库。[添加正式成员](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/HomeScreens.kt#L54-L69)会调用[清除演示数据](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L117-L136)，删除演示成员的单据和应用内原件。该路径不涉及删除来源应用的文件。

**修复与验收**　只在已明确选定正式成员时归档。否则保留到私有暂存区，待用户确认归属。清理演示档案前检查历史版本混入的真实文件，提供迁出选项。[暂存导入](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L77-L97)也应只删除确认成功的文件。用仅有演示成员、演示与正式成员共存、含一份不可读文件的三种场景，验证退出演示后每份真实单据仍可找回。

### R2 · P0 · Android 已有库可把多个不同成员合并到同一人

**已单独执行仓储层 Kotlin 匹配分支。** 目标库有一名“妈妈”，出生年 1980。备份中两人同名同年、ID 各异，与本地都没有共同原件。[实际判断](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L708-L728)把两个外部 ID 都映射到同一个本地 ID。空库测试不会触发这一分支。该行为与[备份规范](../portable-backup-format.md#4-容量边界合并与单一原件约束)的一对一配对约定冲突。

**修复与验收**　先预留全部稳定 ID 匹配，再处理候选。不同 ID 仅凭称呼和年份不能自动合并。若采用共享原件规则，应限制每位本地成员最多配对一次。无原件交集时，以上用例恢复后应为三人，重复恢复仍为三人。

### R3 · P0 · Android 恢复同一单据的多次检测会丢记录

**已单独执行 Kotlin 指纹计算和集合判重分支。** 相同单据、指标、数值 6.0 和单位，ID 不同，检测时间为 08:00 与 10:00。第一次加入成功，第二次被过滤。[指标指纹](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L860-L884)未包含检测时间。该问题仅在关联单据时触发。相邻的[费用和用药逻辑](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L887-L923)也会忽略费用日期、用药频次等区别。

**修复与验收**　不同稳定 ID 在同一备份内默认保留。跨库确实要按内容配对时，纳入成员、就诊、单据、完整检测时间和业务字段，并执行一对一匹配。[日期解析](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L957-L965)遇到错误也应明确报错。两次检测恢复后应有两条，再导入不得增长。补测同额不同日费用、同药不同频次记录。

### R6 · P1 · 同一单据 ID 的新版原件可能被静默忽略

**桌面服务已复现，移动端为源码审阅。** 先导入一份单据，再导入 ID 相同、内容及摘要已变的新备份。桌面返回成功、零新增、无警告，旧内容保留。实际触发场景包括 [Android 多页合并](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L438-L451)沿用目标 ID 并替换内容。三端都有直接按 ID 跳过或复用的分支，见 [Android](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L786-L799)、[iOS](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/ios/MedArchive/Services/BackupService.swift#L409-L433)、[桌面](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L708-L722)。

**修复与验收**　相同 ID 先比较实际摘要。发生分歧时保留本地副本并提示版本冲突，允许另存新版。重复导入同一摘要仍应幂等。验证合并前后两次备份，确保新增页可恢复且指标关联到正确版本。

## 桌面端需配合修复的问题

以下问题由桌面端负责修复，移动端提供跨端回归样本。

### R4 · P0 · 桌面导入已有就诊时仍可能跨成员关联

**已在内存 SQLite 中用实际导出和导入服务复现。** 两个独立数据库对同一就诊 ID 有不同归属。备份中就诊与指标都属于甲，本地该就诊已归乙。导入返回成功且无警告，新增指标的成员是甲，关联就诊的成员是乙。这样的分歧可出现在一端改过成员归属的历史副本中。

[预检](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L482-L504)只检查包内关系。[复用本地就诊](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L677-L706)和[写入指标](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L813-L832)时未再次验证实际归属。

**修复与验收**　在上传原件前生成最终 ID 映射，校验本地就诊、单据与每条待写记录的实际成员。冲突时中止，指出冲突记录，目标库和原件库均不得变化。

## 验证情况与限制

使用 Kotlin 编译器直接编译核心模块并运行 JUnit，10 项测试通过，包含 28 个解析样本。共享资源检查通过。本机 Gradle 守护进程无法绑定本地端口。[本次 Android CI](https://github.com/cd-cloud/local-medical-archive/actions/runs/49121361371/job/151103180758) 已通过核心测试和 Debug APK 构建。尚未做完整真机换机演练。

后端测试 235 项通过，14 项未选中。复审使用虚构资料，未操作实际用户库。

iOS 整包上限为 2 GiB，仍需在内存中处理整包。[桌面上传接口](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/routers/system.py#L228-L231)限制 1 GiB，[Android 解包](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/core/src/main/kotlin/com/cdcloud/medarchive/core/backup/BackupArchiveCodec.kt#L183-L202)每层累计限制 1 GiB。大档案跨端前需明确目标端限制。

---

## 附：Android 侧修复落实情况（2026-12-13）

| 编号 | 状态 | 主要改动与验证 |
|---|---|---|
| R1 | 已修复 | `ShareInboxActivity` 只归档到已明确选定的正式成员或唯一正式成员；仅有演示成员或多位正式成员未选定时，先复制到 `pending_share` 暂存并引导选择归属。暂存文件通过 `sourcePaths` 逐份跟踪（含拼接组合），仅在确认入库或同 SHA 原件已存在后才删除，读取失败的保留并提示。退出演示时若演示成员下有用户导入的真实单据（演示种子本身不含单据），弹出「保留并迁出 / 不保留」确认；常规删除演示成员一律保底保留真实文件。 |
| R2 | 已修复 | `:core` `BackupImportPolicy.pairMembersOneToOne` 改为两轮配对：第一轮预留全部稳定 UUID 精确命中（不受备份顺序影响，同时规避 R7 同类问题）；第二轮仅对未配对的导入前本地成员，在「去空格忽略大小写同名 + 出生年不冲突 + 共享至少一份相同 SHA-256 原件」时做 1:1 配对，每位本地成员最多配对一次，同包内同名成员绝不互并。单测覆盖「本地 1 名妈妈(1980) + 备份 2 名同名同年妈妈」恢复后为 3 人、重复恢复仍为 3 人。 |
| R3 | 已修复 | 指标指纹纳入成员、指标、数值/文本、单位、**完整检测时间（精确到秒）**、单据与就诊 ID；费用纳入就诊、单据、总额/自付/医保与费用日期；用药纳入成员、药名、剂量、**频次**、开始日期、单据与就诊 ID。跨库内容配对使用 `OneToOneMatcher`（每个本地已有记录最多抵消一条，同备份内不同稳定 ID 默认保留）。新增 `PortableTimeParser`，`observedAt` 空白或非法直接报错中止，绝不兜底成导入当天。单测覆盖 08:00/10:00 同值检测、同额不同日费用、同药不同频次与非法时间拒绝。 |
| R6 | 已修复 | 同 ID 单据先比较 SHA-256：一致则幂等复用；不一致（如多页合并产生的新版）时保留本机原件，用 `versionedDocumentUuid(id, sha)` 确定性生成新 ID 另存新版，备份中的指标/费用/用药关联到对应版本，并在恢复完成提示中列出版本差异。重复导入同一备份按 SHA/新版 ID 幂等命中。 |
| A-09 | 已补齐提示 | 核对页对 `mlkit_chinese_pdf_partial` 的扫描 PDF 在列表顶部展示明显提示（仅识别前 100 页，可点「看原图」对照手动补录）。 |

**范围说明**：R4、R5、R7 属桌面端与 iOS 端修复项，本轮未改动 `backend/` 与 `ios/`；对应跨端配对与指纹场景已整理为 `:core` `RecheckRegressionTest`，可作为跨端对齐参考。真机分享/退出演示/多版本恢复仍建议真机复验。
