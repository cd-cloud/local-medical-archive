import { useEffect, useState } from "react";
import { api, type Member } from "../api";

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

/** 待办中心:按状态/类型/成员筛选,完成/取消/编辑。 */
export default function Todos({ members }: { members: Member[] }) {
  const [items, setItems] = useState<Todo[]>([]);
  const [status, setStatus] = useState("pending");
  const [memberId, setMemberId] = useState("");
  const [type, setType] = useState("");
  const [showNew, setShowNew] = useState(false);

  async function refresh() {
    const p = new URLSearchParams();
    if (status) p.set("status", status);
    if (memberId) p.set("member_id", memberId);
    if (type) p.set("action_type", type);
    setItems(await api.get<Todo[]>(`/api/action-items?${p}`));
  }
  useEffect(() => { refresh(); }, [status, memberId, type]);

  async function complete(id: string) { await api.post(`/api/action-items/${id}/complete`); refresh(); }
  async function cancel(id: string) { await api.post(`/api/action-items/${id}/cancel`); refresh(); }

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center gap-2">
        <h2 className="text-lg font-semibold">待办中心</h2>
        <span className="flex-1" />
        <select className="rounded border p-1 text-sm" value={status} onChange={(e) => setStatus(e.target.value)}>
          <option value="">全部状态</option>
          <option value="pending">待处理</option>
          <option value="done">已完成</option>
          <option value="cancelled">已取消</option>
        </select>
        <select className="rounded border p-1 text-sm" value={type} onChange={(e) => setType(e.target.value)}>
          <option value="">全部类型</option>
          {Object.entries(TYPE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
        <select className="rounded border p-1 text-sm" value={memberId} onChange={(e) => setMemberId(e.target.value)}>
          <option value="">全部成员</option>
          {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
        </select>
        <button className="rounded bg-blue-600 px-3 py-1 text-sm text-white" onClick={() => setShowNew(true)}>
          新建待办
        </button>
      </div>

      {items.length === 0 && <p className="text-sm text-gray-500">没有符合条件的待办。</p>}
      <ul className="space-y-2">
        {items.map((t) => (
          <li key={t.id} className={`rounded border bg-white p-3 ${t.overdue ? "border-red-300" : ""}`}>
            <div className="flex items-center gap-2">
              <span className="rounded bg-gray-100 px-1.5 text-xs">{TYPE_LABELS[t.action_type] ?? t.action_type}</span>
              <span className="font-medium">{t.title}</span>
              {t.overdue && <span className="rounded bg-red-100 px-1.5 text-xs text-red-700">已逾期</span>}
              <span className="flex-1" />
              {t.status === "pending" && (
                <>
                  <button className="text-xs text-green-700 underline" onClick={() => complete(t.id)}>完成</button>
                  <button className="text-xs text-gray-500 underline" onClick={() => cancel(t.id)}>取消</button>
                </>
              )}
              {t.status === "done" && <span className="text-xs text-green-700">已完成</span>}
              {t.status === "cancelled" && <span className="text-xs text-gray-400">已取消</span>}
            </div>
            <div className="mt-1 text-xs text-gray-500">
              {t.due_at && <>截止 {t.due_at} · </>}
              {t.instructions_text && <>{t.instructions_text} · </>}
              {t.source_snippet && (
                <span>
                  来源:{t.source_snippet}
                  {t.source_document_id && (
                    <a className="ml-1 text-blue-600 underline" target="_blank" rel="noreferrer"
                      href={`/api/documents/${t.source_document_id}/preview`}>原件</a>
                  )}
                </span>
              )}
            </div>
          </li>
        ))}
      </ul>

      {showNew && (
        <NewTodo members={members} onClose={() => setShowNew(false)}
          onSaved={() => { setShowNew(false); refresh(); }} />
      )}
    </div>
  );
}

function NewTodo({ members, onClose, onSaved }: {
  members: Member[]; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({
    member_id: members[0]?.id ?? "", title: "", action_type: "followup",
    due_at: "", instructions_text: "",
  });
  const [error, setError] = useState<string | null>(null);

  async function save() {
    try {
      await api.post("/api/action-items", {
        ...form, due_at: form.due_at || null,
        instructions_text: form.instructions_text || null,
      });
      onSaved();
    } catch (e) {
      setError(e instanceof Error ? e.message : "保存失败");
    }
  }

  return (
    <div className="fixed inset-0 z-10 flex items-center justify-center bg-black/30 p-4">
      <div className="w-full max-w-md space-y-3 rounded bg-white p-5">
        <h3 className="font-semibold">新建待办</h3>
        <select className="w-full rounded border p-2 text-sm" value={form.member_id}
          onChange={(e) => setForm({ ...form, member_id: e.target.value })}>
          {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
        </select>
        <input className="w-full rounded border p-2 text-sm" placeholder="标题(如:3个月后复查肾功能)"
          value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} />
        <select className="w-full rounded border p-2 text-sm" value={form.action_type}
          onChange={(e) => setForm({ ...form, action_type: e.target.value })}>
          {Object.entries(TYPE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
        <input type="date" className="w-full rounded border p-2 text-sm" value={form.due_at}
          onChange={(e) => setForm({ ...form, due_at: e.target.value })} />
        <textarea className="w-full rounded border p-2 text-sm" placeholder="详细说明(可选)"
          value={form.instructions_text}
          onChange={(e) => setForm({ ...form, instructions_text: e.target.value })} />
        {error && <p className="text-sm text-red-600">{error}</p>}
        <div className="flex justify-end gap-2">
          <button className="rounded border px-3 py-1 text-sm" onClick={onClose}>取消</button>
          <button className="rounded bg-blue-600 px-3 py-1 text-sm text-white" onClick={save}>保存</button>
        </div>
      </div>
    </div>
  );
}
