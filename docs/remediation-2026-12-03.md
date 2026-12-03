# 2026-12-03 审阅问题修复记录

基于 `main` / `3be972b30717e4a9612df45eea6f7b1f406aa610`，按仓库文档处理本轮发现。
F-01 至 F-14 均已落实代码修改，并对当前环境可执行部分做回归。
**这不是 iOS 整机验收通过或发布放行结论**：完整 App 编译、SwiftData 和 UI 测试仍受运行环境限制。
修改保留在本地工作区；本轮没有提交、推送、发布或上传应用。

## 逐项修复与验证边界

| 发现 | 修改 | 回归与当前边界 |
| --- | --- | --- |
| F-01 密码包仍暴露原件 | 双端改为 v2：对包含 JSON 和全部原件的内层 ZIP 做 AES-GCM 加密；兼容旧 v1 导入并显示风险提示 | 后端导出、Swift 解密、Swift 加密后由后端导入均实际执行；原件字节和重复导入已核对。iOS 整机导入待验证 |
| F-02 分享失败删除原件 | 仅成功入库或确定重复后清理投递箱；其他错误保留 bin/json、撤回失败修改并提示可重试 | 实际 `drain` 控制流注入存储空间不足异常，原件与元数据均保留。Repository/ModelContext 使用故障桩；另加原生回归测试，尚未执行 |
| F-03 伪装 IP 的公网域名免授权 | 使用 `inet_pton` 解析完整 IPv4/IPv6 地址，检查私有/回环地址；不再按主机名前缀信任 | 伪装域名、网段边界、IPv6、非法协议和带凭据的 URL 已执行核心检查；未向这些域名发出请求 |
| F-04 手改地址复用旧 Key | Key 与规范化协议/主机/端口绑定；地址跨 origin 变化时清除绑定和外发授权；旧版未绑定 Key 不再自动发送；保存失败有反馈 | 源码审查及 origin 核心检查；Keychain 真机和设置 UI 测试待验证 |
| F-05 首次不能手动记就诊 | 空页增加“没有单据？记一次看病”；底部“+”增加手动就诊；成功后返回看病时间线；拦截成功保存后的重复点按 | 已更新首启及快捷入口 UI 测试，当前无法启动模拟器，未声称完成点击实测 |
| F-06 指标缺少来源串联 | 指标记录可进入原始单据与对应就诊；就诊详情中的指标可进入该成员相应趋势；补充导航栏可见状态 | 源码与语法检查；来源回链、返回及视觉效果待原生 UI 验证 |
| F-07 保存错误被吞掉 | 统一提交/回滚和错误呈现；业务仓库写入传播错误，表单仅保存成功后关闭；成员删除先提交数据库再清理原件；通知在提交后更新 | 已清除应用内 `try? context.save()`；新增 SwiftData 回滚测试，尚未执行，不能把源码修改当作实际磁盘故障测试 |
| F-08 非有限指标和非法区间 | iOS 输入/候选确认/备份导入、后端手动接口/候选确认/备份导入拒绝 nan、inf、溢出指数和反向参考范围；文本结果限制 500 字 | Swift 核心检查与后端实际请求回归通过；iOS 表单交互待验证 |
| F-09 临床参考变化继承确认 | 双端指纹加入数值、文本、单位、上下限、参考文本、异常标记和 LOINC；变化后待重新核对，明确确认后更新对应记录；去重包括单位 | 后端执行重新确认并检查记录 ID 与新参考值；Swift 指纹检查通过，SwiftData 原生用例待执行 |
| F-10 OCR 失败与中断状态不明 | 增加可迁移的可选错误字段；失败显示原因、重试及手动补录；已有失败引擎状态归入失败提示；启动/前台/解锁恢复中断任务；避免同一文档并发识别 | 已加缺原件状态原生用例及源码检查；实际 Vision、后台打断和旧库升级待设备验证 |
| F-11 脱敏承诺和自动复制 | 改为可编辑预览，明确勾选后才能复制/分享；剪贴板仅本机、5 分钟过期；改进英文及长姓名、地址和邮箱遮盖；明确仍可能遗漏 | 核心脱敏样例通过；没有声称完全匿名化。剪贴板、分享及外部 AI App 跳转待原生验证 |
| F-12 费用整数转换溢出 | 转整数前检查范围，单笔上限十亿元（100,000,000,000 分）；后端费用接口、候选及备份导入同步校验；汇总改用 Decimal，避免历史大额整数加总溢出 | Swift 超限输入与后端接口边界测试通过；未测 iPhone 大量数据汇总性能 |
| F-13 缺夹具测试静默通过 | 可选真实桌面备份测试缺少 `LMA_LIVE_DESKTOP_BACKUP` 时用显式 trait 禁用并说明原因；指定但缺失文件时实际失败；保留版本控制内夹具测试 | 源码/语法检查完成；原生测试未运行，未把禁用项计为 PASS |
| F-14 不完整备份仍报成功 | 导出要求每份原件可读且哈希匹配；导入在修改档案前验证原件及完整清单；拒绝重复/危险 ZIP 路径和超限包；失败回滚 | 后端缺文件、哈希错误、清单缺项、额外文件及异常 JSON 测试通过；Swift ZIP/校验核心检查通过；原生完整恢复待验证 |

实现入口：[备份 codec](../ios/MedArchive/Services/BackupArchiveCodec.swift)、[持久化](../ios/MedArchive/Services/Persistence.swift)、[识别](../ios/MedArchive/Services/DocumentIngestService.swift)、[AI 地址策略](../ios/MedArchive/Services/AIEndpointPolicy.swift)、[后端备份](../backend/app/services/portable_backup.py)、[原生新增回归](../ios/MedArchiveTests/RegressionTests.swift)。

