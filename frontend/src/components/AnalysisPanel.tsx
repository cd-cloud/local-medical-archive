import { useEffect, useState } from "react";
import { api, DOC_TYPE_LABELS, errorMessage, type DocumentRef } from "../api";
import { useAIStatus } from "./AIPanel";
import { Badge, Button, Modal, toast } from "../ui";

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
  output: {
    candidates: Candidate[];
    warnings: string[];
    rejected_indices?: number[];
    confirmed_indices?: number[];
  } | null;
  error_code: string | null;
};

type CandidateEdit = {
  name?: string; value?: string; unit?: string;
  ref_low?: string; ref_high?: string; amount?: string; self_pay?: string; insurance?: string;
  dosage?: string; frequency?: string; duration_text?: string;
};

const PROVIDER_LABELS: Record<string, string> = {
  "medme+rules": "本地智能解析(MedMe + 规则)",
  medme: "本地智能解析(MedMe)",
  rule: "本地规则解析",
};

const KIND_LABELS: Record<string, string> = {
  document_type: "单据类型", date: "日期", hospital: "医院",
  observation: "指标", condition_link: "疾病关联", expense: "费用", action_item: "后续待办",
  medication: "用药",
};

/** 分析候选面板:左侧原件/OCR 对照,右侧执行分析与逐条确认/驳回。 */
export default function AnalysisPanel({ docId, onClose }: { docId: string; onClose: () => void }) {
  const [doc, setDoc] = useState<DocumentRef | null>(null);
  const [run, setRun] = useState<Run | null>(null);
  const [busy, setBusy] = useState(false);
  const [confirmed, setConfirmed] = useState<Set<number>>(new Set());
  const [rejected, setRejected] = useState<Set<number>>(new Set());
  const [error, setError] = useState<string | null>(null);
  const [edits, setEdits] = useState<Record<number, CandidateEdit>>({});
  const [leftTab, setLeftTab] = useState<"preview" | "ocr">(() =>
    typeof window !== "undefined" && typeof window.matchMedia === "function"
      && window.matchMedia("(max-width: 639px)").matches ? "ocr" : "preview"
  );
  const [ocrText, setOcrText] = useState<string | null>(null);
  const [ocrLoading, setOcrLoading] = useState(false);
  const aiStatus = useAIStatus();

  function applyRun(r: Run) {
    setRun(r);
    setConfirmed(new Set(r.output?.confirmed_indices ?? []));
    setRejected(new Set(r.output?.rejected_indices ?? []));
  }

  async function loadOcr() {
    setOcrLoading(true);
    try {
      const r = await api.get<{ ocr_text: string | null; message?: string }>(`/api/documents/${docId}/ocr`);
      setOcrText(r.ocr_text ?? r.message ?? "(暂无 OCR 文本)");
    } catch (e) {
      setOcrText(`(OCR 文本加载失败:${errorMessage(e)})`);
    } finally {
      setOcrLoading(false);
    }
  }

  useEffect(() => {
    api.get<DocumentRef>(`/api/documents/${docId}`).then(setDoc).catch(() => {});
    api.get<Run[]>(`/api/documents/${docId}/analysis`)
      .then((runs) => runs[0] && applyRun(runs[0]))
      .catch(() => {});
    loadOcr();
  }, [docId]);

  async function analyze() {
    setBusy(true);
    setError(null);
    try {
      const r = await api.post<Run>(`/api/documents/${docId}/analyze`);
      applyRun(r);
      loadOcr();
      if (r.status === "success") toast("分析完成,请对照原件核对候选");
    } catch (e) {
      setError(errorMessage(e, "分析失败"));
    } finally {
      setBusy(false);
    }
  }

  function parseStrictNumber(raw: string, label: string): number {
    const trimmed = raw.trim();
    const cleaned = trimmed.includes(",")
      ? (/^\d{1,3}(?:,\d{3})+(?:\.\d{1,4})?$/.test(trimmed) ? trimmed.replace(/,/g, "") : "NaN")
      : trimmed;
    const n = Number(cleaned);
    if (!Number.isFinite(n)) throw new Error(`${label}格式不正确,请输入数字`);
    return n;
  }

  function buildOverrides(cand: Candidate, edit?: CandidateEdit): Record<string, unknown> {
    const overrides: Record<string, unknown> = {};
    if (!edit) return overrides;
    const strictNumFields: [string | undefined, string][] = [
      [edit.ref_low, "参考下限"], [edit.ref_high, "参考上限"],
      [edit.amount, "金额"], [edit.self_pay, "自付金额"], [edit.insurance, "医保金额"],
    ];
    for (const [raw, label] of strictNumFields) {
      if (raw !== undefined && raw.trim() !== "") {
        parseStrictNumber(raw, label);
      }
    }
    if (cand.kind === "observation") {
      if (edit.name !== undefined) overrides.name = edit.name;
      if (edit.value !== undefined) {
        const raw = edit.value.trim();
        if (raw === "") {
          throw new Error("结果不能为空");
        }
        const ineq = /^([<>≤≥])\s*([-+]?\d+(?:\.\d+)?)$/.exec(raw);
        if (ineq) {
          overrides.value_numeric = Number(ineq[2]);
          overrides.value_text = raw;
        } else if (Number.isFinite(Number(raw))) {
          overrides.value_numeric = Number(raw);
          if (cand.value.value_text != null) overrides.value_text = null;
        } else if (cand.value.value_numeric != null && cand.value.value_text == null) {
          throw new Error("数值格式不正确,请输入数字");
        } else {
          overrides.value_numeric = null;
          overrides.value_text = raw;
        }
      }
      if (edit.unit !== undefined) overrides.unit = edit.unit || null;
      if (edit.ref_low !== undefined) overrides.reference_low = edit.ref_low === "" ? null : Number(edit.ref_low);
      if (edit.ref_high !== undefined) overrides.reference_high = edit.ref_high === "" ? null : Number(edit.ref_high);
    } else if (cand.kind === "expense") {
      if (edit.amount !== undefined && edit.amount !== "") overrides.amount_yuan = edit.amount.replace(/,/g, "");
      if (edit.self_pay !== undefined) overrides.self_pay_yuan = edit.self_pay ? edit.self_pay.replace(/,/g, "") : null;
      if (edit.insurance !== undefined) overrides.insurance_paid_yuan = edit.insurance ? edit.insurance.replace(/,/g, "") : null;
    } else if (cand.kind === "medication") {
      if (edit.name !== undefined) {
        if (!edit.name.trim()) throw new Error("药品名称不能为空");
        overrides.name = edit.name.trim();
      }
      if (edit.dosage !== undefined) overrides.dosage = edit.dosage.trim() || null;
      if (edit.frequency !== undefined) overrides.frequency = edit.frequency.trim() || null;
      if (edit.duration_text !== undefined) overrides.duration_text = edit.duration_text.trim() || null;
    }
    return overrides;
  }

  async function confirm(idx: number) {
    if (!run) return;
    const cand = run.output?.candidates[idx];
    if (!cand) return;
    try {
      setError(null);
      const overrides = buildOverrides(cand, edits[idx]);
      await api.post(`/api/analysis-runs/${run.id}/confirm`, {
        candidate_index: idx, overrides: Object.keys(overrides).length ? overrides : null,
      });
      setConfirmed(new Set([...confirmed, idx]));
      toast("候选已确认并写入正式记录");
    } catch (e) {
      setError(errorMessage(e, "确认失败"));
    }
  }

  async function reject(idx: number) {
    if (!run) return;
    try {
      await api.post(`/api/analysis-runs/${run.id}/reject`, { candidate_index: idx });
      setRejected(new Set([...rejected, idx]));
    } catch (e) {
      setError(errorMessage(e, "驳回失败"));
    }
  }

  async function confirmAll() {
    if (!run) return;
    setBusy(true);
    setError(null);
    try {
      const overridesByIndex: Record<number, Record<string, unknown>> = {};
      (run.output?.candidates ?? []).forEach((cand, idx) => {
        if (confirmed.has(idx) || rejected.has(idx)) return;
        const ov = buildOverrides(cand, edits[idx]);
        if (Object.keys(ov).length) overridesByIndex[idx] = ov;
      });
      const r = await api.post<{
        ok: boolean; confirmed_count: number; confirmed_indices: number[];
        errors: { index: number; reason: string }[];
      }>(`/api/analysis-runs/${run.id}/confirm-all`, { overrides_by_index: overridesByIndex });
      setConfirmed(new Set(r.confirmed_indices));
      if (r.errors.length) {
        setError(`已确认 ${r.confirmed_count} 项;${r.errors.length} 项需处理:${r.errors[0].reason}`);
      } else {
        toast(`已全部确认 ${r.confirmed_count} 项候选`);
      }
    } catch (e) {
      setError(errorMessage(e, "批量确认失败"));
    } finally {
      setBusy(false);
    }
  }

  function renderValue(c: Candidate): string {
    const v = c.value;
    switch (c.kind) {
      case "document_type":
        return DOC_TYPE_LABELS[String(v.document_type ?? "")] ?? String(v.document_type ?? "");
      case "date": return String(v.date ?? "");
      case "hospital": return String(v.hospital ?? "");
      case "observation":
        return `${v.name} ${v.value_numeric ?? v.value_text ?? ""} ${v.unit ?? ""}` +
          (v.reference_low != null && v.reference_high != null
            ? ` (参考 ${v.reference_low}–${v.reference_high})`
            : v.reference_text
              ? ` (参考 ${v.reference_text})`
              : v.reference_low != null
                ? ` (参考 ≥${v.reference_low})`
                : v.reference_high != null
                  ? ` (参考 ≤${v.reference_high})`
                  : "");
      case "condition_link": return String(v.name ?? "");
      case "expense":
        return `总费用 ${v.amount_yuan ?? "?"} 元` +
          (v.self_pay_yuan != null ? ` · 自付 ${v.self_pay_yuan} 元` : "") +
          (v.insurance_paid_yuan != null ? ` · 医保 ${v.insurance_paid_yuan} 元` : "");
      case "action_item":
        return `${v.title ?? ""}${v.due_date ? ` (截止 ${v.due_date})` : ""}`;
      case "medication": {
        const detail = [v.dosage, v.frequency, v.duration_text].filter(Boolean).join(" · ");
        return `${v.name ?? ""}${detail ? ` · ${detail}` : ""}`;
      }
      default: return JSON.stringify(v);
    }
  }

  const isImage = doc?.mime_type?.startsWith("image/");
  const previewReady = doc?.ingest_status === "consumed";
  const candidates = run?.output?.candidates ?? [];
  const pendingCount = candidates.filter((_, i) => !confirmed.has(i) && !rejected.has(i)).length;

  return (
    <Modal title={`医疗分析对照 · ${doc?.title ?? doc?.original_filename ?? ""}`} onClose={onClose} size="xl">
      <div className="grid grid-cols-1 gap-5 lg:grid-cols-2">
        {/* 左栏:原件预览 / OCR 全文 */}
        <div className="flex min-h-105 flex-col rounded-xl border border-line bg-gray-50">
          <div className="flex items-center gap-1 border-b border-line bg-surface px-3 py-2">
            <button
              className={`rounded-lg px-2.5 py-1 text-xs font-medium ${leftTab === "preview" ? "bg-primary-soft text-primary" : "text-ink-secondary"}`}
              onClick={() => setLeftTab("preview")}>
              原件预览
            </button>
            <button
              className={`rounded-lg px-2.5 py-1 text-xs font-medium ${leftTab === "ocr" ? "bg-primary-soft text-primary" : "text-ink-secondary"}`}
              onClick={() => setLeftTab("ocr")}>
              OCR 全文
            </button>
            <span className="flex-1" />
            {previewReady && (
              <a className="text-xs text-primary hover:underline" target="_blank" rel="noreferrer"
                href={`/api/documents/${docId}/preview`}>新窗口打开 ↗</a>
            )}
          </div>
          <div className="relative flex-1 overflow-auto p-2">
            {leftTab === "preview" ? (
              !previewReady ? (
                <div className="flex h-64 flex-col items-center justify-center gap-2 px-6 text-center text-xs text-ink-secondary">
                  <p>单据正在归档与 OCR 识别中,原件就绪后可在此并排对照。</p>
                  <p className="text-gray-400">可点击「开始分析」或稍后关闭重开本面板。</p>
                </div>
              ) : isImage ? (
                <img src={`/api/documents/${docId}/preview`} alt="单据原件" className="mx-auto max-h-[65vh] object-contain" />
              ) : (
                <iframe title="单据原件预览" src={`/api/documents/${docId}/preview`}
                  className="h-[65vh] min-h-96 w-full rounded-lg bg-white" />
              )
            ) : ocrLoading ? (
              <p className="p-4 text-center text-xs text-ink-secondary">加载 OCR 文本中…</p>
            ) : (
              <pre className="whitespace-pre-wrap break-words p-2 font-sans text-xs leading-relaxed text-ink">
                {ocrText}
              </pre>
            )}
          </div>
        </div>

        {/* 右栏:分析候选 */}
        <div className="space-y-3">
          <div className="flex flex-wrap items-center gap-2">
            <Button variant={pendingCount > 0 ? "ghost" : "primary"} onClick={analyze} disabled={busy}>
              {busy ? "处理中…" : run ? "重新分析" : "开始分析"}
            </Button>
            {aiStatus?.enabled && (
              <Button variant="ghost" disabled={busy} onClick={async () => {
                setBusy(true);
                setError(null);
                try {
                  const r = await api.post<Run>(`/api/documents/${docId}/analyze-ai`);
                  applyRun(r);
                  toast("AI 结构化提取完成,已与本地结果合并,请核对候选");
                } catch (e) {
                  setError(errorMessage(e, "AI 提取失败"));
                } finally {
                  setBusy(false);
                }
              }}>
                AI 提取
              </Button>
            )}
            {pendingCount > 0 && (
              <Button onClick={confirmAll} disabled={busy}>
                全部确认({pendingCount})
              </Button>
            )}
            {previewReady && (
              <Button variant="subtle" className="!px-2 !py-1.5 text-xs" disabled={busy}
                title="若单据是早期上传或识别效果不佳,可让原件库重新提取文字"
                onClick={async () => {
                  try {
                    const r = await api.post<{ message: string }>(`/api/documents/${docId}/reprocess-ocr`);
                    toast(r.message, "info");
                  } catch (e) {
                    setError(errorMessage(e));
                  }
                }}>
                重新识别原文
              </Button>
            )}
            {run && (
              <span className="text-xs text-ink-secondary">
                {PROVIDER_LABELS[run.provider] ?? run.provider}
              </span>
            )}
          </div>
          <p className="text-xs text-gray-400">候选确认后才写入正式记录;重新分析不会覆盖已确认数据。</p>
          {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
          {run && run.status === "failed" && (
            <div className="rounded-lg bg-amber-50 px-3 py-2 text-sm text-amber-800">
              {run.error_code === "no_ocr_text" || run.error_code === "no_input"
                ? "未能从原件识别出文字。若是照片或扫描件,可点击上方「重新识别原文」后再点「重新分析」,或对照左侧原件手工录入。"
                : "本次自动分析未完成,已确认的正式记录不受影响。可点击「重新分析」重试,或对照左侧原件手工录入。"}
              {run.output?.warnings?.map((w, i) => <p key={i} className="mt-1 text-xs">{w}</p>)}
            </div>
          )}
          {run && run.output && run.output.candidates.length > 0 && (
            <ul className="max-h-[62vh] divide-y divide-line overflow-y-auto rounded-xl border border-line px-3">
              {run.output.candidates.map((c, i) => (
                <li key={i} className="py-3 text-sm">
                  <div className="flex items-start gap-2">
                    <Badge tone="gray">{KIND_LABELS[c.kind] ?? c.kind}</Badge>
                    <div className="min-w-0 flex-1">
                      <p className="font-medium">{renderValue(c)}</p>
                      {c.source.snippet && (
                        <p className="mt-0.5 truncate text-xs text-gray-400">原文:{c.source.snippet}</p>
                      )}
                    </div>
                    {confirmed.has(i) ? (
                      <Badge tone="green">已确认</Badge>
                    ) : rejected.has(i) ? (
                      <Badge tone="gray">已驳回</Badge>
                    ) : (
                      <span className="flex shrink-0 gap-1">
                        <Button variant="subtle" className="!px-2 !py-1 text-xs" onClick={() => confirm(i)}>确认</Button>
                        <Button variant="ghost" className="!px-2 !py-1 text-xs" onClick={() => reject(i)}>驳回</Button>
                      </span>
                    )}
                  </div>
                  {c.kind === "observation" && !confirmed.has(i) && !rejected.has(i) && (
                    <div className="mt-2 grid grid-cols-2 gap-1.5 sm:grid-cols-6">
                      <input className="col-span-2 rounded border border-line px-1.5 py-1 text-xs sm:col-span-2"
                        placeholder="指标名称" aria-label={`候选${i + 1}名称`}
                        value={edits[i]?.name ?? String(c.value.name ?? "")}
                        onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], name: e.target.value } })} />
                      <input className="rounded border border-line px-1.5 py-1 text-xs"
                        placeholder="数值/结果" aria-label={`候选${i + 1}数值`}
                        value={edits[i]?.value ?? String(c.value.value_text ?? c.value.value_numeric ?? "")}
                        onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], value: e.target.value } })} />
                      <input className="rounded border border-line px-1.5 py-1 text-xs"
                        placeholder="单位" aria-label={`候选${i + 1}单位`}
                        value={edits[i]?.unit ?? String(c.value.unit ?? "")}
                        onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], unit: e.target.value } })} />
                      <input className="rounded border border-line px-1.5 py-1 text-xs"
                        placeholder="参考下限" aria-label={`候选${i + 1}参考下限`}
                        value={edits[i]?.ref_low ?? (c.value.reference_low != null ? String(c.value.reference_low) : "")}
                        onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], ref_low: e.target.value } })} />
                      <input className="rounded border border-line px-1.5 py-1 text-xs"
                        placeholder="参考上限" aria-label={`候选${i + 1}参考上限`}
                        value={edits[i]?.ref_high ?? (c.value.reference_high != null ? String(c.value.reference_high) : "")}
                        onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], ref_high: e.target.value } })} />
                    </div>
                  )}
                  {c.kind === "expense" && !confirmed.has(i) && !rejected.has(i) && (
                    <div className="mt-2 flex flex-wrap items-center gap-2">
                      <label className="flex items-center gap-1 text-xs text-ink-secondary">
                        总费用
                        <input className="w-24 rounded border border-line px-1.5 py-1 text-xs"
                          placeholder="0.00" aria-label={`候选${i + 1}金额`}
                          value={edits[i]?.amount ?? String(c.value.amount_yuan ?? "")}
                          onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], amount: e.target.value } })} />
                        元
                      </label>
                      <label className="flex items-center gap-1 text-xs text-ink-secondary">
                        自付
                        <input className="w-24 rounded border border-line px-1.5 py-1 text-xs"
                          placeholder="可选" aria-label={`候选${i + 1}自付金额`}
                          value={edits[i]?.self_pay ?? (c.value.self_pay_yuan != null ? String(c.value.self_pay_yuan) : "")}
                          onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], self_pay: e.target.value } })} />
                        元
                      </label>
                      <label className="flex items-center gap-1 text-xs text-ink-secondary">
                        医保
                        <input className="w-24 rounded border border-line px-1.5 py-1 text-xs"
                          placeholder="可选" aria-label={`候选${i + 1}医保金额`}
                          value={edits[i]?.insurance ?? (c.value.insurance_paid_yuan != null ? String(c.value.insurance_paid_yuan) : "")}
                          onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], insurance: e.target.value } })} />
                        元
                      </label>
                    </div>
                  )}
                  {c.kind === "medication" && !confirmed.has(i) && !rejected.has(i) && (
                    <div className="mt-2 grid grid-cols-2 gap-1.5">
                      <input className="col-span-2 rounded border border-line px-1.5 py-1 text-xs"
                        placeholder="药品名称" aria-label={`候选${i + 1}药品名称`}
                        value={edits[i]?.name ?? String(c.value.name ?? "")}
                        onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], name: e.target.value } })} />
                      <input className="rounded border border-line px-1.5 py-1 text-xs"
                        placeholder="每次剂量(如 0.5g)" aria-label={`候选${i + 1}剂量`}
                        value={edits[i]?.dosage ?? String(c.value.dosage ?? "")}
                        onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], dosage: e.target.value } })} />
                      <input className="rounded border border-line px-1.5 py-1 text-xs"
                        placeholder="频次与用法(如 每日2次 口服)" aria-label={`候选${i + 1}频次`}
                        value={edits[i]?.frequency ?? String(c.value.frequency ?? "")}
                        onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], frequency: e.target.value } })} />
                      <input className="col-span-2 rounded border border-line px-1.5 py-1 text-xs"
                        placeholder="疗程(可选,如 7天)" aria-label={`候选${i + 1}疗程`}
                        value={edits[i]?.duration_text ?? String(c.value.duration_text ?? "")}
                        onChange={(e) => setEdits({ ...edits, [i]: { ...edits[i], duration_text: e.target.value } })} />
                    </div>
                  )}
                </li>
              ))}
            </ul>
          )}
          {run && run.output && run.output.candidates.length === 0 && run.status === "success" && (
            <p className="py-4 text-center text-sm text-ink-secondary">
              没有提取到候选,可在「指标 / 费用」页对照左侧原件手工录入。
            </p>
          )}
          <div className="flex justify-end pt-1">
            <Button variant="ghost" onClick={onClose}>关闭</Button>
          </div>
        </div>
      </div>
    </Modal>
  );
}
