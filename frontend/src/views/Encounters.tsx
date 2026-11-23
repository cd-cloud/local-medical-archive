import { useEffect, useState } from "react";
import { api, type Encounter, type Member } from "../api";
import { navigate } from "../router";
import { Badge, Button, Card, EmptyState, Field, inputCls, Modal, PageHeader } from "../ui";

export const ENCOUNTER_TYPE_LABELS: Record<string, string> = {
  outpatient: "门诊", emergency: "急诊", inpatient: "住院", checkup: "体检", other: "其他",
};

/** 就诊时间线:按年份分组的卡片流。 */
export default function Encounters({ members }: { members: Member[] }) {
  const [encounters, setEncounters] = useState<Encounter[]>([]);
  const [memberFilter, setMemberFilter] = useState("");
  const [showNew, setShowNew] = useState(false);

  async function refresh() {
    const q = memberFilter ? `?member_id=${memberFilter}` : "";
    setEncounters(await api.get<Encounter[]>(`/api/timeline${q}`));
  }
  useEffect(() => { refresh(); }, [memberFilter]);

  // 按年份分组
  const byYear = new Map<string, Encounter[]>();
  for (const e of encounters) {
    const year = e.encounter_date?.slice(0, 4) ?? "未定日期";
    if (!byYear.has(year)) byYear.set(year, []);
    byYear.get(year)!.push(e);
  }

  return (
    <div>
      <PageHeader
        title="就诊时间线"
        desc="按时间组织的全部就诊记录"
        actions={
          <>
            <select className="rounded-lg border border-line bg-surface px-3 py-2 text-sm"
              value={memberFilter} onChange={(e) => setMemberFilter(e.target.value)}>
              <option value="">全部成员</option>
              {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
            </select>
            <Button onClick={() => setShowNew(true)}>新建就诊</Button>
          </>
        }
      />

      {encounters.length === 0 && (
        <EmptyState title="还没有就诊记录"
          hint="上传单据后在收件箱整理,或直接新建就诊。"
          action={<Button onClick={() => setShowNew(true)}>新建就诊</Button>} />
      )}

      {[...byYear.entries()].map(([year, list]) => (
        <div key={year} className="mb-6">
          <h2 className="tnum mb-2 text-sm font-semibold text-ink-secondary">{year}</h2>
          <div className="space-y-2 border-l-2 border-line pl-4">
            {list.map((e) => (
              <button key={e.id} onClick={() => navigate("encounter", e.id)}
                className="block w-full rounded-xl border border-line bg-surface p-4 text-left shadow-sm transition-colors hover:border-primary">
                <div className="flex flex-wrap items-center gap-2">
                  <span className="tnum text-sm font-medium">{e.encounter_date ?? "未定日期"}</span>
                  <span className="text-sm">{e.hospital ?? "未知医院"}</span>
                  {e.department && <span className="text-sm text-ink-secondary">{e.department}</span>}
                  <Badge tone="teal">{ENCOUNTER_TYPE_LABELS[e.encounter_type] ?? e.encounter_type}</Badge>
                  <span className="flex-1" />
                  <span className="text-xs text-ink-secondary">{e.document_count ?? 0} 份单据</span>
                </div>
                {e.diagnosis_text && (
                  <p className="mt-1.5 truncate text-sm text-ink-secondary">{e.diagnosis_text}</p>
                )}
              </button>
            ))}
          </div>
        </div>
      ))}

      {showNew && (
        <EncounterForm members={members} onClose={() => setShowNew(false)}
          onSaved={() => { setShowNew(false); refresh(); }} />
      )}
    </div>
  );
}

export function EncounterForm({ members, encounter, onClose, onSaved }: {
  members: Member[]; encounter?: Encounter; onClose: () => void; onSaved: () => void;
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

  if (members.length === 0) {
    return (
      <Modal title="新建就诊" onClose={onClose}>
        <p className="text-sm text-ink-secondary">
          还没有家庭成员。就诊记录需要挂在一位成员名下,请先到「设置」页添加。
        </p>
        <div className="mt-4 flex justify-end">
          <Button onClick={onClose}>知道了</Button>
        </div>
      </Modal>
    );
  }

  return (
    <Modal title={encounter ? "编辑就诊" : "新建就诊"} onClose={onClose}>
      <div className="space-y-3">
        <Field label="家庭成员">
          <select className={inputCls} value={form.member_id}
            onChange={(e) => setForm({ ...form, member_id: e.target.value })}>
            {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
          </select>
        </Field>
        <div className="grid grid-cols-2 gap-3">
          <Field label="就诊日期">
            <input type="date" className={inputCls} value={form.encounter_date}
              onChange={(e) => setForm({ ...form, encounter_date: e.target.value })} />
          </Field>
          <Field label="就诊类型">
            <select className={inputCls} value={form.encounter_type}
              onChange={(e) => setForm({ ...form, encounter_type: e.target.value })}>
              {Object.entries(ENCOUNTER_TYPE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </Field>
        </div>
        <div className="grid grid-cols-2 gap-3">
          <Field label="医院">
            <input className={inputCls} value={form.hospital}
              onChange={(e) => setForm({ ...form, hospital: e.target.value })} />
          </Field>
          <Field label="科室">
            <input className={inputCls} value={form.department}
              onChange={(e) => setForm({ ...form, department: e.target.value })} />
          </Field>
        </div>
        <Field label="诊断(用户确认后填写)">
          <textarea className={inputCls} rows={2} value={form.diagnosis_text}
            onChange={(e) => setForm({ ...form, diagnosis_text: e.target.value })} />
        </Field>
        <Field label="就诊摘要">
          <textarea className={inputCls} rows={3} value={form.summary_text}
            onChange={(e) => setForm({ ...form, summary_text: e.target.value })} />
        </Field>
        {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
        <div className="flex justify-end gap-2 pt-1">
          <Button variant="ghost" onClick={onClose}>取消</Button>
          <Button onClick={save}>保存</Button>
        </div>
      </div>
    </Modal>
  );
}
