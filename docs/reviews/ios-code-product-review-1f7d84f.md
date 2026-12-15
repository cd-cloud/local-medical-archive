# iOS 代码与产品复审 · 就诊档案

2026-12-14 · v0.2.65 build 77 · [本轮差异](https://github.com/cd-cloud/local-medical-archive/compare/ebf9eab...1f7d84f) · [iOS 修改 1a59cd5](https://github.com/cd-cloud/local-medical-archive/commit/1a59cd5) · [上轮报告](ios-product-recheck-ebf9eab.md) · [Android 报告](android-code-product-review-1f7d84f.md)

**发布建议　先修复演示档案可能清除真实原件的问题，再开放家庭资料正式导入。** 组合检索已显著改善，日常使用最值得保留的是「先保存、需要时再核对」。下一版应保证用户能准确判断存给谁、存了几份、有没有漏掉文件。

## 一、代码审查

### P0 · 演示成员可以接收真实文件，退出演示时可能一并删除

**依据为可达代码路径，未在真机执行删除。** 新用户从微信分享一份 PDF，首次打开时点[先看看演示效果](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Views/OnboardingSheet.swift#L147-L162)。[建档回调](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Views/CaptureAndReviewCoordinator.swift#L282-L286)会选中演示成员，关闭引导又会[接收待导入资料](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Views/CaptureAndReviewCoordinator.swift#L320-L325)。[分享投递箱](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Services/SharedInboxService.swift#L69-L73)取已选成员或第一位成员，没有排除演示档。[保存后清理投递文件](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Services/SharedInboxService.swift#L135-L153)。

随后点首页[建我自己的档案](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Views/HomeView.swift#L241-L246)，先执行[清除演示数据](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Services/ArchiveRepository+DemoData.swift#L231-L255)。清理按成员名下全部单据执行，最后删除无引用的本地文件。这样可能连刚收到的真实原件一起清掉。此路径可能影响 App 内副本，不能据此推断微信源文件也被删除。演示档选取和清理规则在上轮已存在，本轮导入优化尚未覆盖。

**修复顺序**　先给演示样本增加明确来源标识。清理时只删已确认为内置样本的内容，旧数据来源不明时保留并提供迁移。分享、扫描、相册和改归属都应排除演示成员。没有正式成员时保留暂存，提示先建档。正式成员创建成功、用户确认归属后才接收真实文件。

**验收**　分别验证先分享再看演示、演示中直接导入、点退出演示后取消建档、旧版本已有真实单据四条路径。只使用测试文件，退出重启后逐份比对内容和成员。取消或写入失败不应清掉暂存。

### P1 · 跨成员重复件可一键转移，原就诊关联随之解除

[确认页的转移按钮](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Views/Documents/DocumentBrowserViews.swift#L275-L307)与查看原件相邻，按下后[直接修改归属](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Views/CaptureAndReviewCoordinator.swift#L233-L247)。[仓库操作](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Services/ArchiveRepository.swift#L509-L528)还会转移关联指标和用药，清除原就诊关联，并解除费用的就诊关联。当前操作影响范围超过按钮可见信息。目标成员消失时，回调还会回退到当前成员。

**修复与验收**　默认提供「查看已有原件」。把「纠正归属」放到次级菜单，再次明确显示「从爸爸移到妈妈」、影响的记录数以及「需要重新关联就诊」。提交前核对原成员和目标成员 ID，任一已变更就停止。取消后所有关系应原样保留，确认后检查原、新成员的指标、费用、用药和就诊详情。

### P1 · 混合导入时，摘要可能让用户误以为整批已存好

**已运行生产摘要函数。** 以最小成员、单据类型替代 SwiftData 依赖，直接执行 [ImportOutcomeSummary.headline](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Services/ImportOutcome.swift#L64-L81)。

| 输入 | 实际标题 | 风险 |
|---|---|---|
| 3 张截图拼成的报告与其他家人已有文件重复，另有 1 份独立 PDF 新增 | 3 张截图已合成 1 份，已保存到妈妈 | 保存成功的可能仅是 PDF |
| 1 份新增、1 份失败 | 已保存到妈妈的档案 · 1 份 | [副标题](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Views/Documents/DocumentBrowserViews.swift#L216-L225)仍说可随时退出，失败详情在下方 |
| 1 份同一成员重复、1 份其他成员重复，无新增 | 这些文件已在其他家人的档案中 | 同一成员的重复件也被概括为他人所有 |

上一轮把拼接减少的份数计作失败的问题已改善。剩余原因是只掌握拼接来源总数和保存总数，无法确定哪一个输出成功。建议按每个输出记录来源、保存结果与文件 ID。只有整批成功才给纯成功标题。部分成功建议写成「妈妈已保存 1 份，另 1 份未保存」，先显示需要处理的文件，再提供重选。

### P1 · 连续分享时第二批结果可能不显示

[分享结果](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Services/SharedInboxService.swift#L29-L43)依赖最近一批的静态字段。[主界面](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Views/CaptureAndReviewCoordinator.swift#L536-L559)先清空待处理状态，再延迟展示。[展示时](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Views/CaptureAndReviewCoordinator.swift#L493-L507)若仍打开上一批确认页、查看器或核对页，就直接返回。这里的风险是漏掉结果提示，文件本身可能已保存。

**修复与验收**　每批保存独立的结果快照，页面关闭后依次展示，用户处理完才移出队列。保持第一批查看器打开，再分享一批只含重复件和失败件的资料，关闭后应能看到第二批明细，且归属与数量正确。

## 二、产品经理复审

| 体验 | 结论与取舍 |
|---|---|
| 初次使用 | 直接选称呼、恢复或看演示很轻。首启已带文件时，将「这份文件存给谁」放在第一位，明确看演示不会处理真实文件 |
| 快速归档 | 继续保留「完成、查看原件、核对指标」。只要有异常，把失败与归属冲突移到首屏。保留核对为可选动作 |
| 复诊查找 | [按词匹配医院别名](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Views/GlobalSearchView.swift#L637-L647)已修复上轮扩大匹配范围的问题。实测「北医三院 不存在XYZ」为 0。搜索页、最近保存和全屏原件是核心路径，建议维持现有导航 |
| 批量整理 | [缺少日期与医院线索时](https://github.com/cd-cloud/local-medical-archive/blob/1f7d84f35938c2b0a04e1441a5499ab84b9cda1f/ios/MedArchive/Views/Review/DocumentReviewViewModel.swift#L134-L146)有了保守默认值。应补一份有线索、一份无文字的混合批次，避免把未知资料默认挂入已知就诊 |

**下一次用户测试**　给参与者两位同称呼家人、50 份模拟资料和 1 份混合失败批次。先不提示操作，观察能否在 10 秒内完成单份保存、20 秒内打开指定报告，且能说清哪份失败、属于谁。计时目标尚未实测。误删、误转移或把失败当成功应优先于耗时处理。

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

本地 Swift 核心检查 51/51 通过，搜索及导入摘要另行测试。[本次 iOS CI](https://github.com/cd-cloud/local-medical-archive/actions/runs/49445679622/job/152206110034) 尚在运行。未执行真机分享、SwiftData 删除与恢复、视觉和大字号评测。P0 指可能造成档案损失，应优先阻止该路径。P1 指可能误导归属或遗漏结果，建议在下一次发布前修复。
