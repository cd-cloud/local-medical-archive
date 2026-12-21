# iOS App 专业多维测试方案（Goal 模式 · 2026-12-22）

- **测试对象**：`local-medical-archive` iOS App（`MedArchive`，SwiftUI + SwiftData + Vision OCR + PDFKit + Share Extension），基线 `326620e` 之上含 v0.2.78 与后续报告改进的未提交工作区改动。
- **角色与方法**：专业 App 测试工程师视角，按「风险驱动 + 契约不变量 + 状态机交叉 + 边界属性测试 + 真实模拟器运行与截图人工复核」执行。只修 iOS 范围问题；**绝不修改/提交并行 Android 会话文件**，绝不 `git commit` / `git push`（除非用户后续明确要求）。
- **专用测试设备**：
  - 主模拟器：`LMA-Accept-20261203-ebf9c97`（`D33B46E9-279E-4A56-B085-0C108D12E30E`，iPhone 17 / iOS 27.2，Xcode 27.2）。
  - 窄屏小屏模拟器：新建专用 `LMA-QA-SE`（iPhone SE 第三代，375pt 宽 / 667pt 高，iOS 27.2）。不触碰其他并行会话的模拟器或进程。

## 一、测试目标与验收门禁

1. **稳定性与数据安全**：任何路径不得闪退、不得产生半提交脏数据、不得误确认未检查指标、不得误删原件或覆盖用户输入；事务失败整批回滚；撤销幂等且只撤自己拥有的关联。
2. **简洁与易用**：主路径按钮唯一明确、文案与真实行为一致；保存后下一步清楚；搜索/选择/分组范围可预期不越界；弹窗与底部栏在窄屏、键盘态、大字体下不遮挡主操作。
3. **自动化门禁（最终冻结源码上重编译执行）**：
   - `xcodebuild build-for-testing` 通过且 0 Swift 警告。
   - Release 严格编译 `-configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO SWIFT_TREAT_WARNINGS_AS_ERRORS=YES` → `BUILD SUCCEEDED` 且 0 Swift 警告。
   - 全量 Swift Testing 0 失败（仅允许既有显式可选跳过），`assert_xcode_tests_executed.py` 校验 executed 数；每次过滤跑完都校验 executed ≥ 预期。
   - `scripts/verify_ios_core.sh` 51/51、iOS 共享资源 `--check`、后端 Ruff（E9/F63/F7/F82）与 Pytest 全过、`dev-flow` preflight `P0=0 且 P1=0`。
   - 全量 XCUITest 在干净卸载 App/runner 后**单次运行** 0 失败、0 非预期跳过，`executed == total`、`results == ['Passed']`。
4. **人工复核**：窄屏 SE、深色模式、AccessibilityM 大字体下关键新页面原生截图逐张复核，无文字截断不可读、无按钮互相遮挡、无对比度失效、无串色或突兀黑白跳变。

## 二、多角度测试矩阵

| 维度 | 重点假设与风险点 | 方法 | 通过判据 |
|---|---|---|---|
| **M1 事务与回滚** | 多组归档中途失败是否整批回滚；嵌套 `Persistence.transaction` 是否提前 commit；VM 记账是否在回滚后残留脏状态 | 单测注入跨成员/已删目标/重叠 docID 组；断言 DB 与内存记账一致 | 归属、指标确认数、Encounter 数、VM 回执计数全部一致回滚 |
| **M2 撤销语义与幂等** | 重复撤销、跨成员切换撤销、撤销后再归档/再修改、仅确认部分文件后撤销、演示成员撤销 | 模型化状态序列单测 + UI 连点/撤销测试 | 不删原件与已确认指标；不误撤别人的归属；二次撤销返回 0 且无副作用 |
| **M3 草稿与用户输入保护** | 核对页改名草稿未确认时打开「修改名称/日期/医院」、翻页、切后台弹窗、合并、AI 重读是否被旧草稿覆盖 | 复现脚本单测（先红）+ XCUITest 完整路径 | 用户最后一次明确保存的名称不被旧草稿覆盖；翻页/返回不丢合法草稿 |
| **M4 并发与异步竞态** | OCR 未完成即按组归档后再完成 OCR；快速连点主按钮/按组添加/合并；sheet 嵌套关闭与打开竞态（`confirmationDialog`→`查看原图`→sheet） | 异步状态机单测 + 真模拟器 XCUITest 连点/时序测试 | 不闪退、不重复建就诊、不丢归属；嵌套弹窗每次都能可靠打开 |
| **M5 内存与大图/PDF** | 4800 万像素长图解码降采样、多页合并 PDF 内存峰值、临时分享副本磁盘清理 | 代码审查 `decodePreviewImage` / `ScannedPDFAssembler` + 大图/多页单测 | 预览后台降采样（≤ maxPixelSize）、合并 PDF 页数正确、临时目录无残留 |
| **M6 搜索与选择边界** | 空串/纯空格/超长串/emoji/异常月份（`0月`/`13月`/`2026-13`）/连写混合；快照重复 ID；跨成员同名；筛选变更后勾选残留 | 确定性伪随机属性测试（固定 seed 可复现，≥2000 例） | 不崩溃、不返回空 token、不死循环、结果 ID 无重复、不越出成员范围 |
| **M7 UX 简洁与文案一致** | 按钮文案与真实副作用是否一致（确认 vs 只移动）；入口名称是否涵盖实际功能；空态/错误态下一步指引；「已核对」是否误导 | Fresh-eyes 全页面文案走查 + 关键流程 XCUITest | 文案承诺 = 实际行为；每个异常态都有明确下一步动作 |
| **M8 键盘与输入焦点** | 垂直多行输入框 Return 换行不收键盘（是否有收起按钮）；`KeyboardBarTapItem` 标识；键盘弹起底部主按钮遮挡；收键盘后去向栏恢复 | 既有键盘用例 + 新键盘边界用例 | `keyboard_dismiss_done` 可点且收起键盘、释放 `hasKeyboardFocus` |
| **M9 窄屏 SE + 深色 + AccessibilityM** | SE 375pt 宽按钮截断/挤压；medium detent 固定底栏在大字体下吃掉全部 ScrollView 高度；深色对比度 | 专用 SE 模拟器跑专项 XCUITest（`-UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityM`、`-UITestDarkMode`）+ 原生截图 | 主按钮可见可点、列表可滚动、无关键文案裁切重叠、深色对比清晰 |
| **M10 隐私与安全红线** | 锁屏遮罩、AI 未授权不外发、`#Predicate` 无双跳、无 `try? context.save()`、临时明文副本权限 `.complete`、外发文件名不含路径穿越 | `ArchitectureBaselineTests` + 静态扫描 + 文件名注入测试 | 红线测试全过；非法文件名字符替换且无 `/` 路径分隔 |

## 三、执行节奏

1. **阶段 0**：方案落盘 + 专用 SE 模拟器准备 + 既有基线确认。
2. **阶段 1–3 并行深查**：静态代码深读 + 编写针对 M1–M8 的新增单测与 XCUITest；先跑复现确认问题（能复现的记录红灯证据），再实施最小修复并转绿。
3. **阶段 4 适配专项**：SE 小屏、深色、AccessibilityM 专项测试与截图复核。
4. **阶段 5 冻结收口**：源码冻结后跑 Release 严格编译、全量单测、跨端检查、干净模拟器全量 XCUITest 单次全绿，导出 `xcresult` 与截图复核，写入 `docs/reviews/ios-qa-report-20261222.md`。
