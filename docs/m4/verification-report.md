# M4 验证报告:备份、安全、故障与交付

日期:2026-11-23 · 状态:**通过**

## 验收对照

| 验收 | 结果 | 证据 |
| --- | --- | --- |
| AC-10 AI 隔离 | ✅ | 无模型/向量库容器;`NullAIProvider` 任何调用显式失败;即使误开开关也只返回 Null;`/api/meta` 显示 AI 未启用 |
| AC-11 故障降级 | ✅ | 停归档后端:结构化数据与首页正常,上传/预览/全文搜索明确降级;恢复后正常;分析模块失败回退规则/手工(M2 已验) |
| AC-12 备份恢复 | ✅ | 备份(manifest + 校验和)→ `down -v` 清空 → 恢复 → 成员/就诊/费用/单据数量与金额完全一致,原件可下载(122KB 一致) |
| AC-13 无敏感数据泄漏 | ✅ | 仓库扫描无密钥/Token/真实病历;`.env` 未跟踪;样本全虚构带水印;`.env.verify` 移出跟踪改模板 |
| AC-16 FHIR 与迁移边界 | ✅ | `r4-local-v1` 映射 + 测试;设置页可见;单一活动归档后端;文档声明不等同完整合规 |

端到端明细:`docs/m4/verification.json`(11/11)。

## M4 范围实现清单

- 备份 `scripts/backup.sh`:Paperless document_exporter 导出 + PostgreSQL pg_dump
  + SQLite 在线快照(备份 API,非文件复制)+ manifest(版本/时间戳/FHIR 映射版本)
  + 全量 SHA-256 校验和;不打印、不纳入任何密钥;
- 恢复 `scripts/restore.sh`:先校验完整性,再恢复 PG → Paperless 导入 → SQLite,
  干净环境实测通过;
- 安全:登录 5 次失败锁定 10 分钟(429)、修改密码端点、分析候选驳回(不写正式记录)、
  `ALLOW_LAN` + `BIND_ADDR` 接线(默认仅 127.0.0.1);
- 交付物:README 完整版(安装/启动/升级/备份/恢复/卸载/局域网/故障排查/安全边界)、
  `THIRD_PARTY.md`、`docs/acceptance-report.md`(16 项 AC 总表)。

## 实测中修复的问题

1. `document_exporter --quiet` 在 2.18 不存在 → `--no-progress-bar`;
2. 备份校验和包含 `checksums.txt` 自身导致恢复误报损坏 → 调整生成顺序并排除自身;
3. 备份/恢复脚本在验证实例上误用主实例端口 → `--env-file` 参数化;
4. 验证脚本对启动时序竞争与重复文件不健壮 → 重试 + 复用已有引用。

## 卸载

```bash
docker compose down -v          # 删除全部容器与数据卷(先备份!)
rm -rf .tools backups           # 删除项目内容器环境与本地备份
```

## 遗留(不掩饰)

见 `docs/acceptance-report.md` "已知限制"一节(Playwright E2E、MedMe sidecar 化、
前端路由与分页等,均不影响首版验收)。
