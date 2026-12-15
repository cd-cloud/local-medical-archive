# iOS 产品复审 · 能否放心存好、准确找到医院文件

2026-12-13 · v0.2.64 build 76 · [上轮报告](ios-product-review-b7c7692.md) · [本轮差异](https://github.com/cd-cloud/local-medical-archive/compare/b7c7692...ebf9eab) · [Android 同期报告](android-product-recheck-ebf9eab.md)

**产品判断　日常归档已经足够轻，建议保留当前首页结构。** 这轮最有价值的改动是把「原件已保存」做成用户可以放心离开的时刻。复诊查找仍有误命中，拼接截图后还可能误报失败。建议下一版只修这些影响信任的问题，暂缓增加首页入口。

## 上轮建议落实情况

| 用户任务 | 当前体验 | 结论 |
|---|---|---|
| 第一次替妈妈建档 | [称呼选择、恢复和可选介绍](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/OnboardingSheet.swift#L14-L144)已前置，不必先读两页引导 | 已简化 |
| 相册、扫描或文件导入后马上离开 | [持久保存后才回调](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Services/DocumentIngestService.swift#L23-L40)，[确认页](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/Documents/DocumentBrowserViews.swift#L205-L275)允许完成、查看或继续核对 | 主路径已改善，异常计数见下 |
| 不记得文件名，先看最近保存 | [首页](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/HomeView.swift#L402-L434)提供最近保存、全部文件，未归入就诊也能看 | 已落实 |
| 复诊时查找并出示 | [搜索页](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/GlobalSearchView.swift#L28-L66)可切换家人、筛选、直达原件。[新增 UI 测试](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchiveUITests/NewUserExperienceWalkthroughTests.swift#L250-L267)覆盖查看后返回及保留关键词 | 路径正确，需补排除错误结果的断言 |
| 一次导入多家医院资料 | [检测出医院或日期冲突时](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/Review/DocumentReviewViewModel.swift#L134-L139)默认留待整理 | 明确冲突已保护。日期和医院都缺失时仍应让用户确认是否同一次就诊 |

## 下版优先修复

### 1 · 高优先级 · 医院命中会掩盖项目不匹配

**独立运行已复现。** 输入「北医三院 血常规」，返回三份，包含葡萄糖报告和发票。即使换成「北医三院 不存在XYZ」仍返回三份。用「市一医院」试不出这个问题，因为示例没有触发内置别名。

[页面](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/GlobalSearchView.swift#L624-L634)把所有词查到的医院汇总到一个数组。[匹配器](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Services/GlobalSearchEngine.swift#L224-L247)检查每个普通词时都允许用这组医院通过。因此「血常规」这个条件也被医院名满足。

**改法与验收**　给每个词单独保留医院别名，只能由对应词使用。加上中文逗号、顿号分词。正式名称和简称都只返回血常规，不存在的项目应为零。测试同时断言目标 ID、排除的 ID 和总数。

### 2 · 高优先级 · 导入结果可能同时多报失败和漏报失败

**代码走查。** 从「文件」选三张可拼接图片，全部读入，合成一张后，[失败数按输入数减拼接后文件数计算](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/CaptureAndReviewCoordinator.swift#L414-L450)。代入 3 和 1，确认页会收到两份失败，尽管没有读取错误。反过来，[相册读取失败的图片直接跳过](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/CaptureAndReviewCoordinator.swift#L332-L368)，不会计入失败数。没有新增、同时有重复和失败件时，[优先提示重复](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/CaptureAndReviewCoordinator.swift#L455-L465)，用户可能漏掉失败件。

**改法与验收**　逐项登记读取结果、拼接关系和落盘结果。三张成功拼一张时只显示「3 张截图已合成 1 份，已保存到妈妈」。再加一张读失败的照片应只报 1 张失败，说明是哪一张并允许单独重选。重复加失败且零新增时也要完整交代两类结果。

### 3 · 高优先级 · 切换家人后，「已存在」没有说明存在哪一份档案

[全库按摘要查重](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Services/ArchiveRepository.swift#L192-L201)没有区分同一成员与其他成员，[确认页](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/Documents/DocumentBrowserViews.swift#L220-L230)只说已跳过。若先给爸爸保存，再给妈妈导入同一 PDF，妈妈的列表里可能没有这份文件。不能仅凭「已存在」让用户推断本次归属正确。

**改法与验收**　同一成员重复保存时给出「打开已有原件」。跨成员冲突时写清「这份文件已存在于另一位家人的档案，本次未存到妈妈」，提供重新选择归属的入口。不得自动移动或关联其他人的原件。用同一 PDF 分别验证两种反馈。

### 4 · 中优先级 · 让不同入口给出一致反馈

- [已建档后的外部分享](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/MedArchiveApp.swift#L222-L235)仍可能[自动进入核对](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/CaptureAndReviewCoordinator.swift#L499-L517)。首启接收、日常微信分享与应用内导入都应优先显示保存结果。
- [首页数字](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/HomeView.swift#L14-L16)统计未关联就诊的文件，却显示[待核对](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/HomeView.swift#L284-L300)。[列表](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/InboxView.swift#L136-L158)可能已标「已核对」。建议首页统一叫「待整理」，行内显示真实状态。看病页已有大搜索框，可去掉[同屏重复的放大镜](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Views/HomeView.swift#L126-L143)，指标页保留。
- [日期匹配](https://github.com/cd-cloud/local-medical-archive/blob/ebf9eab40fdea89daf283f67376b70c3264604e5/ios/MedArchive/Services/GlobalSearchEngine.swift#L265-L270)同时接受报告、就诊和保存时间。本次「9月 血常规」命中 3 月报告。若保留宽松查找，在结果上标明「9 月保存 · 3 月检查」，月份筛选明确是报告时间还是保存时间。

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

本地 Swift 核心检查 51/51 通过。独立搜索回放另行执行。[iOS CI](https://github.com/cd-cloud/local-medical-archive/actions/runs/49194456120/job/151337021139) 的 Debug 测试构建、解析与编解码、SwiftData 和仓库、Vision 和 PDF 识别、大型加密备份集成测试均已通过。审阅时原生 UI 测试尚在运行，Release 编译尚未开始。未在真机验证截图拼接、微信接收和大字号排版，未开展用户计时。上轮「10 秒存好、20 秒找对」仍为目标。建议用两位成员、50 份文件和同院同日相似报告开展 5 人无提示测试，记录是否存对人、能否识别失败件、首次打开是否就是正确原件。
