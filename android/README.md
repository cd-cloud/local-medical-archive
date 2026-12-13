# 就诊档案 · Android 独立版（Kotlin + Jetpack Compose）

与 iOS 独立版（`ios/`）功能与数据格式对齐的原生安卓应用：**纯手机本地离线使用，无需电脑、无需注册账号、无广告统计**。

> 本系统只做个人医疗资料整理、检索与展示，不提供诊断、治疗或用药建议。

## 与 iOS 版的对应关系

| 能力 | Android 实现 | 与 iOS 版一致性 |
| --- | --- | --- |
| 医疗单据解析器 | `:core` 纯 Kotlin `MedicalTextParser`（对齐 v0.2.60 三层分类、票据金额平衡、处方/药盒拉丁缩写、历史列跳过等全部规则） | **直接读取共享的 `shared/rules.json` 与 `shared/indicators.json`，通过全部 28 条 `shared/parser_cases.json` 跨端契约样本** |
| 本机离线中文 OCR | 内置 ML Kit 中文识别模型（`com.google.mlkit:text-recognition-chinese`），垂直中线聚类还原表格行 | **离线内置在 APK 中，华为 / 小米 / OPPO / vivo 等无 Google Play 服务的机型同样可用** |
| 纸质扫描 / 相册 / PDF | CameraX 连拍扫描、系统 Photo Picker（免相册权限）、SAF 文件选择器、`PdfRenderer` 多页渲染 | 拍照、选图、导入 PDF，无需完整存储/相册权限 |
| 微信 / 小程序一键导入 | `ShareInboxActivity` 接收 `ACTION_SEND` / `ACTION_SEND_MULTIPLE` | 微信里「用其他应用打开 → 就诊档案」直接入库识别 |
| 连续重叠截图自动拼接 | `OverlapMatcher`（文字像素 IoU）+ `DocumentPipeline.stitchConsecutiveImages` | 与 iOS `ScreenshotStitcher` 同算法，自动去重拼接长报告 |
| 连续多张核对不闪退 | `BitmapFactory.inSampleSize` 降采样解码 + `Semaphore(2)` 识别并发闸门 | 避免千万像素照片全尺寸解码导致 OOM |
| 核对与一步归档 | 手风琴式单行展开编辑、忽略/恢复、手动补一条、底部「保存到」新建或并入看病 | 与 iOS 核对页交互一致 |
| 单据类型一键改 | 看病详情与待整理列表的类型小标签（含「未分类」）点击直接选类型 | 与 iOS `DocumentKindPickerBadge` 一致 |
| 时间线 / 指标趋势 / 体检对比 / 费用 / 疾病 | Room + Compose Material 3（趋势图自动收紧 Y 轴、异常置顶） | 多位家庭成员隔离、同款青绿主题与深浅色适配 |
| 指纹 / 面容锁与防偷窥 | AndroidX Biometric + 窗口 `FLAG_SECURE`（切后台自动锁定并禁止截屏/录屏） | 对应 iOS Face ID 锁与后台防偷窥遮罩 |
| 加密备份与换机互传 | `:core` `BackupArchiveCodec`（`lma-portable-v2`：SHA256×10万轮 + HKDF-SHA256 + AES-256-GCM + 校验和 ZIP） | **与 iPhone、桌面电脑版 `.lma-backup` 双向直接导入导出（已通过跨语言解密测试向量验证）** |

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

- 运行 `:core` 跨端契约与加密备份单测：`./gradlew :core:test`
- 修改了根目录 `shared/rules.json` 或 `shared/indicators.json` 后，运行：
  ```bash
  bash scripts/sync_android_resources.sh
  ```
  校验是否一致：`bash scripts/sync_android_resources.sh --check`

## 当前边界与后续计划

- 已覆盖：拍照/相册/PDF/微信分享导入（含连续截图自动拼接）→ 电子 PDF 原生文字层直读 / 加密 PDF 密码解锁 / 离线中文 OCR → 核对归档（含内嵌原图对照、「与上一张合并」）→ 全局统一搜索、时间线、指标趋势、体检对比、费用、疾病 → 指纹锁/防截屏与幂等跨端加密备份恢复。
- iOS 版的「外部 AI 辅助提取 / AI 批量整理」「跨医院指标别名合并」尚未移植到 Android，后续可按需同步补齐。
