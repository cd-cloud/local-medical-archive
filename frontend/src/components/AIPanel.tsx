import { useEffect, useState } from "react";
import { api } from "../api";
import { Badge, Button, Card } from "../ui";

export type AIStatus = {
  enabled: boolean;
  provider: string;
  model: string | null;
  remote_allowed: boolean;
  error: string | null;
  note: string;
};

type Proposal = {
  id: string;
  task_type: string;
  target_type: string;
  target_id: string;
  payload: Record<string, unknown>;
  provider: string;
  model: string | null;
  status: string;
};

export function useAIStatus(): AIStatus | null {
  const [status, setStatus] = useState<AIStatus | null>(null);
  useEffect(() => {
    api.get<AIStatus>("/api/ai/status").then(setStatus).catch(() => {});
  }, []);
  return status;
}

const TASK_LABELS: Record<string, string> = {
  document_classification: "单据分类",
  encounter_summary: "就诊摘要",
  action_item_candidates: "待办候选",
  encounter_organize_draft: "就诊整理草稿",
};

/** AI 建议面板:生成提案 → 展示 → 确认/驳回。提案不直接生效。 */
export default function AIPanel({ targetType, targetId, taskTypes, onChanged }: {
  targetType: "document" | "encounter";
  targetId: string;
  taskTypes: string[];
  onChanged: () => void;
}) {
  const status = useAIStatus();
  const [proposals, setProposals] = useState<Proposal[]>([]);
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  async function refresh() {
    setProposals(await api.get<Proposal[]>(
      `/api/ai/proposals?target_type=${targetType}&target_id=${targetId}&status=pending`));
  }
  useEffect(() => { refresh(); }, [targetType, targetId]);

  if (!status?.enabled) return null;

  async function generate(taskType: string) {
    setBusy(taskType);
    setError(null);
    try {
      await api.post("/api/ai/proposals", {
        task_type: taskType, target_type: targetType, target_id: targetId,
      });
      await refresh();
    } catch (e) {
      setError(e instanceof Error ? e.message : "生成失败");
    } finally {
      setBusy(null);
    }
  }

  async function review(id: string, action: "accept" | "reject") {
    try {
      await api.post(`/api/ai/proposals/${id}/${action}`, action === "accept" ? { overrides: null } : undefined);
      await refresh();
      if (action === "accept") onChanged();
    } catch (e) {
      setError(e instanceof Error ? e.message : "操作失败");
    }
  }

  return (
    <Card className="mb-5 border-primary/30 p-5">
      <div className="mb-2 flex flex-wrap items-center gap-2">
        <h2 className="text-sm font-semibold">AI 建议</h2>
        <Badge tone="blue">{status.provider}{status.model ? ` · ${status.model}` : ""}</Badge>
        <span className="text-xs text-gray-400">仅为候选,确认后才生效</span>
        <span className="flex-1" />
        {taskTypes.map((t) => (
          <Button key={t} variant="ghost" className="!px-2.5 !py-1 text-xs"
            disabled={busy !== null} onClick={() => generate(t)}>
            {busy === t ? "生成中…" : `生成${TASK_LABELS[t] ?? t}`}
          </Button>
        ))}
      </div>
      {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
      {proposals.length === 0 && !error && (
        <p className="text-xs text-gray-400">暂无待审提案。</p>
      )}
      <ul className="space-y-2">
        {proposals.map((p) => (
          <li key={p.id} className="rounded-lg border border-line bg-gray-50 p-3 text-sm">
            <div className="mb-1 flex items-center gap-2">
              <Badge tone="gray">{TASK_LABELS[p.task_type] ?? p.task_type}</Badge>
              <span className="text-xs text-gray-400">{p.provider} · {p.model}</span>
            </div>
            <ProposalPayload proposal={p} />
            <div className="mt-2 flex gap-2">
              <Button className="!px-2.5 !py-1 text-xs" onClick={() => review(p.id, "accept")}>
                确认采用
              </Button>
              <Button variant="ghost" className="!px-2.5 !py-1 text-xs" onClick={() => review(p.id, "reject")}>
                驳回
              </Button>
            </div>
          </li>
        ))}
      </ul>
    </Card>
  );
}

function ProposalPayload({ proposal }: { proposal: Proposal }) {
  const p = proposal.payload;
  if (proposal.task_type === "document_classification") {
    return <p>建议类型:<strong>{String(p.document_type ?? "")}</strong>
      {p.reason ? <span className="text-ink-secondary">({String(p.reason)})</span> : null}</p>;
  }
  if (proposal.task_type === "encounter_summary") {
    return <p className="whitespace-pre-wrap">{String(p.summary ?? "")}</p>;
  }
  if (proposal.task_type === "action_item_candidates") {
    const items = (p.items as { title: string; action_type: string; due_date: string | null }[]) ?? [];
    if (items.length === 0) return <p className="text-ink-secondary">未提取到待办事项。</p>;
    return (
      <ul className="list-inside list-disc">
        {items.map((it, i) => (
          <li key={i}>{it.title}
            {it.due_date && <span className="tnum text-xs text-ink-secondary">({it.due_date})</span>}
          </li>
        ))}
      </ul>
    );
  }
  if (proposal.task_type === "encounter_organize_draft") {
    const obs = (p.observations as unknown[]) ?? [];
    const exps = (p.expenses as unknown[]) ?? [];
    const todos = (p.action_items as unknown[]) ?? [];
    const conds = (p.conditions as string[]) ?? [];
    return (
      <div className="space-y-1.5 text-sm">
        {Boolean(p.diagnosis_text) && <p><span className="text-ink-secondary">诊断:</span>{String(p.diagnosis_text)}</p>}
        {Boolean(p.summary_text) && <p className="whitespace-pre-wrap">{String(p.summary_text)}</p>}
        <p className="text-xs text-primary">
          疾病 {conds.length} · 指标 {obs.length} · 费用 {exps.length} · 待办 {todos.length}
          {conds.length > 0 ? `（${conds.join("、")}）` : ""}
        </p>
      </div>
    );
  }
  return <pre className="text-xs">{JSON.stringify(p, null, 2)}</pre>;
}
