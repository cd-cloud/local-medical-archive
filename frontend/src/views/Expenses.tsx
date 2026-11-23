import { useEffect, useState } from "react";
import { api, type Member } from "../api";

type Expense = {
  id: string; encounter_id: string | null; document_id: string | null;
  expense_date: string | null; total_amount_cents: number | null;
  self_pay_amount_cents: number | null; reimbursed_amount_cents: number | null;
  reimbursement_status: string; notes: string | null; is_confirmed: boolean;
  source_type: string;
};

type Summary = {
  group_by: string;
  groups: { key: string; count: number; total_cents: number; self_pay_cents: number; reimbursed_cents: number }[];
  note: string;
};

const REIMBURSE_LABELS: Record<string, string> = {
  not_submitted: "未提交", processing: "处理中", reimbursed: "已报销",
  partial: "部分报销", not_required: "无需报销",
};

const GROUP_LABELS: Record<string, string> = {
  month: "按月", year: "按年", hospital: "按医院", condition: "按疾病", encounter: "按就诊",
};

function yuan(cents: number | null): string {
  return cents == null ? "—" : `¥${(cents / 100).toFixed(2)}`;
}

/** 费用与报销:明细 + 汇总(仅已确认)+ 发票回链。 */
export default function Expenses({ members }: { members: Member[] }) {
  const [items, setItems] = useState<Expense[]>([]);
  const [summary, setSummary] = useState<Summary | null>(null);
  const [groupBy, setGroupBy] = useState("month");
  const [memberId, setMemberId] = useState("");
  const [reimbStatus, setReimbStatus] = useState("");
  const [showNew, setShowNew] = useState(false);

  async function refresh() {
    const p = new URLSearchParams();
    if (memberId) p.set("member_id", memberId);
    if (reimbStatus) p.set("reimbursement_status", reimbStatus);
    setItems(await api.get<Expense[]>(`/api/expenses?${p}`));
    const sp = new URLSearchParams({ group_by: groupBy });
    if (memberId) sp.set("member_id", memberId);
    setSummary(await api.get<Summary>(`/api/expenses/summary?${sp}`));
  }
  useEffect(() => { refresh(); }, [memberId, reimbStatus, groupBy]);

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center gap-2">
        <h2 className="text-lg font-semibold">费用与报销</h2>
        <span className="flex-1" />
        <select className="rounded border p-1 text-sm" value={memberId} onChange={(e) => setMemberId(e.target.value)}>
          <option value="">全部成员</option>
          {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
        </select>
        <select className="rounded border p-1 text-sm" value={reimbStatus} onChange={(e) => setReimbStatus(e.target.value)}>
          <option value="">全部报销状态</option>
          {Object.entries(REIMBURSE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
        <button className="rounded bg-blue-600 px-3 py-1 text-sm text-white" onClick={() => setShowNew(true)}>
          录入费用
        </button>
      </div>

      {summary && (
        <section className="rounded border bg-white p-4">
          <div className="flex items-center gap-2">
            <h3 className="font-semibold">汇总(仅已确认)</h3>
            <span className="flex-1" />
            {Object.entries(GROUP_LABELS).map(([k, v]) => (
              <button key={k}
                className={`rounded px-2 py-0.5 text-xs ${groupBy === k ? "bg-blue-600 text-white" : "bg-gray-100"}`}
                onClick={() => setGroupBy(k)}>{v}</button>
            ))}
          </div>
          <table className="mt-2 w-full text-sm">
            <thead>
              <tr className="text-left text-xs text-gray-500">
                <th>分组</th><th>笔数</th><th>总费用</th><th>自付</th><th>已报销</th>
              </tr>
            </thead>
            <tbody>
              {summary.groups.map((g) => (
                <tr key={g.key} className="border-t">
                  <td className="py-1">{g.key}</td>
                  <td>{g.count}</td>
                  <td>{yuan(g.total_cents)}</td>
                  <td>{yuan(g.self_pay_cents)}</td>
                  <td>{yuan(g.reimbursed_cents)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </section>
      )}

      <section className="rounded border bg-white p-4">
        <h3 className="font-semibold">明细({items.length})</h3>
        <table className="mt-2 w-full text-sm">
          <thead>
            <tr className="text-left text-xs text-gray-500">
              <th>日期</th><th>总费用</th><th>自付</th><th>报销状态</th><th>来源</th><th>发票</th>
            </tr>
          </thead>
          <tbody>
            {items.map((x) => (
              <tr key={x.id} className="border-t">
                <td className="py-1">{x.expense_date ?? "—"}</td>
                <td>{yuan(x.total_amount_cents)}{!x.is_confirmed && <span className="ml-1 text-xs text-amber-600">(待确认)</span>}</td>
                <td>{yuan(x.self_pay_amount_cents)}</td>
                <td>{REIMBURSE_LABELS[x.reimbursement_status] ?? x.reimbursement_status}</td>
                <td className="text-xs text-gray-500">{x.source_type === "manual" ? "手工" : x.source_type}</td>
                <td>
                  {x.document_id && (
                    <a className="text-blue-600 underline" target="_blank" rel="noreferrer"
                      href={`/api/documents/${x.document_id}/preview`}>查看</a>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </section>

      {showNew && (
        <NewExpense members={members} onClose={() => setShowNew(false)}
          onSaved={() => { setShowNew(false); refresh(); }} />
      )}
    </div>
  );
}

function NewExpense({ members, onClose, onSaved }: {
  members: Member[]; onClose: () => void; onSaved: () => void;
}) {
  const [encounters, setEncounters] = useState<{ id: string; label: string }[]>([]);
  const [form, setForm] = useState({
    encounter_id: "", expense_date: "", total: "", self_pay: "",
    reimbursement_status: "not_submitted", notes: "",
  });
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    api.get<{ id: string; encounter_date: string | null; hospital: string | null }[]>("/api/encounters")
      .then((list) => setEncounters(list.map((e) => ({
        id: e.id, label: `${e.encounter_date ?? "未定日期"} ${e.hospital ?? ""}`.trim(),
      }))));
  }, []);

  async function save() {
    try {
      await api.post("/api/expenses", {
        encounter_id: form.encounter_id || null,
        expense_date: form.expense_date || null,
        total_amount_cents: form.total ? Math.round(Number(form.total) * 100) : null,
        self_pay_amount_cents: form.self_pay ? Math.round(Number(form.self_pay) * 100) : null,
        reimbursement_status: form.reimbursement_status,
        notes: form.notes || null,
      });
      onSaved();
    } catch (e) {
      setError(e instanceof Error ? e.message : "保存失败");
    }
  }

  return (
    <div className="fixed inset-0 z-10 flex items-center justify-center bg-black/30 p-4">
      <div className="w-full max-w-md space-y-3 rounded bg-white p-5">
        <h3 className="font-semibold">录入费用</h3>
        <select className="w-full rounded border p-2 text-sm" value={form.encounter_id}
          onChange={(e) => setForm({ ...form, encounter_id: e.target.value })}>
          <option value="">关联就诊…</option>
          {encounters.map((e) => <option key={e.id} value={e.id}>{e.label}</option>)}
        </select>
        <input type="date" className="w-full rounded border p-2 text-sm" value={form.expense_date}
          onChange={(e) => setForm({ ...form, expense_date: e.target.value })} />
        <div className="flex gap-2">
          <input className="w-full rounded border p-2 text-sm" placeholder="总费用(元)"
            value={form.total} onChange={(e) => setForm({ ...form, total: e.target.value })} />
          <input className="w-full rounded border p-2 text-sm" placeholder="自付(元)"
            value={form.self_pay} onChange={(e) => setForm({ ...form, self_pay: e.target.value })} />
        </div>
        <select className="w-full rounded border p-2 text-sm" value={form.reimbursement_status}
          onChange={(e) => setForm({ ...form, reimbursement_status: e.target.value })}>
          {Object.entries(REIMBURSE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
        <textarea className="w-full rounded border p-2 text-sm" placeholder="备注(可选)"
          value={form.notes} onChange={(e) => setForm({ ...form, notes: e.target.value })} />
        {error && <p className="text-sm text-red-600">{error}</p>}
        <div className="flex justify-end gap-2">
          <button className="rounded border px-3 py-1 text-sm" onClick={onClose}>取消</button>
          <button className="rounded bg-blue-600 px-3 py-1 text-sm text-white" onClick={save}>保存</button>
        </div>
      </div>
    </div>
  );
}
