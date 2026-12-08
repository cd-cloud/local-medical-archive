# 就诊档案 iOS 独立版(MedArchive)

纯本地(On-Device First)原生 iOS 客户端:**不依赖电脑或服务器**,拍照识别、原件存储、
指标趋势、费用报销与检索全部在 iPhone 本地完成。电脑端互通与 `.lma-backup` 备份换机当前版本暂不启用（`AppConfig.isDesktopBackupInteropEnabled = false`），作为后续版本可选附加能力上线。

> 本系统仅用于个人医疗资料整理、检索与展示,不提供诊断、治疗或用药建议。

## 技术栈与目录

- **UI**:SwiftUI + Swift Charts(iOS 17+)
- **本地数据**:SwiftData(成员/就诊/单据/疾病/指标观测/用药/整数分费用)
- **原件加密**:App 沙盒 `Documents/Originals/`,开启 `NSFileProtectionComplete`(锁屏即加密),
  SHA-256 单一原件去重;Face ID / 设备密码应用锁(`LocalAuthentication`)
- **识别链路(全离线、零第三方 SDK)**:
  - 扫描相机:`VisionKit`(`VNDocumentCameraViewController`,自动裁边/透视矫正/多页连拍)
  - 电子 PDF:`PDFKit` 直接读取原生文字层
  - 照片/扫描件:`Apple Vision`(`zh-Hans` 高精度识别)+ **去倾斜(De-skew)坐标行重组**,
    斜拍多列表格按行还原,不按列拆散
  - 医疗解析:自研 `MedicalTextParser`(指标标准名/别名归一、LOINC、↑↓ 标记、不等号、
    参考区间、诊断条目、发票总费用/自付/医保单条合并、常见 OCR 单位误识修正)
  - 安全红线:识别结果仅作为**候选**,人工确认后才写入正式档案;重复确认幂等去重

```text
ios/
├── MedArchive.xcodeproj/        # 可直接用 Xcode 16+ 打开(同步目录,无需额外生成工具)
├── MedArchive/
│   ├── MedArchiveApp.swift      # 入口、VersionedSchema 容器、Face ID 锁屏门、分享入库
│   ├── Models/                  # SwiftData 模型与候选/金额值类型
│   ├── Services/                # AppState、业务仓库(核心 + Organize/Candidates/DemoData 扩展)、
│   │                            # OCR、解析器、GlobalSearchEngine、应用锁、ZIP/AES-GCM 备份、投递箱
│   ├── Views/                   # 极简三格根容器(病历 | + 录入 | 我的) + CaptureAndReviewCoordinator、
│   │                            # 待整理、就诊详情、指标趋势、核对页/候选行/原件对照、费用/疾病/搜索与设置
│   ├── Info.plist               # 中文权限说明与 AI App URL Schemes
│   └── PrivacyInfo.xcprivacy    # App Store 隐私清单(零数据收集、零追踪)
├── MedArchiveShare/             # iOS 分享扩展(微信/相册/文件直接分享入库)
├── MedArchiveTests/             # Swift Testing 单元、真实 OCR 与底层备份编解码测试
└── MedArchiveUITests/           # XCUITest 模拟器界面走查(首启引导、三格底栏、手动就诊、成员与设置)
```

## 构建与测试

1. 用 **Xcode 16 或更新版本**打开 `MedArchive.xcodeproj`;
2. 选择 iPhone 模拟器直接运行;真机调试时在 Signing & Capabilities 中选择你的开发团队;
3. 命令行构建与测试:

