import { useEffect, useState } from "react";
import { api, type Member } from "../api";
import { Badge, Button, Card, Field, inputCls, Modal, PageHeader } from "../ui";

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

export default function Expenses({ member }: { member: Member | null }) {
  const [items, setItems] = useState<Expense[]>([]);
  const [summary, setSummary] = useState<Summary | null>(null);
  const [groupBy, setGroupBy] = useState("month");
  const memberId = member?.id ?? "";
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
    <div>
      <PageHeader
        title={member ? `${member.display_name} 的费用与报销` : "费用与报销"}
        desc="汇总仅含已确认金额;明细与汇总可相互对照"
        actions={<Button onClick={() => setShowNew(true)}>录入费用</Button>}
      />

      <Card className="mb-4 flex flex-wrap items-center gap-3 p-4">

        <select className={inputCls + " !w-auto"} value={reimbStatus} onChange={(e) => setReimbStatus(e.target.value)}>
          <option value="">全部报销状态</option>
          {Object.entries(REIMBURSE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
      </Card>

      {summary && summary.groups.length > 0 && (
        <Card className="mb-5 p-5">
          <div className="mb-3 flex flex-wrap items-center gap-2">
            <h2 className="text-sm font-semibold">汇总</h2>
            <span className="flex-1" />
            {Object.entries(GROUP_LABELS).map(([k, v]) => (
              <button key={k}
                className={`rounded-lg px-2.5 py-1 text-xs font-medium ${
                  groupBy === k ? "bg-primary text-white" : "bg-gray-100 text-ink-secondary hover:bg-gray-200"}`}
                onClick={() => setGroupBy(k)}>{v}</button>
            ))}
          </div>
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b border-line text-left text-xs text-ink-secondary">
                <th className="py-1.5 font-medium">分组</th>
                <th className="font-medium">笔数</th>
                <th className="font-medium">总费用</th>
                <th className="font-medium">自付</th>
                <th className="font-medium">已报销</th>
              </tr>
            </thead>
            <tbody>
              {summary.groups.map((g) => (
                <tr key={g.key} className="border-b border-line last:border-0">
                  <td className="py-2">{g.key}</td>
                  <td className="tnum">{g.count}</td>
                  <td className="tnum font-medium">{yuan(g.total_cents)}</td>
                  <td className="tnum">{yuan(g.self_pay_cents)}</td>
                  <td className="tnum">{yuan(g.reimbursed_cents)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </Card>
      )}

      <Card className="p-5">
        <h2 className="mb-2 text-sm font-semibold">明细({items.length})</h2>
        {items.length === 0 ? (
          <p className="py-4 text-center text-sm text-ink-secondary">暂无费用记录。</p>
        ) : (
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b border-line text-left text-xs text-ink-secondary">
                <th className="py-1.5 font-medium">日期</th>
                <th className="font-medium">总费用</th>
                <th className="font-medium">自付</th>
                <th className="font-medium">报销状态</th>
                <th className="font-medium">来源</th>
                <th className="font-medium">发票</th>
              </tr>
            </thead>
            <tbody>
              {items.map((x) => (
                <tr key={x.id} className="border-b border-line last:border-0">
                  <td className="tnum py-2">{x.expense_date ?? "—"}</td>
                  <td className="tnum font-medium">
                    {yuan(x.total_amount_cents)}
                    {!x.is_confirmed && <Badge tone="amber">待确认</Badge>}
                  </td>
                  <td className="tnum">{yuan(x.self_pay_amount_cents)}</td>
                  <td>{REIMBURSE_LABELS[x.reimbursement_status] ?? x.reimbursement_status}</td>
                  <td className="text-xs text-ink-secondary">
                    {x.source_type === "manual" ? "手工" : x.source_type}
                  </td>
                  <td>
                    {x.document_id && (
                      <a className="text-xs text-primary underline" target="_blank" rel="noreferrer"
                        href={`/api/documents/${x.document_id}/preview`}>查看</a>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </Card>

      {showNew && (
        <Modal title="录入费用(手工录入即确认)" onClose={() => setShowNew(false)}>
          <NewExpenseForm onSaved={() => { setShowNew(false); refresh(); }}
            onCancel={() => setShowNew(false)} />
        </Modal>
      )}
    </div>
  );
}

function NewExpenseForm({ onSaved, onCancel }: { onSaved: () => void; onCancel: () => void }) {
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
    if (!form.encounter_id) {
      setError("请选择关联就诊(费用需归属到就诊才能按成员汇总)");
      return;
    }
    if (form.total && Number.isNaN(Number(form.total))) {
      setError("总费用不是有效数字");
      return;
    }
    if (form.self_pay && Number.isNaN(Number(form.self_pay))) {
      setError("自付金额不是有效数字");
      return;
    }
    try {
      await api.post("/api/expenses", {
        encounter_id: form.encounter_id,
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
    <div className="space-y-3">
      <Field label="关联就诊(必选)">
        <select className={inputCls} value={form.encounter_id}
          onChange={(e) => setForm({ ...form, encounter_id: e.target.value })}>
          <option value="">选择就诊…</option>
          {encounters.map((e) => <option key={e.id} value={e.id}>{e.label}</option>)}
        </select>
      </Field>
      <div className="grid grid-cols-2 gap-3">
        <Field label="费用日期">
          <input type="date" className={inputCls} value={form.expense_date}
            onChange={(e) => setForm({ ...form, expense_date: e.target.value })} />
        </Field>
        <Field label="报销状态">
          <select className={inputCls} value={form.reimbursement_status}
            onChange={(e) => setForm({ ...form, reimbursement_status: e.target.value })}>
            {Object.entries(REIMBURSE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </Field>
        <Field label="总费用(元)">
          <input className={inputCls} value={form.total}
            onChange={(e) => setForm({ ...form, total: e.target.value })} />
        </Field>
        <Field label="自付(元)">
          <input className={inputCls} value={form.self_pay}
            onChange={(e) => setForm({ ...form, self_pay: e.target.value })} />
        </Field>
      </div>
      <Field label="备注(可选)">
        <textarea className={inputCls} rows={2} value={form.notes}
          onChange={(e) => setForm({ ...form, notes: e.target.value })} />
      </Field>
      {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
      <div className="flex justify-end gap-2">
        <Button variant="ghost" onClick={onCancel}>取消</Button>
        <Button onClick={save}>保存</Button>
      </div>
    </div>
  );
}
