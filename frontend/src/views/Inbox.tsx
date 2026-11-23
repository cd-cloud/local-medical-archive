import { useEffect, useRef, useState } from "react";
import { api, DOC_TYPE_LABELS, STATUS_LABELS, type DocumentRef, type Member } from "../api";
import { navigate } from "../router";
import AIPanel from "../components/AIPanel";
import AnalysisPanel from "../components/AnalysisPanel";
import { Badge, Button, Card, EmptyState, Field, inputCls, PageHeader } from "../ui";

type UploadResult = {
  filename: string;
  document?: DocumentRef;
  duplicate?: boolean;
  existing_id?: string;
  error?: string;
};

const STATUS_TONE: Record<string, "gray" | "blue" | "green" | "red" | "amber"> = {
  pending: "gray", uploaded: "blue", consumed: "green",
  failed: "red", failed_needs_reupload: "red", done: "green",
};

/** 收件箱:上传 → 识别 → 整理 三步工作流。 */
export default function Inbox({ member }: { member: Member | null }) {
  const memberId = member?.id ?? "";
  const [docDate, setDocDate] = useState("");
  const [hospital, setHospital] = useState("");
  const [results, setResults] = useState<UploadResult[]>([]);
  const [inbox, setInbox] = useState<DocumentRef[]>([]);
  const [encounters, setEncounters] = useState<{ id: string; label: string }[]>([]);
  const [backendDown, setBackendDown] = useState(false);
  const [dragOver, setDragOver] = useState(false);
  const [analyzingDoc, setAnalyzingDoc] = useState<string | null>(null);
  const [aiDoc, setAiDoc] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const fileInput = useRef<HTMLInputElement>(null);
  const cameraInput = useRef<HTMLInputElement>(null);

  async function refresh() {
    try {
      setInbox(await api.get<DocumentRef[]>(`/api/documents?inbox=true&member_id=${memberId}`));
      const encs = await api.get<{ id: string; encounter_date: string | null; hospital: string | null }[]>(
        `/api/encounters?member_id=${memberId}`);
      setEncounters(encs.map((e) => ({
        id: e.id, label: `${e.encounter_date ?? "未定日期"} ${e.hospital ?? ""}`.trim(),
      })));
      setBackendDown(false);
    } catch {
      setBackendDown(true);
    }
  }

  useEffect(() => {
    refresh();
    const t = setInterval(refresh, 10000);
    return () => clearInterval(t);
  }, [memberId]);

  async function doUpload(files: FileList | File[]) {
    if (!files.length) return;
    setBusy(true);
    const form = new FormData();
    Array.from(files).forEach((f) => form.append("files", f));
    const params = new URLSearchParams();
    if (memberId) params.set("member_id", memberId);
    if (docDate) params.set("document_date", docDate);
    if (hospital) params.set("hospital", hospital);
    try {
      const r = await api.upload<{ results: UploadResult[] }>(`/api/documents/upload?${params}`, form);
      setResults((prev) => [...r.results, ...prev]);
      refresh();
    } catch (e) {
      setResults((prev) => [{ filename: "(批量)", error: e instanceof Error ? e.message : "上传失败" }, ...prev]);
    } finally {
      setBusy(false);
    }
  }

  async function assign(docId: string, encounterId: string | null) {
    await api.patch(`/api/documents/${docId}`, { encounter_id: encounterId });
    refresh();
  }

  return (
    <div>
      <PageHeader title="收件箱" desc="上传 → 识别 → 整理:把单据归并到就诊记录" />

      {/* 步骤条 */}
      <div className="mb-5 grid grid-cols-3 gap-2 text-center text-xs">
        {["1 上传单据", "2 自动识别(OCR)", "3 整理成就诊"].map((s, i) => (
          <div key={s} className={`rounded-lg border px-2 py-2 ${
            i === 0 ? "border-primary bg-primary-soft font-medium text-primary" : "border-line bg-surface text-ink-secondary"}`}>
            {s}
          </div>
        ))}
      </div>

      {backendDown && (
        <div className="mb-4 rounded-xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-800">
          归档后端暂不可用:上传、预览与全文搜索暂不可用;已有结构化数据不受影响。
        </div>
      )}

      <Card className="p-5">
        <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
          <Field label="家庭成员(跟随左上角当前成员)">
            <input className={inputCls + " bg-gray-50"} value={member?.display_name ?? "未选择"}
              readOnly disabled />
          </Field>
          <Field label="单据日期">
            <input type="date" className={inputCls} value={docDate} onChange={(e) => setDocDate(e.target.value)} />
          </Field>
          <Field label="医院(可选)">
            <input className={inputCls} placeholder="如:虚构市第一人民医院" value={hospital}
              onChange={(e) => setHospital(e.target.value)} />
          </Field>
        </div>
        <div
          className={`mt-4 flex flex-col items-center justify-center rounded-xl border-2 border-dashed px-6 py-10 text-sm transition-colors ${
            dragOver ? "border-primary bg-primary-soft" : "border-line bg-gray-50"}`}
          onDragOver={(e) => { e.preventDefault(); setDragOver(true); }}
          onDragLeave={() => setDragOver(false)}
          onDrop={(e) => { e.preventDefault(); setDragOver(false); doUpload(e.dataTransfer.files); }}
        >
          <svg className="mb-2 h-8 w-8 text-gray-400" viewBox="0 0 24 24" fill="none" stroke="currentColor"
            strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round">
            <path d="M12 16V4m0 0l-4 4m4-4l4 4M4 20h16" />
          </svg>
          <p className="text-ink-secondary">
            拖拽 PDF / JPG / PNG 到此处,或
            <button className="ml-1 font-medium text-primary underline" onClick={() => fileInput.current?.click()}>
              选择文件
            </button>
          </p>
          <p className="mt-1 text-xs text-gray-400">支持批量;单文件大小限制见设置</p>
          <button
            className="mt-3 inline-flex items-center gap-1.5 rounded-lg border border-primary px-3 py-1.5 text-xs font-medium text-primary hover:bg-primary-soft sm:hidden"
            onClick={() => cameraInput.current?.click()}
          >
            <svg className="h-4 w-4" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8"
              strokeLinecap="round" strokeLinejoin="round">
              <path d="M4 8h3l2-3h6l2 3h3v11H4V8zm8 8a3.5 3.5 0 100-7 3.5 3.5 0 000 7z" />
            </svg>
            拍照上传
          </button>
          <input ref={fileInput} type="file" multiple accept=".pdf,.jpg,.jpeg,.png" className="hidden"
            onChange={(e) => e.target.files && doUpload(e.target.files)} />
          <input ref={cameraInput} type="file" accept="image/*" capture="environment" className="hidden"
            onChange={(e) => e.target.files && doUpload(e.target.files)} />
        </div>
        {busy && <p className="mt-2 text-sm text-ink-secondary">上传中…</p>}
      </Card>

      {results.length > 0 && (
        <Card className="mt-4 p-5">
          <h2 className="mb-2 text-sm font-semibold">本次上传</h2>
          <ul className="divide-y divide-line text-sm">
            {results.map((r, i) => (
              <li key={i} className="flex items-center justify-between py-2">
                <span className="truncate">{r.filename}</span>
                {r.error && <Badge tone="red">{r.error}</Badge>}
                {r.duplicate && <Badge tone="amber">重复文件,已跳过</Badge>}
                {r.document && (
                  <Badge tone={STATUS_TONE[r.document.ingest_status] ?? "gray"}>
                    {STATUS_LABELS[r.document.ingest_status] ?? r.document.ingest_status}
                  </Badge>
                )}
              </li>
            ))}
          </ul>
        </Card>
      )}

      <div className="mt-6 mb-3 flex items-center justify-between">
        <h2 className="text-sm font-semibold">待整理({inbox.length})</h2>
        <Button variant="subtle" className="!px-2 !py-1 text-xs" onClick={refresh}>刷新状态</Button>
      </div>
      {inbox.length === 0 ? (
        <EmptyState title="收件箱已清空" hint="上传的单据在完成识别后会出现在这里,整理归并到就诊。" />
      ) : (
        <div className="space-y-2">
          {inbox.map((d) => (
            <Card key={d.id} className="flex flex-wrap items-center gap-3 px-4 py-3">
              <div className="min-w-0 flex-1">
                <p className="truncate text-sm font-medium">{d.title ?? d.original_filename}</p>
                <p className="mt-0.5 text-xs text-ink-secondary">
                  {d.document_type ? DOC_TYPE_LABELS[d.document_type] ?? d.document_type : "未分类"}
                  {d.hospital ? ` · ${d.hospital}` : ""}
                </p>
              </div>
              <Badge tone={STATUS_TONE[d.ingest_status] ?? "gray"}>
                {STATUS_LABELS[d.ingest_status] ?? d.ingest_status}
              </Badge>
              {d.ingest_status.startsWith("failed") && (
                <Button variant="danger" className="!px-2 !py-1 text-xs"
                  onClick={async () => { await api.post(`/api/documents/${d.id}/retry`); refresh(); }}>
                  重试
                </Button>
              )}
              <select
                className="rounded-lg border border-line px-2 py-1 text-xs"
                value={d.document_type ?? ""}
                onChange={async (e) => {
                  await api.patch(`/api/documents/${d.id}`, {
                    encounter_id: d.encounter_id,
                    document_type: e.target.value || null,
                  });
                  refresh();
                }}
              >
                <option value="">类型…</option>
                {Object.entries(DOC_TYPE_LABELS).map(([k, v]) => (
                  <option key={k} value={k}>{v}</option>
                ))}
              </select>
              <Button variant="ghost" className="!px-2.5 !py-1 text-xs" onClick={() => setAnalyzingDoc(d.id)}>
                分析
              </Button>
              <Button variant="ghost" className="!px-2.5 !py-1 text-xs"
                onClick={() => setAiDoc(aiDoc === d.id ? null : d.id)}>
                AI
              </Button>
              <a className="rounded-lg px-2.5 py-1 text-xs font-medium text-primary hover:bg-primary-soft"
                href={`/api/documents/${d.id}/preview`} target="_blank" rel="noreferrer">
                预览
              </a>
              <select aria-label="移入就诊" className="rounded-lg border border-line px-2 py-1 text-xs" value=""
                onChange={(e) => e.target.value && assign(d.id, e.target.value)}>
                <option value="">移入就诊…</option>
                {encounters.map((e) => <option key={e.id} value={e.id}>{e.label}</option>)}
              </select>
            </Card>
          ))}
        </div>
      )}

      {aiDoc && (
        <AIPanel targetType="document" targetId={aiDoc}
          taskTypes={["document_classification"]}
          onChanged={() => { setAiDoc(null); refresh(); }} />
      )}

      {analyzingDoc && (
        <AnalysisPanel docId={analyzingDoc} onClose={() => { setAnalyzingDoc(null); refresh(); }} />
      )}
    </div>
  );
}
