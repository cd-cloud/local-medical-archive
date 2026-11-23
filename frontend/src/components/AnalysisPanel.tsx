import { useState } from "react";
import { api } from "../api";
import { Badge, Button, Modal } from "../ui";

type Candidate = {
  kind: string;
  value: Record<string, unknown>;
  provider: string;
  confidence: number | null;
  source: { page: number | null; snippet: string | null };
};

type Run = {
  id: string;
  provider: string;
  provider_version: string | null;
  status: string;
  output: { candidates: Candidate[]; warnings: string[]; rejected_indices?: number[] } | null;
  error_code: string | null;
};

const KIND_LABELS: Record<string, string> = {
  document_type: "单据类型", date: "日期", hospital: "医院",
  observation: "指标", condition_link: "疾病关联", expense: "费用",
};

/** 分析候选面板:执行分析、展示候选、逐条确认/驳回。候选不等于事实。 */
export default function AnalysisPanel({ docId, onClose }: { docId: string; onClose: () => void }) {
  const [run, setRun] = useState<Run | null>(null);
  const [busy, setBusy] = useState(false);
  const [confirmed, setConfirmed] = useState<Set<number>>(new Set());
  const [rejected, setRejected] = useState<Set<number>>(new Set());
  const [error, setError] = useState<string | null>(null);

  async function analyze() {
    setBusy(true);
    setError(null);
    try {
      setRun(await api.post<Run>(`/api/documents/${docId}/analyze`));
      setConfirmed(new Set());
      setRejected(new Set());
    } catch (e) {
      setError(e instanceof Error ? e.message : "分析失败");
    } finally {
      setBusy(false);
    }
  }

  async function confirm(idx: number) {
    if (!run) return;
    try {
      await api.post(`/api/analysis-runs/${run.id}/confirm`, { candidate_index: idx });
      setConfirmed(new Set([...confirmed, idx]));
    } catch (e) {
      setError(e instanceof Error ? e.message : "确认失败");
    }
  }

  async function reject(idx: number) {
    if (!run) return;
    await api.post(`/api/analysis-runs/${run.id}/reject`, { candidate_index: idx });
    setRejected(new Set([...rejected, idx]));
  }

  function renderValue(c: Candidate): string {
    const v = c.value;
    switch (c.kind) {
      case "document_type": return String(v.document_type ?? "");
      case "date": return String(v.date ?? "");
      case "hospital": return String(v.hospital ?? "");
      case "observation":
        return `${v.name} ${v.value_numeric ?? ""} ${v.unit ?? ""}` +
          (v.reference_low != null ? ` (参考 ${v.reference_low}–${v.reference_high})` : "");
      case "condition_link": return String(v.name ?? "");
      case "expense": return `${v.amount_yuan ?? "?"} 元`;
      default: return JSON.stringify(v);
    }
  }

  return (
    <Modal title="医疗分析(候选需人工确认)" onClose={onClose} wide>
      <div className="space-y-3">
        <div className="flex items-center gap-2">
          <Button onClick={analyze} disabled={busy}>
            {busy ? "分析中…" : run ? "重新分析" : "开始分析"}
          </Button>
          {run && (
            <span className="text-xs text-ink-secondary">
              提供方:{run.provider} {run.provider_version} · 确认后才写入正式记录,重新分析不覆盖已确认数据
            </span>
          )}
        </div>
        {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
        {run && run.status === "failed" && (
          <div className="rounded-lg bg-amber-50 px-3 py-2 text-sm text-amber-800">
            分析未完成({run.error_code})。可手工整理,或稍后重试。
            {run.output?.warnings?.map((w, i) => <p key={i} className="mt-1 text-xs">{w}</p>)}
          </div>
        )}
        {run && run.output && run.output.candidates.length > 0 && (
          <ul className="divide-y divide-line">
            {run.output.candidates.map((c, i) => (
              <li key={i} className="flex items-center gap-3 py-2.5 text-sm">
                <Badge tone="gray">{KIND_LABELS[c.kind] ?? c.kind}</Badge>
                <span className="min-w-0 flex-1">
                  <span className="block truncate">{renderValue(c)}</span>
                  {c.source.snippet && (
                    <span className="block truncate text-xs text-gray-400">原文:{c.source.snippet}</span>
                  )}
                </span>
                {confirmed.has(i) ? (
                  <Badge tone="green">已确认</Badge>
                ) : rejected.has(i) ? (
                  <Badge tone="gray">已驳回</Badge>
                ) : (
                  <span className="flex gap-1">
                    <Button variant="subtle" className="!px-2 !py-1 text-xs" onClick={() => confirm(i)}>确认</Button>
                    <Button variant="ghost" className="!px-2 !py-1 text-xs" onClick={() => reject(i)}>驳回</Button>
                  </span>
                )}
              </li>
            ))}
          </ul>
        )}
        {run && run.output && run.output.candidates.length === 0 && run.status === "success" && (
          <p className="py-4 text-center text-sm text-ink-secondary">没有提取到候选,可手工录入。</p>
        )}
      </div>
    </Modal>
  );
}