## 实际执行结果

本轮证据存放在仓库外 `medical-archive-fixes-20261203` 目录。每条命令均有完整参数、工作目录、开始/结束 UTC 时间、退出码和日志；测试结果和失败的 `.xcresult` 一并保留。

| 验证 | 结果 | 证据文件（相对证据目录） |
| --- | --- | --- |
| 后端默认测试 | 193 PASS，14 deselected（MedMe/live 标记） | `logs/backend-verified.log`、`results/backend-verified.xml` |
| 本机 MedMe 回归 | 5 PASS，202 deselected | `logs/medme-regression.log`、`results/medme.xml` |
| 前端单元/组件 | 25 PASS，10 个文件 | `logs/frontend-tests.log` |
| TypeScript / Vite 生产构建 | PASS / PASS | `logs/frontend-build.log`、`logs/frontend-vite.log`、`frontend-dist/` |
| Swift 生产核心逻辑 | 48 PASS（含一次 Python → Swift 互通） | `logs/swift-core-verified.log`、`results/swift-core-cases.json` |
| Swift → Python 导入、字节恢复及重复导入 | PASS | `logs/python-cross-verified.log` |
| 分享失败故障注入 | 1 PASS，范围为实际控制流加依赖桩 | `logs/share-failure-run.log` |
| 隔离 API 核心流程 | 11 PASS | `logs/api-journey.log`、`results/api-cases.json` |
| Ruff 严重错误检查 | PASS | `logs/ruff-complete.log` |
| Swift 源码语法检查 | PASS；不代表类型检查或链接成功 | `logs/final-swift-syntax.log` |
| Debug / Release 编译 | BLOCKED，退出码均 65 | `logs/ios-debug.log`、`logs/ios-release.log`、对应 `.xcresult` |
| 原生单元/UI 测试 | BLOCKED，退出码 70 | `logs/ios-tests.log`、`results/native-tests.xcresult` |

API 流程使用真正 FastAPI 路由与隔离 SQLite，但归档为 FakeAdapter、OCR 文本为合成数据；覆盖建档、上传、分析、确认、重复确认、整理就诊、时间线、指标、原件读取、服务中断/恢复、密码备份、退出及 SQLite 会话重开。不是 Paperless 实际部署或 iPhone 点击测试。

Swift 核心检查直接编译生产文件，并加载实际规则/指标资源；涵盖金额、输入、解析、脱敏、地址、ZIP 和加密。[运行脚本](../scripts/verify_ios_core.sh) 可在 macOS 独立执行。原生现有 41 个加新增 9 个 Swift Testing 方法及 5 个 XCUITest 方法未在本轮运行；可选真实桌面夹具用例预期明确禁用 1 项，其实际统计仍须以原生结果包为准。

Debug 首个关键阻塞为 `sandbox-exec: sandbox_apply: Operation not permitted`，随后系统宏插件 malformed response，`@Model` / `@Observable` 无法展开；Release 同类阻塞。测试阶段 CoreSimulator 无可用目标。已保留首错上下文，未通过关闭编译器安全机制绕过环境限制。完整 App 的其余类型错误/废弃 API 仍需正常环境复核。

早期失败日志也保留：旧测试仍期待 `data.enc`，以及互通检查初次硬编码原件文件名，均已修正对应测试预期后通过；不把这些测试脚本假设错误归为新的产品缺陷。

## 额外处理和交接限制

- 当前成员读屏标签包括姓名；看病/指标及底栏选择增加选中语义；快捷卡片支持滚动；扫描失败提示替代导入及系统设置入口。布局、VoiceOver 焦点、键盘、横屏和动态字号仍需截图与设备操作。
- `-InMemoryStore`、`-DemoMode`、`-DisableScreenshotSense` 启动参数仅 Debug 生效；明确标为虚构的可见演示功能继续可用。
- MedMe 引导每次核对固定 commit 和干净工作区，使用 `cargo --locked`；前端 Docker 构建改用 `npm ci` 严格遵循锁文件；测试环境不再继承本机生产数据库/AI 开关；明确 pytest 异步 fixture 作用域。
- 新增 macOS CI，包含生产核心检查、可用 iPhone 模拟器选择、Debug 原生测试、Release 无签名编译及结果上传。本轮没有推送，CI 尚未运行，不能据工作流文件宣布 CI 通过。
- **仍未消除的外部依赖风险**：Docker 基础/服务镜像的可变 tag 尚无验收当日经验证的 digest 锁定；apt 安装不保证字节级可复现。当前网络和 Docker daemon 不可用，未编造锁定值，也未宣称完成容器重建或最新 CVE 核对。TestClient/httpx 仍有第三方废弃提示，测试通过；依赖升级需在联网环境按锁文件重新验证。
- 没有当日 Apple 官方规则的可用联网证据，不能宣称隐私/商店合规已通过；没有签名、真实服务账号、目标用户和真机，Archive/IPA、商店材料、真实权限、历史版本迁移、稳定性/能耗/发热与新手可用性验收继续 BLOCKED/NOT_VERIFIED。本轮安全工作仅限源码、配置及可执行负面测试。

## 兼容性注意

新密码包为 v2，旧客户端不能读取，互传前须更新两端。仍可导入旧 v1，但旧加密包的原件没有被密码保护，应重新导出并妥善处理旧包。
API Key 升级后未绑定地址的旧 Key 需重新保存；更换服务 origin 后需重新保存 Key 并明确授权。
新增的可选 SwiftData 识别错误字段采用默认空值；自动轻量迁移的实际行为尚待旧库/真机验证。
