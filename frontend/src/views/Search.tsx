import { useState } from "react";
import { api, type Member } from "../api";
import { Badge, Button, Card, inputCls, PageHeader } from "../ui";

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

export default function Search({ members, defaultMemberId }: { members: Member[]; defaultMemberId?: string }) {
  const [q, setQ] = useState("");
  const [memberId, setMemberId] = useState(defaultMemberId ?? "");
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
    const sp = new URLSearchParams(params);
    if (dateFrom) sp.set("date_from", dateFrom);
    if (dateTo) sp.set("date_to", dateTo);
    if (hospital) sp.set("hospital", hospital);
    sp.set("keyword", q);
    setStructured(await api.get<Structured>(`/api/search/structured?${sp}`));
  }

  const s = structured ?? result?.structured;

  return (
    <div>
      <PageHeader title="统一搜索" desc="一个关键词,同时查结构化记录与单据全文" />

      <Card className="mb-5 p-4">
        <div className="flex flex-wrap items-center gap-2">
          <input
            className={inputCls + " min-w-60 flex-1"}
            placeholder="医院、药名、检查项目、关键词…"
            value={q}
            onChange={(e) => setQ(e.target.value)}
            onKeyDown={(e) => e.key === "Enter" && run()}
            autoFocus
          />
          <Button onClick={run}>搜索</Button>
        </div>
        <div className="mt-3 flex flex-wrap items-center gap-2 text-sm">
          <select className={inputCls + " !w-auto"} value={memberId} onChange={(e) => setMemberId(e.target.value)}>
            <option value="">全部成员(跨成员查找)</option>
            {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
          </select>
          <input type="date" className={inputCls + " !w-auto"} value={dateFrom}
            onChange={(e) => setDateFrom(e.target.value)} />
          <span className="text-xs text-ink-secondary">至</span>
          <input type="date" className={inputCls + " !w-auto"} value={dateTo}
            onChange={(e) => setDateTo(e.target.value)} />
          <input className={inputCls + " !w-auto"} placeholder="医院" value={hospital}
            onChange={(e) => setHospital(e.target.value)} />
        </div>
      </Card>

      {result && !result.fulltext.available && (
        <div className="mb-4 rounded-xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm text-amber-800">
          {result.fulltext.message}
        </div>
      )}

      {result && (
        <Card className="mb-4 p-5">
          <h2 className="mb-2 text-sm font-semibold">
            全文结果 <span className="text-xs font-normal text-ink-secondary">(归档后端 OCR)</span>
          </h2>
          {result.fulltext.items.length === 0 ? (
            <p className="text-sm text-ink-secondary">无全文命中。</p>
          ) : (
            <ul className="divide-y divide-line text-sm">
              {result.fulltext.items.map((d) => (
                <li key={d.archive_document_id} className="flex items-center gap-2 py-2">
                  <Badge tone="blue">单据</Badge>
                  <span>{d.title}</span>
                </li>
              ))}
            </ul>
          )}
        </Card>
      )}

      {s && (
        <div className="space-y-4">
          <Group title="就诊" items={s.encounters.map((e) =>
            `${e.encounter_date ?? "未定日期"} · ${e.hospital ?? ""} ${e.diagnosis_text ?? ""}`)} />
          <Group title="单据" items={s.documents.map((d) => d.title ?? "(无标题)")} />
          <Group title="指标记录" items={s.observations.map((o) =>
            `${o.observed_at?.slice(0, 10) ?? ""} ${o.value_numeric ?? o.value_text ?? ""} ${o.unit ?? ""}${o.is_confirmed ? "" : "(待确认)"}`)} />
          <Group title="待办" items={s.action_items.map((t) => `${t.title}(${t.status})`)} />
          <Group title="费用" items={s.expenses.map((x) =>
            `${x.total_amount_cents != null ? (x.total_amount_cents / 100).toFixed(2) + " 元" : "金额未定"} · ${x.reimbursement_status}${x.is_confirmed ? "" : "(待确认)"}`)} />
        </div>
      )}
    </div>
  );
}

function Group({ title, items }: { title: string; items: string[] }) {
  if (items.length === 0) return null;
  return (
    <Card className="p-5">
      <h2 className="mb-2 text-sm font-semibold">{title}({items.length})</h2>
      <ul className="divide-y divide-line text-sm">
        {items.map((t, i) => <li key={i} className="py-1.5">{t}</li>)}
      </ul>
    </Card>
  );
}
