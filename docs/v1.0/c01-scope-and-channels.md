# C01 · iOS 首发范围、能力冻结与渠道核查表

基线：`50296dfa4e5797e0a7d1b446be49c0d47b37e307`（在此基础上做本批未提交改动，版本号保持 `0.2.88 (102)` 未递增）。
日期：2026-12-31。本页是外部 AI、云同步、家庭协作、会员与广告的唯一范围口径；改动能力开关只能改 `ios/MedArchive/Services/AppConfig.swift` 中 `LaunchCapabilities` 一处。

## 1. 候选构建与能力范围表

| 项目 | 首发口径（已落地 / 已核实） | 证据与剩余限制 |
| --- | --- | --- |
| 候选平台 | iPhone（SwiftUI + SwiftData + 微信分享扩展），竖屏/横屏声明沿用工程 `Info.plist`；不含 iPad 专门适配声明、不含桌面端联动 | `project.pbxproj` `SDKROOT`/`TARGETED_DEVICE_FAMILY` 按工程默认 |
| 支持系统 | iOS **17.0** 及以上（`IPHONEOS_DEPLOYMENT_TARGET = 17.0`），Swift 6 语言模式（`SWIFT_VERSION = 6.0`），编译工具 Xcode 27.2（27B52） | 已在 iOS 27.2 模拟器构建验证；iOS 17 真机运行未在本机实测（无真机签名包） |
| 构建配置 | `Debug` 与 `Release` 共用同一组编译期常量 `LaunchCapabilities`（无 `#if DEBUG` 旁路）：`externalAIEnabled = false`、`cloudSyncEnabled = false`、`familyCollaborationEnabled = false`、`membershipEnabled = false`、`adsEnabled = false`；`isLocalBackupEnabled = true` | `AppConfig.swift`、`verify_ios_core.sh` `LAUNCH-CAP-01` 通过 |
| 第三方 SDK / 依赖 | Xcode 工程无远程 Swift Package 引用（`XCRemoteSwiftPackageReference` 为 0），无广告、统计、会员、云同步 SDK；不含外部 AI SDK | `project.pbxproj` 检索；`Info.plist` 已删除 `kimi/chatgpt/doubao/deepseek` 四个查询 scheme，仅保留微信指引所需 `weixin` |
| 版本与包标识 | 主 App：`com.cdcloud.localmedicalarchive`，版本 `0.2.88 (102)`；分享扩展：`com.cdcloud.localmedicalarchive.share`，版本 `0.2.88 (102)`；测试 target 保持 `1.0 (1)` | 构建产物 `Info.plist` 实测一致；本轮未推送故未递增 |
| App Group | 主 App `MedArchive.entitlements` 与扩展 `MedArchiveShare.entitlements` 均只声明 `group.com.cdcloud.localmedicalarchive`；`AppConfig.appGroupID` 与 `ShareViewController` 常量一致 | 模拟器 `*-Simulated.xcent` 与二进制 `__entitlements` 段含该 App Group；非模拟器 `.xcent` 在 ad-hoc 无 Team 签名下被剥离为 `<dict/>` |
| 签名来源 | 本机模拟器：`codesign --sign -`（adhoc，`TeamIdentifier=not set`）。真机签名：工程 `DEVELOPMENT_TEAM = ""`，本机 `security find-identity -v -p codesigning` = **0 个有效证书** | **真机签名安装当前 BLOCKED**：需补 Apple Developer Team、主 App 与 `.share` 扩展各自的描述文件并绑定同一 App Group（本机无法代签） |
| 外部 AI 边界 | 四层关闭：① 路由（`morePath` 自动剔除 `.aiOrganize/.aiSettings/.externalAIHandoffGuide`，目标页条件渲染；`lmaarchive://` 深链统一只进待整理）；② 按钮/入口（设置页 `AI 辅助识别` 行、`ai_reread_button`、AI 批量整理与免 Key 接力页不可达）；③ 任务发起（`maybeAutoRunAI`/`runAIExtraction`/`startBatch`/`openExternalAI` 前置 guard，移除未使用的 `-UITestAIPasteJSON` 剪贴板桥）；④ 服务边界（`AIService` 默认 `externalAIAllowed=false` 抛 `launchCapabilityDisabled`，`AISettingsStore.isAPIReady` 硬 false，`ExternalAIBridgeService.installedApps/open` 关闭，`ExternalAIAssistSheet` 复制/分享/导入 guard） | 旧 `UserDefaults` 中 `lma_ai_enabled=YES` 仍全部阻断；本地规则解析、`AIService.mergeCandidates`、Vision/PDFKit 本机 OCR、搜索、用户主动分享均保留。全 App `URLSession` 仅出现在 `AIService.swift` |
| 数据流与存储 | 拍照/相册/文件/微信分享 → App Group `SharedInbox` 暂存（分享扩展只暂存并提示「已接收」）或本机入库；SwiftData SQLite + 沙盒 `Documents/Originals`（`NSFileProtectionComplete` 完整数据保护）；OCR 用本机 Vision/PDFKit，规则解析本地运行；按家人/就诊/事项组织；支持本机查看、搜索、合并、核对与整体撤销 | 未选正式成员时分享投递只暂存不导入演示档；无注册/登录/账号体系 |
| 备份与外发 | 用户主动在「备份与恢复」导出 `.lma-backup`（`lma-portable-v2` 流式加密包，设密码则 AES-GCM；也兼容老桌面 `data.enc` 包与未加密包）；通过系统 `ShareSheet` 或文件导入恢复，可存到「文件」或用户自选的 iCloud Drive 目录（由用户主动选择，非 App 云同步）。`lma_last_backup_export_at` 仅在系统分享 `completed && error == nil` 时更新 | 数据格式未改；跨端互通（iOS ↔ 安卓 T21/X01）未在本轮宣传范围内，须另过 X01 |
| 用户主动外发原件 | 查看器单份分享、就诊/搜索结果/事项多份分享：均经预检确认（成员、份数、顺序、可读文件名预览），构建临时副本前与分享面板拉起前二次复核成员/归属/原件/展示名未变，逐份 SHA/可读检查，取消保留勾选，系统返回后清理临时副本 | 接收方由用户在系统面板自选 |
| 对外可承诺文案边界 | 可写：「本机归档与搜索可离线使用」「不注册账号」「病历与指标默认只存本机、不会自动上传云端或发往外部 AI（首发不开放外部 AI）」「源码公开可审查」。**不得写**：「绝不联网/永不丢失/百分百识别准确/自动诊断/跨端无损互转（未经 X01）」 | 隐私锁页 footer 与新手指引欢迎页已删除「主动用外部 AI 时发送文本」旧表述；欢迎页 `不注册账号、无广告统计` 与事实一致 |
| 隐私清单与加密申报 | 主 App 与扩展 `PrivacyInfo.xcprivacy`：`NSPrivacyTracking=false`、追踪域空、`NSPrivacyCollectedDataTypes=[]`，访问 API 仅 UserDefaults(`CA92.1`) 与 FileTimestamp(`C617.1`)；`Info.plist` `ITSAppUsesNonExemptEncryption=false` | 上架时 App Store Connect 隐私标签与加密问答须与最终签名包及实际规则复核一致（待真包提审前人工确认） |

