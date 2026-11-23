# FHIR 映射说明(版本 r4-local-v1)

本项目的本地实体到 FHIR R4 资源的**版本化映射**定义在
`backend/app/fhir/__init__.py`(`MAPPING_VERSION = "r4-local-v1"`),
测试见 `backend/tests/test_fhir_mapping.py`。

## 映射表

| 本地实体 | FHIR 候选资源 |
| --- | --- |
| FamilyMember | Patient |
| Encounter | Encounter |
| Condition | Condition |
| Observation | Observation |
| DocumentRef | DocumentReference |
| ActionItem | Task |
| Expense | Invoice |

各实体字段级映射见 `FIELD_MAPS`。要点:

- 本地 ID、来源(单据/页码/原文片段)、确认状态、整数分金额等
  通过 extension 保留,映射不丢本地信息;
- `Observation` 的参考区间随单次记录映射到 `referenceRange`,不假定历年不变;
- `Expense` 金额以整数分存储,仅在导出时换算为元;
- 本地疾病目录是用户自定义目录,**不是** ICD/LOINC 等编码体系;
  未来加入编码仅作可选映射,不影响自定义条目。

## 边界声明

- 本映射用于降低未来迁移与交换成本,**不等同于完整 FHIR 合规**;
- 首版不实现 FHIR 服务器,不提供 FHIR API;
- 未来对接 Fasten 或其他系统前,必须先做字段语义验证,不得仅按名称机械转换;
- 映射版本写入配置(`FHIR_MAPPING_VERSION`)与导出元数据;
  映射变更必须递增版本并记录变更原因。

设置页可查看当前映射版本(`GET /api/meta` → `fhir_mapping_version`)。
