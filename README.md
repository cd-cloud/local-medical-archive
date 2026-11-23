# 本地就诊档案(Local Medical Archive)

一套部署在个人电脑/家庭服务器上的本地就诊资料管理系统。
当前状态:**M0 完成(技术验证与工程骨架)**,业务功能自 M1 起实现。

> 本系统只做个人医疗资料整理、检索与展示,不提供诊断、治疗或用药建议。
> 仓库内所有演示数据均为虚构并明确标注。

## 架构(M0 决策,详见 docs/adr/)

```text
浏览器 → 就诊助手(React + FastAPI + SQLite)
          ├─ DocumentArchiveAdapter → Paperless-ngx(唯一原件库,OCR/全文检索)
          ├─ MedicalAnalysisAdapter → 规则兜底(默认)/ MedMe parser(可选,经桥接子进程)
          └─ AIProvider → NullAIProvider(首版 AI 全部关闭)
```

- 唯一原件库:Paperless-ngx(ADR-0001);任何时候只有一个活动归档后端;
- OCR:单一主路径 Paperless/Tesseract `chi_sim+eng`(ADR-0003);
- 医疗分析:规则兜底必备,MedMe parser 经 M0 验证后可选接入(ADR-0002);
- FHIR:版本化映射 `r4-local-v1`(docs/fhir-mapping.md),不等同完整 FHIR 合规。

## 开发(M2)

```bash
# 后端(Python 3.12)
cd backend
uv venv --python 3.12 .venv && uv pip install -e ".[dev]"
.venv/bin/python -m pytest            # 单元 + 契约(Fake)测试
.venv/bin/python -m pytest -m medme   # MedMe 适配器回归(需先 scripts/setup_medme.sh)
.venv/bin/python -m alembic upgrade head
.venv/bin/uvicorn app.main:app --reload --port 8088

# 前端(Node 20+)
cd frontend
npm install
npm run dev                           # 开发服务器,/api 代理到 8088
npm run build && npm test

# 合成样本(全部虚构)
backend/.venv/bin/python scripts/make_samples.py

# 演示数据(虚构)
backend/.venv/bin/python scripts/seed_demo.py load|clear

# MedMe 桥接(可选,需 Rust;自动使用 .tools/medme-src 固定提交)
scripts/setup_medme.sh                # 克隆固定提交并构建桥接
```

## 端到端验证(不污染你的数据)

验证脚本使用**独立 Compose 项目**(独立端口 8089/8001、独立数据卷):

```bash
source scripts/env.sh
export COMPOSE_PROJECT_NAME=lma-verify APP_ENV_FILE=.env.verify
docker compose --env-file .env.verify up -d
backend/.venv/bin/python scripts/setup_paperless_token.py \
    --base-url http://localhost:8001 --env-file .env.verify
docker compose --env-file .env.verify up -d assistant
backend/.venv/bin/python scripts/verify_m1.py --port 8089 --password m1-verify-password
backend/.venv/bin/python scripts/verify_m2.py --port 8089 --password m1-verify-password
# 清理:docker compose --env-file .env.verify down -v
```

## Docker Compose(默认部署)

本仓库自带**免 Docker Desktop、免 sudo** 的容器环境(Lima + Docker 静态客户端,
全部在项目 `.tools` 内)。首次安装:

```bash
scripts/setup_docker_env.sh   # 安装 Lima/Docker 客户端并启动虚拟机(约 5-10 分钟)
```

日常使用:

```bash
source scripts/env.sh         # 之后 docker / docker compose 可直接使用
cp .env.example .env          # 修改所有 change-me
docker compose up -d
backend/.venv/bin/python scripts/setup_paperless_token.py   # 引导 API Token 写入 .env
docker compose up -d assistant   # 重建助手容器使 Token 生效(注意:restart 不会重载 .env)
```

然后访问 http://localhost:8088 ,首次打开会引导创建本地管理员密码。

如使用自己的 Docker Desktop / OrbStack,跳过 setup,直接 `docker compose up -d` 即可。

包含:assistant(8088,默认仅 127.0.0.1)、paperless、postgres、redis。
资源占用:Paperless 全栈(Python + PG + Redis + Tesseract)空载约 1GB 内存;
OCR 批量与文档数量会显著增加 CPU/磁盘需求;MedMe 桥接为按需子进程,非常驻。

## Paperless 实测验证(M0,已通过 13/13)

```bash
source scripts/env.sh
docker compose up -d db broker paperless
backend/.venv/bin/python scripts/verify_paperless.py \
    --base-url http://localhost:8000 --user admin --password <.env 中的密码> --clean
```

结果写入 `docs/m0/paperless-verification.json`。
注意:中文 OCR 语言包由 `deploy/paperless/Dockerfile` 安装;
OCR 模式为 `force`(原因见 `docs/adr/0003-ocr-path.md`);
中文全文搜索由适配器自动加 `*通配*` 获得子串匹配。

## 安全与隐私

- 默认仅监听本机;`ALLOW_LAN=true` 才开放局域网(自担风险,见设置页说明);
- 归档后端 Token 只存在于后端环境变量,不进入前端与日志;
- 本地保存 ≠ 自动加密:建议启用 FileVault/BitLocker 与加密离线备份;
- 真实 `.env`、病历、备份文件不得提交到仓库;
- AI 首版完全关闭(`AI_ENABLED=false`),无任何模型、向量库或远程调用。

## 目录

- `backend/` FastAPI + SQLAlchemy + Alembic + 适配器 + 测试
- `frontend/` React + TypeScript + Vite + Tailwind
- `bridge/medme-parse/` MedMe parser 桥接子进程(AGPL-3.0,独立进程)
- `scripts/` 样本生成、演示数据、Paperless 验证、MedMe 安装
- `docs/adr/` 架构决策记录 · `docs/m0/` M0 验证产物
- `samples/` 合成样本说明(生成物不入库)

## 第三方组件与许可证

见 `docs/license-review.md`。要点:Paperless-ngx GPL-3.0、MedMe AGPL-3.0、
Papra AGPL-3.0(未来候选);本项目不复制其源码,仅以独立服务/子进程方式使用。
