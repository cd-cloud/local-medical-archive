# 就诊档案 iOS 审阅报告与修复方案

2026-12-13 · [审阅版本 cb073cd](https://github.com/cd-cloud/local-medical-archive/commit/cb073cdf7c38a3f622e50d9fc36990726dabd574) · SwiftUI / SwiftData

**发布建议**　优先修复加密备份可恢复性和成员归属。在通过恢复演练前，保留原设备、历史备份和独立原件。不要用新备份覆盖唯一一份已验证的旧备份。

## 结论与证据

| 编号 | 优先级 | 用户影响 | 证据 |
|---|---|---|---|
| I-01 | P0 | 大型加密包能生成，却无法在 iOS 读回 | Swift 生产编解码器实测 |
| I-02 | P0 | 不同家人的记录可能合并到一个档案 | iOS 源码审阅，桌面端同类问题已复现 |
| I-03 | P1 | 一条复查待办候选使整包导入失败 | 桌面真实导出与 Swift 解码实测 |
| I-04 | P1 | 同日独立检测可能被去重，错误时间可能变成今天 | iOS 源码审阅，桌面端同日去重已复现 |
| I-05 | P1 | Android 旧路径中的原件无法被定位 | 合成样本与 iOS 路径规则验证 |
| I-06 | P1 | 用户取消分享后仍可能看到新的备份日期 | 源码审阅，待设备验证 |
| I-07 | P1 | 原生构建和测试尚未通过 | GitHub Actions |

P0 建议阻断涉及数据迁移的发布。P1 建议在对应功能对外承诺可用前解决。以下验收条件均为修复目标。

## 一、先保护现有数据

### I-01　统一备份的读写边界，并保留旧包恢复通道

[ZIP 写入限制](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/ZipArchive.swift#L46-L56) · [读取限制](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/ZipArchive.swift#L123-L181) · [加密封装](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/BackupArchiveCodec.swift#L36-L54)

写入上限为 2 GiB。读取时整包最多 1 GiB，每个条目最多 256 MiB。v2 把所有原件、JSON 和校验信息封装成单个 `payload.enc`，因此多张小图片也会触发单条目限制。

| 使用同一密码原样读回 | 识别为需要密码 | 结果 |
|---|---|---|
| 1 个 8 MiB 模拟文件 | 是 | 成功 |
| 32 个 8 MiB 模拟文件，成包 268,442,555 字节 | 否 | `invalidArchive` |

测试针对编解码层。第二个样本在读取外层 ZIP 时就失败，尚未进入 SwiftData。

**修复顺序**

1. 在 `ZipArchive` 和 `BackupArchiveCodec` 共用容量策略。分别约束外层密文、内层原件、总量和条目数，预留 ZIP 目录、清单及加密开销。区分超限、缺文件、损坏和密码错误。
2. 短期在导出前预估，生成后用同一套读取规则复核。超限时明确告知未完成，保留上次可用备份。避免在手机上同时复制多份大包做自检。
3. 对已经生成的超限包提供受控的兼容读取或桌面迁移工具。先在副本上验证完整性和原件摘要，再输出可恢复包。不要简单取消解压上限。若改为分块加密，单独版本化并保留 v2 读取能力。

**验收**　用小容量的可配置边界跑日常测试，再用真实的 32 × 8 MiB 样本做集成测试。每个提示成功的包都必须能在干净库中解密、恢复并逐件比对 SHA-256。已有超限样本应有可验证的恢复路径。

### I-02　防止同名成员、同日就诊误合并

[成员与就诊映射](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/BackupService.swift#L283-L325) · [记录关联](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/BackupService.swift#L424-L445)

UUID 未匹配时，代码按去空格、忽略大小写的显示名复用成员。新导入的成员也进入姓名索引。即使目标库为空，两个都叫“妈妈”、出生年份分别为 1950 和 1980 的成员也可能共用一个本地 ID。就诊还可能按同成员、同日、同院、同科与已有就诊自动配对。

**修复**　先建立导入预览，按稳定 ID 匹配。不同 ID 默认独立，同名仅列为候选。出生年份冲突时禁止自动合并。对已有就诊，日期、医院和科室仅用于提示，缺乏可靠来源关联时保留独立记录。写入前统一验证单据、指标、用药、费用和就诊的归属，冲突时中止或交由用户选择。对已混合的历史数据，保留快照并提供逐笔核对清单。

**验收**　覆盖空库与已有数据两种情形。同名不同年、同名同年、出生年都为空均保留两个独立 ID。相同备份再次导入不得增加记录。同日同科两次就诊的附件和指标不得串联。

## 二、保证跨端恢复不丢记录

### I-03　按条兼容旧候选，保留人工核对状态

[导入入口](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/BackupService.swift#L168-L177) · [候选枚举](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Models/CandidateModels.swift#L3-L11) · [已有容错逻辑](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/ArchiveRepository+Candidates.swift#L83-L111)

向虚构门诊病历追加“1周后复查血常规”，桌面规则解析器会生成 `action_item`。用测试归档适配器导出加密包后，Swift 可解密，但在 `documents[0].candidates[3].kind` 解码失败。没有这句话的对照包成功。问题出现在单据候选数组，和顶层 `actionItems` 集合需要分别处理。

**修复**　将本地候选解码里的下标映射抽成共用函数，在 `DocumentDTO` 解码阶段逐项识别。未知类型保留原始数据或明确报告未支持项。同步重映射 `confirmedIndices` 与 `rejectedIndices`。已支持类型的数据损坏应报告错误。若所有候选都无法使用，保留原件并标记待核对。

**验收**　导入“已确认指标、未知候选、已拒绝费用”三项样本。若移除中间项，确认下标应为 0，拒绝下标应变为 1。恢复后不得自动确认或重复生成指标。

### I-04　保留同一天不同时间的独立检测

[既有记录去重](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/BackupService.swift#L249-L262) · [导入判断](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/BackupService.swift#L424-L445)

现有规则把检测时间缩减到日期。成员、指标、数值、单位与关联相同时，两条不同 ID 的手工检测会发生冲突。解析失败时 `observedAt` 还会回退到当前时间。

**修复**　优先按稳定 ID 去重。不同 ID 的记录保留完整时间精度，内容相同只提示疑似重复。缺失或非法时间进入待核对流程，禁止填入当天。桌面端把本地时间标成 UTC 的偏移问题应在[桌面序列化层](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/backend/app/services/portable_backup.py#L57-L80)修复，iOS 不应统一减八小时。

**验收**　同日 08:00 和 10:00 两次同值记录均保留，再导入不增长。无效时间不出现在今天的趋势图。带时区的时间戳跨端往返保持同一时刻，纯日期字段保持同一自然日。

### I-05　兼容 Android 已导出的原件路径

[原件预检](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/BackupService.swift#L170-L177) · [落盘读取](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Services/BackupService.swift#L348-L365) · [格式约定](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/docs/portable-backup-format.md)

Android 写入 `documents/demo.pdf`，iOS 将其拼成 `originals/documents/demo.pdf`。合成包验证前者在包内存在，后者查找失败。

**修复**　Android 新包改写 `originals/`。iOS 增加统一的路径解析函数，预检及落盘共用，兼容标准路径、历史裸文件名和明确的旧版 `documents/` 前缀。拒绝非法路径、歧义文件和摘要不符的条目。桌面导入端同步兼容旧包。

**验收**　三种路径各测明文和加密样本。缺件、重名冲突、摘要不符均不得留下半份档案。

## 三、修正用户反馈并恢复自动化验证

### I-06　区分生成临时文件与成功导出

[分享与时间记录](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Views/Settings/PrivacyAndBackupSettingsView.swift#L178-L225) · [ShareSheet](https://github.com/cd-cloud/local-medical-archive/blob/cb073cdf7c38a3f622e50d9fc36990726dabd574/ios/MedArchive/Views/ShareSheet.swift)

当前写出临时文件后立即更新“上次导出备份”，取消分享时临时文件又会被清理。建议在系统分享完成回调中检查用户是否完成，以及是否发生错误。系统只确认分享完成时，界面显示“上次完成分享”。若要标为“已验证备份”，还需实际读回文件并校验。

**验收**　取消、保存失败、成功保存三条路径分别检查时间戳和临时文件。取消和失败保留旧时间。

### I-07　定位原生 CI 失败

本次 `bash scripts/verify_ios_core.sh` 通过 47/47 项。[原生 CI](https://github.com/cd-cloud/local-medical-archive/actions/runs/49112529858/job/151075404013) 在 Debug 构建与原生测试步骤以 65 退出。现有证据不足以判断是编译、模拟器还是具体断言失败。

**修复与验收**　先从 `ios-tests.log` 和 `ios-tests.xcresult` 定位首个失败。将 I-01、I-03 加入编解码测试，将 I-02、I-04、I-05 加入隔离的 SwiftData 恢复测试，将 I-06 加入交互测试。要求核心测试、原生测试与 Release 编译分别通过，并在真机上至少完成一次加密备份换机演练。

## 推荐交付顺序

1. 并行定位 I-07，先交付 I-01、I-02 的保护措施与回归样本。
2. 一起交付 I-03 至 I-05。使用真实客户端导出的跨端样本，比较成员 ID、就诊关联、检测时间、核对状态和原件摘要。
3. 交付 I-06，并验证老包恢复、取消分享及重复导入。保留失败样本和可重复的测试结果，禁止使用真实患者资料作测试夹具。
