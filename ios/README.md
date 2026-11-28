# 就诊档案 iOS 独立版(MedArchive)

纯本地(On-Device First)原生 iOS 客户端:**不依赖电脑或服务器**,拍照识别、原件存储、
指标趋势、费用报销与检索全部在 iPhone 本地完成。电脑端互传作为后续可选附加能力。

> 本系统仅用于个人医疗资料整理、检索与展示,不提供诊断、治疗或用药建议。

## 技术栈与目录

- **UI**:SwiftUI + Swift Charts(iOS 17+)
- **本地数据**:SwiftData(成员/就诊/单据/疾病/指标观测/待办/整数分费用)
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
│   ├── MedArchiveApp.swift      # 入口、SwiftData 容器、Face ID 锁屏门、分享入库与提醒调度
│   ├── Models/                  # SwiftData 模型与候选/金额值类型
│   ├── Services/                # 原件加密存储、业务仓库、OCR、解析器、应用锁、
│   │                            # ZIP/AES-GCM 备份、App Group 投递箱、本地通知
│   ├── Views/                   # 首页/收件箱/就诊/指标/更多五大模块与扫描/校对/分享视图
│   ├── Info.plist               # 中文权限说明与 .lma-backup 自定义文件类型
│   └── PrivacyInfo.xcprivacy    # App Store 隐私清单(零数据收集、零追踪)
├── MedArchiveShare/             # iOS 分享扩展(微信/相册/文件直接分享入库)
├── MedArchiveTests/             # Swift Testing 单元、真实 OCR 与跨平台加密互通测试
└── MedArchiveUITests/           # XCUITest 模拟器界面走查(首启引导、五大 Tab、成员与备份导出)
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

- [x] 原生工程、SwiftData 全实体模型、加密原件存储、Face ID 锁、App Icon(1024×1024)
- [x] **首页一键直达相机**:点击「扫描单据」直接唤起系统相机,拍完识别完成自动进入校对页
- [x] **核对与归档顺滑衔接**:收件箱按「日期 + 医院」自动分组;全部确认后自动进入下一张待核对单据,
  最后一张核对完自动弹出已填好日期医院的「归入就诊」窗口(支持一键完成或并入已有就诊)
- [x] **校对页内嵌原件对照**:可展开/收起原件缩略预览,核对数字无需来回切 Tab;全字段可修改并实时保存草稿;
  忽略项可折叠恢复;重新识别按内容指纹继承已确认与已忽略状态
- [x] **日常纠错能力**:指标历史记录可编辑/删除;家庭成员可编辑姓名/出生年/备注或删除(级联清理);
  待办可编辑/改期/取消/删除;费用支持医保支付、已报销金额与报销状态编辑,并提供四项合计汇总
- [x] **疾病档案详情页**:点击疾病可查看并跳转关联的历次就诊与原始单据;搜索结果中的单据可直接点击打开
- [x] **全局家庭成员切换**:首页与各 Tab 工具栏均可切换/添加就诊人,选择持久化保存,各模块按成员独立过滤
- [x] **浅色/深色模式一致适配**:动态语义色 + 隐藏系统 List/Form 默认底色,跨 Tab 切换不再明暗跳变
- [x] 单据识别覆盖门诊病历、急诊病历、住院/出院资料、医嘱/处方、检验报告、检查/影像报告、病理报告、
  发票/费用清单/缴费凭条、报销材料、其他共 10 类
- [x] **iOS Share Extension(`MedArchiveShare`)**:微信/相册/文件直接「分享 → 存入就诊档案」,高清照片流式降采样,
  面板保存后自动完成关闭;切回主 App 识别完成自动弹出校对页
- [x] **`.lma-backup` 加密备份包导出/导入**:零依赖 ZIP 读写器 + 10 万轮 SHA-256 拉伸 +
  HKDF-SHA256 + AES-256-GCM,支持 AirDrop/文件 App/微信传输,支持「用其他应用打开 → 就诊档案」直接唤起解密导入,
  并与电脑端 `lma-portable-v1` 双向互通
- [x] **本地复诊通知**(`UserNotifications`):待办截止当天上午 9 点纯本地提醒
- [x] 24 项 Swift Testing + 5 项 XCUITest 界面走查全部通过
- [ ] 可选自填 Key 的 AI 整理、App Store 截图与上架文案、TestFlight 内测
