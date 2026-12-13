# 第三方组件声明

本项目作为独立程序/服务使用以下组件,**不把第三方组件源码复制进本仓库**(容器构建时按固定版本拉取编译)。
详细义务分析见 `docs/license-review.md`。

## 运行时服务(独立容器,HTTP API 通信)

| 组件 | 版本 | 许可证 | 用途 | 源码 |
| --- | --- | --- | --- | --- |
| Paperless-ngx | 2.18(自建镜像含 chi_sim 语言包) | GPL-3.0 | 唯一原件归档、OCR、全文检索 | https://github.com/paperless-ngx/paperless-ngx |
| PostgreSQL | 16 | PostgreSQL License | Paperless 元数据 | https://www.postgresql.org |
| Redis | 7 | RSALv2/SSPLv1(7.4 起)/ 此前 BSD-3 | Paperless 消息代理 | https://redis.io |

## 内置医疗分析模块(桥接子进程,随 assistant 镜像分发)

| 组件 | 版本 | 许可证 | 用途 | 源码 |
| --- | --- | --- | --- | --- |
| MedMe parser | 提交 9c9251d(2026-10-16) | AGPL-3.0 | 医疗文档确定性解析(候选提取) | https://github.com/Chesterguan/medme |

`bridge/medme-parse`(本仓库)链接 MedMe parser,以 AGPL-3.0 发布;
就诊助手主程序不链接它,仅以子进程方式调用。不启动 MedMe 保险箱,不产生第二份原件存储。
assistant 镜像在 `/opt/medme/` 中同时分发该二进制、`LICENSE`(AGPL-3.0 全文)、
`SOURCE.md`(对应源码声明)及 `bridge-src/`(桥接程序完整源码)。

## 直接依赖(宽松许可证)

后端:FastAPI(MIT)、Starlette(BSD-3)、SQLAlchemy(MIT)、Alembic(MIT)、
pydantic(MIT)、httpx(BSD-3)、uvicorn(BSD-3)、argon2-cffi(MIT)、
python-multipart(Apache-2.0)。
前端:React(MIT)、Vite(MIT)、Tailwind CSS(MIT)、ECharts(Apache-2.0)。
Android 独立版(`android/`):Jetpack Compose / Room / CameraX / Biometric(AndroidX,Apache-2.0)、
Kotlin 标准库与 kotlinx-serialization / kotlinx-coroutines(Apache-2.0)、
Google ML Kit 中文文字识别 SDK `com.google.mlkit:text-recognition-chinese`(Google APIs Terms / Android SDK License,模型内置离线运行,不上传图片、不收集数据)、
PDFBox-Android `com.tom-roush:pdfbox-android`(Apache-2.0,仅在本机读取电子 PDF 原生文字层与解密 PDF)。
工具:ReportLab(BSD)、Pillow(MIT-CMU)。
容器环境(开发):Lima(Apache-2.0)、Docker CLI(Apache-2.0)、Compose(Apache-2.0)。

## 行为审查

- 上述组件均无默认开启的遥测/行为统计;MedMe 首次 OCR 会下载模型(本项目不启用
  MedMe OCR,不触发);
- 本项目自身不引入任何分析、广告或远程上传;
- 未来新增第三方组件必须更新本文件与 `docs/license-review.md`。