```bash
cd ios
# 查看可用模拟器: xcrun simctl list devices available
xcodebuild test -project MedArchive.xcodeproj -scheme MedArchive \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

调试预览参数(仅 DEBUG 生效):`-DemoMode`(载入虚构演示数据)、`-InMemoryStore`(内存库)、
`-InitialTab indicators`(指定初始 Tab)。

## 当前进度(M1 + M2 核心)

- [x] 原生工程、SwiftData 全实体模型(含用药记录)、加密原件存储、Face ID 锁(默认关闭,用户主动开启)、App Icon(1024×1024)
- [x] **极简三格主框架**:`病历 | 中央 + 录入 | 我的`,新用户空态首屏单一主按钮;顶部「看病 | 指标」轻切;
  待整理单据以动态提醒条按需出现（已移除待办与本地通知功能,界面更聚焦）
- [x] **核对与归档两步直达**:全部确认后自动切换下一张;最后一张核对完弹出「这 N 张属于哪次看病?」,
  一键归档自动带入已确认诊断并按多数日期/医院建卡,检测到批次内日期/医院冲突时醒目提示;待整理页按日期+医院分组一键归档
- [x] **校对页极简核对**:缩略条点开「原件图片 / 识别原文」同屏切换(原文可复制);识别结果点击即改、点 × 忽略,
  「AI 帮我重读」与「手动补一条」并排收为一行轻量按钮,右上角菜单仅留重新识别与删除;忽略项可折叠恢复;重新识别按内容指纹继承已确认与已忽略状态
- [x] **日常纠错与就诊详情**:就诊详情对异常指标标红显示 ↑/↓ 箭头,右上角「+」只留补拍/导入、补记指标/用药/费用与编辑/删除;
  关联疾病标签与合并其他就诊收进「编辑就诊信息 → 更多管理」(合并前二次确认);指标历史可编辑/删除;家庭成员可编辑或级联删除;费用区分医保支付与商保/二次报销
- [x] **按需授权与技术细节收起**:已移除截图自动感知与待办通知,不申请完整相册权限与通知权限（选图走系统 PhotosPicker,微信/文件报告走系统分享扩展）;
  本地网络权限仅用于用户主动配置的局域网 AI 地址（如家中 Ollama）;自有 API Key 配置默认折叠在「高级」中,预设服务自动填充地址与模型;
  「AI 批量整理旧病历」与「免 Key 手机 AI App 帮看（实验）」统一收进「设置 → AI 辅助识别 → 高级 / 实验功能」
- [x] **疾病档案与统一搜索**:疾病详情可跳转历次就诊与单据;搜索框固定于顶部标题栏下方,支持医院简称(如「北医三院」)、
  药名、指标、费用与单据全文检索
- [x] **全局家庭成员切换**:顶栏与各工具栏均可切换/添加就诊人,选择持久化保存,各模块按成员独立过滤
- [x] **浅色/深色模式一致适配**:动态语义色 + 隐藏系统 List/Form 默认底色,跨页面切换不再明暗跳变
- [x] 单据识别覆盖门诊病历、急诊病历、住院/出院资料、医嘱/处方、检验报告、检查/影像报告、病理报告、
  发票/费用清单/缴费凭条、报销材料、导引单、其他共 11 类;136 项标准指标词典 + 单边参考区间 + 血压 +
  电子票据与处方药费金额 + 处方药品/剂量/频次/疗程提取;超长微信截图自动分片识别
- [x] **iOS Share Extension(`MedArchiveShare`)**:微信/相册/文件直接「分享 → 存入就诊档案」,高清照片流式降采样、大 PDF 流式拷贝,
  部分格式不支持时明确提示成功/失败数量;打开主 App 解锁后自动识别并弹出校对页（损坏元数据自动清理，不重复报错）
- [ ] **电脑端互通与备份换机（后续版本上线，当前已关闭）**:底层已实现零依赖 ZIP 读写器（单文件 256MB / 总体 1GB / 200 倍压缩比上限防 ZIP 炸弹）+
  10 万轮 SHA-256 拉伸 + HKDF-SHA256 + AES-256-GCM 的 `.lma-backup` 编解码与单元测试；当前版本由 `AppConfig.isDesktopBackupInteropEnabled = false`
  统一关闭「备份与换机」设置入口、`.lma-backup` 文件关联及外部 URL 导入，后续版本开启开关并恢复 `Info.plist` 文件类型声明即可上线
- [x] **可选 AI 识别与整理**:自填 OpenAI 兼容 API Key(存 Keychain)单张/自动提取与批量整理已归档就诊(写入前可展开逐项核对拟写入明细),
  覆盖类型/日期/医院/诊断/指标/用药/费用;公网端点强制 HTTPS、禁止跨源重定向与磁盘缓存,发送前自动本机脱敏,指标匹配按单位区分同名缩写;
  未配置 API 时核对页优先引导配置 API,免 API Key「AI App 脱敏接力」作为实验功能收在 AI 设置高级区(界面仅展示脱敏后的单据文字供核对，复制/分享时自动拼接提取格式说明)
- [x] **数据级联与隐私加固**:删除就诊/单据/清除演示数据同步清理费用与疾病标签关联;锁屏状态下不处理分享投递箱;扫描页退后台同样覆盖隐私遮罩;
  OCR 全局最多 2 路并发、支持取消与单次回调保护;指标趋势采用直线折线避免样条过冲;脱敏支持多行无冒号姓名、少数民族长姓名与字母紧邻证件号/手机号;
  已固化为 `MedArchiveSchemaV1` + `SchemaMigrationPlan` 基线（数据库打开失败降级为内存模式并提示,不再启动闪退），并在升级后一次性清理旧版 `todo-*` 本地通知
- [x] **v0.2.27 细节加固**:删除单据级联清理未归档指标/费用/用药;各编辑弹窗校验失败改为表单内红字提示并将 Toast 挂载到弹窗上层;
  原件读盘移入 OCR 并发闸门之后,PDF 按 cropBox 渲染并适配非零原点与 `/Rotate` 宽高交换,90° 横拍双向旋转按可解析度择优;冷启动即处理分享投递箱,多任务切换器扫描页快照盖遮罩;
  校对与解析支持 `<=` / `>=` 并拒绝 `≤=` / `< =` 畸形输入;备份导入修复空 sha256 判重并在回滚时清理孤儿原件
- [x] **v0.2.28 架构拆解与查询性能**:拆分 `RootTabView`(独立 `AppState` / `MinimalBottomBar` / `QuickCaptureSheet` / `MemberSwitcher` / `OnboardingSheet` / `CaptureAndReviewCoordinator`)、
  `DocumentReviewSheet`(独立 `ReviewCandidateRow` / `DocumentComparePreview`)与 `ArchiveRepository`(`+Organize` / `+Candidates` / `+DemoData`);
  各列表与详情页 `@Query` 全面下推 `#Predicate`（按成员、就诊、`isConfirmed`、`encounter == nil` 在 SQLite 层过滤），首页/指标/AI 批量整理改为单遍聚合;
  全局搜索改为 220ms 防抖 + 值类型快照后台线程匹配（`GlobalSearchEngine`）
