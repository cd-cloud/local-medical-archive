import { useEffect, useRef, useState } from "react";
import * as echarts from "echarts";
import { api, type Member } from "../api";
import { Badge, Button, Card, Field, inputCls, Modal, PageHeader } from "../ui";

type Category = { id: string; name: string };
type Indicator = { id: string; category_id: string | null; canonical_name: string; aliases: string[]; common_units: string[] };
type Trend = {
  indicator: { id: string; canonical_name: string };
  unit_groups: { unit: string; points: { id: string; observed_at: string; value: number; reference_low: number | null; reference_high: number | null; hospital_or_lab: string | null; document_id: string | null }[] }[];
  unit_mixed: boolean;
  note: string | null;
};

export default function Indicators({ member }: { member: Member | null }) {
  const [categories, setCategories] = useState<Category[]>([]);
  const [indicators, setIndicators] = useState<Indicator[]>([]);
  const [selected, setSelected] = useState("");
  const [trend, setTrend] = useState<Trend | null>(null);
  const memberId = member?.id ?? "";
  const [showEntry, setShowEntry] = useState(false);
  const [showDict, setShowDict] = useState(false);
  const [refreshKey, setRefreshKey] = useState(0);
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
  }, [selected, memberId, refreshKey]);



  return (
    <div>
      <PageHeader
        title={member ? `${member.display_name} 的指标档案` : "指标档案"}
        desc="长期趋势仅含已确认记录;不同单位分组展示,不做静默换算"
        actions={
          <>
            <Button variant="ghost" onClick={() => setShowDict(true)}>指标字典</Button>
            <Button onClick={() => setShowEntry(true)}>录入指标</Button>
          </>
        }
      />

      <Card className="mb-4 flex flex-wrap items-center gap-3 p-4">

        <select aria-label="选择指标查看趋势" className={inputCls + " !w-auto min-w-48"} value={selected} onChange={(e) => setSelected(e.target.value)}>
          <option value="">选择指标查看趋势…</option>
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
      </Card>

      {!selected && (
        <div className="rounded-xl border border-dashed border-line bg-surface px-6 py-12 text-center text-sm text-ink-secondary">
          选择一个指标查看趋势;或先「录入指标」/ 从单据分析确认候选。
        </div>
      )}

      {trend && (
        <Card className="p-5">
          <div className="mb-2 flex items-center gap-2">
            <h2 className="text-sm font-semibold">{trend.indicator.canonical_name} 趋势</h2>
            {trend.unit_mixed && <Badge tone="amber">多单位,已分组</Badge>}
          </div>
          {trend.unit_mixed && (
            <p className="mb-2 rounded-lg bg-amber-50 px-3 py-2 text-xs text-amber-800">{trend.note}</p>
          )}
          {trend.unit_groups.every((g) => g.points.length === 0) ? (
            <p className="py-6 text-center text-sm text-ink-secondary">暂无已确认的数值记录。</p>
          ) : (
            trend.unit_groups.map((g) => (
              <UnitChart key={g.unit} group={g} />
            ))
          )}
          {trend.unit_groups.map((g) => (
            <div key={g.unit} className="mt-4">
              <h3 className="mb-1 text-xs font-semibold text-ink-secondary">
                单位:{g.unit}({g.points.length} 条)
              </h3>
              <table className="w-full text-sm">
                <thead>
                  <tr className="border-b border-line text-left text-xs text-ink-secondary">
                    <th className="py-1.5 font-medium">时间</th>
                    <th className="font-medium">数值</th>
                    <th className="font-medium">参考区间</th>
                    <th className="font-medium">医院/实验室</th>
                    <th className="font-medium">来源</th>
                  </tr>
                </thead>
                <tbody>
                  {g.points.map((p) => (
                    <tr key={p.id} className="border-b border-line last:border-0">
                      <td className="tnum py-2">{p.observed_at.slice(0, 10)}</td>
                      <td className="tnum font-medium">{p.value} {g.unit}</td>
                      <td className="tnum text-ink-secondary">
                        {p.reference_low ?? "?"}–{p.reference_high ?? "?"}
                      </td>
                      <td className="text-ink-secondary">{p.hospital_or_lab ?? "—"}</td>
                      <td>
                        {p.document_id && (
                          <a className="text-xs text-primary underline" target="_blank" rel="noreferrer"
                            href={`/api/documents/${p.document_id}/preview`}>原件</a>
                        )}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ))}
        </Card>
      )}

      {showEntry && (
        <EntryModal member={member} indicators={indicators}
          onClose={() => setShowEntry(false)}
          onSaved={() => { setShowEntry(false); setRefreshKey((k) => k + 1); }} />
      )}
      {showDict && (
        <DictModal categories={categories} indicators={indicators}
          onClose={() => setShowDict(false)} onChange={refresh} />
      )}
    </div>
  );
}

function EntryModal({ member, indicators, onClose, onSaved }: {
  member: Member | null; indicators: Indicator[]; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({
    member_id: member?.id ?? "", indicator_id: "", observed_at: "",
    value: "", unit: "", ref_low: "", ref_high: "", hospital: "",
  });
  const [msg, setMsg] = useState<string | null>(null);

  async function save() {
    try {
      await api.post("/api/observations", {
        member_id: form.member_id, indicator_id: form.indicator_id,
        observed_at: form.observed_at,
        value_numeric: form.value ? Number(form.value) : null,
        unit: form.unit || null,
        reference_low: form.ref_low ? Number(form.ref_low) : null,
        reference_high: form.ref_high ? Number(form.ref_high) : null,
        hospital_or_lab: form.hospital || null,
      });
      onSaved();
    } catch (e) {
      setMsg(e instanceof Error ? e.message : "保存失败");
    }
  }

  return (
    <Modal title="录入指标(手工录入即确认)" onClose={onClose}>
      <div className="space-y-3">
        <div className="grid grid-cols-2 gap-3">
          <Field label="成员">
            <input className={inputCls + " bg-gray-50"} value={member?.display_name ?? "未选择"}
              readOnly disabled />
          </Field>
          <Field label="指标">
            <select className={inputCls} value={form.indicator_id}
              onChange={(e) => setForm({ ...form, indicator_id: e.target.value })}>
              <option value="">选择…</option>
              {indicators.map((i) => <option key={i.id} value={i.id}>{i.canonical_name}</option>)}
            </select>
          </Field>
          <Field label="检测日期">
            <input type="date" className={inputCls} value={form.observed_at}
              onChange={(e) => setForm({ ...form, observed_at: e.target.value })} />
          </Field>
          <Field label="数值">
            <input className={inputCls} value={form.value}
              onChange={(e) => setForm({ ...form, value: e.target.value })} />
          </Field>
          <Field label="单位">
            <input className={inputCls} placeholder="如 umol/L" value={form.unit}
              onChange={(e) => setForm({ ...form, unit: e.target.value })} />
          </Field>
          <Field label="医院/实验室">
            <input className={inputCls} value={form.hospital}
              onChange={(e) => setForm({ ...form, hospital: e.target.value })} />
          </Field>
          <Field label="参考下限">
            <input className={inputCls} value={form.ref_low}
              onChange={(e) => setForm({ ...form, ref_low: e.target.value })} />
          </Field>
          <Field label="参考上限">
            <input className={inputCls} value={form.ref_high}
              onChange={(e) => setForm({ ...form, ref_high: e.target.value })} />
          </Field>
        </div>
        {msg && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{msg}</p>}
        <div className="flex justify-end gap-2">
          <Button variant="ghost" onClick={onClose}>取消</Button>
          <Button onClick={save}>保存</Button>
        </div>
      </div>
    </Modal>
  );
}

function DictModal({ categories, indicators, onClose, onChange }: {
  categories: Category[]; indicators: Indicator[]; onClose: () => void; onChange: () => void;
}) {
  const [catName, setCatName] = useState("");
  const [indName, setIndName] = useState("");
  const [indAliases, setIndAliases] = useState("");
  const [indCat, setIndCat] = useState("");

  return (
    <Modal title="指标字典" onClose={onClose} wide>
      <div className="space-y-4">
        <div>
          <h4 className="mb-2 text-xs font-semibold text-ink-secondary">新增类别</h4>
          <div className="flex gap-2">
            <input className={inputCls} placeholder="如:肾功能" value={catName}
              onChange={(e) => setCatName(e.target.value)} />
            <Button variant="ghost" onClick={async () => {
              if (!catName.trim()) return;
              await api.post("/api/indicator-categories", { name: catName.trim() });
              setCatName(""); onChange();
            }}>添加</Button>
          </div>
        </div>
        <div>
          <h4 className="mb-2 text-xs font-semibold text-ink-secondary">新增指标</h4>
          <div className="grid grid-cols-1 gap-2 sm:grid-cols-4">
            <select className={inputCls} value={indCat} onChange={(e) => setIndCat(e.target.value)}>
              <option value="">所属类别…</option>
              {categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
            <input className={inputCls} placeholder="标准名" value={indName}
              onChange={(e) => setIndName(e.target.value)} />
            <input className={inputCls} placeholder="别名,逗号分隔" value={indAliases}
              onChange={(e) => setIndAliases(e.target.value)} />
            <Button variant="ghost" onClick={async () => {
              if (!indName.trim()) return;
              await api.post("/api/indicators", {
                canonical_name: indName.trim(), category_id: indCat || null,
                aliases: indAliases.split(/[,，]/).map((s) => s.trim()).filter(Boolean),
              });
              setIndName(""); setIndAliases(""); onChange();
            }}>添加</Button>
          </div>
          <p className="mt-2 text-xs text-gray-400">别名只用于归一匹配,不会修改原始报告文本。</p>
        </div>
        <div className="max-h-60 overflow-y-auto rounded-lg border border-line">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b border-line bg-gray-50 text-left text-xs text-ink-secondary">
                <th className="px-3 py-2 font-medium">标准名</th>
                <th className="font-medium">类别</th>
                <th className="font-medium">别名</th>
              </tr>
            </thead>
            <tbody>
              {indicators.map((i) => (
                <tr key={i.id} className="border-b border-line last:border-0">
                  <td className="px-3 py-2 font-medium">{i.canonical_name}</td>
                  <td className="text-ink-secondary">
                    {categories.find((c) => c.id === i.category_id)?.name ?? "—"}
                  </td>
                  <td className="text-ink-secondary">{i.aliases.join("、") || "—"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
    </Modal>
  );
}

function UnitChart({ group }: { group: Trend["unit_groups"][number] }) {
  const ref = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!ref.current || group.points.length === 0) return;
    const chart = echarts.init(ref.current);
    // 参考区间:该单位组内所有记录一致时画背景带;不一致时以表格为准
    const lows = group.points.map((p) => p.reference_low).filter((v) => v != null);
    const highs = group.points.map((p) => p.reference_high).filter((v) => v != null);
    const sameRef =
      lows.length === group.points.length &&
      highs.length === group.points.length &&
      new Set(lows).size === 1 &&
      new Set(highs).size === 1;
    // 点少/跨度小时给时间轴两侧留白,避免出现"小时级"刻度
    const times = group.points.map((p) => new Date(p.observed_at).getTime());
    const span = Math.max(...times) - Math.min(...times);
    const pad = Math.max(span * 0.3, 30 * 24 * 3600 * 1000);
    chart.setOption({
      grid: { left: 56, right: 16, top: 36, bottom: 28 },
      title: { text: group.unit, left: 0, top: 0, textStyle: { fontSize: 12, color: "#6b7280" } },
      tooltip: { trigger: "axis" },
      xAxis: {
        type: "time",
        min: Math.min(...times) - pad,
        max: Math.max(...times) + pad,
        axisLabel: { fontSize: 11, hideOverlap: true },
      },
      yAxis: { type: "value", scale: true },
      series: [{
        type: "line", smooth: true, symbolSize: 7,
        data: group.points.map((p) => [p.observed_at, p.value]),
        lineStyle: { color: "#0f766e" },
        itemStyle: { color: "#0f766e" },
        markArea: sameRef
          ? {
              silent: true,
              itemStyle: { color: "rgba(15, 118, 110, 0.07)" },
              data: [[{ yAxis: lows[0] }, { yAxis: highs[0] }]],
              label: { show: true, position: "insideTop", fontSize: 10, color: "#6b7280",
                formatter: `参考 ${lows[0]}–${highs[0]}` },
            }
          : undefined,
      }],
    });
    return () => chart.dispose();
  }, [group]);

  if (group.points.length === 0) return null;
  return <div ref={ref} className="mt-2 h-56 w-full" />;
}
