# Android 产品复审 · 能否放心存好、准确找到医院文件

2026-12-13 · [当前版本 ebf9eab](https://github.com/cd-cloud/local-medical-archive/commit/ebf9eab) · [Android 改动 c1c36eb](https://github.com/cd-cloud/local-medical-archive/commit/c1c36eb) · [上轮报告](android-product-review-b7c7692.md) · [iOS 同期报告](ios-product-recheck-ebf9eab.md)

**产品判断　现在已经适合以存文件、找原件为主的日常使用流程。** 首页信息更聚焦，误删防护、批量归类和返回路径都有实质改善。上线前应优先修复外部分享中断风险，随后让「全都保存成功」成为最简单的结束路径。

## 上轮建议落实情况

| 用户任务 | 当前体验 | 判断 |
|---|---|---|
| 第一次建档或换机 | [空库可直接选备份](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L231-L238)，不必先建临时成员 | 已落实 |
| 在医院快速找报告 | [首页](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/HomeScreens.kt#L146-L190)有搜索、最近保存、全部文件，成员清晰。识别未完成也能打开 | 保留当前层级 |
| 点错相似报告，返回再查 | [按来源返回](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L239-L263)，[关键词、筛选和滚动位置](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/SearchScreen.kt#L48-L76)由页面外的状态保存 | 上轮固定跳到就诊详情的逻辑已移除，待设备验证两种返回手势 |
| 多份资料分开归类 | [按当前文件保存](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L211-L235)，可[搜索更早就诊](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L494-L520)，多份默认留待整理 | 已改，需用相反导入顺序各验一次 |
| 查看、分享、避免误删 | [核对页](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L117-L151)把删除移到更多菜单，[再次确认](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L465-L490)。[阅读器](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/EncounterScreens.kt#L391-L438)可翻页、重试、分享 | 已改善，建议真机验证第 101 页和外部接收方 |

## 下版优先修复

### 1 · 上线前处理 · 微信分享遇到跨成员重复件时可能整批中断

**代码走查，未在真机触发。** 爸爸档案中已有一份 PDF。切到妈妈，从微信依次分享新照片、该 PDF、另一份新照片。[新增的入库逻辑](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L181-L205)对不同成员持有相同内容抛出异常。应用内导入[逐份处理失败](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L222-L244)，但已有明确目标成员的[外部分享入口](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ShareInboxActivity.kt#L57-L86)仍直接调用可能抛错的接口，识别任务又在全部写入后才启动。

结果可能是第一份已落盘，第二份中断本次处理，第三份没有执行，用户收不到完整明细。这里没有证据表明爸爸的原件被删除。

**修复与验收**　统一应用内、外部分享和暂存重试的逐份导入流程。每份保存成功后独立启动识别。上述场景应明确显示「妈妈已保存 2 份，另 1 份已在其他家人档案中，未保存到妈妈」，两份新文件均能打开。把冲突件放在首、中、尾分别测试。

### 2 · 高优先级 · 全部成功时仍自动进入核对，失败时反而可以直接完成

[导入结果分支](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L238-L248)在出现重复或失败时显示[带完成按钮的结果页](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L377-L415)，全部成功则直接进入「核对单据」。虽然[页顶已有完成按钮](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L117-L125)和[已保存说明](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L315-L321)，底部又有「确认并保存」。赶时间的用户仍要判断哪一个按钮才能真正存好。

**修复与验收**　所有成功件落盘后回到当前成员最近保存区域，轻提示「妈妈 · 已保存 2 份」，给出「查看原件」「核对指标」。仅在需要处理异常时展开明细。若保留核对页，把底部动作改为「确认指标」或「加入这次就诊」，明确改变的是哪一部分。完全不核对、退出重开，仍能看到两份原件，趋势中没有未确认数据。

[读取失败](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L251-L268)还可能统一显示「1 份文件（无法读取或格式不支持）」。多选时至少给出原文件名或选择序号，超过五项允许展开全部失败件。

### 3 · 高优先级 · 多位家人连续分享时，第二批可能没有接收入口

[外部入口](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ShareInboxActivity.kt#L39-L54)无法确定归属时先暂存，并传入待处理标记。[主页面](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L43-L70)没有消费该标记。[暂存检查](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L71-L103)依赖成员列表更新和一次性布尔值。若应用仍在运行，成员列表没变，选过一次或按过「稍后再选」，用户可能需要重开应用才能再看到选择框。

**修复与验收**　收到分享、解锁及应用回到前台时检查未处理批次。首页仅在确有待处理文件时显示「有 2 份分享资料待选家人」，完成或取消后更新。用两名正式成员、停留演示档且无明确目标的场景，连续分享两批，第一批选择稍后，第二批明确选人。两批都须可找回且归属正确。

### 4 · 中优先级 · 完整医院名和简称的体验差异仍大

**独立运行已复现。** 输入医院全称和血常规，命中 1 份。使用「北医三院」则为 0 份。只含「血细胞分析」的报告搜「血常规」也是 0 份。日期明确为 3 月 18 日的样本搜「3月 血常规」成功，改成「3月18日 血常规」又为 0 份。[匹配规则](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/core/src/main/kotlin/com/cdcloud/medarchive/core/search/DocumentSearchEngine.kt#L39-L76)可补充常用医院别名、报告名称和月日格式。

另用一份无报告日期、标题为「日期待补」、2026 年保存的原件试验。输入「2026」返回 0，点「2026年」筛选返回 1。原因是[日期输入](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/core/src/main/kotlin/com/cdcloud/medarchive/core/search/DocumentSearchEngine.kt#L77-L115)在日期缺失时查文字，[年份筛选](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/core/src/main/kotlin/com/cdcloud/medarchive/core/search/DocumentSearchEngine.kt#L126-L140)回退到保存时间。

**修复与验收**　两端共享常用词典和同一批正反例。按每个词分别扩展别名，多词都要满足。清晰区分报告日期与保存日期。若日期待补的文件按保存时间召回，标明原因。「3月18日」和「3月」都应命中目标。仅在指定 18 日时排除 19 日的报告。

### 5 · 细节优化 · 同一天的几份检验单不容易区分

[最近保存卡片](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/HomeScreens.kt#L261-L284)主要展示类型、医院、日期。[搜索卡片](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/SearchScreen.kt#L227-L250)仅在有关键词时展示命中片段。两张同院同日检验单可能看起来完全一样。建议有标题差异时展示报告名称，缺少标题时展示可辨识的正文首行或原文件名。仅在实际存在多份相似文件时补充保存时间或页数，避免首页越来越密。

## 相同样本的搜索回放

同一成员、同一医院，共三份模拟文件。3 月 18 日两份检验报告分别含「血常规」和「葡萄糖」，9 月 12 日一张发票。三份均于 9 月 20 日保存。前四组用「市一医院」，后三组只把医院字段换成「北京大学第三医院」。数字为文件命中数，未计入就诊、指标等其他结果。

| 输入 | 上轮两端 | 本轮 iOS | 本轮 Android | 目标 |
|---|---:|---:|---:|---:|
| 市一医院 血常规 | 0 | 1 | 1 | 1 |
| 3月 血常规 | 0 | 1 | 1 | 1 |
| 3月 市一医院 血常规 | 未测 | 1 | 1 | 1 |
| 市一医院，血常规 | 未测 | 0 | 1 | 1 |
| 北京大学第三医院 血常规 | 未测 | 3 | 1 | 1 |
| 北医三院 血常规 | 未测 | 3 | 0 | 1 |
| 3月 北医三院 血常规 | 未测 | 2 | 0 | 1 |

上轮另外五个输入「市一医院」「血常规」「血糖」「2026-03」「发票」仍分别命中 3、1、1、2、1 份。iOS 直接编译生产搜索引擎，提取医院词库匹配代码并载入仓库内的词典，按页面逻辑传入别名，省略无关的指标词典。Android 调用生产 Kotlin 搜索引擎。仅验证了搜索结果，未测手机响应时间。

## 验证边界与交付建议

本地 JDK 17、Kotlin 与 JUnit 跑通 18 项核心测试，含 28 组共享解析样例和 4 项[产品回归测试](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/android/core/src/test/kotlin/com/cdcloud/medarchive/core/ProductReviewContractTest.kt#L34-L83)。共享资源检查通过。[Android CI](https://github.com/cd-cloud/local-medical-archive/actions/runs/49194456120/job/151337021130) 已通过核心测试和 Debug APK 构建。未在设备上执行微信分享、Room 整批写入、系统返回、分享给第三方或用户计时。建议用两位家人和 50 份模拟文件做 5 人测试，检查 10 秒内存好、20 秒内找对、无需重输即可连续看两份原件。

---

## 附：Android 侧修复落实情况

| 复审项 | 修复摘要 | 验证状态 |
|---|---|---|
| 1 · 微信分享遇跨成员重复件中断整批 | 新增 `IngestCoordinator` 统一应用内导入、外部分享与暂存重试；跨成员重复改为 `IngestOutcome.CrossMemberConflict` 返回原归属成员名，逐份处理、每份落盘即启动 OCR，不再抛异常中断整批。冲突件在本成员已有与其他家人已有中分别列出，可直接切换查看 | `:core` 汇总文案单测通过；微信真机首/中/尾冲突件场景待真机验收 |
| 2 · 全部成功时不再强制进入全屏核对页 | 全部保存成功后回到当前成员首页（最近保存置顶），在底栏上方显示非阻塞轻提示条「妈妈 · 已保存 2 份 · 查看原件 / 核对指标」（12 秒自动消失或手动关闭）；仅在存在重复、冲突或读取失败时弹出明细框，失败件带原文件名/序号，超过 5 项可展开全部。核对页底部按钮按去向改为「确认指标（留在待整理）」「确认并记为一次看病」「确认并并入这次看病」 | 已编译与 Lint 通过；真机不核对直接退出重开场景待验收 |
| 3 · 多位家人连续分享的接收入口 | 暂存分享按独立批次目录（`pending_share/<batchId>`）管理；主界面消费 `EXTRA_IMPORT_PENDING_SHARE`，并在回到前台（`ON_START`）、解锁、收到新分享时主动扫描待分配批次。仅有一位正式成员时自动归入；有多位家人时每批由用户明确指定（首页常驻「有 N 批分享资料待选家人 ›」入口，给第二批选人不会把第一批误并过去） | 已编译与 Lint 通过；两批连续分享真机场景待验收 |
| 4 · 医院简称、检查别名与月日搜索 | `shared/medical_suggestions.json`（医院全称/简称）与 `shared/search_synonyms.json`（血常规↔血细胞分析等）纳入 Android 共享资源同步；`DocumentSearchEngine` 支持「北医三院」「血细胞分析」「3月18日」「2026年3月18日」，指定日时排除其他日期；日期待补文件按保存日期召回时与年份筛选一致，并在卡片标注「按保存日期匹配」 | `:core` `ProductReviewContractTest` 新增正反例全部通过 |
| 5 · 同日同院报告区分 | 最近保存、全部文件与搜索结果卡片在标题下补充可辨识的正文首行（或原文件名），仅在同成员存在同日同院同类型多份文件时追加保存时间（HH:mm），避免首页信息过密 | 已编译与 Lint 通过 |

**验证边界**：本机 `./gradlew :core:test :app:assembleDebug :app:lintDebug` 通过（20 项核心单测全绿，Lint 0 错误、Kotlin 0 编译告警）。微信连续分享、系统返回手势及 5 人计时测试仍需安卓真机验收（`NOT_VERIFIED`）。
