import { useEffect, useState } from "react";
import { api, errorMessage, type Member } from "../api";
import { Badge, Button, Card, ConfirmDialog, EmptyState, Field, inputCls, ListSkeleton, Modal, PageHeader, toast } from "../ui";

type Todo = {
  id: string; member_id: string; encounter_id: string | null;
  source_document_id: string | null; action_type: string; title: string;
  instructions_text: string | null; due_at: string | null; status: string;
  overdue: boolean; source_snippet: string | null; source_type: string;
};

const TYPE_LABELS: Record<string, string> = {
  followup: "复诊", exam: "检查/检验", document: "资料补办",
  reimbursement: "报销", other: "其他",
};

export default function Todos({ member, members }: { member: Member | null; members: Member[] }) {
  const [items, setItems] = useState<Todo[]>([]);
  const [status, setStatus] = useState("pending");
  const memberId = member?.id ?? "";
  const [type, setType] = useState("");
  const [showNew, setShowNew] = useState(false);
  const [editing, setEditing] = useState<Todo | null>(null);
  const [confirmDelete, setConfirmDelete] = useState<Todo | null>(null);
  const [loading, setLoading] = useState(true);

  async function refresh() {
    setLoading(true);
    try {
      const p = new URLSearchParams();
      if (status) p.set("status", status);
      if (memberId) p.set("member_id", memberId);
      if (type) p.set("action_type", type);
      setItems(await api.get<Todo[]>(`/api/action-items?${p}`));
    } catch (e) {
      toast(errorMessage(e, "加载待办失败"), "error");
    } finally {
      setLoading(false);
    }
  }
  useEffect(() => { refresh(); }, [status, memberId, type]);

  async function act(fn: () => Promise<unknown>, msg: string) {
    try {
      await fn();
      toast(msg);
      refresh();
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  return (
    <div>
      <PageHeader
        title={member ? `${member.display_name} 的待办` : "待办中心"}
        desc="复诊、检查、报销等事项;逾期会标红"
        actions={<Button onClick={() => setShowNew(true)}>新建待办</Button>}
      />

      <Card className="mb-4 flex flex-wrap items-center gap-3 p-4">
        <select aria-label="状态筛选" className={inputCls + " !w-auto"} value={status} onChange={(e) => setStatus(e.target.value)}>
          <option value="">全部状态</option>
          <option value="pending">待处理</option>
          <option value="done">已完成</option>
          <option value="cancelled">已取消</option>
        </select>
        <select aria-label="类型筛选" className={inputCls + " !w-auto"} value={type} onChange={(e) => setType(e.target.value)}>
          <option value="">全部类型</option>
          {Object.entries(TYPE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
      </Card>

      {loading ? (
        <ListSkeleton rows={3} />
      ) : items.length === 0 ? (
        <EmptyState title="没有符合条件的待办" />
      ) : (
        <div className="space-y-2">
          {items.map((t) => (
            <Card key={t.id} className={`px-4 py-3 ${t.overdue ? "border-red-300" : ""}`}>
              <div className="flex flex-wrap items-center gap-2">
                <Badge tone="gray">{TYPE_LABELS[t.action_type] ?? t.action_type}</Badge>
                <span className="text-sm font-medium">{t.title}</span>
                {t.overdue && <Badge tone="red">已逾期</Badge>}
                <span className="flex-1" />
                {t.due_at && <span className="tnum text-xs text-ink-secondary">截止 {t.due_at}</span>}
                {t.status === "pending" ? (
                  <>
                    <Button variant="subtle" className="!px-2 !py-1 text-xs"
                      onClick={() => act(() => api.post(`/api/action-items/${t.id}/complete`), "已完成")}>
                      完成
                    </Button>
                    <Button variant="ghost" className="!px-2 !py-1 text-xs"
                      onClick={() => setEditing(t)}>
                      编辑
                    </Button>
                    <Button variant="ghost" className="!px-2 !py-1 text-xs"
                      onClick={() => act(() => api.post(`/api/action-items/${t.id}/cancel`), "已取消")}>
                      取消
                    </Button>
                  </>
                ) : (
                  <>
                    <Badge tone={t.status === "done" ? "green" : "gray"}>
                      {t.status === "done" ? "已完成" : "已取消"}
                    </Badge>
                    <Button variant="ghost" className="!px-2 !py-1 text-xs" onClick={() => setEditing(t)}>编辑</Button>
                  </>
                )}
                <Button variant="danger" className="!px-2 !py-1 text-xs"
                  onClick={() => setConfirmDelete(t)}>
                  删除
                </Button>
              </div>
              {(t.instructions_text || t.source_snippet) && (
                <p className="mt-1.5 text-xs text-ink-secondary">
                  {t.instructions_text}
                  {t.source_snippet && (
                    <>
                      {" "}来源:{t.source_snippet}
                      {t.source_document_id && (
                        <a className="ml-1 text-primary underline" target="_blank" rel="noreferrer"
                          href={`/api/documents/${t.source_document_id}/preview`}>原件</a>
                      )}
                    </>
                  )}
                </p>
              )}
            </Card>
          ))}
        </div>
      )}

      {showNew && (
        <Modal title="新建待办" onClose={() => setShowNew(false)}>
          <TodoForm members={members} defaultMemberId={member?.id}
            onSaved={() => { setShowNew(false); refresh(); }}
            onCancel={() => setShowNew(false)} />
        </Modal>
      )}
      {editing && (
        <Modal title="编辑待办" onClose={() => setEditing(null)}>
          <TodoForm members={members} defaultMemberId={member?.id} todo={editing}
            onSaved={() => { setEditing(null); refresh(); }}
            onCancel={() => setEditing(null)} />
        </Modal>
      )}
      <ConfirmDialog
        open={confirmDelete !== null}
        title="删除待办事项"
        message={`确定删除待办「${confirmDelete?.title ?? ""}」吗?`}
        confirmLabel="确认删除"
        onConfirm={() => {
          const t = confirmDelete;
          setConfirmDelete(null);
          if (t) act(() => api.delete(`/api/action-items/${t.id}`), "待办已删除");
        }}
        onCancel={() => setConfirmDelete(null)}
      />
    </div>
  );
}

function TodoForm({ members, defaultMemberId, todo, onSaved, onCancel }: {
  members: Member[]; defaultMemberId?: string; todo?: Todo;
  onSaved: () => void; onCancel: () => void;
}) {
  const [form, setForm] = useState({
    member_id: todo?.member_id ?? defaultMemberId ?? members[0]?.id ?? "",
    encounter_id: todo?.encounter_id ?? "",
    title: todo?.title ?? "",
    action_type: todo?.action_type ?? "followup",
    due_at: todo?.due_at ?? "",
    instructions_text: todo?.instructions_text ?? "",
  });
  const [encounters, setEncounters] = useState<{ id: string; label: string }[]>([]);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (!form.member_id) return;
    api.get<{ id: string; encounter_date: string | null; hospital: string | null }[]>(
      `/api/encounters?member_id=${form.member_id}`)
      .then((list) => setEncounters(list.map((e) => ({
        id: e.id, label: `${e.encounter_date ?? "未定日期"} ${e.hospital ?? ""}`.trim(),
      }))))
      .catch(() => setEncounters([]));
  }, [form.member_id]);

  async function save() {
    if (!form.title.trim()) {
      setError("请填写待办标题");
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const payload = {
        member_id: form.member_id,
        encounter_id: form.encounter_id || null,
        title: form.title.trim(),
        action_type: form.action_type,
        due_at: form.due_at || null,
        instructions_text: form.instructions_text || null,
      };
      if (todo) await api.patch(`/api/action-items/${todo.id}`, payload);
      else await api.post("/api/action-items", payload);
      toast(todo ? "待办已更新" : "待办已创建");
      onSaved();
    } catch (e) {
      setError(errorMessage(e, "保存失败"));
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="space-y-3">
      <div className="grid grid-cols-2 gap-3">
        <Field label="成员">
          <select className={inputCls} value={form.member_id}
            onChange={(e) => setForm({ ...form, member_id: e.target.value, encounter_id: "" })}>
            {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
          </select>
        </Field>
        <Field label="关联就诊(可选)">
          <select className={inputCls} value={form.encounter_id}
            onChange={(e) => setForm({ ...form, encounter_id: e.target.value })}>
            <option value="">不关联</option>
            {encounters.map((e) => <option key={e.id} value={e.id}>{e.label}</option>)}
          </select>
        </Field>
      </div>
      <Field label="标题">
        <input className={inputCls} placeholder="如:3个月后复查肾功能" value={form.title}
          onChange={(e) => setForm({ ...form, title: e.target.value })} />
      </Field>
      <div className="grid grid-cols-2 gap-3">
        <Field label="类型">
          <select className={inputCls} value={form.action_type}
            onChange={(e) => setForm({ ...form, action_type: e.target.value })}>
            {Object.entries(TYPE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </Field>
        <Field label="截止日期">
          <input type="date" className={inputCls} value={form.due_at}
            onChange={(e) => setForm({ ...form, due_at: e.target.value })} />
        </Field>
      </div>
      <Field label="详细说明(可选)">
        <textarea className={inputCls} rows={2} value={form.instructions_text}
          onChange={(e) => setForm({ ...form, instructions_text: e.target.value })} />
      </Field>
      {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
      <div className="flex justify-end gap-2">
        <Button variant="ghost" onClick={onCancel}>取消</Button>
        <Button onClick={save} disabled={busy}>{busy ? "保存中…" : "保存"}</Button>
      </div>
    </div>
  );
}
