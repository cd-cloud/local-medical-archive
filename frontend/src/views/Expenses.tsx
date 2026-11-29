import { useEffect, useState } from "react";
import { api, errorMessage, type Member } from "../api";
import { Badge, Button, Card, ConfirmDialog, Field, inputCls, ListSkeleton, Modal, PageHeader, TableWrap, toast } from "../ui";

type Expense = {
  id: string; encounter_id: string | null; document_id: string | null;
  expense_date: string | null; total_amount_cents: number | null;
  self_pay_amount_cents: number | null; insurance_paid_amount_cents: number | null;
  reimbursed_amount_cents: number | null;
  reimbursement_status: string; notes: string | null; is_confirmed: boolean;
  source_type: string;
};

type Summary = {
  group_by: string;
  groups: {
    key: string; count: number; total_cents: number; self_pay_cents: number;
    insurance_paid_cents: number; reimbursed_cents: number;
  }[];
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
  const [editing, setEditing] = useState<Expense | null>(null);
  const [confirmDelete, setConfirmDelete] = useState<Expense | null>(null);
  const [loading, setLoading] = useState(true);

  async function refresh() {
    setLoading(true);
    try {
      const p = new URLSearchParams();
      if (memberId) p.set("member_id", memberId);
      if (reimbStatus) p.set("reimbursement_status", reimbStatus);
      setItems(await api.get<Expense[]>(`/api/expenses?${p}`));
      const sp = new URLSearchParams({ group_by: groupBy });
      if (memberId) sp.set("member_id", memberId);
      setSummary(await api.get<Summary>(`/api/expenses/summary?${sp}`));
    } catch (e) {
      toast(errorMessage(e, "加载费用失败"), "error");
    } finally {
      setLoading(false);
    }
  }
  useEffect(() => { refresh(); }, [memberId, reimbStatus, groupBy]);

  async function quickStatus(x: Expense, status: string) {
    try {
      await api.patch(`/api/expenses/${x.id}`, { reimbursement_status: status });
      toast("报销状态已更新");
      refresh();
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  async function confirmRemove() {
    if (!confirmDelete) return;
    const x = confirmDelete;
    setConfirmDelete(null);
    try {
      await api.delete(`/api/expenses/${x.id}`);
      toast("费用记录已删除");
      refresh();
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  return (
    <div>
      <PageHeader
        title={member ? `${member.display_name} 的费用与报销` : "费用与报销"}
        desc="汇总仅含已确认金额;点击报销状态可快速更新,点击「编辑」补录报销金额"
        actions={<Button onClick={() => setShowNew(true)}>录入费用</Button>}
      />

      <Card className="mb-4 flex flex-wrap items-center gap-3 p-4">
        <select aria-label="报销状态筛选" className={inputCls + " !w-auto"} value={reimbStatus} onChange={(e) => setReimbStatus(e.target.value)}>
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
          <TableWrap>
            <table className="w-full min-w-125 text-sm">
              <thead>
                <tr className="border-b border-line text-left text-xs text-ink-secondary">
                  <th className="py-1.5 font-medium">分组</th>
                  <th className="font-medium">笔数</th>
                  <th className="font-medium">总费用</th>
                  <th className="font-medium">自付</th>
                  <th className="font-medium">医保支付</th>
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
                    <td className="tnum">{yuan(g.insurance_paid_cents)}</td>
                    <td className="tnum">{yuan(g.reimbursed_cents)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableWrap>
        </Card>
      )}

      <Card className="p-5">
        <h2 className="mb-2 text-sm font-semibold">明细({items.length})</h2>
        {loading ? (
          <ListSkeleton rows={3} />
        ) : items.length === 0 ? (
          <p className="py-4 text-center text-sm text-ink-secondary">暂无费用记录。</p>
        ) : (
          <>
            {/* 手机窄屏卡片视图 */}
            <div className="space-y-2.5 sm:hidden">
              {items.map((x) => (
                <div key={x.id} className="rounded-xl border border-line p-3 text-sm">
                  <div className="flex items-center justify-between gap-2">
                    <span className="tnum text-xs text-ink-secondary">{x.expense_date ?? "未定日期"}</span>
                    <span className="tnum text-base font-semibold">
                      {yuan(x.total_amount_cents)}
                      {!x.is_confirmed && <Badge tone="amber">待确认</Badge>}
                    </span>
                  </div>
                  <div className="mt-1.5 flex flex-wrap gap-x-3 gap-y-1 text-xs text-ink-secondary">
                    <span>自付 {yuan(x.self_pay_amount_cents)}</span>
                    <span>医保 {yuan(x.insurance_paid_amount_cents)}</span>
                    <span>已报销 {yuan(x.reimbursed_amount_cents)}</span>
                  </div>
                  <div className="mt-2.5 flex flex-wrap items-center gap-2 border-t border-line pt-2">
                    <select aria-label={`更新${x.expense_date ?? ""}报销状态`}
                      className="rounded-md border border-line bg-surface px-1.5 py-1 text-xs"
                      value={x.reimbursement_status}
                      onChange={(e) => quickStatus(x, e.target.value)}>
                      {Object.entries(REIMBURSE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                    </select>
                    <span className="flex-1" />
                    {x.document_id && (
                      <a className="text-xs text-primary underline" target="_blank" rel="noreferrer"
                        href={`/api/documents/${x.document_id}/preview`}>发票</a>
                    )}
                    <button className="text-xs text-primary hover:underline" onClick={() => setEditing(x)}>编辑</button>
                    <button className="text-xs text-red-600 hover:underline" onClick={() => setConfirmDelete(x)}>删除</button>
                  </div>
                </div>
              ))}
            </div>

            {/* 桌面表格视图 */}
            <div className="hidden sm:block">
              <TableWrap>
                <table className="w-full min-w-190 text-sm">
                  <thead>
                    <tr className="border-b border-line text-left text-xs text-ink-secondary">
                      <th className="py-1.5 font-medium">日期</th>
                      <th className="font-medium">总费用</th>
                      <th className="font-medium">自付</th>
                      <th className="font-medium">医保支付</th>
                      <th className="font-medium">已报销</th>
                      <th className="font-medium">报销状态</th>
                      <th className="font-medium">发票</th>
                      <th className="font-medium">操作</th>
                    </tr>
                  </thead>
                  <tbody>
                    {items.map((x) => (
                      <tr key={x.id} className="border-b border-line last:border-0">
                        <td className="tnum whitespace-nowrap py-2">{x.expense_date ?? "—"}</td>
                        <td className="tnum whitespace-nowrap font-medium">
                          {yuan(x.total_amount_cents)}
                          {!x.is_confirmed && <Badge tone="amber">待确认</Badge>}
                        </td>
                        <td className="tnum whitespace-nowrap">{yuan(x.self_pay_amount_cents)}</td>
                        <td className="tnum whitespace-nowrap">{yuan(x.insurance_paid_amount_cents)}</td>
                        <td className="tnum whitespace-nowrap">{yuan(x.reimbursed_amount_cents)}</td>
                        <td>
                          <select aria-label={`更新${x.expense_date ?? ""}报销状态`}
                            className="rounded-md border border-line bg-surface px-1.5 py-1 text-xs"
                            value={x.reimbursement_status}
                            onChange={(e) => quickStatus(x, e.target.value)}>
                            {Object.entries(REIMBURSE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                          </select>
                        </td>
                        <td>
                          {x.document_id ? (
                            <a className="text-xs text-primary underline" target="_blank" rel="noreferrer"
                              href={`/api/documents/${x.document_id}/preview`}>查看</a>
                          ) : <span className="text-xs text-gray-400">—</span>}
                        </td>
                        <td className="whitespace-nowrap">
                          <button className="mr-2 text-xs text-primary hover:underline" onClick={() => setEditing(x)}>编辑</button>
                          <button className="text-xs text-red-600 hover:underline" onClick={() => setConfirmDelete(x)}>删除</button>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </TableWrap>
            </div>
          </>
        )}
      </Card>

      <ConfirmDialog
        open={confirmDelete !== null}
        title="删除费用记录"
        message={`确定删除 ${confirmDelete?.expense_date ?? ""} ${yuan(confirmDelete?.total_amount_cents ?? null)} 的这条费用记录吗?`}
        confirmLabel="确认删除"
        onConfirm={confirmRemove}
        onCancel={() => setConfirmDelete(null)}
      />

      {showNew && (
        <Modal title="录入费用(手工录入即确认)" onClose={() => setShowNew(false)}>
          <ExpenseForm memberId={memberId} onSaved={() => { setShowNew(false); refresh(); }}
            onCancel={() => setShowNew(false)} />
        </Modal>
      )}
      {editing && (
        <Modal title="编辑费用记录" onClose={() => setEditing(null)}>
          <ExpenseForm memberId={memberId} expense={editing}
            onSaved={() => { setEditing(null); refresh(); }}
            onCancel={() => setEditing(null)} />
        </Modal>
      )}
    </div>
  );
}

function ExpenseForm({ memberId, expense, onSaved, onCancel }: {
  memberId: string; expense?: Expense; onSaved: () => void; onCancel: () => void;
}) {
  const [encounters, setEncounters] = useState<{ id: string; label: string }[]>([]);
  const [form, setForm] = useState({
    encounter_id: expense?.encounter_id ?? "",
    expense_date: expense?.expense_date ?? "",
    total: expense?.total_amount_cents != null ? (expense.total_amount_cents / 100).toFixed(2) : "",
    self_pay: expense?.self_pay_amount_cents != null ? (expense.self_pay_amount_cents / 100).toFixed(2) : "",
    insurance: expense?.insurance_paid_amount_cents != null ? (expense.insurance_paid_amount_cents / 100).toFixed(2) : "",
    reimbursed: expense?.reimbursed_amount_cents != null ? (expense.reimbursed_amount_cents / 100).toFixed(2) : "",
    reimbursement_status: expense?.reimbursement_status ?? "not_submitted",
    notes: expense?.notes ?? "",
  });
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    const q = memberId ? `?member_id=${memberId}` : "";
    api.get<{ id: string; encounter_date: string | null; hospital: string | null }[]>(`/api/encounters${q}`)
      .then((list) => setEncounters(list.map((e) => ({
        id: e.id, label: `${e.encounter_date ?? "未定日期"} ${e.hospital ?? ""}`.trim(),
      }))))
      .catch(() => {});
  }, [memberId]);

  function parseYuan(v: string, label: string): number | null {
    if (!v.trim()) return null;
    const n = Number(v);
    if (!Number.isFinite(n) || n < 0) throw new Error(`${label}不是有效金额`);
    return Math.round(n * 100);
  }

  async function save() {
    if (!form.encounter_id) {
      setError("请选择关联就诊(费用需归属到就诊才能按成员汇总)");
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const payload = {
        encounter_id: form.encounter_id,
        expense_date: form.expense_date || null,
        total_amount_cents: parseYuan(form.total, "总费用"),
        self_pay_amount_cents: parseYuan(form.self_pay, "自付金额"),
        insurance_paid_amount_cents: parseYuan(form.insurance, "医保支付金额"),
        reimbursed_amount_cents: parseYuan(form.reimbursed, "已报销金额"),
        reimbursement_status: form.reimbursement_status,
        notes: form.notes || null,
      };
      if (expense) await api.patch(`/api/expenses/${expense.id}`, payload);
      else await api.post("/api/expenses", payload);
      toast(expense ? "费用记录已更新" : "费用已录入");
      onSaved();
    } catch (e) {
      setError(errorMessage(e, "保存失败"));
    } finally {
      setBusy(false);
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
          <input className={inputCls} inputMode="decimal" value={form.total}
            onChange={(e) => setForm({ ...form, total: e.target.value })} />
        </Field>
        <Field label="自付(元)">
          <input className={inputCls} inputMode="decimal" value={form.self_pay}
            onChange={(e) => setForm({ ...form, self_pay: e.target.value })} />
        </Field>
        <Field label="医保支付(元)">
          <input className={inputCls} inputMode="decimal" placeholder="医保统筹/个账已付" value={form.insurance}
            onChange={(e) => setForm({ ...form, insurance: e.target.value })} />
        </Field>
        <Field label="已报销(元)">
          <input className={inputCls} inputMode="decimal" placeholder="报销到账后填写" value={form.reimbursed}
            onChange={(e) => setForm({ ...form, reimbursed: e.target.value })} />
        </Field>
      </div>
      <Field label="备注(可选)">
        <textarea className={inputCls} rows={2} value={form.notes}
          onChange={(e) => setForm({ ...form, notes: e.target.value })} />
      </Field>
      {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
      <div className="flex justify-end gap-2">
        <Button variant="ghost" onClick={onCancel}>取消</Button>
        <Button onClick={save} disabled={busy}>{busy ? "保存中…" : "保存"}</Button>
      </div>
    </div>
  );
}
