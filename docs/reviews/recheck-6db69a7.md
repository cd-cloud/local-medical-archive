# 就诊档案移动端修复复审

2026-12-13 · [基线 cb073cd 至 6db69a7 的差异](https://github.com/cd-cloud/local-medical-archive/compare/cb073cd...6db69a7) · 原报告 [iOS](ios-review.md) / [Android](android-review.md)

**结论**　大包解密、跨端原件路径和旧候选解码的原失败样本已通过。仍建议暂缓把现有档案整库迁移到另一台已有数据的设备，优先解决 R1 至 R4 和 R7。以下测试均使用虚构资料，未操作实际用户库。

## 优先处理的问题

### R1 · P0 · Android 分享到演示成员后，退出演示会删除真实单据

**证据为源码路径。** [分享入口](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/ShareInboxActivity.kt#L33-L62)直接选中当前成员或第一位成员，没有排除 `isDemo`。只存在演示成员时，分享的真实 PDF 因此会入演示库。[添加正式成员](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/HomeScreens.kt#L54-L69)会调用[清除演示数据](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L117-L136)，删除演示成员的单据和应用内原件。该路径不涉及删除来源应用的文件。

**修复与验收**　只在已明确选定正式成员时归档。否则保留到私有暂存区，待用户确认归属。清理演示档案前检查历史版本混入的真实文件，提供迁出选项。[暂存导入](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L77-L97)也应只删除确认成功的文件。用仅有演示成员、演示与正式成员共存、含一份不可读文件的三种场景，验证退出演示后每份真实单据仍可找回。

### R2 · P0 · Android 已有库可把多个不同成员合并到同一人

**已单独执行仓储层 Kotlin 匹配分支。** 目标库有一名“妈妈”，出生年 1980。备份中两人同名同年、ID 各异，与本地都没有共同原件。[实际判断](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L708-L728)把两个外部 ID 都映射到同一个本地 ID。空库测试不会触发这一分支。该行为与[备份规范](../portable-backup-format.md#4-容量边界合并与单一原件约束)的一对一配对约定冲突。

**修复与验收**　先预留全部稳定 ID 匹配，再处理候选。不同 ID 仅凭称呼和年份不能自动合并。若采用共享原件规则，应限制每位本地成员最多配对一次。无原件交集时，以上用例恢复后应为三人，重复恢复仍为三人。

### R3 · P0 · Android 恢复同一单据的多次检测会丢记录

**已单独执行 Kotlin 指纹计算和集合判重分支。** 相同单据、指标、数值 6.0 和单位，ID 不同，检测时间为 08:00 与 10:00。第一次加入成功，第二次被过滤。[指标指纹](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L860-L884)未包含检测时间。该问题仅在关联单据时触发。相邻的[费用和用药逻辑](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L887-L923)也会忽略费用日期、用药频次等区别。

**修复与验收**　不同稳定 ID 在同一备份内默认保留。跨库确实要按内容配对时，纳入成员、就诊、单据、完整检测时间和业务字段，并执行一对一匹配。[日期解析](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L957-L965)遇到错误也应明确报错。两次检测恢复后应有两条，再导入不得增长。补测同额不同日费用、同药不同频次记录。

### R4 · P0 · 桌面导入已有就诊时仍可能跨成员关联

**已在内存 SQLite 中用实际导出和导入服务复现。** 两个独立数据库对同一就诊 ID 有不同归属。备份中就诊与指标都属于甲，本地该就诊已归乙。导入返回成功且无警告，新增指标的成员是甲，关联就诊的成员是乙。这样的分歧可出现在一端改过成员归属的历史副本中。

[预检](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L482-L504)只检查包内关系。[复用本地就诊](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L677-L706)和[写入指标](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L813-L832)时未再次验证实际归属。

**修复与验收**　在上传原件前生成最终 ID 映射，校验本地就诊、单据与每条待写记录的实际成员。冲突时中止，指出冲突记录，目标库和原件库均不得变化。

### R5 · P1 · iOS 往返桌面时，同一 UUID 可能生成重复档案

**已用 Swift 编解码器和桌面数据库复现。** 桌面导出一位无附件的成员，按 [iOS 导出方式](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/ios/MedArchive/Services/BackupService.swift#L63-L72)用 Foundation 的 `UUID.uuidString` 格式化 ID 后重新加密。导回原桌面库，同一人出现两次，ID 仅十六进制字母大小写不同。该测试模拟 SwiftData 中的 ID 格式化步骤。

**修复与验收**　[桌面端](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L643-L675)对合法 UUID 建立一致的比较键，覆盖主键与引用，保留旧式非 UUID 标识。遇到历史大小写冲突先提示核对。无附件成员和纯手工就诊在桌面、iOS、Android 往返后数量与归属保持不变。

### R6 · P1 · 同一单据 ID 的新版原件可能被静默忽略

**桌面服务已复现，移动端为源码审阅。** 先导入一份单据，再导入 ID 相同、内容及摘要已变的新备份。桌面返回成功、零新增、无警告，旧内容保留。实际触发场景包括 [Android 多页合并](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L438-L451)沿用目标 ID 并替换内容。三端都有直接按 ID 跳过或复用的分支，见 [Android](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L786-L799)、[iOS](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/ios/MedArchive/Services/BackupService.swift#L409-L433)、[桌面](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L708-L722)。

**修复与验收**　相同 ID 先比较实际摘要。发生分歧时保留本地副本并提示版本冲突，允许另存新版。重复导入同一摘要仍应幂等。验证合并前后两次备份，确保新增页可恢复且指标关联到正确版本。

### R7 · P0 · iOS 与桌面端的同名配对结果受备份顺序影响

**桌面实际导入与独立 Swift 匹配分支均复现。** 本地有成员 A，备份有同名、出生年均为空的 A 和 B，B 的单据与本地 A 的一份原件摘要相同。只改变备份成员顺序，先 A 后 B 时保留两人，先 B 后 A 时只剩一人。桌面端两次都返回成功且无警告，第二次 B 的就诊被挂到 A 名下。Swift 测试从生产源码提取配对分支，以最小模型代替 SwiftData。

[iOS](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/ios/MedArchive/Services/BackupService.swift#L350-L374)和[桌面](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L643-L675)在遍历中同时执行精确匹配和按摘要配对。先处理 B 时，A 的本地 ID 尚未被预留。随后 A 按 ID 直接命中同一对象。

**修复与验收**　分两轮处理，先为包中所有精确 ID 预留本地对象，再从未配对对象中匹配。不同成员争用同一份原件时标明冲突，不能静默合并或丢弃关联。AB 和 BA 两种排列必须给出相同结果，就诊归属不变。

## 上次 17 项逐项复核

| 项目 | 复核结论 |
|---|---|
| I-01 | 32 × 8 MiB 加密样本现在能识别密码并读回 34 个内层条目。未做真机极限容量测试。 |
| I-02 | 已增加共享原件和配对限制。桌面同名不同年空库样本通过。已有库需补 R4、R5、R7。 |
| I-03 | 桌面规则解析生成的 `action_item` 不再导致 Swift 解码失败，下标重映射检查通过。 |
| I-04 | iOS 按秒判重。桌面两次恢复均保留 08:00、10:00 两条记录，19:00 也没有跨日。 |
| I-05 | iOS 已共用原件路径解析，桌面新旧目录样本通过。Kotlin 新包在 Swift 可解码并定位附件。 |
| I-06 | 已按分享成功回调更新，取消与失败保留旧日期。待系统分享面板实测。 |
| I-07 | 见下方 CI 结果。 |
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

## 验证边界与未改动项

- 本地干净快照运行后端 235 项通过，14 项未选中。Swift 核心 51/51 通过。使用缓存的 Kotlin 编译器直接编译核心模块并运行 JUnit，10 项通过，包含 28 个解析样本。Android 共享资源检查通过。
- 本机 Gradle 守护进程无法绑定本地端口，CoreSimulator 服务不可用。APK 和原生测试以 [GitHub CI](https://github.com/cd-cloud/local-medical-archive/actions/runs/49121361371) 为准。截至复审时后端、前端、Android 通过，iOS 已启动模拟器，Debug 构建进行中，原生测试与 Release 尚未确认。
- iOS 整包上限为 2 GiB，仍需在内存中处理整包。[桌面上传接口](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/routers/system.py#L228-L231)限制 1 GiB，[Android 解包](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/core/src/main/kotlin/com/cdcloud/medarchive/core/backup/BackupArchiveCodec.kt#L183-L202)每层累计限制 1 GiB。大档案跨端前需明确目标端限制。
- 本轮未修改 [桌面恢复脚本](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/scripts/restore.sh#L16-L52)。网页整机 ZIP 不能直接用于命令行覆盖恢复，仍应先校验备份种类和必需文件，再允许清卷。[镜像发布工作流](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/.github/workflows/release-image.yml#L55-L57)第 57 行 YAML 解析仍失败。
