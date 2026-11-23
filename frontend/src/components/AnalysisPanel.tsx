import { useState } from "react";
import { api } from "../api";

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
  output: { candidates: Candidate[]; warnings: string[] } | null;
  error_code: string | null;
};

const KIND_LABELS: Record<string, string> = {
  document_type: "单据类型",
  date: "日期",
  hospital: "医院",
  observation: "指标",
  condition_link: "疾病关联",
  expense: "费用",
};

/** 分析候选面板:执行分析、展示候选、逐条确认。候选不等于事实,确认才生效。 */
export default function AnalysisPanel({ docId, onClose }: { docId: string; onClose: () => void }) {
  const [run, setRun] = useState<Run | null>(null);
  const [busy, setBusy] = useState(false);
  const [confirmed, setConfirmed] = useState<Set<number>>(new Set());
  const [error, setError] = useState<string | null>(null);

  async function analyze() {
    setBusy(true);
    setError(null);
    try {
      setRun(await api.post<Run>(`/api/documents/${docId}/analyze`));
      setConfirmed(new Set());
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
    <div className="fixed inset-0 z-10 flex items-center justify-center bg-black/30 p-4">
      <div className="max-h-[85vh] w-full max-w-xl space-y-3 overflow-y-auto rounded bg-white p-5">
        <div className="flex items-center">
          <h3 className="font-semibold">医疗分析(候选需人工确认)</h3>
          <span className="flex-1" />
          <button className="text-sm underline" onClick={onClose}>关闭</button>
        </div>
        <button className="rounded bg-blue-600 px-3 py-1 text-sm text-white disabled:opacity-50"
          disabled={busy} onClick={analyze}>
          {busy ? "分析中…" : run ? "重新分析" : "开始分析"}
        </button>
        {error && <p className="text-sm text-red-600">{error}</p>}
        {run && run.status === "failed" && (
          <p className="rounded bg-amber-50 p-2 text-sm text-amber-800">
            分析未完成({run.error_code})。可手工整理,或稍后重试。
            {run.output?.warnings?.map((w, i) => <span key={i} className="block">{w}</span>)}
          </p>
        )}
        {run && run.output && run.output.candidates.length > 0 && (
          <>
            <p className="text-xs text-gray-500">
              提供方:{run.provider} {run.provider_version} · 候选 {run.output.candidates.length} 条
              · 确认后才会写入正式记录,重新分析不会覆盖已确认数据
            </p>
            <ul className="divide-y text-sm">
              {run.output.candidates.map((c, i) => (
                <li key={i} className="flex items-center gap-2 py-2">
                  <span className="rounded bg-gray-100 px-1.5 text-xs">
                    {KIND_LABELS[c.kind] ?? c.kind}
                  </span>
                  <span className="flex-1">
                    {renderValue(c)}
                    {c.source.snippet && (
                      <span className="block text-xs text-gray-400">原文:{c.source.snippet}</span>
                    )}
                  </span>
                  {confirmed.has(i) ? (
                    <span className="text-xs text-green-700">已确认</span>
                  ) : (
                    <button className="text-xs text-blue-600 underline" onClick={() => confirm(i)}>
                      确认
                    </button>
                  )}
                </li>
              ))}
            </ul>
          </>
        )}
        {run && run.output && run.output.candidates.length === 0 && run.status === "success" && (
          <p className="text-sm text-gray-500">没有提取到候选,可手工录入。</p>
        )}
      </div>
    </div>
  );
}
