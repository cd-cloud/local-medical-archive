# ADR-0004:AI 接入 —— OpenAI 兼容远程 API(Kimi/OpenAI),显式授权 + 人工确认

- 状态:已接受
- 日期:2026-11-23
- 决策者:用户(明确选择"用 API,做好兼容性管理,至少支持 Kimi 和 OpenAI")

## 背景

PRD §10 与 §5.3 规定"首版不接入云端 AI",并预留了 `AIProvider` 接口、
`ai_proposals` 表与确认流。M4 完成后用户要求接入 AI,并明确授权使用远程 API。
本 ADR 记录对 PRD 的偏离及护栏设计。

## 决定

1. **提供方**:实现 `OpenAICompatProvider`(OpenAI 兼容协议),预设
   `openai`(api.openai.com)与 `kimi`(api.moonshot.cn),`custom` 支持任意
   兼容端点(含未来本地 Ollama,无需改代码);
2. **远程护栏**:`AI_ALLOW_REMOTE=false`(默认)时,指向非本机/内网端点的
   提供方在构造时直接失败;启用远程必须显式 `AI_ALLOW_REMOTE=true`,
   设置页明示"内容出机";
3. **密钥**:`AI_API_KEY` 只存后端 `.env`,不进入前端、日志、错误信息;
4. **数据流**(不可绕过):OCR 文本 → AI 建议 → `ai_proposals`(pending)→
   人工确认 → 正式记录(`source_type=ai_confirmed`,记录 provider/model/
   prompt_version/确认时间);驳回不写入任何正式记录;
5. **首批任务**:单据分类、就诊摘要草稿、待办候选;**指标数值不交给 AI**
   (继续走 MedMe/规则确定性路径,PRD 红线);
6. AI 不可用时(未启用/服务故障)所有核心功能不受影响。

## 对 PRD 的偏离

PRD §5.3"云端 AI 不在首版范围"——经用户明确授权提前接入,护栏不低于
PRD §10.3 的全部禁止项(不直接覆盖正式档案、不自动确认、不暗示确定结论)。

## 后果

- 病历内容在用户授权下会发送到所选提供方;README 与设置页均明示;
- 未来接入本地模型(Ollama)只需把 `AI_BASE_URL` 指向本机并去掉
  `AI_ALLOW_REMOTE`,代码无需改动。
