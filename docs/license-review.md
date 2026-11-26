# M0 第三方许可证审查

日期:2026-11-23 · 审查人:Kimi Code(M0 执行)

## 结论摘要

| 组件 | 版本/提交 | 许可证 | 使用方式 | 义务评估 | 结论 |
| --- | --- | --- | --- | --- | --- |
| Paperless-ngx | 2.x(Compose 固定次版本) | GPL-3.0 | 独立容器,HTTP API 通信,不修改源码 | 仅作为独立程序运行与调用,不产生衍生作品;不重新分发其镜像以外的修改版 | **可采用(默认归档后端)** |
| MedMe | 见 ADR-0002 固定提交 | AGPL-3.0 | 候选:CLI 子进程调用(首选)/ 本地库链接(避免) | 见下文专项分析 | **有条件可采用** |
| Papra | main(评估时) | AGPL-3.0 | 未来候选归档后端,HTTP API | 同 Paperless 分析;若替换需同样审查 | **未来可选** |
| Fasten(fasten-onprem) | — | GPL-3.0 | 仅架构参考与 FHIR 方向参考,不使用代码 | 无复制,无义务 | **仅参考** |

## MedMe(AGPL-3.0)专项分析

MedMe 采用 AGPL-3.0,其意图(README 明示)是防止他人将其改为托管服务而闭源。对本项目的影响按接入方式区分:

1. **CLI 子进程调用(已采用,v0.2 起随 assistant 镜像分发)**:就诊助手通过独立桥接
   `medme-parse-bridge` 子进程获取结构化解析结果。
   两程序进程间以命令行/stdout JSON 交互,属于"arm's length"通信,就诊助手本体不构成 MedMe 的衍生作品。义务落实:
   - 镜像 `/opt/medme/` 同时包含 `medme-parse-bridge` 二进制、AGPL-3.0 `LICENSE` 全文、
     `SOURCE.md`(MedMe 固定提交哈希与源码 URL)以及 `bridge-src/`(桥接源码);
   - 本项目仅个人本地运行,不向公众提供网络托管服务,AGPL §13 网络条款不被触发。
2. **本地库链接(不推荐)**:将 MedMe Rust crate 直接链接进就诊助手后端,
   会形成单一衍生作品,若分发则整个后端须以 AGPL-3.0 提供源码。
   本项目为个人本地部署,法律风险低,但会不必要地改变本项目许可证安排,**M0 决定不采用**。
3. **不复制代码**:无论是否接入,均不将 MedMe 源码复制进本仓库;
   复用通过固定提交哈希 + 构建脚本完成,修改(如需要)以补丁形式记录。

## 运行时依赖(本项目直接依赖)

后端:FastAPI(MIT)、Starlette(BSD-3)、SQLAlchemy(MIT)、Alembic(MIT)、
pydantic(MIT)、httpx(BSD-3)、uvicorn(BSD-3)、python-multipart(Apache-2.0)。
前端:React(MIT)、Vite(MIT)、Tailwind CSS(MIT)、ECharts(Apache-2.0)。
样本生成:ReportLab(BSD)、Pillow(MIT-CMU)。
以上均为宽松许可证,无 copyleft 义务,保留版权声明即可。

## 行为审查

- Paperless-ngx:官方镜像,无行为统计外发(其文档与源码未见遥测);
- MedMe:README 明示"默认不上传、无账号无云端",OCR 模型首次运行下载(~21MB 至 `~/.oar`)是唯一网络行为,接入时须在文档中说明并允许离线预置;
- Papra:未见遥测声明,未来接入前需复核;
- 本项目自身:不引入任何分析、广告、外部字体/CDN。

## 义务落实清单

- [x] 本文件记录各组件许可证与使用方式;
- [x] 不把第三方 AGPL 组件源码复制进仓库(构建时按固定 commit 拉取);
- [x] `THIRD_PARTY.md` 维护第三方组件表(随依赖变更更新);
- [x] assistant 镜像内置 MedMe 桥接时,同目录附带 AGPL LICENSE 与对应源码声明(`bridge/medme-parse/SOURCE.md`)。
