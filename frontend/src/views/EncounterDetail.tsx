import { useEffect, useState } from "react";
import { api, DOC_TYPE_LABELS, STATUS_LABELS, type DocumentRef, type Encounter, type Member } from "../api";
import { navigate } from "../router";
import AIPanel from "../components/AIPanel";
import { Badge, Button, Card, Field, inputCls, Modal, Spinner } from "../ui";
import { ENCOUNTER_TYPE_LABELS, EncounterForm } from "./Encounters";

const SOURCE_LABELS: Record<string, string> = {
  manual: "用户整理", rule: "规则建议", medme: "MedMe 建议",
  ai_confirmed: "AI 建议(已确认)", mixed: "混合来源",
};

type Summary = {
  basic: { member: string | null; encounter_date: string | null; hospital: string | null; department: string | null; encounter_type: string };
  diagnosis: { text: string | null; source_type: string };
  summary: { text: string | null; source_type: string; note: string };
  conditions: { id: string; name: string; source_type: string; is_confirmed: boolean }[];
  action_items: { id: string; title: string; status: string; due_at: string | null }[];
  observations: { id: string; value_numeric: number | null; value_text: string | null; unit: string | null; is_confirmed: boolean; source_type: string }[];
  expense_overview: { confirmed_count: number; total_cents: number; self_pay_cents: number; pending_count: number };
  documents: DocumentRef[];
};

