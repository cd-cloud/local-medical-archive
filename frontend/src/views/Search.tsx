import { useEffect, useState } from "react";
import { api, DOC_TYPE_LABELS, errorMessage, type Member } from "../api";
import { navigate } from "../router";
import { Badge, Button, Card, inputCls, PageHeader, toast } from "../ui";

type Structured = {
  encounters: { id: string; encounter_date: string | null; hospital: string | null; diagnosis_text: string | null }[];
  documents: { id: string; title: string | null; document_type: string | null; encounter_id: string | null }[];
  observations: {
    id: string; indicator_id: string; indicator_name: string | null;
    encounter_id: string | null; document_id: string | null;
    observed_at: string | null; value_numeric: number | null; value_text: string | null;
    unit: string | null; is_confirmed: boolean;
  }[];
  action_items: { id: string; title: string; status: string; due_at: string | null; encounter_id: string | null }[];
  expenses: {
    id: string; total_amount_cents: number | null; reimbursement_status: string;
    is_confirmed: boolean; encounter_id: string | null; document_id: string | null;
    expense_date: string | null;
  }[];
  medications?: {
    id: string; drug_name: string; dosage: string | null; frequency: string | null;
    is_active: boolean; encounter_id: string | null; document_id: string | null; start_date: string | null;
  }[];
};

type FulltextItem = {
  archive_document_id: string; title: string | null; document_date: string | null;
  local_document_id: string | null; encounter_id?: string | null;
};

type Unified = {
  keyword: string;
  structured: Structured;
  fulltext: { available: boolean; items: FulltextItem[]; message?: string };
};

function openPreview(docId: string) {
  window.open(`/api/documents/${docId}/preview`, "_blank", "noopener,noreferrer");
}

