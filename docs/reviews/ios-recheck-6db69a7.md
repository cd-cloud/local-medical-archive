# 就诊档案 iOS 第二轮复审与修复方案

2026-12-13 · [基线 cb073cd 至 6db69a7 的差异](https://github.com/cd-cloud/local-medical-archive/compare/cb073cd...6db69a7) · [第一轮报告](ios-review.md)

**结论**　优先修复同名成员随导入顺序误合并的问题，并恢复原生构建。256 MiB 加密样本已能读回，仍需用真机验证大包恢复和分享取消。

## 第一轮问题复核

| 项目 | 复核结论 |
|---|---|
| I-01 | 32 × 8 MiB 加密样本现在能识别密码并读回 34 个内层条目。未做真机极限容量测试。 |
| I-02 | 已增加共享原件和配对限制。桌面同名不同年空库样本通过。已有库需补 R4、R5、R7。 |
| I-03 | 桌面规则解析生成的 `action_item` 不再导致 Swift 解码失败，下标重映射检查通过。 |
| I-04 | iOS 按秒判重。桌面两次恢复均保留 08:00、10:00 两条记录，19:00 也没有跨日。 |
| I-05 | iOS 已共用原件路径解析，桌面新旧目录样本通过。Kotlin 新包在 Swift 可解码并定位附件。 |
| I-06 | 已按分享成功回调更新，取消与失败保留旧日期。待系统分享面板实测。 |
| I-07 | 原生 CI 的 Debug 测试构建失败，原生单元测试、UI 测试与 Release 编译未获通过结论。 |

## iOS 端待修复问题

沿用第二轮问题编号。P0 涉及档案丢失或归属错误，建议在迁移前修复。P1 需在跨端交付前验证。

### R7 · P0 · iOS 与桌面端的同名配对结果受备份顺序影响

**桌面实际导入与独立 Swift 匹配分支均复现。** 本地有成员 A，备份有同名、出生年均为空的 A 和 B，B 的单据与本地 A 的一份原件摘要相同。只改变备份成员顺序，先 A 后 B 时保留两人，先 B 后 A 时只剩一人。桌面端两次都返回成功且无警告，第二次 B 的就诊被挂到 A 名下。Swift 测试从生产源码提取配对分支，以最小模型代替 SwiftData。

[iOS](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/ios/MedArchive/Services/BackupService.swift#L350-L374)和[桌面](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L643-L675)在遍历中同时执行精确匹配和按摘要配对。先处理 B 时，A 的本地 ID 尚未被预留。随后 A 按 ID 直接命中同一对象。

**修复与验收**　分两轮处理，先为包中所有精确 ID 预留本地对象，再从未配对对象中匹配。不同成员争用同一份原件时标明冲突，不能静默合并或丢弃关联。AB 和 BA 两种排列必须给出相同结果，就诊归属不变。

### R6 · P1 · 同一单据 ID 的新版原件可能被静默忽略

**桌面服务已复现，移动端为源码审阅。** 先导入一份单据，再导入 ID 相同、内容及摘要已变的新备份。桌面返回成功、零新增、无警告，旧内容保留。实际触发场景包括 [Android 多页合并](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L438-L451)沿用目标 ID 并替换内容。三端都有直接按 ID 跳过或复用的分支，见 [Android](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L786-L799)、[iOS](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/ios/MedArchive/Services/BackupService.swift#L409-L433)、[桌面](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L708-L722)。

**修复与验收**　相同 ID 先比较实际摘要。发生分歧时保留本地副本并提示版本冲突，允许另存新版。重复导入同一摘要仍应幂等。验证合并前后两次备份，确保新增页可恢复且指标关联到正确版本。

## 桌面端需配合修复的问题

以下问题由桌面端负责修复，移动端提供跨端回归样本。

### R4 · P0 · 桌面导入已有就诊时仍可能跨成员关联

**已在内存 SQLite 中用实际导出和导入服务复现。** 两个独立数据库对同一就诊 ID 有不同归属。备份中就诊与指标都属于甲，本地该就诊已归乙。导入返回成功且无警告，新增指标的成员是甲，关联就诊的成员是乙。这样的分歧可出现在一端改过成员归属的历史副本中。

[预检](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L482-L504)只检查包内关系。[复用本地就诊](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L677-L706)和[写入指标](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L813-L832)时未再次验证实际归属。

**修复与验收**　在上传原件前生成最终 ID 映射，校验本地就诊、单据与每条待写记录的实际成员。冲突时中止，指出冲突记录，目标库和原件库均不得变化。

### R5 · P1 · iOS 往返桌面时，同一 UUID 可能生成重复档案

**已用 Swift 编解码器和桌面数据库复现。** 桌面导出一位无附件的成员，按 [iOS 导出方式](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/ios/MedArchive/Services/BackupService.swift#L63-L72)用 Foundation 的 `UUID.uuidString` 格式化 ID 后重新加密。导回原桌面库，同一人出现两次，ID 仅十六进制字母大小写不同。该测试模拟 SwiftData 中的 ID 格式化步骤。

**修复与验收**　[桌面端](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/services/portable_backup.py#L643-L675)对合法 UUID 建立一致的比较键，覆盖主键与引用，保留旧式非 UUID 标识。遇到历史大小写冲突先提示核对。无附件成员和纯手工就诊在桌面、iOS、Android 往返后数量与归属保持不变。

## 验证情况与限制

Swift 核心检查 51/51 通过。由于本机 CoreSimulator 服务不可用，未完成设备测试。[本次 iOS CI](https://github.com/cd-cloud/local-medical-archive/actions/runs/49121361371/job/151103180650) 在 Debug build for testing 步骤失败，退出码为 65。需从 ios-build.log 定位首个错误，修复后重跑原生单元测试、UI 测试及 Release 编译。

后端测试 235 项通过，14 项未选中。复审使用虚构资料，未操作实际用户库。

iOS 整包上限为 2 GiB，仍需在内存中处理整包。[桌面上传接口](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/backend/app/routers/system.py#L228-L231)限制 1 GiB，[Android 解包](https://github.com/cd-cloud/local-medical-archive/blob/6db69a7a1736c0847666aec115d65188b7530aa4/android/core/src/main/kotlin/com/cdcloud/medarchive/core/backup/BackupArchiveCodec.kt#L183-L202)每层累计限制 1 GiB。大档案跨端前需明确目标端限制。
