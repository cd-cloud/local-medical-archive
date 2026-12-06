import { useCallback, useEffect, useState } from "react";
import { api, errorMessage, type Medication, type Member } from "../api";
import { navigate } from "../router";
import { Badge, Button, EmptyState, Modal, Spinner, toast } from "../ui";

type Observation = {
  id: string; indicator_id: string; encounter_id: string | null; document_id: string | null;
  observed_at: string | null; value_numeric: number | null; value_text: string | null;
  unit: string | null; source_snippet: string | null; source_type: string;
};
type ConditionPending = {
  pending_encounter_links: {
    id: string; encounter_id: string; condition_id: string; condition_name: string | null;
    target_label: string; source_snippet: string | null;
  }[];
  pending_document_links: {
    id: string; document_id: string; condition_id: string; condition_name: string | null;
    target_label: string; source_snippet: string | null;
  }[];
};
type Expense = {
  id: string; encounter_id: string | null; document_id: string | null;
  expense_date: string | null; total_amount_cents: number | null;
  self_pay_amount_cents: number | null; source_snippet: string | null;
};

export default function PendingReview({ member, onClose, onChanged }: {
  member: Member | null; onClose: () => void; onChanged: () => void;
}) {
  const [obs, setObs] = useState<Observation[]>([]);
  const [indNames, setIndNames] = useState<Record<string, string>>({});
  const [conds, setConds] = useState<ConditionPending | null>(null);
  const [expenses, setExpenses] = useState<Expense[]>([]);
  const [medications, setMedications] = useState<Medication[]>([]);
  const [loading, setLoading] = useState(true);
  const memberId = member?.id ?? "";

  const refresh = useCallback(async () => {
    setLoading(true);
    try {
      const q = memberId ? `?member_id=${encodeURIComponent(memberId)}` : "";
      const [o, inds, c, x, meds] = await Promise.all([
        api.get<Observation[]>(`/api/observations/pending${q}`),
        api.get<{ id: string; canonical_name: string }[]>("/api/indicators"),
        api.get<ConditionPending>(`/api/conditions/filters/unconfirmed${q}`),
        api.get<Expense[]>(`/api/expenses${q ? `${q}&` : "?"}confirmed=false`),
        api.get<Medication[]>(`/api/medications${q ? `${q}&` : "?"}confirmed=false`),
      ]);
      setObs(o);
      setIndNames(Object.fromEntries(inds.map((i) => [i.id, i.canonical_name])));
      setConds(c);
      setExpenses(x);
      setMedications(meds);
    } catch (e) {
      toast(errorMessage(e, "加载待确认记录失败"), "error");
    } finally {
      setLoading(false);
    }
  }, [memberId]);

  useEffect(() => { refresh(); }, [refresh]);

  async function run(action: () => Promise<unknown>, okMsg: string) {
    try {
      await action();
      toast(okMsg);
      await refresh();
      onChanged();
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  const encLinks = conds?.pending_encounter_links ?? [];
  const docLinks = conds?.pending_document_links ?? [];
  const total = obs.length + encLinks.length + docLinks.length + expenses.length + medications.length;

  return (
    <Modal title={`待确认记录(${total})`} onClose={onClose} size="wide">
      <p className="mb-4 text-xs text-ink-secondary">
        以下候选尚未计入正式档案与汇总。核对无误后点击「确认」，误识别记录可删除。
      </p>
      {loading ? <Spinner /> : total === 0 ? (
        <EmptyState title="没有待确认的记录" hint="在收件箱对单据执行「分析」并逐条确认候选后,数据会自动进入正式档案。" />
      ) : (
        <div className="space-y-5 text-sm">
          {obs.length > 0 && (
            <section>
              <h3 className="mb-2 text-xs font-semibold text-ink-secondary">待确认指标({obs.length})</h3>
              <ul className="divide-y divide-line rounded-xl border border-line">
                {obs.map((o) => (
                  <li key={o.id} className="flex flex-wrap items-center gap-2 px-3 py-2.5">
                    <Badge tone="blue">指标</Badge>
                    <span className="font-medium">{indNames[o.indicator_id] ?? "未知指标"}</span>
                    <span className="tnum">{o.value_numeric ?? o.value_text} {o.unit ?? ""}</span>
                    <span className="text-xs text-ink-secondary">{o.observed_at?.slice(0, 10)}</span>
                    {o.encounter_id && (
                      <button className="text-xs text-primary underline"
                        onClick={() => { onClose(); navigate("encounter", o.encounter_id!); }}>
                        查看就诊
                      </button>
                    )}
                    <span className="flex-1" />
                    <Button variant="subtle" className="!px-2 !py-1 text-xs"
                      onClick={() => run(() => api.post(`/api/observations/${o.id}/confirm`), "指标已确认")}>
                      确认
                    </Button>
                    <Button variant="danger" className="!px-2 !py-1 text-xs"
                      onClick={() => run(() => api.delete(`/api/observations/${o.id}`), "已删除")}>
                      删除
                    </Button>
                  </li>
                ))}
              </ul>
            </section>
          )}

          {(encLinks.length > 0 || docLinks.length > 0) && (
            <section>
              <h3 className="mb-2 text-xs font-semibold text-ink-secondary">
                待确认疾病关联({encLinks.length + docLinks.length})
              </h3>
              <ul className="divide-y divide-line rounded-xl border border-line">
                {encLinks.map((l) => (
                  <li key={l.id} className="flex flex-wrap items-center gap-2 px-3 py-2.5">
                    <Badge tone="teal">就诊关联</Badge>
                    <span className="font-medium">{l.condition_name}</span>
                    <span className="text-xs text-ink-secondary">← {l.target_label}</span>
                    <span className="flex-1" />
                    <Button variant="subtle" className="!px-2 !py-1 text-xs"
                      onClick={() => run(() => api.post(
                        `/api/conditions/links/${l.id}/confirm?target=encounter`), "关联已确认")}>
                      确认
                    </Button>
                    <Button variant="danger" className="!px-2 !py-1 text-xs"
                      onClick={() => run(() => api.delete(
                        `/api/conditions/links/${l.id}?target=encounter`), "已解除关联")}>
                      解除
                    </Button>
                  </li>
                ))}
                {docLinks.map((l) => (
                  <li key={l.id} className="flex flex-wrap items-center gap-2 px-3 py-2.5">
                    <Badge tone="teal">单据关联</Badge>
                    <span className="font-medium">{l.condition_name}</span>
                    <span className="text-xs text-ink-secondary">← {l.target_label}</span>
                    <span className="flex-1" />
                    <Button variant="subtle" className="!px-2 !py-1 text-xs"
                      onClick={() => run(() => api.post(
                        `/api/conditions/links/${l.id}/confirm?target=document`), "关联已确认")}>
                      确认
                    </Button>
                    <Button variant="danger" className="!px-2 !py-1 text-xs"
                      onClick={() => run(() => api.delete(
                        `/api/conditions/links/${l.id}?target=document`), "已解除关联")}>
                      解除
                    </Button>
                  </li>
                ))}
              </ul>
            </section>
          )}

          {expenses.length > 0 && (
            <section>
              <h3 className="mb-2 text-xs font-semibold text-ink-secondary">待确认费用({expenses.length})</h3>
              <ul className="divide-y divide-line rounded-xl border border-line">
                {expenses.map((x) => (
                  <li key={x.id} className="flex flex-wrap items-center gap-2 px-3 py-2.5">
                    <Badge tone="amber">费用</Badge>
                    <span className="tnum font-medium">
                      {x.total_amount_cents != null ? `¥${(x.total_amount_cents / 100).toFixed(2)}` : "金额未定"}
                    </span>
                    <span className="text-xs text-ink-secondary">{x.expense_date ?? "未定日期"}</span>
                    <span className="flex-1" />
                    <Button variant="subtle" className="!px-2 !py-1 text-xs"
                      onClick={() => run(() => api.post(`/api/expenses/${x.id}/confirm`), "费用已确认")}>
                      确认
                    </Button>
                    <Button variant="danger" className="!px-2 !py-1 text-xs"
                      onClick={() => run(() => api.delete(`/api/expenses/${x.id}`), "已删除")}>
                      删除
                    </Button>
                  </li>
                ))}
              </ul>
            </section>
          )}

          {medications.length > 0 && (
            <section>
              <h3 className="mb-2 text-xs font-semibold text-ink-secondary">待确认用药({medications.length})</h3>
              <ul className="divide-y divide-line rounded-xl border border-line">
                {medications.map((m) => (
                  <li key={m.id} className="flex flex-wrap items-center gap-2 px-3 py-2.5">
                    <Badge tone="teal">用药</Badge>
                    <span className="font-medium">{m.drug_name}</span>
                    <span className="text-xs text-ink-secondary">
                      {[m.dosage, m.frequency].filter(Boolean).join(" · ") || "未填写用法"}
                    </span>
                    {m.encounter_id && (
                      <button className="text-xs text-primary underline"
                        onClick={() => { onClose(); navigate("encounter", m.encounter_id!); }}>
                        查看就诊
                      </button>
                    )}
                    <span className="flex-1" />
                    <Button variant="subtle" className="!px-2 !py-1 text-xs"
                      onClick={() => run(() => api.post(`/api/medications/${m.id}/confirm`), "用药已确认")}>
                      确认
                    </Button>
                    <Button variant="danger" className="!px-2 !py-1 text-xs"
                      onClick={() => run(() => api.delete(`/api/medications/${m.id}`), "已删除")}>
                      删除
                    </Button>
                  </li>
                ))}
              </ul>
            </section>
          )}
        </div>
      )}
    </Modal>
  );
}