export default function Search({ members, defaultMemberId }: { members: Member[]; defaultMemberId?: string }) {
  const [q, setQ] = useState("");
  const [memberId, setMemberId] = useState(defaultMemberId ?? "");
  const [dateFrom, setDateFrom] = useState("");
  const [dateTo, setDateTo] = useState("");
  const [hospital, setHospital] = useState("");
  const [docType, setDocType] = useState("");
  const [conditionId, setConditionId] = useState("");
  const [conditions, setConditions] = useState<{ id: string; name: string }[]>([]);
  const [result, setResult] = useState<Unified | null>(null);
  const [searching, setSearching] = useState(false);

  useEffect(() => { setMemberId(defaultMemberId ?? ""); }, [defaultMemberId]);
  useEffect(() => {
    api.get<{ id: string; name: string }[]>("/api/conditions").then(setConditions).catch(() => {});
  }, []);

  async function run() {
    setSearching(true);
    try {
      const params = new URLSearchParams();
      if (q) params.set("q", q);
      if (memberId) params.set("member_id", memberId);
      if (dateFrom) params.set("date_from", dateFrom);
      if (dateTo) params.set("date_to", dateTo);
      if (hospital) params.set("hospital", hospital);
      if (docType) params.set("document_type", docType);
      if (conditionId) params.set("condition_id", conditionId);
      setResult(await api.get<Unified>(`/api/search?${params}`));
    } catch (e) {
      toast(errorMessage(e, "搜索失败"), "error");
    } finally {
      setSearching(false);
    }
  }

  const s = result?.structured;

  return (
    <div>
      <PageHeader title="统一搜索" desc="一个关键词,同时查结构化记录与单据全文;点击结果直达详情或原件" />

      <Card className="mb-5 p-4">
        <div className="flex flex-wrap items-center gap-2">
          <input
            className={inputCls + " min-w-0 flex-1 sm:min-w-60"}
            placeholder="医院、药名、检查项目、关键词…"
            value={q}
            onChange={(e) => setQ(e.target.value)}
            onKeyDown={(e) => e.key === "Enter" && run()}
            autoFocus
          />
          <Button onClick={run} disabled={searching}>{searching ? "搜索中…" : "搜索"}</Button>
        </div>
        <div className="mt-3 flex flex-wrap items-center gap-2 text-sm">
          <select className={inputCls + " !w-auto"} value={memberId} onChange={(e) => setMemberId(e.target.value)}>
            <option value="">全部成员(跨成员查找)</option>
            {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
          </select>
          <input type="date" aria-label="开始日期" className={inputCls + " !w-auto"} value={dateFrom}
            onChange={(e) => setDateFrom(e.target.value)} />
          <span className="text-xs text-ink-secondary">至</span>
          <input type="date" aria-label="结束日期" className={inputCls + " !w-auto"} value={dateTo}
            onChange={(e) => setDateTo(e.target.value)} />
          <input className={inputCls + " !w-auto"} placeholder="医院" value={hospital}
            onChange={(e) => setHospital(e.target.value)} />
          <select aria-label="单据类型筛选" className={inputCls + " !w-auto"} value={docType}
            onChange={(e) => setDocType(e.target.value)}>
            <option value="">全部单据类型</option>
            {Object.entries(DOC_TYPE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
          {conditions.length > 0 && (
            <select aria-label="疾病筛选" className={inputCls + " !w-auto"} value={conditionId}
              onChange={(e) => setConditionId(e.target.value)}>
              <option value="">全部疾病</option>
              {conditions.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          )}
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
            全文结果({result.fulltext.items.length})
            <span className="ml-1 text-xs font-normal text-ink-secondary">归档后端 OCR</span>
          </h2>
          {result.fulltext.items.length === 0 ? (
            <p className="text-sm text-ink-secondary">无全文命中。</p>
          ) : (
            <ul className="divide-y divide-line text-sm">
              {result.fulltext.items.map((d) => (
                <li key={d.archive_document_id} className="flex items-center gap-2 py-2">
                  {d.local_document_id ? (
                    <>
                      <button className="flex flex-1 items-center gap-2 text-left hover:text-primary"
                        onClick={() => openPreview(d.local_document_id!)}>
                        <Badge tone="blue">单据</Badge>
                        <span className="flex-1 truncate">{d.title}</span>
                        <span className="text-xs text-ink-secondary">{d.document_date?.slice(0, 10) ?? ""}</span>
                        <span className="text-xs text-primary">查看原件 →</span>
                      </button>
                      {d.encounter_id && (
                        <button className="shrink-0 text-xs text-ink-secondary underline hover:text-primary"
                          onClick={() => navigate("encounter", d.encounter_id!)}>所属就诊</button>
                      )}
                    </>
                  ) : (
                    <div className="flex items-center gap-2 text-ink-secondary">
                      <Badge tone="gray">未关联</Badge>
                      <span>{d.title}</span>
                    </div>
                  )}
                </li>
              ))}
            </ul>
          )}
        </Card>
      )}

      {s && (
        <div className="space-y-4">
          <ResultGroup title="就诊" count={s.encounters.length}>
            {s.encounters.map((e) => (
              <li key={e.id}>
                <button className="flex w-full items-center gap-2 py-2 text-left hover:text-primary"
                  onClick={() => navigate("encounter", e.id)}>
                  <span className="tnum text-xs text-ink-secondary">{e.encounter_date ?? "未定日期"}</span>
                  <span>{e.hospital ?? "未知医院"}</span>
                  {e.diagnosis_text && <span className="truncate text-xs text-ink-secondary">— {e.diagnosis_text}</span>}
                  <span className="ml-auto shrink-0 text-xs text-primary">详情 →</span>
                </button>
              </li>
            ))}
          </ResultGroup>

          <ResultGroup title="单据" count={s.documents.length}>
            {s.documents.map((d) => (
              <li key={d.id} className="flex items-center gap-2 py-2">
                <button className="flex flex-1 items-center gap-2 text-left hover:text-primary"
                  onClick={() => openPreview(d.id)}>
                  {d.document_type && <Badge tone="gray">{DOC_TYPE_LABELS[d.document_type] ?? d.document_type}</Badge>}
                  <span className="truncate">{d.title ?? "(无标题)"}</span>
                  <span className="ml-auto shrink-0 text-xs text-primary">预览 →</span>
                </button>
                {d.encounter_id && (
                  <button className="shrink-0 text-xs text-ink-secondary underline hover:text-primary"
                    onClick={() => navigate("encounter", d.encounter_id!)}>所属就诊</button>
                )}
              </li>
            ))}
          </ResultGroup>

          <ResultGroup title="指标记录" count={s.observations.length}>
            {s.observations.map((o) => (
              <li key={o.id}>
                <button className="flex w-full items-center gap-2 py-2 text-left hover:text-primary"
                  onClick={() => o.encounter_id
                    ? navigate("encounter", o.encounter_id)
                    : o.document_id
                      ? openPreview(o.document_id)
                      : navigate("indicators")}>
                  <span className="tnum text-xs text-ink-secondary">{o.observed_at?.slice(0, 10) ?? ""}</span>
                  <span>{o.indicator_name ?? "指标"}</span>
                  <span className="tnum font-medium">{o.value_numeric ?? o.value_text ?? ""} {o.unit ?? ""}</span>
                  {!o.is_confirmed && <Badge tone="amber">待确认</Badge>}
                  <span className="ml-auto text-xs text-primary">{o.encounter_id ? "就诊 →" : o.document_id ? "原件 →" : "指标 →"}</span>
                </button>
              </li>
            ))}
          </ResultGroup>

          <ResultGroup title="待办" count={s.action_items.length}>
            {s.action_items.map((t) => (
              <li key={t.id}>
                <button className="flex w-full items-center gap-2 py-2 text-left hover:text-primary"
                  onClick={() => t.encounter_id ? navigate("encounter", t.encounter_id) : navigate("todos")}>
                  <Badge tone={t.status === "done" ? "green" : "blue"}>
                    {t.status === "done" ? "已完成" : t.status === "cancelled" ? "已取消" : "待处理"}
                  </Badge>
                  <span className="truncate">{t.title}</span>
                  {t.due_at && <span className="tnum ml-auto text-xs text-ink-secondary">{t.due_at}</span>}
                </button>
              </li>
            ))}
          </ResultGroup>

          <ResultGroup title="费用" count={s.expenses.length}>
            {s.expenses.map((x) => (
              <li key={x.id}>
                <button className="flex w-full items-center gap-2 py-2 text-left hover:text-primary"
                  onClick={() => x.encounter_id ? navigate("encounter", x.encounter_id) : navigate("expenses")}>
                  <span className="tnum text-xs text-ink-secondary">{x.expense_date ?? ""}</span>
                  <span className="tnum font-medium">
                    {x.total_amount_cents != null ? `¥${(x.total_amount_cents / 100).toFixed(2)}` : "金额未定"}
                  </span>
                  {!x.is_confirmed && <Badge tone="amber">待确认</Badge>}
                  <span className="ml-auto text-xs text-primary">{x.encounter_id ? "就诊 →" : "费用 →"}</span>
                </button>
              </li>
            ))}
          </ResultGroup>

          <ResultGroup title="用药记录" count={s.medications?.length ?? 0}>
            {(s.medications ?? []).map((m) => (
              <li key={m.id}>
                <button className="flex w-full items-center gap-2 py-2 text-left hover:text-primary"
                  onClick={() => m.encounter_id
                    ? navigate("encounter", m.encounter_id)
                    : m.document_id
                      ? openPreview(m.document_id!)
                      : navigate("encounters")}>
                  <span className="font-medium">{m.drug_name}</span>
                  {!m.is_active && <Badge tone="gray">已停药</Badge>}
                  <span className="truncate text-xs text-ink-secondary">
                    {[m.dosage, m.frequency].filter(Boolean).join(" · ")}
                  </span>
                  <span className="ml-auto text-xs text-primary">{m.encounter_id ? "就诊 →" : m.document_id ? "原件 →" : "时间线 →"}</span>
                </button>
              </li>
            ))}
          </ResultGroup>
        </div>
      )}
    </div>
  );
}

function ResultGroup({ title, count, children }: { title: string; count: number; children: React.ReactNode }) {
  if (count === 0) return null;
  return (
    <Card className="p-5">
      <h2 className="mb-2 text-sm font-semibold">{title}({count})</h2>
      <ul className="divide-y divide-line text-sm">{children}</ul>
    </Card>
  );
}
