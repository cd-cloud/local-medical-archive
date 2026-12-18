# 就诊档案 · Android 独立版（Kotlin + Jetpack Compose）

与 iOS 独立版（`ios/`）功能与数据格式对齐的原生安卓应用：**纯手机本地离线使用，无需电脑、无需注册账号、无广告统计**。

> 本系统只做个人医疗资料整理、检索与展示，不提供诊断、治疗或用药建议。

## 与 iOS 版的对应关系

| 能力 | Android 实现 | 与 iOS 版一致性 |
| --- | --- | --- |
| 医疗单据解析器 | `:core` 纯 Kotlin `MedicalTextParser`（对齐 v0.2.60 三层分类、票据金额平衡、处方/药盒拉丁缩写、历史列跳过等全部规则） | **直接读取共享的 `shared/rules.json` 与 `shared/indicators.json`，通过全部 28 条 `shared/parser_cases.json` 跨端契约样本** |
| 本机离线中文 OCR | 内置 ML Kit 中文识别模型（`com.google.mlkit:text-recognition-chinese`），垂直中线聚类还原表格行 | **离线内置在 APK 中，华为 / 小米 / OPPO / vivo 等无 Google Play 服务的机型同样可用** |
| 纸质扫描 / 相册 / PDF | CameraX 连拍扫描、系统 Photo Picker（免相册权限）、SAF 文件选择器、`PdfRenderer` 多页渲染；落盘即保存成功，导入明细区分「新保存 / 已存在 / 未读入」并可直接打开已有原件 | 拍照、选图、导入 PDF，无需完整存储/相册权限；保存完可随时退出，稍后再核对归类 |
| 首页与找文件 | 首页顶部成员切换 + 大搜索框 +「最近保存 / 全部文件 ›」+「按次就诊 / 指标趋势」；`:core` `DocumentSearchEngine` 直接读取共享 `shared/medical_suggestions.json`（医院全称/简称互查）与 `shared/search_synonyms.json`（检查/指标同义词），支持「3月 北医三院 血常规」「3月18日 血常规」跨字段组合搜索与年份/医院/类型筛选；日期待补文件按保存日期召回时明确标注，同日同院相似报告显示正文线索与保存时间 | 只记得大致时间、医院简称和项目也能组合查找；从原件返回自动回到原搜索词、筛选与列表位置 |
| 微信 / 小程序一键导入 | `ShareInboxActivity` 与 `IngestCoordinator` 统一逐份入库（单份重复或跨家人冲突不中断整批，多批次结果排队展示并绑定所有者 ID），应用级协程后台 OCR；暂存先写 `.tmp` 原子发布、按自然序号排序；未建档或多位家人未选定时按独立批次暂存，自动尝试限一次，损坏件可手动重试或移除 | 微信里「用其他应用打开 → 就诊档案」直接入库识别，绝不落入演示档案或误并给其他家人 |
| 跨时区日历日期一致性 | 报告日、就诊日、费用日、用药开始日统一按 UTC 零点毫秒存储与解析（Room v2 自动迁移历史本地零点值）；检测时刻与保存时刻保留时区语义 | 切换时区后列表、搜索（如「3月18日」）、导出与恢复均保持同一日历日期；核心测试在 UTC / 洛杉矶 / 上海三时区全绿 |
| 连续重叠截图自动拼接 | `OverlapMatcher`（文字像素 IoU）+ `DocumentPipeline.stitchConsecutiveImages`（源矩形裁剪拼接，不覆盖上图、不留尾部空白） | 与 iOS `ScreenshotStitcher` 同算法，自动去重拼接长报告 |
| 连续多张核对不闪退 | `BitmapFactory.inSampleSize` 降采样解码 + `Semaphore(2)` 识别并发闸门 | 避免千万像素照片全尺寸解码导致 OOM |
| 核对与逐份归档 / 多页合并 | 顶栏只留「完成 / 看原件 / 更多」；删除原件移入更多并二次确认，与「忽略识别内容」分离；多份导入默认逐份处理，每张按各自选择独立生效（待整理 / 新看病 / 并入旧就诊），支持查找更早就诊；「看原件」打开可翻页缩放并可主动分享的全屏阅读器 | 保存完即可离开；「与上一张合并」用 PDFBox 原生合并 PDF 页（保留文字层），失败回滚不丢源件 |
| 单据类型一键改 | 看病详情与待整理列表的类型小标签（含「未分类」）点击直接选类型 | 与 iOS `DocumentKindPickerBadge` 一致 |
| 时间线 / 指标趋势 / 体检对比 / 费用 / 疾病 | Room + Compose Material 3（趋势图自动收紧 Y 轴、异常置顶）；就诊、指标、费用/报销、用药均支持修改与单条删除，手动录入可选日期与关联就诊；删除看病分组仅退回单据到待整理、保留原件与指标；体检对比可自选两次且归档/编辑时可设「体检」类型；删除家庭成员需二次确认 | 多位家庭成员隔离、同款青绿主题与深浅色适配 |
| 指纹 / 面容锁与防偷窥 | AndroidX Biometric + 窗口与核对弹窗 `FLAG_SECURE`；锁定时整棵业务 UI 与所有弹窗/底部面板均不挂载，切后台前自动保存核对草稿 | 对应 iOS Face ID 锁与后台防偷窥遮罩 |
| 加密备份与换机互传 | `:core` `BackupArchiveCodec`（`lma-portable-v2`：SHA256×10万轮 + HKDF-SHA256 + AES-256-GCM + 校验和 ZIP）+ `OriginalPathResolver` | **统一写 `originals/`，三端均兼容读取 `originals/`、旧 Android `documents/` 与裸文件名；导出/导入逐件校验原件与 SHA-256，缺件、摘要不符或跨成员冲突立即中止并列出受影响单据；空密码导出前先弹明文风险确认** |

