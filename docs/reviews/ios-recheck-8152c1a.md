# 就诊档案 iOS 第三轮复审与修复方案

2026-12-13 · [第二轮报告](ios-recheck-6db69a7.md) · [6db69a7 至 8152c1a](https://github.com/cd-cloud/local-medical-archive/compare/6db69a7...8152c1a) · v0.2.63

**建议暂缓发布和正式迁移。** 最新提交已拆分上一版编译超时的表达式，原生构建尚待验证。跨端恢复也有两个可复现的数据完整性问题，分别是共享原件时丢失单据关联，以及同一时间同值的不同化验记录只恢复一条。两例在桌面端完成了实际导入，在 iOS 端确认了对应代码路径，尚未通过 SwiftData 端到端验证。

## 上轮问题复核

| 项目 | 复核结果 |
|---|---|
| R4 就诊串档 | 桌面端对跨成员复用同一就诊 ID 的样本已拒绝，未留下新增数据。[iOS 归属检查](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/ios/MedArchive/Services/BackupService.swift#L428-L441)也已增加拦截。 |
| R5 UUID 大小写 | 桌面导出后经 Swift 的 UUID 和编解码器转换，再加密回导两次，成员数量保持 1。 |
| R6 同 ID 原件更新 | 桌面端有摘要样本的单据数依次为 1、2、2，新版另存并有提示。iOS 已增加版本分支，仍需处理旧包空摘要。 |
| R7 同名成员匹配 | 桌面实际导入及从[生产代码](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/ios/MedArchive/Services/BackupService.swift#L367-L412)抽取的 Swift 配对逻辑均通过 AB、BA 排列测试。两名候选同时争用本地一人时，Swift 两种排列都保持独立并提示。单据保留仍有遗漏。 |
| I-07 原生 CI | 工作流现已输出具体编译错误。17adfaf 的 Debug 测试构建失败，8152c1a 已针对该错误修改，尚待新一轮 CI 验证。 |

## 需要修复的问题

### I3-01 · P0 · 共享原件时第二位成员的指标失去单据链接

**桌面复现**　已有 A 的单据 D1。导入包含 A、B 的备份，B 有就诊 EB、单据 D2 和明确指向 D2、EB 的指标。D2 与 D1 字节相同，ID 不同。AB 和 BA 两种顺序都保留两人和各自就诊，但都返回 `ok=true, documents_imported=0, records_imported=1, warnings=[]`。数据库中该指标的成员、单据、就诊变成 `(B, NULL, EB)`。A 的原件仍在，B 无法从指标追溯到原件。

[桌面冲突分支](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/backend/app/services/portable_backup.py#L833-L838)把跨成员同摘要标为跳过，随后[映射为空](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/backend/app/services/portable_backup.py#L882-L887)。[iOS 的 linkExisting](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/ios/MedArchive/Services/BackupService.swift#L513-L543)遇到其他成员会直接返回，外层仍继续下一件。[指标写入](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/ios/MedArchive/Services/BackupService.swift#L645-L663)允许关联为空。现有 [iOS](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/ios/MedArchiveTests/BackupAndShareTests.swift#L577-L585) 和 [桌面测试](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/backend/tests/test_portable_backup.py#L645-L658)检查了成员和就诊，未检查指标能否打开单据。

**修复与验收**　先检查所有非空外键能否解析到正确成员。若暂不支持两位成员各自持有相同内容的单据，应在上传或写库前明确拒绝并整体回滚。若支持共享存储，应分别保留两条有独立归属的单据引用。两种排列均须验证 B 的指标可打开 B 的单据，或确认整包失败且文件和数据库零变更。

### I3-02 · P0 · 两份不同医院的化验记录恢复后只剩一份

**桌面空库回放已复现。** 甲、乙医院各有一条独立指标，ID 不同，时间均为 2026-11-20 08:00，值均为 6，参考上限分别为 5、7，无单据和就诊。通过生产导出和导入流程恢复到空库，只保留甲医院记录，返回成功且无警告。两份报告的参考区间差异随之丢失。另从最新 Swift 源码直接抽取第 653 至 655 行，用最小数据模型运行相同样本，正序仅保留甲、倒序仅保留乙。

[桌面端](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/backend/app/services/portable_backup.py#L988-L1003)与 [iOS](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/ios/MedArchive/Services/BackupService.swift#L645-L664)都在遍历时把本次新增记录放回指纹集合，指纹没有机构和参考区间。即使原始 ID 不同，后一条仍会被过滤。

**修复与验收**　稳定 ID 优先。同一备份内的独立 ID 应逐条保留。跨库内容匹配仅使用导入前未被精确命中的记录，每条只匹配一次，机构或参考区间冲突时保留差异。对空库、已有甲记录的库，正反序各导入两次，都应保留甲乙两条，核对其机构、参考范围和来源。

### I3-03 · P1 · 旧包缺少摘要时仍可能忽略新版原件

**源码审阅。** [预检](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/ios/MedArchive/Services/BackupService.swift#L237-L241)已能取得字节，但摘要为空时没有将实算值交给版本判断。[同 ID 分支](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/ios/MedArchive/Services/BackupService.swift#L497-L511)直接跳过来件，后面才会计算摘要。因此同 ID 单页变双页、来件摘要为空时，新增页可能没有恢复且不提示。

**修复与验收**　预检时计算并缓存实际摘要，补算缺失的本地摘要，无法读取本地原件时明确提示。空摘要组合要和摘要完整的样本执行相同版本判断。恢复一次生成两版并将新指标指向新版，再恢复仍为两版。

### I3-04 · 发布前验证 · 疾病页面编译超时已有针对性修改

[上一版 CI](https://github.com/cd-cloud/local-medical-archive/actions/runs/49128480757/job/151125731896) 的 Debug build for testing 报告 [ConditionsView.swift 第 59 行](https://github.com/cd-cloud/local-medical-archive/blob/17adfaf0f7056c98d958231bb54b4cb70760e7ea/ios/MedArchive/Views/ConditionsView.swift#L50-L71)表达式类型检查超时。[8152c1a](https://github.com/cd-cloud/local-medical-archive/commit/8152c1acb24086b6de40725e1f2481c395b832fc) 已拆分列表、页脚、单行计数和删除逻辑。OCR 评分也拆成独立计数，权重未变。没有发现这两处重构改变原业务规则。

[本轮 iOS CI](https://github.com/cd-cloud/local-medical-archive/actions/runs/49129442991/job/151128821311) 仍在运行。本机 Xcode 27.2 构建该版本副本时出现沙箱拒绝及 SwiftData 宏插件响应异常，无法确认完整构建通过。

**验收**　同一提交依次通过模拟器测试构建、原生单元测试、UI 测试和无签名 Release 编译，再验证疾病页的成员切换、计数和删除。

## 验证范围与桌面配套

本地 `bash scripts/verify_ios_core.sh` 通过 51/51 项，后端 239 项通过、14 项未选中、4 条警告。另用临时 SQLite 库、模拟归档适配器和合成数据验证导入结果。Swift 独立配对样本使用最小模型。没有连接真实 Paperless 或真机，也没有对现有档案执行恢复。

桌面部署另有独立风险。[恢复脚本](https://github.com/cd-cloud/local-medical-archive/blob/8152c1acb24086b6de40725e1f2481c395b832fc/scripts/restore.sh#L16-L52)校验清单后仍可能在确认必需的数据库转储可读前执行 `--wipe`。应先检查完整的必需文件集合和转储可读性，缺项时保持现有卷不变。不要把移动端便携 ZIP 作为该脚本的整站恢复目录。