/** 就诊详情(全页):摘要 + 单据 + 疾病 + 指标 + 待办 + 费用。 */
export default function EncounterDetail({ id, members }: { id: string; members: Member[] }) {
  const [encounter, setEncounter] = useState<Encounter | null>(null);
  const [summary, setSummary] = useState<Summary | null>(null);
  const [allEncounters, setAllEncounters] = useState<Encounter[]>([]);
  const [inboxDocs, setInboxDocs] = useState<DocumentRef[]>([]);
  const [conditions, setConditions] = useState<{ id: string; name: string }[]>([]);
  const [checked, setChecked] = useState<Set<string>>(new Set());
  const [editing, setEditing] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function refresh() {
    const enc = await api.get<Encounter>(`/api/encounters/${id}`);
    setEncounter(enc);
    setSummary(await api.get<Summary>(`/api/encounters/${id}/summary`));
    setAllEncounters(await api.get<Encounter[]>("/api/encounters"));
    setInboxDocs(await api.get<DocumentRef[]>(`/api/documents?inbox=true&member_id=${enc.member_id}`));
    setConditions(await api.get<{ id: string; name: string }[]>("/api/conditions"));
  }
  useEffect(() => { refresh().catch(() => setError("就诊不存在或已删除")); }, [id]);

  if (error) return <p className="text-sm text-red-600">{error}</p>;
  if (!encounter || !summary) return <Spinner />;

  const docs = encounter.documents ?? [];
  const others = allEncounters.filter(
    (e) => e.id !== id && e.member_id === encounter.member_id);

  function toggle(docId: string) {
    const next = new Set(checked);
    if (next.has(docId)) next.delete(docId);
    else next.add(docId);
    setChecked(next);
  }

  return (
    <div>
      <button className="mb-3 text-sm text-ink-secondary hover:text-primary" onClick={() => navigate("encounters")}>
        ← 返回时间线
      </button>

      <div className="mb-5 flex flex-wrap items-center gap-3">
        <h1 className="text-xl font-semibold">
          <span className="tnum">{encounter.encounter_date ?? "未定日期"}</span>
          <span className="ml-2">{encounter.hospital ?? "未知医院"}</span>
        </h1>
        <Badge tone="teal">{ENCOUNTER_TYPE_LABELS[encounter.encounter_type] ?? encounter.encounter_type}</Badge>
        <Badge tone="blue">{members.find((m) => m.id === encounter.member_id)?.display_name ?? "未知成员"}</Badge>
        {encounter.department && <span className="text-sm text-ink-secondary">{encounter.department}</span>}
        <span className="flex-1" />
        <Button variant="ghost" onClick={() => setEditing(true)}>编辑</Button>
        <Button variant="danger" onClick={async () => {
          const imp = await api.get<{ documents_to_inbox: number; note: string }>(
            `/api/encounters/${id}/delete-impact`);
          if (window.confirm(`删除影响:${imp.documents_to_inbox} 份单据将回到收件箱。${imp.note}\n确认删除?`)) {
            await api.delete(`/api/encounters/${id}`);
            navigate("encounters");
          }
        }}>删除</Button>
      </div>

      <AIPanel targetType="encounter" targetId={id}
        taskTypes={["encounter_summary", "action_item_candidates"]}
        onChanged={refresh} />

      {/* 摘要 */}
      <Card className="mb-5 p-5">
        <div className="mb-3 flex items-center gap-2">
          <h2 className="text-sm font-semibold">就诊摘要</h2>
          <Badge tone="gray">{SOURCE_LABELS[summary.diagnosis.source_type] ?? summary.diagnosis.source_type}</Badge>
        </div>
        {encounter.diagnosis_text && (
          <p className="mb-2 text-sm"><span className="text-ink-secondary">诊断:</span>{encounter.diagnosis_text}</p>
        )}
        {encounter.summary_text && (
          <p className="mb-2 text-sm"><span className="text-ink-secondary">摘要:</span>{encounter.summary_text}</p>
        )}
        <div className="flex flex-wrap gap-1.5">
          {summary.conditions.map((c) => (
            <Badge key={c.id} tone={c.is_confirmed ? "teal" : "amber"}>
              {c.name}{!c.is_confirmed && "(待确认)"}
            </Badge>
          ))}
          {summary.observations.map((o) => (
            <Badge key={o.id} tone={o.is_confirmed ? "blue" : "amber"}>
              {o.value_numeric ?? o.value_text}{o.unit ?? ""}{!o.is_confirmed && "(待确认)"}
            </Badge>
          ))}
        </div>
        <div className="mt-3 grid grid-cols-3 gap-3 border-t border-line pt-3 text-center text-sm">
          <div>
            <div className="tnum font-semibold">{summary.expense_overview.confirmed_count} 笔</div>
            <div className="text-xs text-ink-secondary">已确认费用</div>
          </div>
          <div>
            <div className="tnum font-semibold">¥{(summary.expense_overview.total_cents / 100).toFixed(2)}</div>
            <div className="text-xs text-ink-secondary">总费用</div>
          </div>
          <div>
            <div className="tnum font-semibold">¥{(summary.expense_overview.self_pay_cents / 100).toFixed(2)}</div>
            <div className="text-xs text-ink-secondary">自付</div>
          </div>
        </div>
        <p className="mt-3 text-xs text-gray-400">{summary.summary.note}</p>
      </Card>

      {/* 单据 */}
      <Card className="mb-5 p-5">
        <h2 className="mb-3 text-sm font-semibold">原始单据({docs.length})</h2>
        {docs.length === 0 && <p className="text-sm text-ink-secondary">尚无单据;可从收件箱移入。</p>}
        <ul className="divide-y divide-line">
          {docs.map((d) => (
            <li key={d.id} className="flex flex-wrap items-center gap-3 py-2.5">
              <input type="checkbox" className="accent-primary" checked={checked.has(d.id)}
                onChange={() => toggle(d.id)} />
              <div className="min-w-0 flex-1">
                <p className="truncate text-sm font-medium">{d.title ?? d.original_filename}</p>
                <p className="text-xs text-ink-secondary">
                  {d.document_type ? DOC_TYPE_LABELS[d.document_type] ?? d.document_type : "未分类"}
                </p>
              </div>
              <Badge tone={d.ingest_status === "consumed" ? "green" : "blue"}>
                {STATUS_LABELS[d.ingest_status] ?? d.ingest_status}
              </Badge>
              <a className="rounded-lg px-2.5 py-1 text-xs font-medium text-primary hover:bg-primary-soft"
                href={`/api/documents/${d.id}/preview`} target="_blank" rel="noreferrer">预览</a>
              <button className="text-xs text-ink-secondary hover:text-red-600"
                onClick={async () => { await api.patch(`/api/documents/${d.id}`, { encounter_id: null }); refresh(); }}>
                移出
              </button>
            </li>
          ))}
        </ul>
        <div className="mt-3 flex flex-wrap items-center gap-2 border-t border-line pt-3">
          {inboxDocs.length > 0 && (
            <select aria-label="从收件箱移入" className="rounded-lg border border-line px-2 py-1 text-xs" value=""
              onChange={async (e) => {
                if (!e.target.value) return;
                await api.patch(`/api/documents/${e.target.value}`, { encounter_id: id });
                refresh();
              }}>
              <option value="">从收件箱移入…</option>
              {inboxDocs.map((d) => (
                <option key={d.id} value={d.id}>{d.title ?? d.original_filename}</option>
              ))}
            </select>
          )}
          <Button variant="ghost" className="!px-2.5 !py-1 text-xs" disabled={!checked.size}
            onClick={async () => {
              await api.post(`/api/encounters/${id}/split`, { document_ids: [...checked] });
              setChecked(new Set());
              refresh();
            }}>
            拆分选中({checked.size})为新就诊
          </Button>
          {others.length > 0 && (
            <select aria-label="合并其他就诊进来" className="rounded-lg border border-line px-2 py-1 text-xs" value=""
              onChange={async (e) => {
                if (!e.target.value) return;
                await api.post(`/api/encounters/${id}/merge`, { source_encounter_id: e.target.value });
                refresh();
              }}>
              <option value="">合并其他就诊进来…</option>
              {others.map((e) => (
                <option key={e.id} value={e.id}>{e.encounter_date ?? "未定日期"} {e.hospital ?? ""}</option>
              ))}
            </select>
          )}
        </div>
      </Card>

      {/* 待办 */}
      {summary.action_items.length > 0 && (
        <Card className="mb-5 p-5">
          <h2 className="mb-2 text-sm font-semibold">关联待办</h2>
          <ul className="divide-y divide-line text-sm">
            {summary.action_items.map((t) => (
              <li key={t.id} className="flex items-center gap-2 py-2">
                <span className="flex-1">{t.title}</span>
                {t.due_at && <span className="tnum text-xs text-ink-secondary">{t.due_at}</span>}
                <Badge tone={t.status === "done" ? "green" : t.status === "cancelled" ? "gray" : "blue"}>
                  {t.status === "done" ? "已完成" : t.status === "cancelled" ? "已取消" : "待处理"}
                </Badge>
              </li>
            ))}
          </ul>
        </Card>
      )}

      {editing && (
        <EncounterForm members={members} encounter={encounter}
          onClose={() => setEditing(false)} onSaved={() => { setEditing(false); refresh(); }} />
      )}
    </div>
  );
}
