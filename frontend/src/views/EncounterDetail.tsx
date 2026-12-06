import { useEffect, useRef, useState } from "react";
import { api, DOC_TYPE_LABELS, errorMessage, STATUS_LABELS, type DocumentRef, type Encounter, type Medication, type Member } from "../api";
import { navigate } from "../router";
import AIPanel from "../components/AIPanel";
import AnalysisPanel from "../components/AnalysisPanel";
import DocumentEditModal from "../components/DocumentEditModal";
import { Badge, Button, Card, ConfirmDialog, Modal, Spinner, inputCls, toast } from "../ui";
import { ENCOUNTER_TYPE_LABELS, EncounterForm } from "./Encounters";

const SOURCE_LABELS: Record<string, string> = {
  manual: "用户整理", rule: "规则建议", medme: "MedMe 建议",
  ai_confirmed: "AI 建议(已确认)", mixed: "混合来源",
};

type MedFormState = {
  drug_name: string; dosage: string; frequency: string;
  duration_text: string; start_date: string; is_active: boolean; notes: string;
};

const emptyMedForm = (defaultDate: string | null): MedFormState => ({
  drug_name: "", dosage: "", frequency: "", duration_text: "",
  start_date: defaultDate ?? "", is_active: true, notes: "",
});

type Summary = {
  basic: { member: string | null; encounter_date: string | null; hospital: string | null; department: string | null; encounter_type: string };
  diagnosis: { text: string | null; source_type: string };
  summary: { text: string | null; source_type: string; note: string };
  conditions: { id: string; link_id: string; name: string; source_type: string; is_confirmed: boolean }[];
  action_items: { id: string; title: string; status: string; due_at: string | null }[];
  observations: {
    id: string; indicator_id: string; indicator_name: string | null;
    value_numeric: number | null; value_text: string | null; unit: string | null;
    is_confirmed: boolean; source_type: string;
  }[];
  medications?: Medication[];
  expense_overview: {
    confirmed_count: number; total_cents: number; self_pay_cents: number;
    insurance_paid_cents?: number; reimbursed_cents?: number; pending_count: number;
  };
  documents: DocumentRef[];
};

