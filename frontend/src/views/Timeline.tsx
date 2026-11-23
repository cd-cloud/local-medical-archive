import { useEffect, useState } from "react";
import { api, DOC_TYPE_LABELS, STATUS_LABELS, type DocumentRef, type Encounter, type Member } from "../api";

const ENCOUNTER_TYPE_LABELS: Record<string, string> = {
  outpatient: "门诊",
  emergency: "急诊",
  inpatient: "住院",
  checkup: "体检",
  other: "其他",
};

const SOURCE_LABELS: Record<string, string> = {
  manual: "用户整理",
  rule: "规则建议",
  medme: "MedMe 建议",
  ai_confirmed: "AI 建议(已确认)",
  mixed: "混合来源",
};

type Summary = {
  basic: { member: string | null; encounter_date: string | null; hospital: string | null; department: string | null; encounter_type: string };
  diagnosis: { text: string | null; source_type: string };
  summary: { text: string | null; source_type: string; note: string };
  conditions: { id: string; name: string; source_type: string; is_confirmed: boolean }[];
  action_items: { id: string; title: string; status: string; due_at: string | null }[];
  observations: { id: string; value_numeric: number | null; value_text: string | null; unit: string | null; is_confirmed: boolean; source_type: string }[];
  expense_overview: { confirmed_count: number; total_cents: number; self_pay_cents: number; pending_count: number };
  documents: DocumentRef[];
};

/** 时间线 + 就诊详情(单据、分组调整、拆分、合并、删除)。 */
export default function Timeline({ members }: { members: Member[] }) {
  const [encounters, setEncounters] = useState<Encounter[]>([]);
  const [memberFilter, setMemberFilter] = useState("");
  const [selected, setSelected] = useState<Encounter | null>(null);
  const [showNew, setShowNew] = useState(false);

  async function refresh() {
    const q = memberFilter ? `?member_id=${memberFilter}` : "";
    setEncounters(await api.get<Encounter[]>(`/api/timeline${q}`));
  }
  useEffect(() => { refresh(); }, [memberFilter]);

  async function open(id: string) {
    setSelected(await api.get<Encounter>(`/api/encounters/${id}`));
  }

  return (
    <div className="space-y-4">
      <div className="flex items-center gap-2">
        <h2 className="text-lg font-semibold">就诊时间线</h2>
        <span className="flex-1" />
        <select
          className="rounded border p-1 text-sm"
          value={memberFilter}
          onChange={(e) => setMemberFilter(e.target.value)}
        >
          <option value="">全部成员</option>
          {members.map((m) => (
            <option key={m.id} value={m.id}>{m.display_name}</option>
          ))}
        </select>
        <button
          className="rounded bg-blue-600 px-3 py-1 text-sm text-white"
          onClick={() => setShowNew(true)}
        >
          新建就诊
        </button>
      </div>

      {encounters.length === 0 && (
        <p className="text-sm text-gray-500">还没有就诊记录。上传单据后在这里创建就诊。</p>
      )}
      <ul className="space-y-2">
        {encounters.map((e) => (
          <li key={e.id}>
            <button
              className="w-full rounded border bg-white p-3 text-left hover:border-blue-400"
              onClick={() => open(e.id)}
            >
              <div className="flex items-center gap-2">
                <span className="font-medium">{e.encounter_date ?? "未定日期"}</span>
                <span>{e.hospital}</span>
                <span className="text-sm text-gray-500">{e.department}</span>
                <span className="rounded bg-gray-100 px-1.5 text-xs">
                  {ENCOUNTER_TYPE_LABELS[e.encounter_type] ?? e.encounter_type}
                </span>
                <span className="flex-1" />
                <span className="text-xs text-gray-500">{e.document_count} 份单据</span>
              </div>
              {e.diagnosis_text && (
                <p className="mt-1 text-sm text-gray-600">{e.diagnosis_text}</p>
              )}
            </button>
          </li>
        ))}
      </ul>

      {showNew && (
        <EncounterForm
          members={members}
          onClose={() => setShowNew(false)}
          onSaved={() => { setShowNew(false); refresh(); }}
        />
      )}
      {selected && (
        <EncounterDetail
          encounter={selected}
          members={members}
          allEncounters={encounters}
          onClose={() => setSelected(null)}
          onChanged={() => { setSelected(null); refresh(); }}
        />
      )}
    </div>
  );
}