- [x] **v0.2.29 边界加固**:底栏「+」恢复选择器打开中防重入;无选中成员时使用哨兵 UUID 避免 `nil == nil` 误命中,跨级双跳 `||` 拆为两条单链查询合并以兼容 iOS 17;
  搜索防抖期显示加载态不再闪「无结果」,返回详情自动刷新,指标/费用医院支持简称同义词;首页/AI 批量整理聚合真正移出循环;
  分享扩展兜底绘制固定 `scale = 1` 且先查文件大小再读盘;脱敏仅匹配水平空白不跨行吞指标;OCR 取消窗口兜底恢复 continuation;内存降级模式禁止清空分享投递箱;
  指标录入/编辑与新建费用改为弹窗内行内校验;原件图片后台解码缓存保持缩放倍数
- [x] **v0.2.30 复查加固**:脱敏分隔符升级为 `\h`（兼容全角空格 `　` 且不跨行,支持 CRLF 与尾随空格）;疾病联想与批量核对页联想历史随查询结果同步刷新
- [x] **v0.2.31 新用户全流程体验打磨**:待整理单张「去核对」确认后直接弹出「归入哪次看病」,不再中断归档;核对页展开编辑器补齐常驻字段标签与圆角输入框底;
  「我的」成员切换移至导航栏右上角避免标题折行与胶囊截断;家庭成员出生年份去掉千分位（`1958 年生`）;新增 `NewUserExperienceWalkthroughTests` 覆盖首启建档、演示归档、全部设置页与深色模式截图走查
- 2026-12-08 本机验证（Xcode 27.2，iPhone 17 模拟器）：通过 `TEST_RUNNER_LMA_LIVE_DESKTOP_BACKUP=<电脑端加密包路径> xcodebuild test ...` 注入后，89 项 Swift Testing 单元测试与 16 项 XCUITest 界面走查全部实际通过（0 跳过）；`verify_ios_core.sh` 47/47 通过；Release 真机目标编译（不签名）与静态分析通过（零 Swift 警告）。后续结果以实际 `.xcresult` 为准。
- [ ] App Store 截图与上架文案、TestFlight 内测

## 修复后的核心流程与验证

- 首次建档后可拍单据，也可直接「没有单据？记一次看病」；底部「+」也可添加就诊。
- 单据识别失败保留原件、显示原因，支持重试或手动补录；中断任务在启动/回到前台后恢复。
- 指标记录可回看原件与就诊；就诊详情中的指标可进入同一成员的趋势页。
- 保存失败撤回未保存修改并提示，成功保存后才关闭表单或提示成功。
- 参考范围、异常标记等改变会要求重新核对；复核后更新对应指标，不重复生成相同记录。
- 密码备份加密与导入校验（后续版本启用，当前已关闭入口）。参见 [备份格式](../docs/portable-backup-format.md)。
- API Key 绑定协议、主机及端口；改变服务地址会清除旧密钥绑定和外发授权。升级前未绑定地址的密钥需重新保存。

在 macOS 可先执行 `bash scripts/verify_ios_core.sh` 验证生产核心逻辑；完整验证使用共享 Scheme `MedArchive`。
CI 包含 Debug 原生测试、Release 编译和结果包上传。模拟器 UI 走查与真实旧库迁移检查不替代真机：
相机、Face ID、真实第三方 AI 服务、VoiceOver、发热与长时性能、签名发行仍需在真机环境验收。
详见 [本轮修复记录](../docs/remediation-2026-12-03.md)。