## 目录结构

```
android/
├── core/                         # 纯 Kotlin/JVM 业务核心（不依赖 Android 框架，可在任意 JDK 17 上跑单测）
│   └── src/main/kotlin/.../core/
│       ├── model/Models.kt       # DocumentKind、ParsedCandidate、PortableBackup DTO
│       ├── parser/               # MedicalTextParser / ObservationValueParser / ObservationAbnormality / MoneyParser
│       ├── backup/               # BackupArchiveCodec（与 iOS 互通的加密备份编解码）
│       └── stitch/               # OverlapMatcher（连续截图重叠文字 IoU 匹配）
└── app/                          # 原生 Android 应用（Jetpack Compose + Room + CameraX + ML Kit）
    └── src/main/java/.../medarchive/
        ├── MainActivity.kt       # 三格底栏（病历 | + 录入 | 我的）、指纹锁遮罩、导航
        ├── ShareInboxActivity.kt # 微信/小程序分享接收
        ├── capture/ScanActivity.kt
        ├── data/                 # Room 实体、DAO、ArchiveRepository、演示档案、备份导入导出
        ├── ocr/DocumentPipeline.kt
        └── ui/screens/           # 首页时间线、指标趋势、核对归档、就诊详情、体检对比、费用、疾病、设置
```

## 如何编译与安装到安卓手机

### 方式一：Android Studio（推荐，图形界面最省心）

1. 安装 **Android Studio**（Hedgehog / Iguana 或更新版本，内置 JDK 17 与 Android SDK 34）；
2. 选择 **Open**，打开本目录 `android/`；
3. 等待右下角 Gradle Sync 完成（首次会下载内置 OCR 模型与依赖，需要几分钟）；
4. 安卓手机开启「开发者选项 → USB 调试」并连接电脑（或在同一局域网开启无线调试）；
5. 顶部选择你的手机，点击绿色 **Run ▶** 即可安装运行（Debug 包自带签名，无需付费开发者账号、无 7 天过期限制）。

### 方式二：命令行直接打出 APK

需要本机已安装 **JDK 17** 与 **Android SDK（Platform 34 + Build-Tools 34.0.0）**，并设置 `ANDROID_HOME`：

```bash
cd android
./gradlew :core:test :app:assembleDebug
```

生成的安装包位于：
```
android/app/build/outputs/apk/debug/app-debug.apk
```
可通过微信文件传输助手或数据线发送到安卓手机，点击安装（首次需在系统中允许「安装未知来源应用」）。

## 验证与共享资源同步

- 运行 `:core` 跨端契约、搜索、日期与加密备份单测：`./gradlew :core:test`（CI 会在 UTC 与 Asia/Shanghai 双时区各跑一遍）
- 运行 `:app` 组件/迁移单测（Room v1→v2 迁移、入库冲突分类、取消语义，Robolectric）：`./gradlew :app:testDebugUnitTest`
- 构建与静态检查：`./gradlew :app:assembleDebug :app:assembleRelease :app:lintDebug`
- 修改了根目录 `shared/` 下的共享资源后，运行：
  ```bash
  bash scripts/sync_android_resources.sh
  ```
  校验是否一致：`bash scripts/sync_android_resources.sh --check`
- 完整测试方案与现状评估见 `docs/reviews/android-test-plan.md`。

## 当前边界与后续计划

- 已覆盖：拍照/相册/PDF/微信分享导入（含连续截图自动拼接）→ 电子 PDF 原生文字层直读 / 加密 PDF 密码解锁 / 离线中文 OCR → 核对归档（含内嵌原图对照、「与上一张合并」）→ 全局统一搜索、时间线、指标趋势、体检对比、费用、疾病 → 指纹锁/防截屏与幂等跨端加密备份恢复。
- iOS 版的「外部 AI 辅助提取 / AI 批量整理」「跨医院指标别名合并」尚未移植到 Android，后续可按需同步补齐。