/** 就诊详情(全页):摘要 + 疾病 + 指标 + 用药 + 单据 + 待办 + 费用。 */
export default function EncounterDetail({ id, members }: { id: string; members: Member[] }) {
  const [encounter, setEncounter] = useState<Encounter | null>(null);
  const [summary, setSummary] = useState<Summary | null>(null);
  const [allEncounters, setAllEncounters] = useState<Encounter[]>([]);
  const [inboxDocs, setInboxDocs] = useState<DocumentRef[]>([]);
  const [conditions, setConditions] = useState<{ id: string; name: string }[]>([]);
  const [checked, setChecked] = useState<Set<string>>(new Set());
  const [editing, setEditing] = useState(false);
  const [analyzingDoc, setAnalyzingDoc] = useState<string | null>(null);
  const [editingDoc, setEditingDoc] = useState<DocumentRef | null>(null);
  const [confirmDeleteEnc, setConfirmDeleteEnc] = useState<string | null>(null);
  const [confirmDeleteDoc, setConfirmDeleteDoc] = useState<DocumentRef | null>(null);
  const [uploading, setUploading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [medTarget, setMedTarget] = useState<Medication | "new" | null>(null);
  const [medForm, setMedForm] = useState<MedFormState>(emptyMedForm(null));
  const [savingMed, setSavingMed] = useState(false);
  const uploadRef = useRef<HTMLInputElement>(null);

  async function refresh() {
    const enc = await api.get<Encounter>(`/api/encounters/${id}`);
    setEncounter(enc);
    const [sum, encs, inbox, conds] = await Promise.all([
      api.get<Summary>(`/api/encounters/${id}/summary`),
      api.get<Encounter[]>(`/api/encounters?member_id=${enc.member_id}`),
      api.get<DocumentRef[]>(`/api/documents?inbox=true&member_id=${enc.member_id}`),
      api.get<{ id: string; name: string }[]>("/api/conditions"),
    ]);
    setSummary(sum);
    setAllEncounters(encs);
    setInboxDocs(inbox);
    setConditions(conds);
  }
  useEffect(() => { refresh().catch(() => setError("就诊不存在或已删除")); }, [id]);

  if (error) return <p className="text-sm text-red-600">{error}</p>;
  if (!encounter || !summary) return <Spinner />;

  const docs = encounter.documents ?? [];
  const others = allEncounters.filter((e) => e.id !== id && e.member_id === encounter.member_id);
  const linkedIds = new Set(summary.conditions.map((c) => c.id));
  const availableConditions = conditions.filter((c) => !linkedIds.has(c.id));

  function toggle(docId: string) {
    const next = new Set(checked);
    if (next.has(docId)) next.delete(docId);
    else next.add(docId);
    setChecked(next);
  }

  async function runAction(action: () => Promise<unknown>, okMsg: string) {
    try {
      await action();
      toast(okMsg);
      await refresh();
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  function openMedication(target: Medication | "new") {
    setMedTarget(target);
    if (target === "new") {
      setMedForm(emptyMedForm(encounter?.encounter_date ?? null));
    } else {
      setMedForm({
        drug_name: target.drug_name,
        dosage: target.dosage ?? "",
        frequency: target.frequency ?? "",
        duration_text: target.duration_text ?? "",
        start_date: target.start_date ?? "",
        is_active: target.is_active,
        notes: target.notes ?? "",
      });
    }
  }

  async function saveMedication() {
    if (!encounter || !medTarget || savingMed) return;
    if (!medForm.drug_name.trim()) {
      toast("药品名称不能为空", "error");
      return;
    }
    setSavingMed(true);
    const payload = {
      member_id: encounter.member_id,
      encounter_id: id,
      drug_name: medForm.drug_name.trim(),
      dosage: medForm.dosage.trim() || null,
      frequency: medForm.frequency.trim() || null,
      duration_text: medForm.duration_text.trim() || null,
      start_date: medForm.start_date || null,
      is_active: medForm.is_active,
      notes: medForm.notes.trim() || null,
    };
    try {
      if (medTarget === "new") await api.post("/api/medications", payload);
      else await api.patch(`/api/medications/${medTarget.id}`, payload);
      toast(medTarget === "new" ? "已添加用药记录" : "用药记录已更新");
      setMedTarget(null);
      await refresh();
    } catch (e) {
      toast(errorMessage(e, "保存用药失败"), "error");
    } finally {
      setSavingMed(false);
    }
  }

  async function uploadDirect(files: FileList | null) {
    if (!files?.length || !encounter) return;
    const encMemberId = encounter.member_id;
    setUploading(true);
    const form = new FormData();
    Array.from(files).forEach((f) => form.append("files", f));
    try {
      const r = await api.upload<{ results: { filename: string; error?: string; duplicate?: boolean }[] }>(
        `/api/documents/upload?member_id=${encMemberId}&encounter_id=${id}`, form);
      const failed = r.results.filter((x) => x.error || x.duplicate);
      if (failed.length) {
        toast(`${r.results.length - failed.length} 份已上传,${failed.length} 份重复或失败`, "info");
      } else {
        toast(`已上传 ${r.results.length} 份单据`);
      }
      await refresh();
    } catch (e) {
      toast(errorMessage(e, "上传失败"), "error");
    } finally {
      setUploading(false);
      if (uploadRef.current) uploadRef.current.value = "";
    }
  }

  return (
    <div>
      <button className="mb-3 text-sm text-ink-secondary hover:text-primary" onClick={() => navigate("encounters")}>
        ← 返回时间线
      </button>

      <div className="mb-5 flex flex-wrap items-center gap-3">
        <h1 className="text-xl font-semibold">
          <span className="tnum">{encounter.encounter_date ?? "未定日期"}</span>
          <span className="ml-2">{encounter.hospital ?? "未知医院"}</span>
        </h1>
        <Badge tone="teal">{ENCOUNTER_TYPE_LABELS[encounter.encounter_type] ?? encounter.encounter_type}</Badge>
        <Badge tone="blue">{members.find((m) => m.id === encounter.member_id)?.display_name ?? "未知成员"}</Badge>
        {encounter.department && <span className="text-sm text-ink-secondary">{encounter.department}</span>}
        <span className="flex-1" />
        <Button variant="ghost" onClick={() => setEditing(true)}>编辑</Button>
        <Button variant="danger" onClick={async () => {
          try {
            const imp = await api.get<{ documents_to_inbox: number; note: string }>(
              `/api/encounters/${id}/delete-impact`);
            setConfirmDeleteEnc(`删除影响:${imp.documents_to_inbox} 份单据将回到收件箱。\n${imp.note}`);
          } catch (e) {
            toast(errorMessage(e), "error");
          }
        }}>删除</Button>
      </div>

      <AIPanel targetType="encounter" targetId={id}
        taskTypes={["encounter_summary", "action_item_candidates"]}
        onChanged={refresh} />

      {/* 摘要 */}
      <Card className="mb-5 p-5">
        <div className="mb-3 flex items-center gap-2">
          <h2 className="text-sm font-semibold">就诊摘要</h2>
          <Badge tone="gray">{SOURCE_LABELS[summary.diagnosis.source_type] ?? summary.diagnosis.source_type}</Badge>
        </div>
        {encounter.diagnosis_text && (
          <p className="mb-2 text-sm"><span className="text-ink-secondary">诊断:</span>{encounter.diagnosis_text}</p>
        )}
        {encounter.summary_text && (
          <p className="mb-2 text-sm"><span className="text-ink-secondary">摘要:</span>{encounter.summary_text}</p>
        )}

        {/* 疾病关联 */}
        <div className="mb-3 flex flex-wrap items-center gap-1.5">
          <span className="text-xs text-ink-secondary">疾病:</span>
          {summary.conditions.length === 0 && <span className="text-xs text-gray-400">未关联疾病</span>}
          {summary.conditions.map((c) => (
            <span key={c.id} className="inline-flex items-center gap-1">
              <Badge tone={c.is_confirmed ? "teal" : "amber"}>
                {c.name}{!c.is_confirmed && "(待确认)"}
              </Badge>
              {!c.is_confirmed && (
                <button className="text-xs text-primary underline" title="确认关联"
                  onClick={() => runAction(
                    () => api.post(`/api/conditions/links/${c.link_id}/confirm?target=encounter`), "疾病关联已确认")}>
                  确认
                </button>
              )}
              <button className="text-xs text-gray-400 hover:text-red-600" title="解除关联" aria-label={`解除${c.name}关联`}
                onClick={() => runAction(
                  () => api.delete(`/api/conditions/links/${c.link_id}?target=encounter`), "已解除疾病关联")}>
                ✕
              </button>
            </span>
          ))}
          <select aria-label="关联疾病" className="rounded-lg border border-line px-2 py-1 text-xs" value=""
            onChange={(e) => {
              if (!e.target.value) return;
              if (e.target.value === "__new__") { navigate("conditions"); return; }
              runAction(() => api.post(`/api/conditions/${e.target.value}/link`, {
                target: "encounter", target_id: id,
              }), "已关联疾病");
            }}>
            <option value="">+ 关联疾病…</option>
            {availableConditions.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            <option value="__new__">管理疾病目录…</option>
          </select>
        </div>

        {/* 指标 */}
        <div className="flex flex-wrap items-center gap-1.5">
          <span className="text-xs text-ink-secondary">指标:</span>
          {summary.observations.length === 0 && <span className="text-xs text-gray-400">暂无指标记录</span>}
          {summary.observations.map((o) => (
            <Badge key={o.id} tone={o.is_confirmed ? "blue" : "amber"}>
              {o.indicator_name ?? "指标"} {o.value_numeric ?? o.value_text}{o.unit ? ` ${o.unit}` : ""}
              {!o.is_confirmed && "(待确认)"}
            </Badge>
          ))}
        </div>

        <div className="mt-3 grid grid-cols-2 gap-3 border-t border-line pt-3 text-center text-sm sm:grid-cols-4">
          <div>
            <div className="tnum font-semibold">¥{(summary.expense_overview.total_cents / 100).toFixed(2)}</div>
            <div className="text-xs text-ink-secondary">总费用({summary.expense_overview.confirmed_count} 笔)</div>
          </div>
          <div>
            <div className="tnum font-semibold">¥{(summary.expense_overview.self_pay_cents / 100).toFixed(2)}</div>
            <div className="text-xs text-ink-secondary">个人自付</div>
          </div>
          <div>
            <div className="tnum font-semibold">¥{((summary.expense_overview.insurance_paid_cents ?? 0) / 100).toFixed(2)}</div>
            <div className="text-xs text-ink-secondary">医保支付</div>
          </div>
          <div>
            <div className="tnum font-semibold">¥{((summary.expense_overview.reimbursed_cents ?? 0) / 100).toFixed(2)}</div>
            <div className="text-xs text-ink-secondary">已报销</div>
          </div>
        </div>
        <p className="mt-3 text-xs text-gray-400">{summary.summary.note}</p>
      </Card>

      {/* 用药记录 */}
      <Card className="mb-5 p-5">
        <div className="mb-3 flex items-center justify-between gap-2">
          <h2 className="text-sm font-semibold">用药记录({summary.medications?.length ?? 0})</h2>
          <Button variant="ghost" className="!px-2.5 !py-1 text-xs" onClick={() => openMedication("new")}>
            + 记一种用药
          </Button>
        </div>
        {!summary.medications?.length ? (
          <p className="text-sm text-ink-secondary">暂无用药记录;可从处方分析确认,或手工补记。</p>
        ) : (
          <ul className="divide-y divide-line">
            {summary.medications.map((m) => (
              <li key={m.id} className="flex flex-wrap items-center gap-2 py-2.5">
                <div className="min-w-40 flex-1">
                  <p className="text-sm font-medium">
                    {m.drug_name}
                    {!m.is_active && <span className="ml-2 text-xs text-gray-400">(已停药)</span>}
                  </p>
                  <p className="text-xs text-ink-secondary">
                    {[m.dosage, m.frequency, m.duration_text].filter(Boolean).join(" · ") || "未填写剂量与用法"}
                    {m.start_date ? ` · ${m.start_date} 起` : ""}
                  </p>
                </div>
                {m.is_confirmed === false ? (
                  <>
                    <Badge tone="amber">待确认</Badge>
                    <Button variant="subtle" className="!px-2 !py-1 text-xs"
                      onClick={() => runAction(() => api.post(`/api/medications/${m.id}/confirm`), "用药已确认")}>
                      确认
                    </Button>
                  </>
                ) : (
                  <Button variant="ghost" className="!px-2 !py-1 text-xs" onClick={() => openMedication(m)}>编辑</Button>
                )}
                <button className="text-xs text-ink-secondary hover:text-red-600"
                  onClick={() => runAction(() => api.delete(`/api/medications/${m.id}`), "用药记录已删除")}>
                  移除
                </button>
              </li>
            ))}
          </ul>
        )}
      </Card>

      {/* 单据 */}
      <Card className="mb-5 p-5">
        <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
          <h2 className="text-sm font-semibold">原始单据({docs.length})</h2>
          <Button variant="ghost" className="!px-2.5 !py-1 text-xs" disabled={uploading}
            onClick={() => uploadRef.current?.click()}>
            {uploading ? "上传中…" : "+ 上传单据"}
          </Button>
          <input ref={uploadRef} type="file" multiple accept=".pdf,.jpg,.jpeg,.png" className="hidden"
            onChange={(e) => uploadDirect(e.target.files)} />
        </div>
        {docs.length === 0 && <p className="text-sm text-ink-secondary">尚无单据;可直接上传,或从收件箱移入。</p>}
        <ul className="divide-y divide-line">
          {docs.map((d) => (
            <li key={d.id} className="flex flex-wrap items-center gap-2 py-2.5">
              <input type="checkbox" aria-label={`选择${d.title ?? d.original_filename}`} className="accent-primary"
                checked={checked.has(d.id)} onChange={() => toggle(d.id)} />
              <div className="min-w-40 flex-1">
                <p className="truncate text-sm font-medium">{d.title ?? d.original_filename}</p>
                <p className="text-xs text-ink-secondary">
                  {d.document_date ?? "未定日期"} · {d.document_type ? DOC_TYPE_LABELS[d.document_type] ?? d.document_type : "未分类"}
                </p>
              </div>
              <Badge tone={d.ingest_status === "consumed" ? "green" : "blue"}>
                {STATUS_LABELS[d.ingest_status] ?? d.ingest_status}
              </Badge>
              <Button variant="ghost" className="!px-2 !py-1 text-xs" onClick={() => setAnalyzingDoc(d.id)}>分析</Button>
              <Button variant="ghost" className="!px-2 !py-1 text-xs" onClick={() => setEditingDoc(d)}>编辑</Button>
              <a className="rounded-lg px-2 py-1 text-xs font-medium text-primary hover:bg-primary-soft"
                href={`/api/documents/${d.id}/preview`} target="_blank" rel="noreferrer">预览</a>
              <button className="text-xs text-ink-secondary hover:text-primary"
                onClick={() => runAction(() => api.patch(`/api/documents/${d.id}`, { encounter_id: null }), "已移回收件箱")}>
                移出
              </button>
              <button className="text-xs text-ink-secondary hover:text-red-600"
                onClick={() => setConfirmDeleteDoc(d)}>
                移除
              </button>
            </li>
          ))}
        </ul>
        <div className="mt-3 flex flex-wrap items-center gap-2 border-t border-line pt-3">
          {inboxDocs.length > 0 && (
            <select aria-label="从收件箱移入" className="rounded-lg border border-line px-2 py-1 text-xs" value=""
              onChange={(e) => {
                if (!e.target.value) return;
                runAction(() => api.patch(`/api/documents/${e.target.value}`, { encounter_id: id }), "已移入本次就诊");
              }}>
              <option value="">从收件箱移入…</option>
              {inboxDocs.map((d) => (
                <option key={d.id} value={d.id}>{d.title ?? d.original_filename}</option>
              ))}
            </select>
          )}
          <Button variant="ghost" className="!px-2.5 !py-1 text-xs" disabled={!checked.size}
            onClick={() => runAction(async () => {
              await api.post(`/api/encounters/${id}/split`, { document_ids: [...checked] });
              setChecked(new Set());
            }, "已拆分为新就诊")}>
            拆分选中({checked.size})为新就诊
          </Button>
          {others.length > 0 && (
            <select aria-label="合并其他就诊进来" className="rounded-lg border border-line px-2 py-1 text-xs" value=""
              onChange={(e) => {
                if (!e.target.value) return;
                runAction(() => api.post(`/api/encounters/${id}/merge`, { source_encounter_id: e.target.value }), "就诊已合并");
              }}>
              <option value="">合并其他就诊进来…</option>
              {others.map((e) => (
                <option key={e.id} value={e.id}>{e.encounter_date ?? "未定日期"} {e.hospital ?? ""}</option>
              ))}
            </select>
          )}
        </div>
      </Card>

      {/* 待办 */}
      {summary.action_items.length > 0 && (
        <Card className="mb-5 p-5">
          <div className="mb-2 flex items-center justify-between">
            <h2 className="text-sm font-semibold">关联待办</h2>
            <button className="text-xs text-primary hover:underline" onClick={() => navigate("todos")}>前往待办中心 →</button>
          </div>
          <ul className="divide-y divide-line text-sm">
            {summary.action_items.map((t) => (
              <li key={t.id} className="flex items-center gap-2 py-2">
                <span className="flex-1">{t.title}</span>
                {t.due_at && <span className="tnum text-xs text-ink-secondary">{t.due_at}</span>}
                <Badge tone={t.status === "done" ? "green" : t.status === "cancelled" ? "gray" : "blue"}>
                  {t.status === "done" ? "已完成" : t.status === "cancelled" ? "已取消" : "待处理"}
                </Badge>
              </li>
            ))}
          </ul>
        </Card>
      )}

      {editing && (
        <EncounterForm members={members} encounter={encounter}
          onClose={() => setEditing(false)} onSaved={() => { setEditing(false); refresh(); }} />
      )}
      {analyzingDoc && (
        <AnalysisPanel docId={analyzingDoc} onClose={() => { setAnalyzingDoc(null); refresh(); }} />
      )}
      {editingDoc && (
        <DocumentEditModal doc={editingDoc} onClose={() => setEditingDoc(null)} onSaved={refresh} />
      )}
      {medTarget && (
        <Modal title={medTarget === "new" ? "记一种用药" : "编辑用药"} onClose={() => !savingMed && setMedTarget(null)}>
          <div className="space-y-3 text-sm">
            <label className="block">
              <span className="mb-1 block text-xs text-ink-secondary">药品名称 *</span>
              <input className={inputCls} value={medForm.drug_name} maxLength={120}
                onChange={(e) => setMedForm({ ...medForm, drug_name: e.target.value })} />
            </label>
            <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
              <label className="block">
                <span className="mb-1 block text-xs text-ink-secondary">每次剂量</span>
                <input className={inputCls} placeholder="如 0.5g / 1片" value={medForm.dosage} maxLength={100}
                  onChange={(e) => setMedForm({ ...medForm, dosage: e.target.value })} />
              </label>
              <label className="block">
                <span className="mb-1 block text-xs text-ink-secondary">频次与用法</span>
                <input className={inputCls} placeholder="如 每日2次 口服" value={medForm.frequency} maxLength={100}
                  onChange={(e) => setMedForm({ ...medForm, frequency: e.target.value })} />
              </label>
              <label className="block">
                <span className="mb-1 block text-xs text-ink-secondary">疗程</span>
                <input className={inputCls} placeholder="如 7天 / 长期" value={medForm.duration_text} maxLength={100}
                  onChange={(e) => setMedForm({ ...medForm, duration_text: e.target.value })} />
              </label>
              <label className="block">
                <span className="mb-1 block text-xs text-ink-secondary">开始日期</span>
                <input type="date" className={inputCls} value={medForm.start_date}
                  onChange={(e) => setMedForm({ ...medForm, start_date: e.target.value })} />
              </label>
            </div>
            <label className="flex items-center gap-2">
              <input type="checkbox" className="accent-primary" checked={medForm.is_active}
                onChange={(e) => setMedForm({ ...medForm, is_active: e.target.checked })} />
              目前仍在服用
            </label>
            <label className="block">
              <span className="mb-1 block text-xs text-ink-secondary">备注</span>
              <textarea className={inputCls} rows={2} value={medForm.notes}
                onChange={(e) => setMedForm({ ...medForm, notes: e.target.value })} />
            </label>
            <div className="flex justify-end gap-2 pt-1">
              <Button variant="ghost" disabled={savingMed} onClick={() => setMedTarget(null)}>取消</Button>
              <Button disabled={savingMed || !medForm.drug_name.trim()} onClick={saveMedication}>
                {savingMed ? "保存中…" : "保存"}
              </Button>
            </div>
          </div>
        </Modal>
      )}
      <ConfirmDialog
        open={confirmDeleteEnc !== null}
        title="删除就诊记录"
        message={confirmDeleteEnc ?? ""}
        confirmLabel="确认删除"
        onConfirm={async () => {
          setConfirmDeleteEnc(null);
          try {
            await api.delete(`/api/encounters/${id}`);
            toast("就诊已删除,单据已回到收件箱");
            navigate("encounters");
          } catch (e) {
            toast(errorMessage(e), "error");
          }
        }}
        onCancel={() => setConfirmDeleteEnc(null)}
      />
      <ConfirmDialog
        open={confirmDeleteDoc !== null}
        title="移除单据记录"
        message={`确定移除「${confirmDeleteDoc?.title ?? confirmDeleteDoc?.original_filename ?? ""}」的本地记录吗?\n归档库中的原件不会删除。`}
        confirmLabel="确认移除"
        onConfirm={() => {
          const target = confirmDeleteDoc;
          setConfirmDeleteDoc(null);
          if (target) runAction(() => api.delete(`/api/documents/${target.id}`), "已移除单据记录");
        }}
        onCancel={() => setConfirmDeleteDoc(null)}
      />
    </div>
  );
}