function EncounterForm({
  members,
  encounter,
  onClose,
  onSaved,
}: {
  members: Member[];
  encounter?: Encounter;
  onClose: () => void;
  onSaved: () => void;
}) {
  const [form, setForm] = useState({
    member_id: encounter?.member_id ?? members[0]?.id ?? "",
    encounter_date: encounter?.encounter_date ?? "",
    hospital: encounter?.hospital ?? "",
    department: encounter?.department ?? "",
    encounter_type: encounter?.encounter_type ?? "outpatient",
    diagnosis_text: encounter?.diagnosis_text ?? "",
    summary_text: encounter?.summary_text ?? "",
  });
  const [error, setError] = useState<string | null>(null);
  const noMembers = members.length === 0;

  async function save() {
    if (!form.member_id) {
      setError("请选择家庭成员");
      return;
    }
    try {
      if (encounter) await api.patch(`/api/encounters/${encounter.id}`, form);
      else await api.post("/api/encounters", form);
      onSaved();
    } catch (e) {
      setError(e instanceof Error ? e.message : "保存失败");
    }
  }

  if (noMembers) {
    return (
      <div className="fixed inset-0 z-10 flex items-center justify-center bg-black/30 p-4">
        <div className="w-full max-w-md space-y-3 rounded bg-white p-5">
          <h3 className="font-semibold">新建就诊</h3>
          <p className="text-sm text-gray-600">
            还没有家庭成员。就诊记录需要挂在一位成员名下,请先到「家庭成员」页添加。
          </p>
          <div className="flex justify-end">
            <button className="rounded border px-3 py-1 text-sm" onClick={onClose}>知道了</button>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="fixed inset-0 z-10 flex items-center justify-center bg-black/30 p-4">
      <div className="w-full max-w-md space-y-3 rounded bg-white p-5">
        <h3 className="font-semibold">{encounter ? "编辑就诊" : "新建就诊"}</h3>
        <select className="w-full rounded border p-2 text-sm" value={form.member_id}
          onChange={(e) => setForm({ ...form, member_id: e.target.value })}>
          {members.map((m) => (
            <option key={m.id} value={m.id}>{m.display_name}</option>
          ))}
        </select>
        <input type="date" className="w-full rounded border p-2 text-sm" value={form.encounter_date}
          onChange={(e) => setForm({ ...form, encounter_date: e.target.value })} />
        <input className="w-full rounded border p-2 text-sm" placeholder="医院"
          value={form.hospital}
          onChange={(e) => setForm({ ...form, hospital: e.target.value })} />
        <input className="w-full rounded border p-2 text-sm" placeholder="科室"
          value={form.department}
          onChange={(e) => setForm({ ...form, department: e.target.value })} />
        <select className="w-full rounded border p-2 text-sm" value={form.encounter_type}
          onChange={(e) => setForm({ ...form, encounter_type: e.target.value })}>
          {Object.entries(ENCOUNTER_TYPE_LABELS).map(([k, v]) => (
            <option key={k} value={k}>{v}</option>
          ))}
        </select>
        <textarea className="w-full rounded border p-2 text-sm" placeholder="诊断(用户确认后填写)"
          value={form.diagnosis_text}
          onChange={(e) => setForm({ ...form, diagnosis_text: e.target.value })} />
        <textarea className="w-full rounded border p-2 text-sm" placeholder="就诊摘要"
          value={form.summary_text}
          onChange={(e) => setForm({ ...form, summary_text: e.target.value })} />
        {error && <p className="text-sm text-red-600">{error}</p>}
        <div className="flex justify-end gap-2">
          <button className="rounded border px-3 py-1 text-sm" onClick={onClose}>取消</button>
          <button className="rounded bg-blue-600 px-3 py-1 text-sm text-white" onClick={save}>
            保存
          </button>
        </div>
      </div>
    </div>
  );
}

function EncounterDetail({
  encounter,
  members,
  allEncounters,
  onClose,
  onChanged,
}: {
  encounter: Encounter;
  members: Member[];
  allEncounters: Encounter[];
  onClose: () => void;
  onChanged: () => void;
}) {
  const [checked, setChecked] = useState<Set<string>>(new Set());
  const [editing, setEditing] = useState(false);
  const [impact, setImpact] = useState<string | null>(null);
  const [summary, setSummary] = useState<Summary | null>(null);
  const docs = encounter.documents ?? [];
  const others = allEncounters.filter((e) => e.id !== encounter.id);

  useEffect(() => {
    api.get<Summary>(`/api/encounters/${encounter.id}/summary`).then(setSummary).catch(() => {});
  }, [encounter.id]);

  function toggle(id: string) {
    const next = new Set(checked);
    if (next.has(id)) next.delete(id);
    else next.add(id);
    setChecked(next);
  }

  async function split() {
    if (!checked.size) return;
    await api.post(`/api/encounters/${encounter.id}/split`, {
      document_ids: Array.from(checked),
    });
    onChanged();
  }

  async function merge(sourceId: string) {
    await api.post(`/api/encounters/${encounter.id}/merge`, {
      source_encounter_id: sourceId,
    });
    onChanged();
  }

  async function remove() {
    const imp = await api.get<{ documents_to_inbox: number; note: string }>(
      `/api/encounters/${encounter.id}/delete-impact`
    );
    if (!window.confirm(`删除影响:${imp.documents_to_inbox} 份单据将回到收件箱。${imp.note}\n确认删除?`)) {
      return;
    }
    await api.delete(`/api/encounters/${encounter.id}`);
    onChanged();
  }

  async function unassign(docId: string) {
    await api.patch(`/api/documents/${docId}`, { encounter_id: null });
    onChanged();
  }

  if (editing) {
    return (
      <EncounterForm
        members={members}
        encounter={encounter}
        onClose={() => setEditing(false)}
        onSaved={onChanged}
      />
    );
  }

  return (
    <div className="fixed inset-0 z-10 flex items-center justify-center bg-black/30 p-4">
      <div className="max-h-[85vh] w-full max-w-2xl space-y-3 overflow-y-auto rounded bg-white p-5">
        <div className="flex items-center gap-2">
          <h3 className="font-semibold">
            {encounter.encounter_date ?? "未定日期"} · {encounter.hospital ?? "未知医院"}
          </h3>
          <span className="flex-1" />
          <button className="text-sm text-blue-600 underline" onClick={() => setEditing(true)}>编辑</button>
          <button className="text-sm text-red-600 underline" onClick={remove}>删除</button>
          <button className="text-sm underline" onClick={onClose}>关闭</button>
        </div>
        {encounter.diagnosis_text && (
          <p className="text-sm"><span className="text-gray-500">诊断:</span>{encounter.diagnosis_text}</p>
        )}
        {encounter.summary_text && (
          <p className="text-sm"><span className="text-gray-500">摘要:</span>{encounter.summary_text}</p>
        )}

        {summary && (
          <section className="space-y-2 rounded border bg-gray-50 p-3 text-sm">
            <h4 className="font-semibold">就诊摘要
              <span className="ml-2 rounded bg-gray-200 px-1 text-xs">
                {SOURCE_LABELS[summary.diagnosis.source_type] ?? summary.diagnosis.source_type}
              </span>
            </h4>
            {summary.conditions.length > 0 && (
              <p>
                <span className="text-gray-500">疾病:</span>
                {summary.conditions.map((c) => (
                  <span key={c.id} className="mr-1 rounded bg-white px-1">
                    {c.name}{!c.is_confirmed && <span className="text-amber-600">(待确认)</span>}
                  </span>
                ))}
              </p>
            )}
            {summary.observations.length > 0 && (
              <p>
                <span className="text-gray-500">指标:</span>
                {summary.observations.map((o) => (
                  <span key={o.id} className="mr-1 rounded bg-white px-1">
                    {o.value_numeric ?? o.value_text}{o.unit ?? ""}
                    {!o.is_confirmed && <span className="text-amber-600">(待确认)</span>}
                  </span>
                ))}
              </p>
            )}
            {summary.action_items.length > 0 && (
              <p>
                <span className="text-gray-500">事项:</span>
                {summary.action_items.map((t) => (
                  <span key={t.id} className="mr-1 rounded bg-white px-1">
                    {t.title}{t.due_at ? `(${t.due_at})` : ""}
                  </span>
                ))}
              </p>
            )}
            <p>
              <span className="text-gray-500">费用:</span>
              {summary.expense_overview.confirmed_count} 笔已确认 · 总{" "}
              {(summary.expense_overview.total_cents / 100).toFixed(2)} 元 · 自付{" "}
              {(summary.expense_overview.self_pay_cents / 100).toFixed(2)} 元
              {summary.expense_overview.pending_count > 0 &&
                ` · ${summary.expense_overview.pending_count} 笔待确认`}
            </p>
            <p className="text-xs text-gray-400">{summary.summary.note}</p>
          </section>
        )}

        <h4 className="text-sm font-semibold">单据({docs.length})</h4>
        <ul className="divide-y text-sm">
          {docs.map((d: DocumentRef) => (
            <li key={d.id} className="flex items-center gap-2 py-1.5">
              <input type="checkbox" checked={checked.has(d.id)} onChange={() => toggle(d.id)} />
              <span>{d.title ?? d.original_filename}</span>
              <span className="text-xs text-gray-500">
                {d.document_type ? DOC_TYPE_LABELS[d.document_type] ?? d.document_type : "未分类"}
                {" · "}{STATUS_LABELS[d.ingest_status] ?? d.ingest_status}
              </span>
              <span className="flex-1" />
              <a className="text-xs text-blue-600 underline" href={`/api/documents/${d.id}/preview`}
                target="_blank" rel="noreferrer">预览</a>
              <button className="text-xs text-gray-600 underline" onClick={() => unassign(d.id)}>
                移出
              </button>
            </li>
          ))}
        </ul>

        <div className="flex flex-wrap items-center gap-2 border-t pt-3 text-sm">
          <button
            className="rounded border px-2 py-1 disabled:opacity-40"
            disabled={!checked.size}
            onClick={split}
          >
            拆分选中({checked.size})为新就诊
          </button>
          {others.length > 0 && (
            <select
              className="rounded border p-1"
              value=""
              onChange={(e) => e.target.value && merge(e.target.value)}
            >
              <option value="">合并其他就诊进来…</option>
              {others.map((e) => (
                <option key={e.id} value={e.id}>
                  {e.encounter_date ?? "未定日期"} {e.hospital ?? ""}
                </option>
              ))}
            </select>
          )}
        </div>
        {impact && <p className="text-sm text-gray-600">{impact}</p>}
      </div>
    </div>
  );
}
