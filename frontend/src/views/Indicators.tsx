import { useEffect, useRef, useState } from "react";
import * as echarts from "echarts";
import { api, type Member } from "../api";

type Category = { id: string; name: string };
type Indicator = { id: string; category_id: string | null; canonical_name: string; aliases: string[]; common_units: string[] };
type Trend = {
  indicator: { id: string; canonical_name: string };
  unit_groups: { unit: string; points: { id: string; observed_at: string; value: number; reference_low: number | null; reference_high: number | null; hospital_or_lab: string | null; document_id: string | null }[] }[];
  unit_mixed: boolean;
  note: string | null;
};

/** 指标档案:字典管理、手工录入、确认、趋势(单位分组,不静默换算)。 */
export default function Indicators({ members }: { members: Member[] }) {
  const [categories, setCategories] = useState<Category[]>([]);
  const [indicators, setIndicators] = useState<Indicator[]>([]);
  const [selected, setSelected] = useState<string>("");
  const [trend, setTrend] = useState<Trend | null>(null);
  const [memberId, setMemberId] = useState("");
  const chartRef = useRef<HTMLDivElement>(null);

  async function refresh() {
    setCategories(await api.get<Category[]>("/api/indicator-categories"));
    setIndicators(await api.get<Indicator[]>("/api/indicators"));
  }
  useEffect(() => { refresh(); }, []);

  useEffect(() => {
    if (!selected) { setTrend(null); return; }
    const q = memberId ? `?member_id=${memberId}` : "";
    api.get<Trend>(`/api/indicators/${selected}/trend${q}`).then(setTrend);
  }, [selected, memberId]);

  useEffect(() => {
    if (!trend || !chartRef.current) return;
    const chart = echarts.init(chartRef.current);
    chart.setOption({
      tooltip: { trigger: "axis" },
      xAxis: { type: "time" },
      yAxis: { type: "value", scale: true },
      series: trend.unit_groups.map((g) => ({
        name: g.unit,
        type: "line",
        data: g.points.map((p) => [p.observed_at, p.value]),
        // 参考区间用 markArea 只画第一组,避免多单位混淆
      })),
      legend: { data: trend.unit_groups.map((g) => g.unit) },
    });
    return () => chart.dispose();
  }, [trend]);

  return (
    <div className="space-y-4">
      <h2 className="text-lg font-semibold">指标档案</h2>
      <div className="flex flex-wrap gap-2">
        <select className="rounded border p-2 text-sm" value={memberId}
          onChange={(e) => setMemberId(e.target.value)}>
          <option value="">全部成员</option>
          {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
        </select>
        <select className="rounded border p-2 text-sm" value={selected}
          onChange={(e) => setSelected(e.target.value)}>
          <option value="">选择指标…</option>
          {categories.map((c) => (
            <optgroup key={c.id} label={c.name}>
              {indicators.filter((i) => i.category_id === c.id).map((i) => (
                <option key={i.id} value={i.id}>{i.canonical_name}</option>
              ))}
            </optgroup>
          ))}
          {indicators.filter((i) => !i.category_id).map((i) => (
            <option key={i.id} value={i.id}>{i.canonical_name}</option>
          ))}
        </select>
      </div>

      {trend && (
        <section className="rounded border bg-white p-4">
          <h3 className="font-semibold">{trend.indicator.canonical_name} 趋势(仅已确认)</h3>
          {trend.unit_mixed && (
            <p className="mt-1 rounded bg-amber-50 p-2 text-xs text-amber-800">{trend.note}</p>
          )}
          {trend.unit_groups.every((g) => g.points.length === 0) ? (
            <p className="mt-2 text-sm text-gray-500">暂无已确认的数值记录。</p>
          ) : (
            <div ref={chartRef} className="mt-2 h-72 w-full" />
          )}
          {trend.unit_groups.map((g) => (
            <div key={g.unit} className="mt-3">
              <h4 className="text-sm font-medium">单位:{g.unit}({g.points.length} 条)</h4>
              <table className="mt-1 w-full text-sm">
                <thead>
                  <tr className="text-left text-xs text-gray-500">
                    <th>时间</th><th>数值</th><th>参考区间</th><th>医院/实验室</th><th>来源</th>
                  </tr>
                </thead>
                <tbody>
                  {g.points.map((p) => (
                    <tr key={p.id} className="border-t">
                      <td>{p.observed_at.slice(0, 10)}</td>
                      <td>{p.value} {g.unit}</td>
                      <td>{p.reference_low ?? "?"}–{p.reference_high ?? "?"}</td>
                      <td>{p.hospital_or_lab ?? "—"}</td>
                      <td>
                        {p.document_id && (
                          <a className="text-blue-600 underline" target="_blank" rel="noreferrer"
                            href={`/api/documents/${p.document_id}/preview`}>原件</a>
                        )}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ))}
        </section>
      )}

      <ManualEntry members={members} indicators={indicators} onSaved={refresh} />
      <DictManager categories={categories} indicators={indicators} onChange={refresh} />
    </div>
  );
}

function ManualEntry({ members, indicators, onSaved }: {
  members: Member[]; indicators: Indicator[]; onSaved: () => void;
}) {
  const [form, setForm] = useState({
    member_id: "", indicator_id: "", observed_at: "", value: "", unit: "",
    ref_low: "", ref_high: "", hospital: "",
  });
  const [msg, setMsg] = useState<string | null>(null);

  async function save() {
    setMsg(null);
    try {
      await api.post("/api/observations", {
        member_id: form.member_id,
        indicator_id: form.indicator_id,
        observed_at: form.observed_at,
        value_numeric: form.value ? Number(form.value) : null,
        unit: form.unit || null,
        reference_low: form.ref_low ? Number(form.ref_low) : null,
        reference_high: form.ref_high ? Number(form.ref_high) : null,
        hospital_or_lab: form.hospital || null,
      });
      setMsg("已保存(手工录入,已确认)");
      onSaved();
    } catch (e) {
      setMsg(e instanceof Error ? e.message : "保存失败");
    }
  }

  return (
    <section className="rounded border bg-white p-4">
      <h3 className="font-semibold">手工录入指标</h3>
      <div className="mt-2 grid grid-cols-2 gap-2 sm:grid-cols-4">
        <select className="rounded border p-2 text-sm" value={form.member_id}
          onChange={(e) => setForm({ ...form, member_id: e.target.value })}>
          <option value="">成员…</option>
          {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
        </select>
        <select className="rounded border p-2 text-sm" value={form.indicator_id}
          onChange={(e) => setForm({ ...form, indicator_id: e.target.value })}>
          <option value="">指标…</option>
          {indicators.map((i) => <option key={i.id} value={i.id}>{i.canonical_name}</option>)}
        </select>
        <input type="date" className="rounded border p-2 text-sm" value={form.observed_at}
          onChange={(e) => setForm({ ...form, observed_at: e.target.value })} />
        <input className="rounded border p-2 text-sm" placeholder="数值" value={form.value}
          onChange={(e) => setForm({ ...form, value: e.target.value })} />
        <input className="rounded border p-2 text-sm" placeholder="单位(如 umol/L)" value={form.unit}
          onChange={(e) => setForm({ ...form, unit: e.target.value })} />
        <input className="rounded border p-2 text-sm" placeholder="参考下限" value={form.ref_low}
          onChange={(e) => setForm({ ...form, ref_low: e.target.value })} />
        <input className="rounded border p-2 text-sm" placeholder="参考上限" value={form.ref_high}
          onChange={(e) => setForm({ ...form, ref_high: e.target.value })} />
        <input className="rounded border p-2 text-sm" placeholder="医院/实验室" value={form.hospital}
          onChange={(e) => setForm({ ...form, hospital: e.target.value })} />
      </div>
      <div className="mt-2 flex items-center gap-2">
        <button className="rounded bg-blue-600 px-3 py-1 text-sm text-white" onClick={save}>保存</button>
        {msg && <span className="text-sm text-gray-600">{msg}</span>}
      </div>
    </section>
  );
}

function DictManager({ categories, indicators, onChange }: {
  categories: Category[]; indicators: Indicator[]; onChange: () => void;
}) {
  const [catName, setCatName] = useState("");
  const [indName, setIndName] = useState("");
  const [indAliases, setIndAliases] = useState("");
  const [indCat, setIndCat] = useState("");

  return (
    <section className="rounded border bg-white p-4">
      <h3 className="font-semibold">指标字典</h3>
      <div className="mt-2 flex flex-wrap gap-2 text-sm">
        <input className="rounded border p-2" placeholder="新类别(如 肾功能)" value={catName}
          onChange={(e) => setCatName(e.target.value)} />
        <button className="rounded border px-3" onClick={async () => {
          if (!catName.trim()) return;
          await api.post("/api/indicator-categories", { name: catName.trim() });
          setCatName(""); onChange();
        }}>加类别</button>
      </div>
      <div className="mt-2 flex flex-wrap gap-2 text-sm">
        <select className="rounded border p-2" value={indCat} onChange={(e) => setIndCat(e.target.value)}>
          <option value="">所属类别…</option>
          {categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
        </select>
        <input className="rounded border p-2" placeholder="指标标准名" value={indName}
          onChange={(e) => setIndName(e.target.value)} />
        <input className="rounded border p-2" placeholder="别名,逗号分隔(如 Cr,血肌酐)" value={indAliases}
          onChange={(e) => setIndAliases(e.target.value)} />
        <button className="rounded border px-3" onClick={async () => {
          if (!indName.trim()) return;
          await api.post("/api/indicators", {
            canonical_name: indName.trim(),
            category_id: indCat || null,
            aliases: indAliases.split(/[,，]/).map((s) => s.trim()).filter(Boolean),
          });
          setIndName(""); setIndAliases(""); onChange();
        }}>加指标</button>
      </div>
      <p className="mt-2 text-xs text-gray-500">
        别名只用于归一匹配,不会修改原始报告文本。
      </p>
    </section>
  );
}
