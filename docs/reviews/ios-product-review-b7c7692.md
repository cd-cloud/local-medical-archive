# 就诊档案 iOS 产品审阅

2026-12-13 · [b7c7692](https://github.com/cd-cloud/local-medical-archive/commit/b7c7692) · iOS 0.2.63，构建 75 · [Android 同期报告](android-product-review-b7c7692.md)

**总体判断　界面结构简洁，第一次存文件仍有学习成本，复诊时找到原件的路径还不够直接。** 对愿意按次整理就诊、持续看指标的人，当前设计已经有价值。对只想替家人存好报告、需要时马上给医生看的人，产品过早要求他们理解「核对、待整理、归入看病」之间的区别。

本轮从 [8152c1a 到 b7c7692](https://github.com/cd-cloud/local-medical-archive/compare/8152c1a...b7c7692) 主要调整了持久化、备份处理、测试和构建流程。iOS 视图目录未变。以下评的是当前完整体验，未把存量设计归因于最新提交。

## 哪些地方已经做得好

| 维度 | 判断 | 产品取舍 |
|---|---|---|
| 简洁 | [底部只有病历、加号、我的](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/MinimalBottomBar.swift#L11-L70)。[添加面板](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/QuickCaptureSheet.swift#L17-L95)突出扫描，并说明资料将保存给谁 | 保留三格布局和明确归属。不要再加一个独立底栏入口 |
| 优雅 | [首页顶栏](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/HomeView.swift#L71-L125)将成员、看病与指标切换、搜索放在一起，空间不足时能换行。归档后的阅读器已支持翻看和分享 | 复用现有阅读器，统一从就诊、搜索、最近保存打开同一份文件的行为 |
| 功能聚焦 | [体检对比、费用、疾病等](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/MoreViews.swift#L58-L94)已放在「我的」。首页的主要对象仍是就诊和指标，缺少按保存时间浏览文件的固定入口 | 保留按次就诊，增加轻量的文件浏览方式。指标仍可直达，暂缓扩大首页分析内容 |
| 上手 | 称呼预设、本机保存说明、无需注册和恢复入口很实用。初次打开默认先看两页介绍，创建成员后再看到首次导入 | 尽早让用户完成第一次保存。把讲解放到首次成功之后 |

## 优先改的四件事

### 1 · 首要 · 搜到单据就打开原件

医生要求看上次化验单时，用户目的是读原件。[搜索结果](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/GlobalSearchView.swift#L157-L188)先列就诊，再列单据。点单据[打开核对页](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/GlobalSearchView.swift#L293-L299)，全屏对照藏在[更多菜单](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/DocumentReviewSheet.swift#L230-L257)。同一份文件从[就诊详情](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/Encounters/EncounterDetailView.swift#L456-L467)进入时，已有可直接分享的[全屏阅读器](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/DocumentViewerSheet.swift#L4-L65)。

**推荐改法**　单据结果统一点开全屏原件，工具栏保留「分享」和「核对」。未核对时显示轻提示，仍可阅读。指标结果有来源时提供「看原件」。返回后保留搜索词和滚动位置。搜索结果有多份同名单据时，显示日期、医院、类型、命中片段和页数，优先展示能区分两份报告的信息。

**验收**　从已归档和待整理结果各点一次即可看原件。没有修改意图时，用户无须接触编辑、删除或确认按钮。

### 2 · 首要 · 让用户确定文件已经存好

[导入后进入批量核对](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/CaptureAndReviewCoordinator.swift#L390-L396)，[关闭会保存草稿](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/DocumentReviewSheet.swift#L230-L235)。但最醒目的动作可能是「确认并记为一次看病」，「先放一边，留在待整理」位于[保存到菜单](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/DocumentReviewSheet.swift#L640-L691)。仅有待整理文件时，[首页还会显示「还没有看病记录」](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/HomeView.swift#L228-L272)。对刚拍完第一份报告的人，这些信号难以回答「可以放心退出了吗」。

**推荐改法**　文件和成员关系持久保存成功后，立即显示「已保存到妈妈的档案 · 3 份」，给出「查看原件」「完成」和次要动作「核对指标」。只有部分成功时列明成功、重复、失败数及重试入口。OCR 继续在后台运行，未经确认的提取结果不进入趋势。首页有文件时用最近保存替代空就诊提示，显示实际保存时间，报告日期另列。

**批量边界**　当前[日期或医院不一致时会提醒](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/DocumentReviewSheet.swift#L682-L692)，[新建时仍可把整批放进同一次看病并以今天兜底](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/Review/DocumentReviewViewModel.swift#L532-L551)。改为默认分开保存，只有用户确认「是同一次就诊」后才合并。看不清日期时标「报告日期待补」，保留保存时间。

### 3 · 首要 · 用人记得的线索找，没关键词也能浏览

[搜索快照](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/GlobalSearchView.swift#L75-L105)中，单据只有标题、医院和正文可匹配。就诊和单据按当前成员查，家庭成员资料另行参与匹配。[点击成员结果](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/GlobalSearchView.swift#L128-L155)会切换成员并关闭搜索。用户在搜索页难以确认自己正在查谁，也难以用「3 月 + 医院 + 文件类型」缩小范围。

**推荐改法**　搜索入口写「找报告、病历、发票」。首行明确「正在查妈妈」，切换成员时保留条件、刷新结果。空查询先列最近保存和「全部文件」。只露出时间、医院、类型三个可选筛选，不要求记住准确文件名。空格分开的多个词可分别匹配不同字段。无结果时允许移除单个条件，提示当前成员及无文字的文件。桌面已有[成员、起止日期、医院与单据类型筛选](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/frontend/src/views/Search.tsx#L96-L111)，手机可复用字段定义。

### 4 · 次优先 · 缩短首次打开流程，统一用词

[两页引导](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/OnboardingGuideView.swift#L3-L42)可跳过，[创建页](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/OnboardingSheet.swift#L68-L159)也有「本人」等快捷称呼。建议首屏直接问「这份资料存给谁？」并提供「本人」「家人」「从备份恢复」。保留演示作为文字链接。若从微信带文件进入，选择归属后直接回到本次导入，不重复要求选文件。把「导入 PDF」改成「从文件导入」，[实际选择器也支持图片](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Views/CaptureAndReviewCoordinator.swift#L153-L157)。

| 现有表达 | 建议文案 | 使用位置 |
|---|---|---|
| 关闭 | 完成，稍后整理 | 仅在原件确实保存成功后 |
| 确认并并入看病记录 | 加到这次就诊 | 已选定目标就诊时 |
| 待整理 | 已保存 · 待核对 | 有未确认识别内容时 |
| 单据全文 | 相关文件 | 搜索结果也可能仅命中标题或医院 |

## 建议的首页与操作顺序

| 位置 | 用户看到什么 | 点击后 |
|---|---|---|
| 顶部 | 妈妈 ▾　找报告、病历、发票 | 在当前成员下查找或切换 |
| 第一组 | 最近保存　全部文件 › | 只露最近两三份，点开直接看原件 |
| 第二组 | 按次就诊　指标 | 保留现有时间线和趋势，待核对数量作为轻提示 |
| 底部 | 病历　＋　我的 | 继续使用现有入口 |

首次没有文件时，只显示「拍照或导入第一份资料」。有文件后，浏览原件和按次查看并存，不要求用户先维护目录、病种或标签。先验证前面三项，再决定是否需要调整「指标」的位置。

## 找回文件的独立验证

用同一成员的三份虚构文件测试，两份标题均为「2026-03-18 · 检验报告」，正文分别含「血常规」和「葡萄糖」。第三份标题为「2026-09-12 · 发票」，无正文。医院字段均为「市一医院」。下表只统计单据，不含就诊、指标等结果。

| 输入 | iOS 命中 | Android 命中 | 对用户意味着什么 |
|---|---:|---:|---|
| 市一医院 | 3 | 3 | 可从医院开始找 |
| 血常规 | 1 | 1 | 能搜到正文 |
| 血糖 | 1 | 1 | 关联词能找到写着葡萄糖的报告 |
| 市一医院 血常规 | 0 | 0 | 已知条件更多，目标反而消失 |
| 3月 血常规 | 0 | 0 | 月份和项目不能组合 |
| 2026-03 | 2 | 2 | 本例靠标题字面命中，不能推定支持日期筛选 |
| 发票 | 1 | 1 | 无正文仍可按标题找 |

直接运行 [Swift 搜索引擎](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/ios/MedArchive/Services/GlobalSearchEngine.swift#L80-L133)，未额外传入医院别名。Android 从 [SearchScreen](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/SearchScreen.kt#L22-L80) 抽取实际扩词、匹配和单据过滤表达式，以最小 Kotlin 对象执行。结果仅描述这批样本。页面路径、返回行为与操作层级来自代码走查，未在手机上做可用性访谈、点击计时或视觉评测。

## 下一轮怎么判断改对了

建议招募 5 位首次使用者，至少 2 位日常替家人整理材料，包含使用大号字体的人。设备预置两位成员和 50 份虚构文件，混入同院同日同名报告、识别失败件、跨院资料和多页 PDF。观察时不提示按钮位置，记录首次点击、回退次数、选错成员、误认已丢失和求助点。以下是小样本试验目标，尚无实测达标结论。

| 给参与者的任务 | 建议验收目标 |
|---|---|
| 刚拿到一张纸质单据，赶着离开医院，先替妈妈收好 | 至少 4/5 无帮助完成，能说出存给谁、下次去哪找。无需核对任何指标 |
| 刚导入的照片没有识别出文字，退出重开后找回 | 5/5 能从最近保存打开原件，识别失败不能显示成保存失败 |
| 复诊时只记得「妈妈、3 月、市一医院、血常规」 | 至少 4/5 在 20 秒内打开正确原件。计时从已解锁首页开始，打开错误成员文件不算成功 |
| 打开一份相似报告，发现不是目标，返回再看另一份 | 一次返回恢复原查询、成员、筛选和列表位置，第二次无需重新输入 |
| 一次导入两家医院的三份文件，稍后再整理 | 文件数和成员可核对，无静默合并、无未经确认的指标进入趋势 |

**上线判断**　先看是否收全、找对、能返回，再看核对完成率。用户保存后离开、日后能顺利调出原件，也算一次成功使用。