## 2. 已确认与待确认渠道

**原则：未拿到渠道对主体、类目的明确答复前，不公开提审；沉默不算许可；不借账号、不挂靠。**

| 渠道 | 当前状态 | 主体 / 签名 / 材料要求与结论 |
| --- | --- | --- |
| 中国区 App Store（个人开发者主体直接送审） | **待确认**（未公开提审） | Apple 审核指南 5.1.1(ix) 对受严格监管/敏感信息类服务倾向要求法人主体提交；本工具为纯本地归档无问诊，是否仍适用 5.1.1(ix) 须向 Apple 如实说明并取书面答复。同时本机无 Team、0 证书。材料：App 备案（若适用，按真实联网功能与管局口径核实）、ICP/主体信息、隐私政策 URL 与支持 URL（可公开访问的中文页面）、5 张真实截图与审核演示步骤（无账号可用）。**当前全部未落实，不具备公开提审条件。** |
| TestFlight 内部/外部测试 | **待确认（当前本机受阻）** | 需有效 Apple Developer Program 账号、Team 描述文件与签名安装；外部 TestFlight 测试还需 Beta 审核。**前置阻塞：本机 0 签名证书、`DEVELOPMENT_TEAM` 为空。** |
| 小范围 Ad Hoc / 开发签名真机安装 | **BLOCKED（本机环境）** | 同上，需开发者账号、注册设备 UDID 与匹配描述文件；拿到签名包后再做真机相机权限、微信分享、锁屏恢复与旧包覆盖升级（T01/T02/T03/T11/T24 真机项）。 |
| 安卓国内商店（OPPO/vivo/小米，仅作背景对照，不在本 iOS 范围发版） | **未确认 / 受限**（沿用 `docs/reviews/mainland-launch-50296df.md` 调研口径） | 小米公开账号规则明确暂不接受个人开发者申请；OPPO/vivo 个人类目与资质尚未取得明确书面答复。均不得视为已许可，且安卓进度不阻塞 iOS 独立判定。 |

## 3. C01 结论

- 工程侧首发范围已冻结并可由单点配置 + 服务边界 + 静态/单元测试共同锁定；外部 AI 在 Debug、Release 及带旧 AI 开启配置的升级场景下均不可用。
- 商业/渠道侧尚未放行：主体类目书面答复、正式签名证书与描述文件、可公开访问的隐私政策/支持页面、APP 备案适用性确认、最终签名包的 T01/T02/T03/T24 真机验证及每端 6 人真人观察均未完成，**当前只能进入受控准备与模拟器验证阶段，不能直接公开送审上架**。
