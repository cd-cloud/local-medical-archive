import { useEffect, useState } from "react";
import { api, errorMessage, type Encounter, type Member } from "../api";
import { useAIStatus } from "../components/AIPanel";
import { navigate } from "../router";
import { Badge, Button, Card, EmptyState, Field, inputCls, ListSkeleton, Modal, PageHeader, toast } from "../ui";

export const ENCOUNTER_TYPE_LABELS: Record<string, string> = {
  outpatient: "门诊", emergency: "急诊", inpatient: "住院", exam: "检查检验", checkup: "体检", other: "其他",
};

/** 就诊时间线:按年份分组的卡片流。 */
export default function Encounters({ member, members }: { member: Member | null; members: Member[] }) {
  const [encounters, setEncounters] = useState<Encounter[]>([]);
  const [loading, setLoading] = useState(true);
  const [showNew, setShowNew] = useState(false);
  const [showAIBatch, setShowAIBatch] = useState(false);
  const aiStatus = useAIStatus();

  async function refresh() {
    if (!member) { setLoading(false); return; }
    setLoading(true);
    try {
      setEncounters(await api.get<Encounter[]>(`/api/timeline?member_id=${member.id}`));
    } finally {
      setLoading(false);
    }
  }
  useEffect(() => { refresh(); }, [member?.id]);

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
        title={member ? `${member.display_name} 的就诊时间线` : "就诊时间线"}
        desc="按时间组织的就诊记录"
        actions={
          <div className="flex gap-2">
            {aiStatus?.enabled && (
              <Button variant="ghost" onClick={() => setShowAIBatch(true)}>AI 批量整理</Button>
            )}
            <Button onClick={() => setShowNew(true)}>新建就诊</Button>
          </div>
        }
      />

      {loading ? (
        <ListSkeleton rows={3} />
      ) : encounters.length === 0 && (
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
        <EncounterForm members={members} defaultMemberId={member?.id} onClose={() => setShowNew(false)}
          onSaved={() => { setShowNew(false); refresh(); }} />
      )}
      {showAIBatch && member && (
        <AIBatchModal member={member} encounters={encounters} onClose={() => setShowAIBatch(false)} onApplied={refresh} />
      )}
    </div>
  );
}

type DraftProposal = {
  id: string; target_id: string;
  payload: {
    encounter_date?: string | null; hospital?: string | null;
    diagnosis_text?: string | null; summary_text?: string | null;
    conditions?: string[]; observations?: unknown[]; expenses?: unknown[]; action_items?: unknown[];
  };
};

function AIBatchModal({ member, encounters, onClose, onApplied }: {
  member: Member; encounters: Encounter[]; onClose: () => void; onApplied: () => void;
}) {
  const [items, setItems] = useState<DraftProposal[]>([]);
  const [busy, setBusy] = useState(false);
  const [loadingPending, setLoadingPending] = useState(true);
  const [ranBatch, setRanBatch] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const encById = new Map(encounters.map((e) => [e.id, e]));

  // 打开弹窗时自动恢复当前成员已生成但尚未处理的 pending 草稿,避免中途关闭后找不到
  useEffect(() => {
    let active = true;
    (async () => {
      try {
        const list = await api.get<DraftProposal[]>(
          "/api/ai/proposals?target_type=encounter&task_type=encounter_organize_draft&status=pending"
        );
        if (!active) return;
        const memberIds = new Set(encounters.map((e) => e.id));
        setItems(list.filter((p) => memberIds.has(p.target_id)));
      } catch {
        // 忽略初始拉取失败,仍可点击开始梳理
      } finally {
        if (active) setLoadingPending(false);
      }
    })();
    return () => { active = false; };
  }, [member.id, encounters.length]);

  async function start() {
    setBusy(true);
    setError(null);
    try {
      const r = await api.post<{ proposals: DraftProposal[]; errors: string[] }>(
        "/api/ai/batch-organize", { member_id: member.id, limit: 10 });
      setItems((prev) => {
        const ids = new Set(prev.map((x) => x.id));
        return [...r.proposals.filter((x) => !ids.has(x.id)), ...prev];
      });
      setRanBatch(true);
      if (r.errors.length) setError(r.errors[0]);
    } catch (e) {
      setError(errorMessage(e, "批量整理失败"));
    } finally {
      setBusy(false);
    }
  }

  async function review(id: string, action: "accept" | "reject") {
    try {
      await api.post(`/api/ai/proposals/${id}/${action}`, action === "accept" ? { overrides: null } : undefined);
      setItems((prev) => prev.filter((x) => x.id !== id));
      if (action === "accept") { toast("草稿已采用并写入就诊档案"); onApplied(); }
    } catch (e) {
      setError(errorMessage(e));
    }
  }

  return (
    <Modal title={`AI 批量整理 · ${member.display_name}`} onClose={onClose} wide>
      <div className="space-y-3 text-sm">
        <p className="text-xs text-ink-secondary">
          自动筛选已归档但缺少诊断、摘要或已确认指标/费用的就诊(单次最多 10 次),调用 AI 生成整理草稿。逐次点击「采用并写入」后才会写入正式档案。
        </p>
        <div className="flex items-center gap-2">
          <Button onClick={start} disabled={busy}>
            {busy ? "AI 正在逐次梳理…" : items.length > 0 ? "继续批量梳理其他就诊" : "开始批量梳理"}
          </Button>
          {items.length > 0 && (
            <span className="text-xs text-ink-secondary">当前有 {items.length} 份待审草稿</span>
          )}
        </div>
        {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
        {!loadingPending && ranBatch && items.length === 0 && !error && (
          <p className="py-4 text-center text-ink-secondary">本次没有需要新增梳理的就诊(当前就诊均已完整或暂无 OCR 文字)。</p>
        )}
        <ul className="space-y-2">
          {items.map((p) => {
            const enc = encById.get(p.target_id);
            const dateLabel = enc?.encounter_date ?? p.payload.encounter_date ?? "未定日期";
            const hospLabel = enc?.hospital ?? p.payload.hospital ?? "未知医院";
            return (
              <li key={p.id} className="rounded-xl border border-line p-3">
                <div className="mb-1.5 flex items-center justify-between gap-2 text-xs text-ink-secondary">
                  <span className="tnum font-medium text-ink">{dateLabel} · {hospLabel}</span>
                  {enc?.department && <span>{enc.department}</span>}
                </div>
                {p.payload.diagnosis_text && <p className="mb-1"><span className="text-ink-secondary">诊断:</span>{p.payload.diagnosis_text}</p>}
                {p.payload.summary_text && <p className="mb-1 whitespace-pre-wrap text-ink-secondary">{p.payload.summary_text}</p>}
                <p className="mb-2 text-xs text-primary">
                  疾病 {p.payload.conditions?.length ?? 0} · 指标 {p.payload.observations?.length ?? 0} · 费用 {p.payload.expenses?.length ?? 0} · 待办 {p.payload.action_items?.length ?? 0}
                </p>
                <div className="flex justify-end gap-2">
                  <Button variant="ghost" className="!px-2.5 !py-1 text-xs" onClick={() => review(p.id, "reject")}>忽略</Button>
                  <Button className="!px-2.5 !py-1 text-xs" onClick={() => review(p.id, "accept")}>采用并写入</Button>
                </div>
              </li>
            );
          })}
        </ul>
      </div>
    </Modal>
  );
}

export function EncounterForm({ members, defaultMemberId, encounter, onClose, onSaved }: {
  members: Member[]; defaultMemberId?: string; encounter?: Encounter; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({
    member_id: encounter?.member_id ?? defaultMemberId ?? members[0]?.id ?? "",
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
