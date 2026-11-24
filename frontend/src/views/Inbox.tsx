import { useEffect, useRef, useState } from "react";
import { api, DOC_TYPE_LABELS, errorMessage, STATUS_LABELS, type DocumentRef, type Member } from "../api";
import { useAIStatus } from "../components/AIPanel";
import AnalysisPanel from "../components/AnalysisPanel";
import AIPanel from "../components/AIPanel";
import DocumentEditModal from "../components/DocumentEditModal";
import { Badge, Button, Card, EmptyState, Field, inputCls, PageHeader, toast } from "../ui";
import { EncounterForm } from "./Encounters";

type UploadResult = {
  filename: string;
  file?: File;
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
export default function Inbox({ member, members }: { member: Member | null; members: Member[] }) {
  const memberId = member?.id ?? "";
  const [docDate, setDocDate] = useState("");
  const [hospital, setHospital] = useState("");
  const [results, setResults] = useState<UploadResult[]>([]);
  const [inbox, setInbox] = useState<DocumentRef[]>([]);
  const [encounters, setEncounters] = useState<{ id: string; label: string }[]>([]);
  const [backendDown, setBackendDown] = useState(false);
  const [dragOver, setDragOver] = useState(false);
  const [analyzingDoc, setAnalyzingDoc] = useState<string | null>(null);
  const [editingDoc, setEditingDoc] = useState<DocumentRef | null>(null);
  const [aiDoc, setAiDoc] = useState<string | null>(null);
  const [showNewEncounter, setShowNewEncounter] = useState(false);
  const [busy, setBusy] = useState(false);
  const aiStatus = useAIStatus();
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

  async function uploadFiles(files: File[], allowDuplicate = false) {
    if (!files.length) return;
    if (!memberId) {
      toast("请先添加并选择一位家庭成员再上传单据", "error");
      return;
    }
    setBusy(true);
    const form = new FormData();
    files.forEach((f) => form.append("files", f));
    const params = new URLSearchParams();
    params.set("member_id", memberId);
    if (docDate) params.set("document_date", docDate);
    if (hospital) params.set("hospital", hospital);
    if (allowDuplicate) params.set("allow_duplicate", "true");
    try {
      const r = await api.upload<{ results: Omit<UploadResult, "file">[] }>(
        `/api/documents/upload?${params}`, form);
      const mapped = r.results.map((item, idx) => ({ ...item, file: files[idx] }));
      setResults((prev) => [
        ...mapped,
        ...(allowDuplicate ? prev.filter((p) => !mapped.some((m) => m.filename === p.filename)) : prev),
      ]);
      refresh();
    } catch (e) {
      toast(errorMessage(e, "上传失败"), "error");
    } finally {
      setBusy(false);
    }
  }

  async function assign(docId: string, encounterId: string | null) {
    try {
      await api.patch(`/api/documents/${docId}`, { encounter_id: encounterId });
      toast(encounterId ? "已移入就诊" : "已移回收件箱");
      refresh();
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  async function removeDoc(d: DocumentRef) {
    if (!window.confirm(`确定从档案中移除「${d.title ?? d.original_filename}」吗?\n本地记录与分析结果将被移除,归档库中的原件不会删除。`)) return;
    try {
      await api.delete(`/api/documents/${d.id}`);
      toast("已移除单据记录");
      refresh();
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  const hasProcessing = inbox.some((d) => d.ingest_status === "pending" || d.ingest_status === "uploaded");
  const activeStep = hasProcessing ? 1 : inbox.length > 0 ? 2 : 0;

  return (
    <div>
      <PageHeader title="收件箱" desc="上传 → 识别 → 整理:把单据归并到就诊记录"
        actions={<Button variant="ghost" onClick={() => setShowNewEncounter(true)}>新建就诊</Button>} />

      {/* 步骤条 */}
      <div className="mb-5 grid grid-cols-3 gap-2 text-center text-xs">
        {["1 上传单据", "2 自动识别(OCR)", "3 整理成就诊"].map((s, i) => (
          <div key={s} className={`rounded-lg border px-2 py-2 ${
            i === activeStep ? "border-primary bg-primary-soft font-medium text-primary" : "border-line bg-surface text-ink-secondary"}`}>
            {s}
          </div>
        ))}
      </div>

      {backendDown && (
        <div className="mb-4 rounded-xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-800">
          后端或归档服务暂不可用:上传、预览与全文搜索可能受影响;已有结构化数据不受影响。
        </div>
      )}

      <Card className="p-5">
        <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
          <Field label="家庭成员(跟随左上角当前成员)">
            <input className={inputCls + " bg-gray-50"} value={member?.display_name ?? "未选择"}
              readOnly disabled />
          </Field>
          <Field label="单据日期(可选)">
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
          onDrop={(e) => { e.preventDefault(); setDragOver(false); uploadFiles(Array.from(e.dataTransfer.files)); }}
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
          <p className="mt-1 text-xs text-gray-400">支持批量;日期和医院留空时可在识别后自动提取</p>
          <button
            className="mt-3 inline-flex items-center gap-1.5 rounded-lg border border-primary px-3 py-1.5 text-xs font-medium text-primary hover:bg-primary-soft sm:hidden"
            onClick={() => cameraInput.current?.click()}
          >
            拍照上传
          </button>
          <input ref={fileInput} type="file" multiple accept=".pdf,.jpg,.jpeg,.png" className="hidden"
            onChange={(e) => { if (e.target.files) uploadFiles(Array.from(e.target.files)); e.target.value = ""; }} />
          <input ref={cameraInput} type="file" accept="image/*" capture="environment" className="hidden"
            onChange={(e) => { if (e.target.files) uploadFiles(Array.from(e.target.files)); e.target.value = ""; }} />
        </div>
        {busy && <p className="mt-2 text-sm text-ink-secondary">上传中…</p>}
      </Card>

      {results.length > 0 && (
        <Card className="mt-4 p-5">
          <div className="mb-2 flex items-center justify-between">
            <h2 className="text-sm font-semibold">本次上传</h2>
            <button className="text-xs text-ink-secondary hover:text-ink" onClick={() => setResults([])}>清空提示</button>
          </div>
          <ul className="divide-y divide-line text-sm">
            {results.map((r, i) => (
              <li key={`${r.filename}-${i}`} className="flex flex-wrap items-center gap-2 py-2">
                <span className="min-w-0 flex-1 truncate">{r.filename}</span>
                {r.error && <Badge tone="red">{r.error}</Badge>}
                {r.duplicate && (
                  <>
                    <Badge tone="amber">内容已存在</Badge>
                    {r.existing_id && (
                      <a className="text-xs text-primary underline" target="_blank" rel="noreferrer"
                        href={`/api/documents/${r.existing_id}/preview`}>查看已有</a>
                    )}
                    {r.file && (
                      <Button variant="ghost" className="!px-2 !py-1 text-xs" disabled={busy}
                        onClick={() => uploadFiles([r.file!], true)}>仍保留副本</Button>
                    )}
                  </>
                )}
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
            <Card key={d.id} className="flex flex-wrap items-center gap-2 px-4 py-3">
              <div className="min-w-40 flex-1">
                <p className="truncate text-sm font-medium">{d.title ?? d.original_filename}</p>
                <p className="mt-0.5 text-xs text-ink-secondary">
                  {d.document_date ?? "未定日期"}
                  {" · "}{d.document_type ? DOC_TYPE_LABELS[d.document_type] ?? d.document_type : "未分类"}
                  {d.hospital ? ` · ${d.hospital}` : ""}
                </p>
              </div>
              <Badge tone={STATUS_TONE[d.ingest_status] ?? "gray"}>
                {STATUS_LABELS[d.ingest_status] ?? d.ingest_status}
              </Badge>
              {d.ingest_status.startsWith("failed") && (
                <Button variant="danger" className="!px-2 !py-1 text-xs"
                  onClick={async () => {
                    try { await api.post(`/api/documents/${d.id}/retry`); refresh(); }
                    catch (e) { toast(errorMessage(e), "error"); }
                  }}>
                  重试
                </Button>
              )}
              <Button variant="ghost" className="!px-2.5 !py-1 text-xs" onClick={() => setAnalyzingDoc(d.id)}>
                分析
              </Button>
              {aiStatus?.enabled && (
                <Button variant="ghost" className="!px-2.5 !py-1 text-xs"
                  onClick={() => setAiDoc(aiDoc === d.id ? null : d.id)}>
                  AI
                </Button>
              )}
              <Button variant="ghost" className="!px-2.5 !py-1 text-xs" onClick={() => setEditingDoc(d)}>
                编辑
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
              <Button variant="danger" className="!px-2 !py-1 text-xs" onClick={() => removeDoc(d)}>
                移除
              </Button>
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
      {editingDoc && (
        <DocumentEditModal doc={editingDoc} onClose={() => setEditingDoc(null)} onSaved={refresh} />
      )}
      {showNewEncounter && (
        <EncounterForm members={members} defaultMemberId={memberId}
          onClose={() => setShowNewEncounter(false)}
          onSaved={() => { setShowNewEncounter(false); refresh(); }} />
      )}
    </div>
  );
}
