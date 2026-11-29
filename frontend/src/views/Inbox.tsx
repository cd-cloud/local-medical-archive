import { useEffect, useRef, useState } from "react";
import { api, DOC_TYPE_LABELS, errorMessage, STATUS_LABELS, type DocumentRef, type Member } from "../api";
import { navigate } from "../router";
import { useAIStatus } from "../components/AIPanel";
import AnalysisPanel from "../components/AnalysisPanel";
import AIPanel from "../components/AIPanel";
import DocumentEditModal from "../components/DocumentEditModal";
import { Badge, Button, Card, ConfirmDialog, EmptyState, Field, inputCls, ListSkeleton, Modal, PageHeader, toast } from "../ui";
import { EncounterForm } from "./Encounters";

type UploadResult = {
  filename: string;
  document?: DocumentRef;
  duplicate?: boolean;
  existing_id?: string;
  existing_encounter_id?: string | null;
  existing_member_id?: string | null;
  error?: string;
};

const STATUS_TONE: Record<string, "gray" | "blue" | "green" | "red" | "amber"> = {
  pending: "gray", uploaded: "blue", consumed: "green",
  failed: "red", failed_needs_reupload: "red", done: "green", duplicate: "amber",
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
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [showOrganize, setShowOrganize] = useState(false);
  const [organizeBusy, setOrganizeBusy] = useState(false);
  const [busy, setBusy] = useState(false);
  const [loaded, setLoaded] = useState(false);
  const [confirmRemoveDoc, setConfirmRemoveDoc] = useState<DocumentRef | null>(null);
  const [openMenuId, setOpenMenuId] = useState<string | null>(null);
  const aiStatus = useAIStatus();
  const fileInput = useRef<HTMLInputElement>(null);
  const cameraInput = useRef<HTMLInputElement>(null);

  async function refresh() {
    try {
      const list = await api.get<DocumentRef[]>(`/api/documents?inbox=true&member_id=${memberId}`);
      setInbox(list);
      setResults((prev) => {
        if (!prev.some((r) => r.document)) return prev;
        const byId = new Map(list.map((d) => [d.id, d]));
        return prev.map((r) => r.document ? { ...r, document: byId.get(r.document.id) ?? r.document } : r);
      });
      const alive = new Set(list.map((d) => d.id));
      setSelected((prev) => new Set([...prev].filter((id) => alive.has(id))));
      const encs = await api.get<{ id: string; encounter_date: string | null; hospital: string | null }[]>(
        `/api/encounters?member_id=${memberId}`);
      setEncounters(encs.map((e) => ({
        id: e.id, label: `${e.encounter_date ?? "未定日期"} ${e.hospital ?? ""}`.trim(),
      })));
      setBackendDown(false);
      setLoaded(true);
    } catch {
      setBackendDown(true);
      setLoaded(true);
    }
  }

  useEffect(() => {
    refresh();
    const t = setInterval(refresh, 10000);
    return () => clearInterval(t);
  }, [memberId]);

  useEffect(() => {
    if (!openMenuId) return;
    const onDocClick = (e: MouseEvent) => {
      const target = e.target as HTMLElement | null;
      if (!target?.closest("[data-inbox-menu]")) setOpenMenuId(null);
    };
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") setOpenMenuId(null);
    };
    document.addEventListener("mousedown", onDocClick);
    window.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("mousedown", onDocClick);
      window.removeEventListener("keydown", onKey);
    };
  }, [openMenuId]);

  async function uploadFiles(files: File[]) {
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
    try {
      const r = await api.upload<{ results: UploadResult[] }>(
        `/api/documents/upload?${params}`, form);
      setResults((prev) => [...r.results, ...prev]);
      refresh();
    } catch (e) {
      toast(errorMessage(e, "上传失败"), "error");
    } finally {
      setBusy(false);
    }
  }

  async function claimExisting(docId: string) {
    try {
      await api.patch(`/api/documents/${docId}`, { member_id: memberId, encounter_id: null });
      toast("已归入当前成员收件箱");
      refresh();
    } catch (e) {
      toast(errorMessage(e), "error");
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

  async function confirmRemove() {
    if (!confirmRemoveDoc) return;
    const d = confirmRemoveDoc;
    setConfirmRemoveDoc(null);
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
                    <Badge tone="amber">原件已归档(唯一原件)</Badge>
                    {r.existing_id && (
                      <a className="text-xs text-primary underline" target="_blank" rel="noreferrer"
                        href={`/api/documents/${r.existing_id}/preview`}>查看原件</a>
                    )}
                    {r.existing_encounter_id ? (
                      <Button variant="ghost" className="!px-2 !py-1 text-xs"
                        onClick={() => navigate("encounter", r.existing_encounter_id!)}>
                        查看所属就诊
                      </Button>
                    ) : r.existing_id && r.existing_member_id !== memberId ? (
                      <Button variant="ghost" className="!px-2 !py-1 text-xs"
                        onClick={() => claimExisting(r.existing_id!)}>
                        归入当前成员
                      </Button>
                    ) : null}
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

      <div className="mt-6 mb-3 flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-3">
          <h2 className="text-sm font-semibold">待整理({inbox.length})</h2>
          {inbox.length > 0 && (
            <label className="flex cursor-pointer items-center gap-1.5 text-xs text-ink-secondary">
              <input type="checkbox" className="accent-primary"
                checked={inbox.length > 0 && selected.size === inbox.length}
                onChange={(e) => setSelected(e.target.checked ? new Set(inbox.map((d) => d.id)) : new Set())} />
              全选
            </label>
          )}
        </div>
        <Button variant="subtle" className="!px-2 !py-1 text-xs" onClick={refresh}>刷新状态</Button>
      </div>

      {selected.size > 0 && (
        <Card className="mb-3 flex flex-wrap items-center gap-2 border-primary/40 bg-primary-soft/50 px-4 py-3">
          <span className="text-sm font-medium text-primary">已选 {selected.size} 份单据</span>
          <span className="flex-1" />
          <Button className="!px-3 !py-1.5 text-xs" onClick={() => setShowOrganize(true)}>
            一键整理成新就诊
          </Button>
          {encounters.length > 0 && (
            <select aria-label="批量移入已有就诊" className="rounded-lg border border-line bg-surface px-2 py-1.5 text-xs"
              value="" disabled={organizeBusy}
              onChange={async (e) => {
                if (!e.target.value || !memberId) return;
                setOrganizeBusy(true);
                try {
                  await api.post("/api/encounters/organize", {
                    member_id: memberId, document_ids: [...selected], encounter_id: e.target.value,
                  });
                  toast(`已将 ${selected.size} 份单据归入就诊`);
                  setSelected(new Set());
                  refresh();
                } catch (err) {
                  toast(errorMessage(err), "error");
                } finally {
                  setOrganizeBusy(false);
                }
              }}>
              <option value="">移入已有就诊…</option>
              {encounters.map((enc) => <option key={enc.id} value={enc.id}>{enc.label}</option>)}
            </select>
          )}
          <Button variant="ghost" className="!px-2 !py-1 text-xs" onClick={() => setSelected(new Set())}>取消</Button>
        </Card>
      )}

      {inbox.some((d) => d.ingest_status === "consumed" && d.analysis_status === "pending") && (
        <p className="mb-3 rounded-lg bg-primary-soft/60 px-3 py-2 text-xs text-primary">
          单据已归档:点击每行的「分析」可自动提取日期、医院、检验指标或发票金额;核对确认后再勾选「一键整理成新就诊」。
        </p>
      )}

      {!loaded ? (
        <ListSkeleton rows={3} />
      ) : inbox.length === 0 ? (
        <EmptyState title="收件箱已清空" hint="上传的单据在完成识别后会出现在这里;勾选多份单据可一键整理成一次就诊。" />
      ) : (
        <div className="space-y-2">
          {inbox.map((d) => (
            <Card key={d.id} className={`flex flex-wrap items-center gap-2 px-4 py-3 ${selected.has(d.id) ? "border-primary bg-primary-soft/30" : ""}`}>
              <input type="checkbox" aria-label={`选择${d.title ?? d.original_filename}`}
                className="h-4 w-4 shrink-0 accent-primary" checked={selected.has(d.id)}
                onChange={(e) => {
                  const next = new Set(selected);
                  if (e.target.checked) next.add(d.id);
                  else next.delete(d.id);
                  setSelected(next);
                }} />
              <div className="min-w-40 flex-1">
                <p className="truncate text-sm font-medium">{d.title ?? d.original_filename}</p>
                <p className="mt-0.5 text-xs text-ink-secondary">
                  {d.document_date ?? "未定日期"}
                  {" · "}{d.document_type ? DOC_TYPE_LABELS[d.document_type] ?? d.document_type : "未分类"}
                  {d.hospital ? ` · ${d.hospital}` : ""}
                </p>
              </div>
              <Badge tone={STATUS_TONE[d.ingest_status] ?? "gray"}>
                {d.ingest_status === "duplicate" ? "重复原件" : STATUS_LABELS[d.ingest_status] ?? d.ingest_status}
              </Badge>
              {d.ingest_status === "duplicate" && d.duplicate_of_ref_id && (
                <a className="text-xs text-primary underline" target="_blank" rel="noreferrer"
                  href={`/api/documents/${d.duplicate_of_ref_id}/preview`}>查看已归档原件</a>
              )}
              {d.ingest_status.startsWith("failed") && (
                <Button variant="danger" className="!px-2 !py-1 text-xs"
                  onClick={async () => {
                    try { await api.post(`/api/documents/${d.id}/retry`); refresh(); }
                    catch (e) { toast(errorMessage(e), "error"); }
                  }}>
                  重试
                </Button>
              )}
              <Button
                variant={d.ingest_status === "consumed" && d.analysis_status === "pending" ? "primary" : "subtle"}
                className="!px-2.5 !py-1 text-xs"
                onClick={() => setAnalyzingDoc(d.id)}>
                分析
              </Button>
              <select aria-label="移入就诊" className="rounded-lg border border-line bg-surface px-2 py-1 text-xs" value=""
                onChange={(e) => e.target.value && assign(d.id, e.target.value)}>
                <option value="">移入就诊…</option>
                {encounters.map((e) => <option key={e.id} value={e.id}>{e.label}</option>)}
              </select>
              <div className="relative" data-inbox-menu>
                <Button variant="ghost" className="!px-2 !py-1 text-xs" aria-label="更多操作"
                  onClick={() => setOpenMenuId(openMenuId === d.id ? null : d.id)}>
                  更多 ▾
                </Button>
                {openMenuId === d.id && (
                  <div className="absolute right-0 z-20 mt-1 w-28 rounded-xl border border-line bg-surface p-1 shadow-lg"
                    onClick={() => setOpenMenuId(null)}>
                    <a className="block rounded-lg px-2.5 py-1.5 text-xs text-ink hover:bg-gray-50"
                      href={`/api/documents/${d.id}/preview`} target="_blank" rel="noreferrer">
                      预览原件
                    </a>
                    <button className="block w-full rounded-lg px-2.5 py-1.5 text-left text-xs text-ink hover:bg-gray-50"
                      onClick={() => setEditingDoc(d)}>
                      编辑信息
                    </button>
                    {aiStatus?.enabled && (
                      <button className="block w-full rounded-lg px-2.5 py-1.5 text-left text-xs text-ink hover:bg-gray-50"
                        onClick={() => setAiDoc(aiDoc === d.id ? null : d.id)}>
                        AI 分类建议
                      </button>
                    )}
                    <button className="block w-full rounded-lg px-2.5 py-1.5 text-left text-xs text-red-600 hover:bg-red-50"
                      onClick={() => setConfirmRemoveDoc(d)}>
                      移除记录
                    </button>
                  </div>
                )}
              </div>
            </Card>
          ))}
        </div>
      )}

      <ConfirmDialog
        open={confirmRemoveDoc !== null}
        title="移除单据记录"
        message={`确定从档案中移除「${confirmRemoveDoc?.title ?? confirmRemoveDoc?.original_filename ?? ""}」吗?\n本地记录与分析结果将被移除,归档库中的原件不会删除。`}
        confirmLabel="确认移除"
        onConfirm={confirmRemove}
        onCancel={() => setConfirmRemoveDoc(null)}
      />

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
      {showOrganize && member && (
        <OrganizeModal member={member} docs={inbox.filter((d) => selected.has(d.id))}
          onClose={() => setShowOrganize(false)}
          onDone={(encounterId) => {
            setShowOrganize(false);
            setSelected(new Set());
            navigate("encounter", encounterId);
          }} />
      )}
    </div>
  );
}

function OrganizeModal({ member, docs, onClose, onDone }: {
  member: Member; docs: DocumentRef[]; onClose: () => void; onDone: (id: string) => void;
}) {
  const inferredDate = docs.find((d) => d.document_date)?.document_date ?? "";
  const inferredHospital = docs.find((d) => d.hospital)?.hospital ?? "";
  const distinctDates = [...new Set(docs.map((d) => d.document_date).filter(Boolean))];
  const distinctHospitals = [...new Set(docs.map((d) => d.hospital).filter(Boolean))];
  const hasMixedMeta = distinctDates.length > 1 || distinctHospitals.length > 1;
  const [date, setDate] = useState(inferredDate);
  const [hospital, setHospital] = useState(inferredHospital);
  const [department, setDepartment] = useState("");
  const [diagnosis, setDiagnosis] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function submit() {
    setBusy(true);
    setError(null);
    try {
      const r = await api.post<{ encounter: { id: string } }>("/api/encounters/organize", {
        member_id: member.id,
        document_ids: docs.map((d) => d.id),
        encounter_date: date || null,
        hospital: hospital || null,
        department: department || null,
        diagnosis_text: diagnosis || null,
      });
      toast(`已把 ${docs.length} 份单据整理成一次就诊`);
      onDone(r.encounter.id);
    } catch (e) {
      setError(errorMessage(e, "整理失败"));
      setBusy(false);
    }
  }

  return (
    <Modal title={`整理成一次就诊(${docs.length} 份单据)`} onClose={onClose}>
      <div className="space-y-3">
        <p className="rounded-lg bg-gray-50 px-3 py-2 text-xs text-ink-secondary">
          {member.display_name} · {docs.map((d) => d.title ?? d.original_filename).join("、")}
        </p>
        {hasMixedMeta && (
          <p className="rounded-lg bg-amber-50 px-3 py-2 text-xs text-amber-800">
            提醒:所选单据包含不同的日期或医院
            {distinctDates.length > 1 && `(日期:${distinctDates.join("、")})`}
            {distinctHospitals.length > 1 && `(医院:${distinctHospitals.join("、")})`}。
            如非同一次就诊,建议取消后分批整理。
          </p>
        )}
        <div className="grid grid-cols-2 gap-3">
          <Field label="就诊日期">
            <input type="date" className={inputCls} value={date} onChange={(e) => setDate(e.target.value)} />
          </Field>
          <Field label="科室(可选)">
            <input className={inputCls} placeholder="如:内分泌科" value={department}
              onChange={(e) => setDepartment(e.target.value)} />
          </Field>
        </div>
        <Field label="医院">
          <input className={inputCls} placeholder="如:市第一人民医院" value={hospital}
            onChange={(e) => setHospital(e.target.value)} />
        </Field>
        <Field label="诊断(可选)">
          <input className={inputCls} placeholder="如:2型糖尿病; 高血压" value={diagnosis}
            onChange={(e) => setDiagnosis(e.target.value)} />
        </Field>
        {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
        <div className="flex justify-end gap-2 pt-1">
          <Button variant="ghost" onClick={onClose} disabled={busy}>取消</Button>
          <Button onClick={submit} disabled={busy}>{busy ? "整理中…" : "确认整理"}</Button>
        </div>
      </div>
    </Modal>
  );
}
