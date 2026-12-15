# 就诊档案 Android 第三轮复审与修复方案

2026-12-13 · [第二轮报告](android-recheck-6db69a7.md) · [6db69a7 至 8152c1a](https://github.com/cd-cloud/local-medical-archive/compare/6db69a7...8152c1a) · v0.2.63 · Android 修复提交 [6ee39cd](https://github.com/cd-cloud/local-medical-archive/commit/6ee39cd)

**建议暂缓用本版批量迁移家庭档案。** 优先修复同包重复单据 ID 覆盖已校验字节的问题，随后处理同名成员争用、指标少导和时间误改。普通构建和核心测试已通过。

## 上轮问题复核

| 项目 | 结果和边界 |
|---|---|
| R1 分享归属 | [分享入口](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/ShareInboxActivity.kt#L34-L49)已过滤演示成员。[首页](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/HomeScreens.kt#L62-L104)提供保留或迁移选项。连续分享与跨成员重复文件仍需修复。 |
| R2 成员合并 | 精确 ID 会优先占位。同名同年却没有共享原件的成员保持独立。没有精确命中时仍受排列影响。 |
| R3 指标、费用和用药 | 核心测试确认同日 08:00、10:00 两条指标可以区分。费用日期、用药频次已纳入判重。已有库增量恢复和非法时间仍有缺口。 |
| R6 原件版本 | 双方摘要齐全且不同会选择另存新版。缺少摘要时仍可能忽略新增页。 |
| A-09 长 PDF | 已提示 100 页截断，核对页的原图入口仍只能看第一页。 |

## 需要修复的问题

### A3-01 · P0 · 重复单据 ID 会覆盖已校验的原件

**加密样本已复现到写库前。** 同一 ID 的两条单据分别引用 a.pdf 和 b.pdf，内容不同且各自摘要正确。使用生产编解码器、原件校验器，并按[导入预检](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L715-L736)的循环写入映射，得到 `docs=2 verified=1 first matches=false`。后一个文件覆盖了前一个文件。[写文件分支](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L881-L913)用映射中的字节复核写入结果，却沿用单据声明的摘要。第一条元数据可能对应第二份文件。未在 Room 中执行实际落库。

**修复与验收**　在写入文件和数据库之前，对每类实体分别检查重复 ID，同时检查规范化 UUID 及最终映射 ID 的碰撞。以校验过的单据、实际摘要和字节组成一条不可分开的记录。明文、加密、同 ID 不同路径及 UUID 大小写变体均应明确报错，数据库和原件目录保持原状。

### A3-02 · P1 · 两名导入成员争用一个本地成员时先到先得

**生产 Kotlin 函数已复现。** 本地 A 持有 h1、h2。备份 B、C 同名，出生年不冲突，分别持有 h1、h2，均无精确 ID 命中。[第二轮匹配](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/core/src/main/kotlin/com/cdcloud/medarchive/core/backup/BackupImportPolicy.kt#L34-L65)对 BC 返回 B→A、C→C，对 CB 返回 C→A、B→B。这里确认的是配对结果，后续归属校验仍可能中止事务。

**修复与验收**　预留精确命中后一次性计算双方候选，仅两边各有一个候选时允许合并。争用时保留 B 和 C 并提示冲突。两种排列都要断言成员、就诊、单据和警告一致，增加一位导入成员同时符合两位本地成员的反向用例。

### A3-03 · P1 · 已按 ID 命中的记录仍可抵消另一条指标

**核心匹配器与仓库循环组合复现。** 本地有指标 A，备份同时含 A 和 B，两者 ID 不同，检测时间、值、单位和关联相同。[仓库](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L939-L978)把全部已有记录放进指纹池，遇到 A 按 ID 跳过，B 又消耗了 A 的指纹，最终仅剩 A。检验机构、参考区间不同也无法区分。

**修复与验收**　先从本地候选池排除包内精确 ID 已经命中的记录，再做一对一匹配。对不同机构或参考区间保留差异。空库和已有 A 的库分别导入 AB、BA 两次，都应保留两条且不增长。对费用和用药复用同一组边界测试。

### A3-04 · P1 · 无效检测时间被改写成有效日期

**生产解析器已复现。** 在 Asia/Shanghai 时区调用 [PortableTimeParser](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/core/src/main/kotlin/com/cdcloud/medarchive/core/backup/PortableTimeParser.kt#L16-L36)，`2026-02-30T09:00:00` 被改到 2 月 28 日，`2026-10-01T29:61:00` 和 `2026-10-01bad` 均变为 10 月 1 日零点。[导入处](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L959-L974)仅在解析失败时拒绝记录。

**修复与验收**　使用严格 ISO 或 `uuuu` 配合 `ResolverStyle.STRICT`，仅在整串符合约定日期格式时接受纯日期。以上三例都应拒绝并指出记录 ID，合法闰日、秒及带偏移时间应保持原时刻。

### A3-05 · P1 · 旧包缺少摘要时可能跳过同 ID 新版

**核心函数已复现。** [版本策略](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/core/src/main/kotlin/com/cdcloud/medarchive/core/backup/BackupImportPolicy.kt#L128-L133)在任一摘要为空时返回 `REUSE_EXISTING`。[仓库](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L850-L875)已有校验过的文件字节，却仍传入清单字段。

**修复与验收**　从实际字节补算来件和本地缺失的摘要，本地原件不可读时明确提示。用旧版单页和同 ID 新版双页覆盖空摘要组合，首次导入保留两版并正确关联新版指标，重复导入仍为两版。

### A3-06 · P1 · 暂存分享可能迟迟不弹出，跨成员重复件可能被清理

**源码审阅，待设备验证。** [主页面](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L41-L62)未消费分享入口传来的 `EXTRA_IMPORT_PENDING_SHARE`。[暂存检查](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L47-L78)依赖成员列表发射且用一次性标记。应用已打开、停留演示档且有两名正式成员时，新一批分享可能等不到选择框。此外，[全库摘要命中](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L176-L180)会返回空值，[清理逻辑](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L113-L125)仍按调用成功删除暂存文件，目标成员可能拿不到这份单据。

**修复与验收**　启动、收到新 Intent 和解锁后按批次检查暂存。区分新增、同成员已有、跨成员冲突和失败，仅前两种可清理。验证热启动连续两批、稍后再选、切换成员、现有原件属于另一人和进程重启，确认每批可重试且核对页显示目标成员。

### A3-07 · P2 · 100 页后的核对入口不可用

[超限提示](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L294-L299)引导用户查看原图，但[预览](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L63-L74)只打开第 0 页。复用[完整阅读器](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/EncounterScreens.kt#L247-L315)，用 101 页扫描件验证从提示可直接到第 101 页。

## 与桌面端互导时的额外风险

桌面端 SQLite 实测出现两处静默遗漏。第一，本地已有另一位成员的同内容单据时，[导入逻辑](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/backend/app/services/portable_backup.py#L833-L838)会跳过备份中的单据，仍写入缺少原件链接的指标。第二，空库恢复不同医院、同一时刻、相同数值的两条独立指标时，[内容去重](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/backend/app/services/portable_backup.py#L988-L1003)只保留第一条。桌面端应在无法保留关联时中止导入，并保留同包内不同 ID 的独立记录。详细样本和验收见[同期 iOS 报告](ios-recheck-8152c1a.md)的 I3-01、I3-02。

## 验证范围

[Android CI](https://github.com/cd-cloud/local-medical-archive/actions/runs/49129442991/job/151128821335) 的核心测试和 Debug APK 构建通过。本地使用 JDK 17、Kotlin 与 JUnit 运行 14 项测试通过，包含 28 组共享解析样例，资源同步检查通过。人工构造的 Kotlin 明文与加密小包均可由 Swift 和桌面端读取。未做 Room 全流程、设备分享或大文件压力测试。

另需统一[格式约定](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/docs/portable-backup-format.md#L74-L91)与[解码上限](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/android/core/src/main/kotlin/com/cdcloud/medarchive/core/backup/BackupArchiveCodec.kt#L186-L202)。格式允许整包达到 2 GiB，Android 每层累计解压超过 1 GiB 即中止。建议先公开各端可恢复范围，再用流式读取和边界样本验证跨端容量。
