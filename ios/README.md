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
│   ├── Views/                   # 极简三格根容器(病历 | + 录入 | 我的)、待整理、就诊详情、指标趋势、
│   │                            # 待办/费用/疾病/搜索、AI 批量整理、免 Key AI 接力与设置视图
│   ├── Info.plist               # 中文权限说明、AI App URL Schemes 与 .lma-backup 自定义文件类型
│   └── PrivacyInfo.xcprivacy    # App Store 隐私清单(零数据收集、零追踪)
├── MedArchiveShare/             # iOS 分享扩展(微信/相册/文件直接分享入库)
├── MedArchiveTests/             # Swift Testing 单元、真实 OCR 与跨平台加密互通测试
└── MedArchiveUITests/           # XCUITest 模拟器界面走查(首启引导、三格底栏、手动就诊、成员与备份导出)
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
- [x] **极简三格主框架**:`病历 | 中央 + 录入 | 我的`,新用户空态首屏单一主按钮;顶部「看病 | 指标」轻切;
  待整理单据与待办以动态提醒条按需出现
- [x] **核对与归档两步直达**:全部确认后自动切换下一张;最后一张核对完弹出「这 N 张属于哪次看病?」,
  已识别日期/医院时一键完成归档,也可并入已有就诊或修改后再归档
- [x] **校对页极简核对**:单行缩略图点开全屏看原图;识别结果点击即改、点 × 跳过,底部唯一主按钮一次确认;
  忽略项可折叠恢复;重新识别按内容指纹继承已确认与已忽略状态
- [x] **日常纠错能力**:指标历史记录可编辑/删除;家庭成员可编辑姓名/出生年/备注或删除(级联清理);
  待办可编辑/改期/取消/删除;费用支持医保支付、已报销金额与报销状态编辑,并提供四项合计汇总
- [x] **疾病档案详情页**:点击疾病可查看并跳转关联的历次就诊与原始单据;搜索结果中的单据可直接点击打开
- [x] **全局家庭成员切换**:顶栏与各工具栏均可切换/添加就诊人,选择持久化保存,各模块按成员独立过滤
- [x] **浅色/深色模式一致适配**:动态语义色 + 隐藏系统 List/Form 默认底色,跨页面切换不再明暗跳变
- [x] 单据识别覆盖门诊病历、急诊病历、住院/出院资料、医嘱/处方、检验报告、检查/影像报告、病理报告、
  发票/费用清单/缴费凭条、报销材料、导引单、其他共 11 类;136 项标准指标词典 + 单边参考区间 + 血压 +
  电子票据总额/自付/医保合并 + 复查待办提取;超长微信截图自动分片识别
- [x] **iOS Share Extension(`MedArchiveShare`)**:微信/相册/文件直接「分享 → 存入就诊档案」,高清照片流式降采样,
  面板保存后自动完成关闭;切回主 App 识别完成自动弹出校对页
- [x] **`.lma-backup` 加密备份包导出/导入**:零依赖 ZIP 读写器 + 10 万轮 SHA-256 拉伸 +
  HKDF-SHA256 + AES-256-GCM,支持 AirDrop/文件 App/微信传输,支持「用其他应用打开 → 就诊档案」直接唤起解密导入,
  并与更新后的电脑端 v2 密码容器双向互通（继续读取旧 v1，JSON 负载仍为 v1）
- [x] **本地复诊通知**(`UserNotifications`):待办截止当天上午 9 点纯本地提醒
- [x] **可选 AI 识别与整理**:自填 OpenAI 兼容 API Key(存 Keychain)单张/自动提取与批量整理已归档就诊;
  以及免 API Key「AI App 脱敏接力」(尝试遮盖常见隐私字段，用户核对编辑并授权复制后跳转 AI App 粘贴回填)
- 原生 Swift Testing 与 5 项 XCUITest 的当前结果以 `.xcresult` 为准；本轮受环境限制未运行成功，不能据历史测试宣布当前通过。可选真实桌面备份测试仅在设置 `LMA_LIVE_DESKTOP_BACKUP` 时启用，缺失时明确禁用。
- [ ] App Store 截图与上架文案、TestFlight 内测

## 修复后的核心流程与验证

- 首次建档后可拍单据，也可直接「没有单据？记一次看病」；底部「+」也可添加就诊。
- 单据识别失败保留原件、显示原因，支持重试或手动补录；中断任务在启动/回到前台后恢复。
- 指标记录可回看原件与就诊；就诊详情中的指标可进入同一成员的趋势页。
- 保存失败撤回未保存修改并提示，成功保存后才关闭表单或提示成功。
- 参考范围、异常标记等改变会要求重新核对；复核后更新对应指标，不重复生成相同记录。
- 密码备份加密全部原件；导入前检查全部文件与哈希。参见 [备份格式](../docs/portable-backup-format.md)。
- API Key 绑定协议、主机及端口；改变服务地址会清除旧密钥绑定和外发授权。升级前未绑定地址的密钥需重新保存。

在 macOS 可先执行 `bash scripts/verify_ios_core.sh` 验证生产核心逻辑；完整验证使用共享 Scheme `MedArchive`。
CI 包含 Debug 原生测试、Release 编译和结果包上传。本轮完整 App 编译、截图、VoiceOver、权限弹窗、
SwiftData 迁移、真机性能与签名发行仍需可用的 Xcode/Simulator/真机环境，不能用核心逻辑检查替代。
详见 [本轮修复记录](../docs/remediation-2026-12-03.md)。
