import { useEffect, useState } from "react";
import { api, type Member } from "../api";
import { Badge, Button, Card, EmptyState, Field, inputCls, Modal, PageHeader } from "../ui";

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

  return (
    <div>
      <PageHeader
        title="待办中心"
        desc="复诊、检查、报销等事项;逾期会标红"
        actions={<Button onClick={() => setShowNew(true)}>新建待办</Button>}
      />

      <Card className="mb-4 flex flex-wrap items-center gap-3 p-4">
        <select className={inputCls + " !w-auto"} value={status} onChange={(e) => setStatus(e.target.value)}>
          <option value="">全部状态</option>
          <option value="pending">待处理</option>
          <option value="done">已完成</option>
          <option value="cancelled">已取消</option>
        </select>
        <select className={inputCls + " !w-auto"} value={type} onChange={(e) => setType(e.target.value)}>
          <option value="">全部类型</option>
          {Object.entries(TYPE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
        <select className={inputCls + " !w-auto"} value={memberId} onChange={(e) => setMemberId(e.target.value)}>
          <option value="">全部成员</option>
          {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
        </select>
      </Card>

      {items.length === 0 ? (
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
                      onClick={async () => { await api.post(`/api/action-items/${t.id}/complete`); refresh(); }}>
                      完成
                    </Button>
                    <Button variant="ghost" className="!px-2 !py-1 text-xs"
                      onClick={async () => { await api.post(`/api/action-items/${t.id}/cancel`); refresh(); }}>
                      取消
                    </Button>
                  </>
                ) : (
                  <Badge tone={t.status === "done" ? "green" : "gray"}>
                    {t.status === "done" ? "已完成" : "已取消"}
                  </Badge>
                )}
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
          <NewTodoForm members={members} onSaved={() => { setShowNew(false); refresh(); }}
            onCancel={() => setShowNew(false)} />
        </Modal>
      )}
    </div>
  );
}

function NewTodoForm({ members, onSaved, onCancel }: {
  members: Member[]; onSaved: () => void; onCancel: () => void;
}) {
  const [form, setForm] = useState({
    member_id: members[0]?.id ?? "", title: "", action_type: "followup",
    due_at: "", instructions_text: "",
  });
  const [error, setError] = useState<string | null>(null);

  return (
    <div className="space-y-3">
      <Field label="成员">
        <select className={inputCls} value={form.member_id}
          onChange={(e) => setForm({ ...form, member_id: e.target.value })}>
          {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
        </select>
      </Field>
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
        <Button onClick={async () => {
          try {
            await api.post("/api/action-items", {
              ...form, due_at: form.due_at || null,
              instructions_text: form.instructions_text || null,
            });
            onSaved();
          } catch (e) {
            setError(e instanceof Error ? e.message : "保存失败");
          }
        }}>保存</Button>
      </div>
    </div>
  );
}
