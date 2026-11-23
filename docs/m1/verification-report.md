# M1 验证报告:上传、原件与就诊事件

日期:2026-11-23 · 状态:**通过**

## 验收对照

| 验收 | 结果 | 证据 |
| --- | --- | --- |
| AC-01 一键本地启动 | ✅ | `docker compose down -v && up -d` 干净环境全栈启动,http://localhost:8088 单入口访问;Token 引导脚本 `scripts/setup_paperless_token.py` |
| AC-02 真实后端入库 | ✅ | 助手上传合成 PDF → Paperless 出现原件(id=1);助手只保存 `archive_backend+archive_document_id` 等通用引用,无第二份原件库 |
| AC-04 就诊归档 | ✅ | 一次就诊关联 2 份单据;拆分、合并通过;`docker compose restart` 后数据完整 |
| AC-14 适配器抽象 | ✅ | 契约测试 9/9 在 FakeAdapter 与 PaperlessAdapter 上均通过;业务代码只依赖 `DocumentArchiveAdapter` |

## 测试

- 后端:47 项默认测试(单元 + 契约 Fake + M1 集成)全绿;
- 实机契约:`pytest -m live` 9/9 通过(Paperless 2.18);
- 端到端:`scripts/verify_m1.py` 13/13 通过(`docs/m1/verification.json`);
- 前端:构建通过,vitest 通过。

## M1 范围实现清单

- 本地管理员:首次启动创建(Argon2 哈希),HttpOnly + SameSite=Strict 会话 Cookie,
  状态修改请求需与会话绑定的 `X-CSRF-Token`;登录成功/失败写审计;
- 批量上传:PDF/JPG/PNG,大小限制可配置(`MAX_UPLOAD_MB`),SHA-256 重复检测,
  重复时由用户决定跳过/保留副本;
- 异步状态:上传→归档消费由后台循环(15s)轮询,重启自动恢复;失败可重试,
  重试不制造重复档案;
- 收件箱:待整理列表、移入就诊、类型设置、受保护预览/下载;
- 就诊事件:创建/编辑/删除(删除前影响预览,单据回收件箱,原件不动)、
  拆分、合并;
- 时间线:按就诊日期倒序,可按成员筛选;
- 降级:归档后端不可用时结构化数据可读写,上传/预览/同步返回明确 503。

## 实测中修复的问题

1. Paperless 任务 API 返回 list、状态大写、`related_document` 为字符串(适配器已兼容);
2. 契约测试重复内容被后端去重干扰(测试改用唯一内容);
3. `.env` 变更后 `docker compose restart` 不重载环境变量,需 `up -d`(README 已注明);
4. SQLite 数据目录需先创建(Dockerfile CMD 已处理);
5. Paperless 401/403 映射为明确的"认证失败"降级错误,不再抛 500。

## 已知限制(转入 M2+)

- 单据类型/疾病/指标等字典管理界面在 M2;
- 医疗分析(MedMe/规则)业务接入在 M2;
- 统一搜索入口在 M2;
- 删除文档引用(仅从助手移除,不动原件)的端点随 M2 字典管理一起补。
