import { useState } from "react";
import { api, type Member } from "../api";

type Structured = {
  encounters: { id: string; encounter_date: string | null; hospital: string | null; diagnosis_text: string | null }[];
  documents: { id: string; title: string | null; document_type: string | null }[];
  observations: { id: string; observed_at: string | null; value_numeric: number | null; value_text: string | null; unit: string | null; is_confirmed: boolean }[];
  action_items: { id: string; title: string; status: string; due_at: string | null }[];
  expenses: { id: string; total_amount_cents: number | null; reimbursement_status: string; is_confirmed: boolean }[];
};

type Unified = {
  keyword: string;
  structured: Structured;
  fulltext: { available: boolean; items: { archive_document_id: string; title: string | null }[]; message?: string };
};

/** 统一搜索:一个关键词,结构化与全文分组展示 + 组合筛选。 */
export default function Search({ members }: { members: Member[] }) {
  const [q, setQ] = useState("");
  const [memberId, setMemberId] = useState("");
  const [dateFrom, setDateFrom] = useState("");
  const [dateTo, setDateTo] = useState("");
  const [hospital, setHospital] = useState("");
  const [result, setResult] = useState<Unified | null>(null);
  const [structured, setStructured] = useState<Structured | null>(null);

  async function run() {
    const params = new URLSearchParams();
    if (q) params.set("q", q);
    if (memberId) params.set("member_id", memberId);
    const r = await api.get<Unified>(`/api/search?${params}`);
    setResult(r);
    // 组合筛选(结构化)
    const sp = new URLSearchParams(params);
    if (dateFrom) sp.set("date_from", dateFrom);
    if (dateTo) sp.set("date_to", dateTo);
    if (hospital) sp.set("hospital", hospital);
    sp.set("keyword", q);
    setStructured(await api.get<Structured>(`/api/search/structured?${sp}`));
  }

  const s = structured ?? result?.structured;

  return (
    <div className="space-y-4">
      <h2 className="text-lg font-semibold">统一搜索</h2>
      <div className="flex flex-wrap gap-2">
        <input className="min-w-60 flex-1 rounded border p-2 text-sm"
          placeholder="医院、药名、检查项目、关键词…"
          value={q} onChange={(e) => setQ(e.target.value)}
          onKeyDown={(e) => e.key === "Enter" && run()} />
        <select className="rounded border p-2 text-sm" value={memberId}
          onChange={(e) => setMemberId(e.target.value)}>
          <option value="">全部成员</option>
          {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
        </select>
        <input type="date" className="rounded border p-2 text-sm" value={dateFrom}
          onChange={(e) => setDateFrom(e.target.value)} />
        <input type="date" className="rounded border p-2 text-sm" value={dateTo}
          onChange={(e) => setDateTo(e.target.value)} />
        <input className="rounded border p-2 text-sm" placeholder="医院" value={hospital}
          onChange={(e) => setHospital(e.target.value)} />
        <button className="rounded bg-blue-600 px-4 py-1 text-sm text-white" onClick={run}>搜索</button>
      </div>

      {result && !result.fulltext.available && (
        <p className="rounded bg-amber-50 p-3 text-sm text-amber-800">{result.fulltext.message}</p>
      )}

      {result && (
        <section className="rounded border bg-white p-4">
          <h3 className="font-semibold">全文结果(归档后端)</h3>
          {result.fulltext.items.length === 0 ? (
            <p className="mt-1 text-sm text-gray-500">无全文命中。</p>
          ) : (
            <ul className="mt-1 text-sm">
              {result.fulltext.items.map((d) => (
                <li key={d.archive_document_id} className="py-1">
                  <span className="mr-1 rounded bg-gray-100 px-1 text-xs">单据</span>
                  {d.title}
                </li>
              ))}
            </ul>
          )}
        </section>
      )}

      {s && (
        <div className="space-y-3">
          <Section title="就诊" items={s.encounters.map((e) =>
            `${e.encounter_date ?? "未定日期"} · ${e.hospital ?? ""} ${e.diagnosis_text ?? ""}`)} />
          <Section title="单据" items={s.documents.map((d) => d.title ?? "(无标题)")} />
          <Section title="指标记录" items={s.observations.map((o) =>
            `${o.observed_at?.slice(0, 10) ?? ""} ${o.value_numeric ?? o.value_text ?? ""} ${o.unit ?? ""}${o.is_confirmed ? "" : "(待确认)"}`)} />
          <Section title="待办" items={s.action_items.map((t) => `${t.title}(${t.status})`)} />
          <Section title="费用" items={s.expenses.map((x) =>
            `${x.total_amount_cents != null ? (x.total_amount_cents / 100).toFixed(2) + " 元" : "金额未定"} · ${x.reimbursement_status}${x.is_confirmed ? "" : "(待确认)"}`)} />
        </div>
      )}
    </div>
  );
}

function Section({ title, items }: { title: string; items: string[] }) {
  if (items.length === 0) return null;
  return (
    <section className="rounded border bg-white p-4">
      <h3 className="font-semibold">{title}({items.length})</h3>
      <ul className="mt-1 text-sm">
        {items.map((t, i) => <li key={i} className="py-0.5">{t}</li>)}
      </ul>
    </section>
  );
}
