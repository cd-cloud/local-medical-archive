# 就诊档案 Android 产品审阅

2026-12-13 · [b7c7692](https://github.com/cd-cloud/local-medical-archive/commit/b7c7692) · Android 目录最近一次变更 [6ee39cd](https://github.com/cd-cloud/local-medical-archive/commit/6ee39cd) · [iOS 同期报告](ios-product-review-b7c7692.md)

**总体判断　第一次上手比较轻，保存结果不够明确，翻找多份报告时容易迷路。** 如果只存一张纸质报告，记得项目名称，也选对了家人，现有功能可以完成任务。换成常见的家庭场景，例如一次收到几份不同医院的报告，几个月后要找其中一份，就会遇到确认、归类和返回路径上的障碍。

[上一轮以来的修改](https://github.com/cd-cloud/local-medical-archive/compare/8152c1a...b7c7692)未触及 Android 目录。以下评的是当前版本的用户体验。

## 哪些地方值得保留

| 维度 | 判断 | 产品取舍 |
|---|---|---|
| 简洁 | [单页建档](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ToolsScreens.kt#L32-L63)直接给本人和家人称呼，不强迫填详细资料。底部只有[病历、录入、我的](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L171-L207) | 保留单页和三个入口，首次建档不要再加教程轮播 |
| 优雅 | [录入面板](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L333-L355)说明保存给谁，搜索文件能直接看原件，阅读器支持放大和翻页 | 保留直接打开。重点统一左上角返回和系统返回，避免用户丢失位置 |
| 功能聚焦 | [首页](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/HomeScreens.kt#L131-L197)空态给出拍照、选图和 PDF 提示。积累资料后按看病记录浏览，文件常被藏在就诊里 | 首页补最近保存和全部文件，不增加新的底部栏目。先不增加健康分析卡片 |
| 上手 | 新用户选称呼即可开始。换机用户在[空库入口](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L202-L208)只有创建和演示，[恢复备份](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ToolsScreens.kt#L315-L335)在设置里 | 空库增加「从备份恢复」，避免为了找回旧档案先建临时成员 |

## 优先改的五件事

### 1 · 首要 · 防止把看原图误操作成删除原件

[核对页顶部](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L129-L148)并排放置「看原图」和「删除」。点击删除直接调用[文件与记录删除逻辑](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L435-L439)，没有确认步骤。用户此时还在判断识别结果是否正确，很容易把「放弃识别结果」理解为不会影响照片。

**推荐改法**　首行只留「完成」「看原件」「更多」。将「删除原件」移到更多中，写清成员、文件名和影响范围，提供取消。将「忽略识别内容」和「删除原件」分开。可以先做明确确认，再评估是否需要最近删除功能。

**验收**　从核对页误触一次不会删除文件。取消删除后原图、核对进度和其余批次不变。无论是否识别成功，用户都能只保存照片。

### 2 · 首要 · 让一次导入的每个文件都有明确去向

[相册和文件导入](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/MainViewModel.kt#L198-L222)会跳过部分无法读取或已存在的项目。有新增时进入核对，无新增时可能只提示「原件已存在或无法读取」。重复文件需要的是打开已有原件，读取失败需要的是重新选择，两者对应的下一步不同。

[核对页](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L150-L179)默认新建看病，选择「留在待整理」也要经过[候选项确认](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L186-L222)。关闭按钮缺少保存去向说明。[待整理列表](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/EncounterScreens.kt#L177-L205)按识别是否完成展示「待核对」，并列「去核对」和「归档」，用户难判断哪些动作还没完成。

**推荐改法**　落盘后立即显示「妈妈 · 已保存 2 份，已有 1 份，1 份未读入」。每行给出「查看」「打开已有文件」或「重试」。跨成员重复件先明确归属冲突。允许直接点「完成」离开。核对指标只影响是否写入趋势，整理归属只影响如何按就诊分组。识别失败时保留可打开的原件。

**验收**　一次选择四份文件，包含一份重复和一份不可读文件。用户无需重新导入整批即可找出失败件，退出重开能看到两份新增原件。连续截图合成长图时说明几张合为几份。

### 3 · 首要 · 多选文件不应默认属于同一次就诊

[保存目标随当前文件重置为新建](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L50-L59)。前几张点击确认后进入下一张，最后一张才以当时的保存目标、日期和医院[处理全部 activeIds](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L201-L222)。若第一张是三月的检验单，最后一张是九月的发票，用户很难知道最后一次确认会影响整批。日期缺失时还可能把导入当天当成就诊日。

**推荐改法**　默认逐份保存，整批归到同一次就诊需要一次明确选择。识别到不同日期、医院时，展示分组预览和每组文件数，允许拆开或暂不整理。日期缺失显示「报告日期待补」，保留独立的保存时间。现有[最近五次就诊菜单](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L169-L178)追加「查找更早的就诊」，避免补录旧文件时另建一次。

**验收**　给第一张选「留在待整理」，第二张选「加入旧就诊」，两份去向各自生效。反转顺序重复一次，结果不变。同一次就诊的多份文件仍可一次归组。

### 4 · 首要 · 从原件返回时回到刚才的搜索

[搜索命中单据时](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L209-L224)只更新查看器文件 ID。阅读器左上角返回却固定打开就诊页。若本次打开应用后尚未选择过就诊，[就诊 ID 初始为空](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L83-L90)，[详情页](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/EncounterScreens.kt#L53-L57)就会显示「该看病记录已删除」。之前选过就诊时，还可能跳回无关记录。[系统返回](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/MainActivity.kt#L140-L145)则直接回主页面。这个提示源于页面路径，本身不能证明文件已删除。

**推荐改法**　记住实际来源。搜索来的回搜索，就诊来的回就诊。保存搜索词、当前成员、筛选与列表位置。左上角返回和系统返回使用同一逻辑。原件确实不存在时提供「重试」「返回列表」，避免一直显示[加载动画](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/EncounterScreens.kt#L254-L258)。

**验收**　冷启动后直接搜文件、先打开另一条就诊再搜文件、从就诊打开附件，三条路径各用两种返回方式测试。都应回到来源，绝不能出现错误删除提示。

### 5 · 下一步 · 从「知道精确词」扩展到「只记得一点线索」

[搜索框和无结果提示](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/SearchScreen.kt#L95-L116)没有显式展示当前查询成员。单据在就诊和指标之后才出现，[结果卡](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/SearchScreen.kt#L144-L158)主要显示标题和命中片段。[自动标题](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/data/ArchiveRepository.kt#L198-L211)常是日期加类型，同日两份检验报告难区分。点击指标会去趋势，找报告时容易绕路。

**推荐改法**　显示「正在查妈妈」，允许原地切换。无关键词时先列最近保存。只露出时间、医院、类型三个可选筛选。[桌面端已有这些筛选字段](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/frontend/src/views/Search.tsx#L96-L111)。输入多词可跨字段同时匹配。在「找文件」场景中优先列单据，卡片显示医院、日期、类型、页数和命中片段。指标有来源时提供「看原件」。无结果可以去掉单个条件，或浏览尚未识别的文件。

**顺带统一阅读体验**　[核对页只预览第一页](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L63-L77)，[超长报告提示](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/ReviewScreen.kt#L294-L299)却让人点「看原图」查看后续页。复用已有[可翻页阅读器](https://github.com/cd-cloud/local-medical-archive/blob/b7c7692678736060759cfbe4bef753e7dd7b814c/android/app/src/main/java/com/cdcloud/medarchive/ui/screens/EncounterScreens.kt#L284-L315)，在阅读器提供由用户主动触发的单份原件分享入口。

## 建议的首页与操作顺序

| 位置 | 用户看到什么 | 点击后 |
|---|---|---|
| 顶部 | 妈妈 ▾　找报告、病历、发票 | 明确当前成员，随时查找 |
| 第一组 | 最近保存　全部文件 › | 文件卡直接打开原件，可返回继续比较 |
| 第二组 | 按次就诊　指标 | 沿用现有时间线和趋势。待核对数量作为轻提示 |
| 底部 | 病历　录入　我的 | 维持现有导航 |

先让「保存完可以走」和「点开后能回去」成立，再调整首页。以「妈妈的报告存好了吗」「医生要看的那张在哪里」作为判断新功能是否值得占据首页的标准。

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

---

## 附：Android 侧落地情况

| 审阅建议 | 改动摘要 | 验证状态 |
|---|---|---|
| 1 · 防止看原图误删原件 | 核对页顶栏改为「完成 / 看原件 / 更多」；「删除原件…」移入更多并弹二次确认，写明成员、文件名与不可撤销影响，同时提供独立的「忽略本张识别内容（保留原件）」；识别失败卡片明确「原件已安全保存」并提供「重新识别」 | 已编译通过；真机交互待验收 |
| 2 · 每份导入文件有明确去向 | 入库区分新增、同 SHA 已存在（跨成员重复明确提示归属冲突）、读取失败三类；落盘后即时提示「妈妈 · 已保存 2 份，已有 1 份，1 份未读入」（含截图拼接说明）。有重复或失败件时弹出明细，可直接「打开已有原件」「重新选择」或「完成」；无异常时进入可随时点「完成」离开的核对页 | `:core` `ProductFlowHelpers` 契约单测通过；SAF 读取失败分支待真机验收 |
| 3 · 多选不默认同一次就诊 | 多份导入或识别未完成时默认「留在待整理」，每张点确认立即按本张选择的去向独立生效（待整理 / 新看病 / 并入旧就诊），不再由最后一张决定整批；同批含不同日期/医院时展示提示；日期缺失显示「日期待补」且不再用导入当天冒充就诊日；就诊菜单增加「查找更早的就诊…」 | 分组判断已入 `:core` 单测；逐份归档流程待真机验收 |
| 4 · 从原件返回原搜索 | `MainActivity` 改为真实来源返回栈，左上角与系统返回共用同一逻辑：搜索→原件→回搜索，就诊→原件→回就诊，疾病→就诊→回疾病；搜索词、筛选与列表滚动位置保存在 `MainViewModel` 中，切换成员自动清空上一位家人的医院/年份筛选；阅读器加载失败提供「重试 / 返回」 | 已编译通过；三条返回路径待真机按验收步骤走查 |
| 5 · 模糊线索搜索与首页聚焦 | 新增 `:core` `DocumentSearchEngine`：空格分词跨字段 AND 匹配 + 医疗同义词组 OR 扩展 +「3月 / 2026-03 / 2026年3月」时间词识别；搜索页单据优先展示，显示「正在查妈妈」可原地切换，提供年份/医院/类型筛选与无结果一键去条件；首页改为「成员 ▾ + 大搜索框 + 最近保存 / 全部文件 › + 按次就诊 / 指标趋势」；阅读器支持翻页、缩放与用户主动触发的单份原件分享，核对页「看原件」复用同一翻页阅读器；空库页新增「从备份恢复旧档案」，并打通直接点击 `.lma-backup` 文件唤起恢复 | 报告第 75–86 行全部搜索样本（含此前 0 命中的「市一医院 血常规」「3月 血常规」）已由 `:core` `ProductReviewContractTest` 验证命中 |

**验证边界**：本机 `./gradlew :core:test :app:assembleDebug`（17 项核心单测全绿，0 Kotlin 编译告警）通过。5 位首次使用者的 10 秒保存 / 20 秒查找计时试验属真机用户测试，本轮未执行，标记 `NOT_VERIFIED`（需安装 Debug APK 招募受试者按上表计时）。
