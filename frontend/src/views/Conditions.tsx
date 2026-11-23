import { useEffect, useState } from "react";
import { api } from "../api";

type Condition = { id: string; name: string; aliases: string[]; is_active: boolean };
type Archive = {
  condition: Condition;
  encounters: { id: string; encounter_date: string | null; hospital: string | null; department: string | null; diagnosis_text: string | null }[];
  documents: { id: string; title: string | null; document_type: string | null }[];
  observation_count: number;
  action_items: { id: string; title: string; status: string; due_at: string | null }[];
  expense_summary: { count: number; total_cents: number; self_pay_cents: number };
};

/** 疾病档案:列表、新建、档案视图、待确认入口。 */
export default function Conditions() {
  const [conditions, setConditions] = useState<Condition[]>([]);
  const [archive, setArchive] = useState<Archive | null>(null);
  const [pending, setPending] = useState<{ pending_document_links: unknown[]; pending_encounter_links: unknown[] } | null>(null);
  const [name, setName] = useState("");

  async function refresh() {
    setConditions(await api.get<Condition[]>("/api/conditions"));
    setPending(await api.get("/api/conditions/filters/unconfirmed"));
  }
  useEffect(() => { refresh(); }, []);

  async function add() {
    if (!name.trim()) return;
    await api.post("/api/conditions", { name: name.trim() });
    setName("");
    refresh();
  }

  async function open(id: string) {
    setArchive(await api.get<Archive>(`/api/conditions/${id}/archive`));
  }

  const pendingCount =
    (pending?.pending_document_links.length ?? 0) + (pending?.pending_encounter_links.length ?? 0);

  return (
    <div className="space-y-4">
      <div className="flex items-center gap-2">
        <h2 className="text-lg font-semibold">疾病档案</h2>
        {pendingCount > 0 && (
          <span className="rounded bg-amber-100 px-2 py-0.5 text-xs text-amber-800">
            {pendingCount} 条关联待确认
          </span>
        )}
      </div>
      <div className="flex gap-2">
        <input className="rounded border p-2 text-sm" placeholder="新增疾病(演示分类,非医学编码)"
          value={name} onChange={(e) => setName(e.target.value)} />
        <button className="rounded bg-blue-600 px-3 py-1 text-sm text-white" onClick={add}>添加</button>
      </div>
      <ul className="grid grid-cols-1 gap-2 sm:grid-cols-2">
        {conditions.map((c) => (
          <li key={c.id}>
            <button className="w-full rounded border bg-white p-3 text-left hover:border-blue-400"
              onClick={() => open(c.id)}>
              <span className="font-medium">{c.name}</span>
              {c.aliases.length > 0 && (
                <span className="ml-2 text-xs text-gray-500">别名:{c.aliases.join("、")}</span>
              )}
            </button>
          </li>
        ))}
      </ul>

      {archive && (
        <div className="fixed inset-0 z-10 flex items-center justify-center bg-black/30 p-4">
          <div className="max-h-[85vh] w-full max-w-2xl space-y-3 overflow-y-auto rounded bg-white p-5">
            <div className="flex items-center">
              <h3 className="font-semibold">{archive.condition.name}</h3>
              <span className="flex-1" />
              <button className="text-sm underline" onClick={() => setArchive(null)}>关闭</button>
            </div>
            <section>
              <h4 className="text-sm font-semibold">相关就诊({archive.encounters.length})</h4>
              <ul className="text-sm">
                {archive.encounters.map((e) => (
                  <li key={e.id} className="py-1">
                    {e.encounter_date ?? "未定日期"} · {e.hospital} · {e.department}
                    {e.diagnosis_text && <span className="text-gray-500"> — {e.diagnosis_text}</span>}
                  </li>
                ))}
              </ul>
            </section>
            <section>
              <h4 className="text-sm font-semibold">相关单据({archive.documents.length})</h4>
              <ul className="text-sm">
                {archive.documents.map((d) => (
                  <li key={d.id} className="py-1">
                    {d.title}
                    <a className="ml-2 text-xs text-blue-600 underline"
                      href={`/api/documents/${d.id}/preview`} target="_blank" rel="noreferrer">
                      原件
                    </a>
                  </li>
                ))}
              </ul>
            </section>
            <section className="text-sm">
              <h4 className="font-semibold">指标记录:{archive.observation_count} 条</h4>
            </section>
            <section>
              <h4 className="text-sm font-semibold">相关待办({archive.action_items.length})</h4>
              <ul className="text-sm">
                {archive.action_items.map((t) => (
                  <li key={t.id} className="py-1">
                    {t.title} <span className="text-xs text-gray-500">{t.status}{t.due_at ? ` · ${t.due_at}` : ""}</span>
                  </li>
                ))}
              </ul>
            </section>
            <section className="text-sm">
              <h4 className="font-semibold">费用汇总(已确认)</h4>
              <p>
                {archive.expense_summary.count} 笔 · 总费用{" "}
                {(archive.expense_summary.total_cents / 100).toFixed(2)} 元 · 自付{" "}
                {(archive.expense_summary.self_pay_cents / 100).toFixed(2)} 元
              </p>
            </section>
          </div>
        </div>
      )}
    </div>
  );
}
