import { useEffect, useState } from "react";
import { api, errorMessage, type Member } from "../api";
import PendingReview from "../components/PendingReview";
import { navigate } from "../router";
import { Badge, Button, Card, ConfirmDialog, EmptyState, Field, inputCls, ListSkeleton, Modal, PageHeader, toast } from "../ui";

type Condition = { id: string; name: string; aliases: string[]; is_active: boolean };
type Archive = {
  condition: Condition;
  encounters: { id: string; encounter_date: string | null; hospital: string | null; department: string | null; diagnosis_text: string | null; member_id: string }[];
  documents: { id: string; title: string | null; document_type: string | null }[];
  observation_count: number;
  action_items: { id: string; title: string; status: string; due_at: string | null }[];
  expense_summary: { count: number; total_cents: number; self_pay_cents: number };
};

export default function Conditions({ members, memberId }: {
  members: Member[]; memberId?: string;
}) {
  const [conditions, setConditions] = useState<Condition[]>([]);
  const [archive, setArchive] = useState<Archive | null>(null);
  const [pendingCount, setPendingCount] = useState(0);
  const [showPending, setShowPending] = useState(false);
  const [editing, setEditing] = useState<Condition | "new" | null>(null);
  const [confirmDelete, setConfirmDelete] = useState<Condition | null>(null);
  const [loading, setLoading] = useState(true);

  async function refresh() {
    setLoading(true);
    try {
      const q = memberId ? `?member_id=${memberId}` : "";
      const [list, p] = await Promise.all([
        api.get<Condition[]>("/api/conditions?include_inactive=true"),
        api.get<{ pending_document_links: unknown[]; pending_encounter_links: unknown[] }>(
          `/api/conditions/filters/unconfirmed${q}`),
      ]);
      setConditions(list);
      setPendingCount(p.pending_document_links.length + p.pending_encounter_links.length);
    } catch (e) {
      toast(errorMessage(e, "加载疾病目录失败"), "error");
    } finally {
      setLoading(false);
    }
  }
  useEffect(() => { refresh(); }, [memberId]);

  async function openArchive(c: Condition) {
    try {
      const q = memberId ? `?member_id=${encodeURIComponent(memberId)}` : "";
      setArchive(await api.get<Archive>(`/api/conditions/${c.id}/archive${q}`));
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  async function confirmRemove() {
    if (!confirmDelete) return;
    const c = confirmDelete;
    setConfirmDelete(null);
    try {
      await api.delete(`/api/conditions/${c.id}`);
      toast("疾病分类已删除");
      refresh();
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  return (
    <div>
      <PageHeader
        title="疾病档案"
        desc="按疾病串联就诊、单据、指标、待办与费用"
        actions={
          <>
            {pendingCount > 0 && (
              <button onClick={() => setShowPending(true)}>
                <Badge tone="amber">{pendingCount} 条关联待确认 →</Badge>
              </button>
            )}
            <Button onClick={() => setEditing("new")}>添加疾病</Button>
          </>
        }
      />

      {loading ? (
        <ListSkeleton rows={3} />
      ) : conditions.length === 0 && (
        <EmptyState title="还没有疾病分类"
          hint="疾病分类是本地自定义目录(非医学编码),用于把就诊和单据串联起来。"
          action={<Button onClick={() => setEditing("new")}>添加疾病</Button>} />
      )}

      {!loading && <div className="grid grid-cols-1 gap-3 sm:grid-cols-2 lg:grid-cols-3">
        {conditions.map((c) => (
          <Card key={c.id} className={`p-4 transition-colors hover:border-primary ${!c.is_active ? "opacity-60" : ""}`}>
            <div className="flex items-start justify-between gap-2">
              <button className="min-w-0 flex-1 text-left" onClick={() => openArchive(c)}>
                <p className="truncate font-medium">
                  {c.name}{!c.is_active && <span className="ml-1 text-xs text-gray-400">(已停用)</span>}
                </p>
                {c.aliases.length > 0 && (
                  <p className="mt-1 truncate text-xs text-ink-secondary">别名:{c.aliases.join("、")}</p>
                )}
              </button>
              <div className="flex shrink-0 gap-2 text-xs">
                <button className="text-primary hover:underline" onClick={() => setEditing(c)}>编辑</button>
                <button className="text-red-600 hover:underline" onClick={() => setConfirmDelete(c)}>删除</button>
              </div>
            </div>
            <button className="mt-2 text-xs text-primary hover:underline" onClick={() => openArchive(c)}>
              查看疾病档案 →
            </button>
          </Card>
        ))}
      </div>}

      <ConfirmDialog
        open={confirmDelete !== null}
        title="删除疾病分类"
        message={`确定删除疾病分类「${confirmDelete?.name ?? ""}」吗?\n仅未关联任何就诊或单据的分类可删除。`}
        confirmLabel="确认删除"
        onConfirm={confirmRemove}
        onCancel={() => setConfirmDelete(null)}
      />

      {editing && (
        <ConditionForm condition={editing === "new" ? undefined : editing}
          onClose={() => setEditing(null)}
          onSaved={() => { setEditing(null); refresh(); }} />
      )}

      {showPending && (
        <PendingReview member={members.find((m) => m.id === memberId) ?? null}
          onClose={() => setShowPending(false)} onChanged={refresh} />
      )}

      {archive && (
        <Modal title={archive.condition.name} onClose={() => setArchive(null)} wide>
          <div className="space-y-4 text-sm">
            <Section title={`相关就诊(${archive.encounters.length})`}>
              {archive.encounters.map((e) => (
                <li key={e.id}>
                  <button className="w-full py-1.5 text-left hover:text-primary"
                    onClick={() => { setArchive(null); navigate("encounter", e.id); }}>
                    <span className="tnum">{e.encounter_date ?? "未定日期"}</span> · {e.hospital} · {e.department}
                    <span className="ml-1 text-xs text-ink-secondary">
                      ({members.find((m) => m.id === e.member_id)?.display_name ?? "未知成员"})
                    </span>
                    {e.diagnosis_text && <span className="text-ink-secondary"> — {e.diagnosis_text}</span>}
                  </button>
                </li>
              ))}
            </Section>
            <Section title={`相关单据(${archive.documents.length})`}>
              {archive.documents.map((d) => (
                <li key={d.id} className="py-1">
                  {d.title}
                  <a className="ml-2 text-xs text-primary underline" target="_blank" rel="noreferrer"
                    href={`/api/documents/${d.id}/preview`}>原件</a>
                </li>
              ))}
            </Section>
            <Section title={`相关待办(${archive.action_items.length})`}>
              {archive.action_items.map((t) => (
                <li key={t.id} className="py-1">
                  {t.title} <span className="text-xs text-ink-secondary">{t.status}{t.due_at ? ` · ${t.due_at}` : ""}</span>
                </li>
              ))}
            </Section>
            <div className="grid grid-cols-3 gap-3 border-t border-line pt-3 text-center">
              <div><div className="tnum font-semibold">{archive.observation_count}</div>
                <div className="text-xs text-ink-secondary">指标记录</div></div>
              <div><div className="tnum font-semibold">¥{(archive.expense_summary.total_cents / 100).toFixed(2)}</div>
                <div className="text-xs text-ink-secondary">总费用(已确认)</div></div>
              <div><div className="tnum font-semibold">¥{(archive.expense_summary.self_pay_cents / 100).toFixed(2)}</div>
                <div className="text-xs text-ink-secondary">自付</div></div>
            </div>
          </div>
        </Modal>
      )}
    </div>
  );
}

function ConditionForm({ condition, onClose, onSaved }: {
  condition?: Condition; onClose: () => void; onSaved: () => void;
}) {
  const [name, setName] = useState(condition?.name ?? "");
  const [aliases, setAliases] = useState(condition?.aliases.join(", ") ?? "");
  const [active, setActive] = useState(condition?.is_active ?? true);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  async function save() {
    if (!name.trim()) { setError("名称不能为空"); return; }
    setBusy(true);
    setError(null);
    try {
      const payload = {
        name: name.trim(),
        aliases: aliases.split(/[,，]/).map((s) => s.trim()).filter(Boolean),
        is_active: active,
      };
      if (condition) await api.patch(`/api/conditions/${condition.id}`, payload);
      else await api.post("/api/conditions", payload);
      toast(condition ? "疾病分类已更新" : "疾病分类已添加");
      onSaved();
    } catch (e) {
      setError(errorMessage(e));
      setBusy(false);
    }
  }

  return (
    <Modal title={condition ? "编辑疾病分类" : "添加疾病"} onClose={onClose}>
      <div className="space-y-3">
        <Field label="名称(本地自定义分类,非医学编码)">
          <input className={inputCls} value={name} onChange={(e) => setName(e.target.value)} autoFocus />
        </Field>
        <Field label="别名(逗号分隔,可选)">
          <input className={inputCls} placeholder="如:慢阻肺, COPD" value={aliases}
            onChange={(e) => setAliases(e.target.value)} />
        </Field>
        {condition && (
          <label className="flex items-center gap-2 text-sm">
            <input type="checkbox" className="accent-primary" checked={active}
              onChange={(e) => setActive(e.target.checked)} />
            启用该分类
          </label>
        )}
        {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
        <div className="flex justify-end gap-2 pt-1">
          <Button variant="ghost" onClick={onClose} disabled={busy}>取消</Button>
          <Button onClick={save} disabled={busy}>{busy ? "保存中…" : "保存"}</Button>
        </div>
      </div>
    </Modal>
  );
}

function Section({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <section>
      <h4 className="mb-1 text-xs font-semibold text-ink-secondary">{title}</h4>
      <ul className="divide-y divide-line">{children}</ul>
    </section>
  );
}
