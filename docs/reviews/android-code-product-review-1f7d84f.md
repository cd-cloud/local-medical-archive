# Android 代码与产品复审 · 就诊档案

2026-12-14 · [本轮提交 1f7d84f](https://github.com/cd-cloud/local-medical-archive/commit/1f7d84f) · [上轮报告](android-product-recheck-ebf9eab.md) · [iOS 报告](ios-code-product-review-1f7d84f.md)

**发布建议　保留本轮轻量交互，暂缓正式发布。** 搜索和快速保存明显改善。当前 Android CI 失败，本地能稳定复现跨时区选错报告。单一正式成员下，无法读取的暂存件还可能触发连续重试。先解决这两项，再验收完整 APK。

## 一、代码审查

### P1 · 发布前修复 · 跨时区后「3 月 18 日」命中了 19 日的检验单

[产品回归测试](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/core/src/test/kotlin/com/cdcloud/medarchive/core/ProductReviewContractTest.kt#L76-L100)用[上海时区的零点](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/core/src/test/kotlin/com/cdcloud/medarchive/core/ProductReviewContractTest.kt#L11-L14)创建样本。[搜索引擎](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/core/src/main/kotlin/com/cdcloud/medarchive/core/search/DocumentSearchEngine.kt#L169-L191)默认按运行设备的时区还原日期。使用同一批编译产物分别运行 20 项核心测试，并向生产搜索引擎传入同一对 18 日与 19 日的时间戳。

| 运行时区 | 核心测试 | 搜「3月18日 血常规」 |
|---|---:|---|
| Asia/Shanghai | 20/20 | 18 日文件 |
| UTC | 19/20 | 19 日文件 |
| America/Los_Angeles | 19/20 | 19 日文件 |

**影响**　同地创建并查找的普通样例正常。报告日期经[本地零点转毫秒](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/core/src/main/kotlin/com/cdcloud/medarchive/core/backup/PortableTimeParser.kt#L31-L38)保存，显示和备份导出又使用[当前设备时区](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L1093-L1103)。如果保存后更换时区，或者测试数据与设备使用不同时区，相同的时间戳可能落到前一天。复诊时用户可能打开相邻日期的报告。

**修复与验收**　仅有年月日的报告和就诊日期按日历日期存储，例如 ISO 日期或 epochDay。创建、检测等具体时刻继续保留时间和时区语义。历史记录优先利用原始日期或采集地时区还原，缺乏依据时保留原值待核对。普通单元测试明确指定样本时区，另外保留跨时区用例。切换时区后列表、搜索、导出和恢复应都显示 18 日。只把 CI 时区固定为上海会遗漏设备换区问题。

### P1 · 唯一正式成员下，损坏文件可能被连续自动重试

[刷新批次](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L103-L124)发现只有一位正式成员时自动导入。遇到读取或写入失败，[处理逻辑](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L136-L167)会保留源文件，随后在 finally 里先解除进行中标记、再立即刷新。原批次仍在目录内，因而再次满足自动导入条件。

**验证**　提取生产目录扫描、单成员分支和 finally 代码，以一个保留的失败批次代替实际解码。一次刷新连续触发 5 次尝试，测试在第五次主动停止。尚未在真机量测耗电或卡顿。

**修复与验收**　分开「更新列表」和「触发重试」。自动尝试失败后记为待处理，仅在用户点重试或明确的后续事件下重试，限制次数。成功件从队列移除。用一份正常 PDF 和一份损坏图片验证，正常件只入库一次，损坏件只提示一次并可重试或移除，静置期间不继续处理。

### P1 · 暂存文件未完整写入就可能被当成正式输入

[暂存入口](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/ShareInboxActivity.kt#L91-L106)直接向最终路径复制数据，异常时没有移除半写文件。只要同批还有成功件，目录就会留下。[读取器](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/ocr/DocumentPipeline.kt#L96-L101)会直接把可读取的 PDF 字节作为待入库原件。这样一份复制中断的 PDF 可能被计入新增，之后打不开。此项为代码路径推断。

另外，入口以 1、2、…、12 编号，[读取时按文件名字典序排序](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L141-L150)。临时目录实测顺序为 `1, 10, 11, 12, 2, 3, …, 9`。这会改变选页顺序，影响连续截图拼接。

**修复与验收**　先写临时文件，成功关闭后再原子发布，失败清理半成品并记录选择序号。只消费已完成批次，按数字序号排序。模拟第二份复制中断和 12 页连续截图，确认没有截断文件进入最近保存，顺序与选择一致。

### P1 · 成员切换后，提示条里的操作可能使用错误的家人

成功提示条会停留 12 秒，[核对入口](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L354-L381)只传递文件 ID。[核对页面](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L36-L46)读取当前成员，[保存提示](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L319-L327)也显示当前成员。若用户给妈妈存完马上切到爸爸，再点上次提示的「核对指标」，界面可能说已存给爸爸。[仓库归属校验](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L423-L434)会阻止部分跨成员写入，因此此处不能据此认定已写错档。

另有[重复件的查看按钮](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L488-L497)按称呼取首个匹配成员。[冲突结果](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L176-L190)未带原成员 ID。同名时返回的家庭档案可能与正在查看的文件不一致。

**修复与验收**　查看和核对始终绑定批次成员 ID 与文件实际所有者。切换成员后关闭旧提示，或在打开前显式返回原成员。同名家人用 ID 区分。两批同时完成时排队展示，不用单个[最近结果变量](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/MedArchiveApp.kt#L15-L21)覆盖尚未处理的失败信息。

### P0 · 上轮遗留 · 异常备份中重复单据 ID 仍会覆盖原件映射

用加密备份构造两条同 ID 不同字节、各自摘要正确的单据。运行生产编解码器和原件验证器，按[仓库的预检循环](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L745-L760)建立字节映射，实测 `docs=2 verified=1 first matches=false`。[写入逻辑](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L908-L941)可能给第一条元数据配上第二份文件。本次验证到写库前，没有在 Room 中制造损坏记录。

**修复与验收**　解析后立即校验每一类实体的原始与规范化 ID 唯一性。同一 ID 或仅 UUID 大小写不同的冲突都应在写文件前拒绝。失败后数据库和文件目录保持不变。发布前重新演练明文与加密两种恢复。

## 二、产品经理复审

| 上轮问题 | 本轮判断 | 还需要什么 |
|---|---|---|
| 一份跨成员重复件中断整批分享 | [统一逐件处理](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/data/IngestCoordinator.kt#L35-L74)能区分新增、已存在、冲突和失败，新增后立即启动识别 | 保留这套反馈。用真实分享源把冲突件放在首、中、尾各测一次 |
| 完全成功也要进核对 | 已改为非阻塞提示，用户可以直接退出 | 保留当前设计。多份成功时「查看原件」只开第一份，建议改为「查看本批 3 份」并支持连续翻看 |
| 连续分享找不到暂存批次 | [待选家人入口](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L416-L465)支持稍后分配 | 批次要能识别，建议显示选择时间、首份文件名和总数。失败件单独标注，避免一直显示成未选人 |
| 同日同院文件难区分 | [文件卡片](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/HomeScreens.kt#L289-L322)增加区分文字和保存时间 | 用医院抬头完全相同的两份报告验证。优先显示检查项目，避免重复展示医院名 |

**产品取舍**　首页已有找文件、最近保存和按次就诊，功能数量足够。下一版重点是让所有入口准确回答「这份文件存给了谁，哪一份还没存好」。可以安排 5 名首次使用者，在 50 份模拟文件中查同院相邻日期报告。记录第一次是否选对、是否误认已保存，以及能否独立处理失败件。10 秒保存和 20 秒找回仍是目标，尚无用户计时结论。

## 双端搜索和桌面恢复复测

使用虚构数据，单个成员、同一家医院、3 月 18 日两份检验单分别含「血常规」「葡萄糖」，9 月 12 日一张发票，都在 9 月 20 日保存。按行替换医院字段。下表统计单据命中数，未计入就诊和指标。Swift 直接编译搜索引擎并抽取生产医院词典匹配方法，载入随包医院词典。Kotlin 调用生产搜索引擎。基础对照样例的创建和读取使用相同时区。

| 搜索输入 | 上轮 iOS / Android | 本轮 iOS / Android | 评价 |
|---|---|---|---|
| 市一医院，血常规 | 0 / 1 | 1 / 1 | 中文逗号可用 |
| 北京大学第三医院 血常规 | 3 / 1 | 1 / 1 | 同院无关文件已排除 |
| 北医三院 血常规 | 3 / 0 | 1 / 1 | 简称可用 |
| 3月 北医三院 血常规 | 2 / 0 | 1 / 1 | 三个线索可组合 |
| 3月18日 血常规 | 1 / 0 | 1 / 1 | 同时区可用 |
| 9月 血常规 | 1 / 0 | 1 / 0 | iOS 可按保存月找，Android 有报告日期时优先按报告日找 |

建议两端都把「检查时间」作为默认时间条件，另提供「按保存时间找」。若保留两种日期混合召回，应优先显示报告日期匹配结果，并标明其余命中的原因。

**跨端迁移仍建议暂缓。** 本次更新没有改动桌面恢复逻辑。后端常规回归 239 项通过、14 项未选、4 条警告。另在临时 SQLite 和模拟归档适配器中跑了两个自制恢复样例，均实测异常。

| 桌面复现场景 | 实际结果 | 修复及验收 |
|---|---|---|
| 本地爸爸有原件，备份中妈妈的另一张单据内容相同，且有指标指向它 | [跨成员去重](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/backend/app/services/portable_backup.py#L833-L838)跳过妈妈的单据。两种成员顺序都返回成功、无警告，妈妈的指标保留就诊 ID，但原件链接为空 | 无法保留归属时应在写入前中止并明确提示，或为两位成员分别保留独立引用。验收时从指标点开正确原件 |
| 两家医院同一时间同一数值，独立记录 ID，参考上限分别为 5 和 7 | [内容去重](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/backend/app/services/portable_backup.py#L988-L1003)在空库恢复后只剩第一家，返回成功且无警告 | 同包不同 ID 的独立记录保留。避免用本轮刚插入的记录抵消下一条。重复恢复后仍为两条且机构与范围正确 |

这是桌面端实际导入结果。未用真实家庭数据，未执行手机整机恢复。建议继续保留迁移前的独立备份，确认文件数、关键报告内容与原件关联均一致后再清理旧设备。

## 验证范围

本地使用 JDK 17、Kotlin 和 JUnit 运行核心测试，资源同步检查通过。[GitHub Android 任务](https://github.com/cd-cloud/local-medical-archive/actions/runs/49445679622/job/152206109675) 在核心测试与 Debug APK 构建步骤失败。公开页面未给出完整失败日志，不能确认本地复现是唯一原因。本地 Gradle 启动守护进程时被运行环境拒绝绑定套接字，未独立完成 APK 构建。微信、设备锁屏、Room 整批写入和真实手机页面未实测。

---

## 附：Android 侧修复落实情况

| 复审项 | 修复摘要 | 验证状态 |
|---|---|---|
| P1 · 跨时区「3月18日」命中 19 日 & CI 失败 | 新增 `:core` `CalendarDates`：报告日、就诊日、费用日、用药开始日统一按 **UTC 零点毫秒**存储，展示/搜索/备份导入导出均按 UTC 还原日历日期；检测时刻与保存时刻保留真实毫秒与设备时区。Room 升至 v2，`MIGRATION_1_2` 将历史本地零点值迁移为同一日历日期的 UTC 零点（单据优先采用候选中的原始日期字符串）。此前在 `TZ=UTC` 下复现了与 CI 一致的失败（20 项中 1 项失败），修复后 `TZ=UTC`、`TZ=America/Los_Angeles`、`TZ=Asia/Shanghai` 三时区均全绿 | 22 项核心单测三时区全绿；真机跨时区切换待验收 |
| P1 · 唯一正式成员下损坏暂存件连续自动重试 | `:core` `PendingBatchAutoRetry` 闸门限制每批每次启动最多自动尝试一次；刷新列表、回前台或解锁只更新状态，不再自动重试残留批次。待处理弹窗标注「含暂无法读取的文件（已暂停自动重试）」，提供「重试」与「移除失败件」 | 新增单测验证连续 5 次刷新不重复触发，手动重置后可再试一次 |
| P1 · 暂存半成品与字典序翻页错乱 | `ShareInboxActivity` 先写 `.tmp`、完整关闭并 flush 后再原子改名，异常立即清理半成品；扫描暂存目录时忽略并清理 `.tmp`。批次内文件按数字前缀自然排序（`1, 2, …, 10, 12`） | 新增单测验证 `.tmp` 过滤与 12 页自然排序 |
| P1 · 提示条跨成员操作与同名家人冲突查看 | 跨成员冲突项携带 `ownerMemberId`；提示条、核对与查看操作均显式切换到对应批次/单据的实际所有者 ID；`MedArchiveApp` 改为结果队列，多批次同时完成时逐个展示不覆盖；多份成功时按钮改为「查看本批 N 份」，阅读器底部支持「‹ 上一份 / 下一份 ›」连续翻看；待处理批次显示保存时间 | 已编译与 Lint 通过；真机多成员切换场景待验收 |
| P0 · 备份重复单据 ID 覆盖原件映射 | `BackupImportPolicy.requireUniqueNormalizedIds` 在 `importBackup` 读取任何原件或写库前，校验全部 8 类实体的原始与规范化 UUID（忽略大小写）唯一性，重复或空白立即中止 | 新增单测覆盖完全重复与仅大小写不同的 UUID |
| 桌面端跨成员同原件与指纹误并 | 属桌面端 `portable_backup.py` 修复范围，本轮未改动 `backend/` | 待桌面侧修复 |
