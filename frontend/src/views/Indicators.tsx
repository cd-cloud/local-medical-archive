import { lazy, Suspense, useEffect, useState } from "react";
import { api, errorMessage, type Member } from "../api";
import { Badge, Button, Card, ConfirmDialog, Field, inputCls, Modal, PageHeader, TableWrap, toast } from "../ui";

const TrendChart = lazy(() => import("../components/TrendChart"));

type Category = { id: string; name: string };
type Indicator = {
  id: string; category_id: string | null; canonical_name: string;
  aliases: string[]; common_units: string[]; is_active: boolean;
  confirmed_count?: number;
};
type Point = {
  id: string; observed_at: string; value: number; value_text?: string | null;
  reference_low: number | null; reference_high: number | null; reference_text?: string | null;
  hospital_or_lab: string | null; document_id: string | null;
  encounter_id: string | null;
};
type TextRecord = {
  id: string; observed_at: string; value_text: string;
  unit: string | null; reference_text: string | null;
  hospital_or_lab: string | null; document_id: string | null;
  encounter_id: string | null;
};
type Trend = {
  indicator: { id: string; canonical_name: string };
  unit_groups: { unit: string; points: Point[] }[];
  text_records?: TextRecord[];
  unit_mixed: boolean;
  note: string | null;
};

function deltaSummary(points: Point[], unit: string): { text: string; tone: "gray" | "red" | "amber" | "teal" } | null {
  if (points.length < 2) return null;
  const last = points[points.length - 1];
  const prev = points[points.length - 2];
  const diff = last.value - prev.value;
  if (Math.abs(diff) < 1e-9) return { text: `较上次持平`, tone: "gray" };
  const sign = diff > 0 ? "+" : "";
  const formatted = Number(diff.toFixed(2));
  const abnormal = (last.reference_high != null && last.value > last.reference_high)
    || (last.reference_low != null && last.value < last.reference_low);
  return {
    text: `较上次 ${diff > 0 ? "↑" : "↓"} ${sign}${formatted} ${unit === "(无单位)" ? "" : unit}`.trim(),
    tone: abnormal ? "red" : "teal",
  };
}

export default function Indicators({ member }: { member: Member | null }) {
  const [categories, setCategories] = useState<Category[]>([]);
  const [indicators, setIndicators] = useState<Indicator[]>([]);
  const [selected, setSelected] = useState("");
  const [trend, setTrend] = useState<Trend | null>(null);
  const memberId = member?.id ?? "";
  const [showEntry, setShowEntry] = useState(false);
  const [editingPoint, setEditingPoint] = useState<{
    id: string; observed_at: string; value: string; unit: string;
    reference_low: number | null; reference_high: number | null;
    hospital_or_lab: string | null; encounter_id: string | null;
  } | null>(null);
  const [confirmDeleteId, setConfirmDeleteId] = useState<string | null>(null);
  const [showDict, setShowDict] = useState(false);
  const [refreshKey, setRefreshKey] = useState(0);

  async function refresh() {
    try {
      const mq = memberId ? `?member_id=${encodeURIComponent(memberId)}` : "";
      const [cats, inds] = await Promise.all([
        api.get<Category[]>("/api/indicator-categories"),
        api.get<Indicator[]>(`/api/indicators${mq}`),
      ]);
      setCategories(cats);
      setIndicators(inds);
      setSelected((cur) => {
        const withData = inds.find((i) => i.is_active && (i.confirmed_count ?? 0) > 0);
        if (cur && inds.some((i) => i.id === cur && (i.confirmed_count ?? 0) > 0)) return cur;
        if (withData) return withData.id;
        return "";
      });
    } catch (e) {
      toast(errorMessage(e, "加载指标字典失败"), "error");
    }
  }
  useEffect(() => { refresh(); }, [memberId, refreshKey]);

  useEffect(() => {
    if (!selected) { setTrend(null); return; }
    const q = memberId ? `?member_id=${memberId}` : "";
    api.get<Trend>(`/api/indicators/${selected}/trend${q}`).then(setTrend).catch(() => {});
  }, [selected, memberId, refreshKey]);

  async function confirmRemovePoint() {
    if (!confirmDeleteId) return;
    const id = confirmDeleteId;
    setConfirmDeleteId(null);
    try {
      await api.delete(`/api/observations/${id}`);
      toast("记录已删除");
      setRefreshKey((k) => k + 1);
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  async function seedDefaults() {
    try {
      const r = await api.post<{ added: number }>("/api/system/indicators/seed-defaults");
      toast(r.added > 0 ? `已载入 ${r.added} 项常用检验指标` : "常用指标字典已存在");
      refresh();
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  const activeIndicators = indicators.filter((i) => i.is_active);
  const usedIndicators = activeIndicators.filter((i) => (i.confirmed_count ?? 0) > 0);
  const textRecords = trend?.text_records ?? [];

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

      <Card className="mb-4 space-y-3 p-4">
        {usedIndicators.length > 0 && (
          <div className="flex flex-wrap items-center gap-1.5">
            <span className="text-xs text-ink-secondary">已有记录:</span>
            {usedIndicators.map((i) => (
              <button key={i.id} onClick={() => setSelected(i.id)}
                className={`rounded-lg px-2.5 py-1 text-xs font-medium transition-colors ${
                  selected === i.id ? "bg-primary text-white" : "bg-primary-soft text-primary hover:opacity-80"
                }`}>
                {i.canonical_name} ({i.confirmed_count})
              </button>
            ))}
          </div>
        )}
        <div className="flex flex-wrap items-center gap-3">
          <select aria-label="选择指标查看趋势" className={inputCls + " !w-auto min-w-48"} value={selected}
            onChange={(e) => setSelected(e.target.value)}>
            <option value="">选择指标查看趋势…</option>
            {usedIndicators.length > 0 && (
              <optgroup label="当前成员已有记录">
                {usedIndicators.map((i) => (
                  <option key={`used-${i.id}`} value={i.id}>{i.canonical_name} ({i.confirmed_count} 条)</option>
                ))}
              </optgroup>
            )}
            {categories.map((c) => {
              const list = activeIndicators.filter((i) => i.category_id === c.id);
              if (list.length === 0) return null;
              return (
                <optgroup key={c.id} label={c.name}>
                  {list.map((i) => (
                    <option key={i.id} value={i.id}>
                      {i.canonical_name}{(i.confirmed_count ?? 0) > 0 ? ` (${i.confirmed_count})` : ""}
                    </option>
                  ))}
                </optgroup>
              );
            })}
            {activeIndicators.filter((i) => !i.category_id).map((i) => (
              <option key={i.id} value={i.id}>{i.canonical_name}</option>
            ))}
          </select>
          {indicators.length === 0 && (
            <Button variant="subtle" className="!px-2.5 !py-1.5 text-xs" onClick={seedDefaults}>
              一键载入常用指标字典
            </Button>
          )}
        </div>
      </Card>

      {!selected && (
        <div className="rounded-xl border border-dashed border-line bg-surface px-6 py-12 text-center text-sm text-ink-secondary">
          选择一个指标查看趋势;或先「录入指标」/ 从单据分析确认候选。
        </div>
      )}

      {trend && (
        <Card className="p-5">
          <div className="mb-2 flex flex-wrap items-center gap-2">
            <h2 className="text-sm font-semibold">{trend.indicator.canonical_name} 趋势</h2>
            {trend.unit_mixed && <Badge tone="amber">多单位,已分组</Badge>}
            {trend.unit_groups.length === 1 && (() => {
              const d = deltaSummary(trend.unit_groups[0].points, trend.unit_groups[0].unit);
              return d ? <Badge tone={d.tone}>{d.text}</Badge> : null;
            })()}
          </div>
          {trend.unit_mixed && (
            <p className="mb-2 rounded-lg bg-amber-50 px-3 py-2 text-xs text-amber-800">{trend.note}</p>
          )}
          {trend.unit_groups.every((g) => g.points.length === 0) && textRecords.length === 0 ? (
            <p className="py-6 text-center text-sm text-ink-secondary">暂无已确认的检测记录。</p>
          ) : (
            trend.unit_groups.map((g) => <UnitChart key={g.unit} group={g} />)
          )}
          {trend.unit_groups.map((g) => (
            <div key={g.unit} className="mt-4">
              <div className="mb-1 flex items-center gap-2">
                <h3 className="text-xs font-semibold text-ink-secondary">
                  单位:{g.unit}({g.points.length} 条)
                </h3>
                {trend.unit_groups.length > 1 && (() => {
                  const d = deltaSummary(g.points, g.unit);
                  return d ? <Badge tone={d.tone}>{d.text}</Badge> : null;
                })()}
              </div>
              <TableWrap>
                <table className="w-full min-w-150 text-sm">
                  <thead>
                    <tr className="border-b border-line text-left text-xs text-ink-secondary">
                      <th className="py-1.5 font-medium">时间</th>
                      <th className="font-medium">数值</th>
                      <th className="font-medium">参考区间</th>
                      <th className="font-medium">医院/实验室</th>
                      <th className="font-medium">来源</th>
                      <th className="font-medium">操作</th>
                    </tr>
                  </thead>
                  <tbody>
                    {g.points.map((p) => {
                      const high = p.reference_high != null && p.value > p.reference_high;
                      const low = p.reference_low != null && p.value < p.reference_low;
                      return (
                        <tr key={p.id} className="border-b border-line last:border-0">
                          <td className="tnum whitespace-nowrap py-2">{p.observed_at.slice(0, 10)}</td>
                          <td className="tnum whitespace-nowrap font-medium">
                            <span className={high ? "text-red-600" : low ? "text-amber-700" : ""}>
                              {p.value_text || p.value} {g.unit === "(无单位)" ? "" : g.unit}
                              {high ? " ↑" : low ? " ↓" : ""}
                            </span>
                          </td>
                          <td className="tnum text-ink-secondary">
                            {p.reference_low != null || p.reference_high != null
                              ? `${p.reference_low ?? "?"}–${p.reference_high ?? "?"}`
                              : (p.reference_text ?? "—")}
                          </td>
                          <td className="text-ink-secondary">{p.hospital_or_lab ?? "—"}</td>
                          <td>
                            {p.document_id ? (
                              <a className="text-xs text-primary underline" target="_blank" rel="noreferrer"
                                href={`/api/documents/${p.document_id}/preview`}>原件</a>
                            ) : <span className="text-xs text-gray-400">手工</span>}
                          </td>
                          <td className="whitespace-nowrap">
                            <button className="mr-2 text-xs text-primary hover:underline"
                              onClick={() => setEditingPoint({
                                id: p.id, observed_at: p.observed_at,
                                value: p.value_text ?? String(p.value),
                                unit: g.unit === "(无单位)" ? "" : g.unit,
                                reference_low: p.reference_low, reference_high: p.reference_high,
                                hospital_or_lab: p.hospital_or_lab, encounter_id: p.encounter_id,
                              })}>编辑</button>
                            <button className="text-xs text-red-600 hover:underline"
                              onClick={() => setConfirmDeleteId(p.id)}>删除</button>
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </TableWrap>
            </div>
          ))}

          {textRecords.length > 0 && (
            <div className="mt-4">
              <h3 className="mb-1 text-xs font-semibold text-ink-secondary">
                定性 / 文本结果({textRecords.length} 条,不绘制折线)
              </h3>
              <TableWrap>
                <table className="w-full min-w-130 text-sm">
                  <thead>
                    <tr className="border-b border-line text-left text-xs text-ink-secondary">
                      <th className="py-1.5 font-medium">时间</th>
                      <th className="font-medium">结果</th>
                      <th className="font-medium">参考</th>
                      <th className="font-medium">医院/实验室</th>
                      <th className="font-medium">操作</th>
                    </tr>
                  </thead>
                  <tbody>
                    {textRecords.map((r) => (
                      <tr key={r.id} className="border-b border-line last:border-0">
                        <td className="tnum whitespace-nowrap py-2">{r.observed_at.slice(0, 10)}</td>
                        <td className="font-medium">{r.value_text} {r.unit ?? ""}</td>
                        <td className="text-ink-secondary">{r.reference_text ?? "—"}</td>
                        <td className="text-ink-secondary">{r.hospital_or_lab ?? "—"}</td>
                        <td className="whitespace-nowrap">
                          <button className="mr-2 text-xs text-primary hover:underline"
                            onClick={() => setEditingPoint({
                              id: r.id, observed_at: r.observed_at,
                              value: r.value_text, unit: r.unit ?? "",
                              reference_low: null, reference_high: null,
                              hospital_or_lab: r.hospital_or_lab, encounter_id: r.encounter_id,
                            })}>编辑</button>
                          <button className="text-xs text-red-600 hover:underline"
                            onClick={() => setConfirmDeleteId(r.id)}>删除</button>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </TableWrap>
            </div>
          )}
        </Card>
      )}

      {showEntry && (
        <EntryModal member={member} indicators={activeIndicators}
          defaultIndicatorId={selected}
          onClose={() => setShowEntry(false)}
          onSaved={() => { setShowEntry(false); setRefreshKey((k) => k + 1); }} />
      )}
      {editingPoint && trend && (
        <EntryModal member={member} indicators={indicators}
          observation={{ ...editingPoint, indicator_id: trend.indicator.id }}
          onClose={() => setEditingPoint(null)}
          onSaved={() => { setEditingPoint(null); setRefreshKey((k) => k + 1); }} />
      )}
      {showDict && (
        <DictModal categories={categories} indicators={indicators}
          onClose={() => setShowDict(false)}
          onChange={() => { refresh(); setRefreshKey((k) => k + 1); }}
          onSeed={seedDefaults} />
      )}
      <ConfirmDialog
        open={confirmDeleteId !== null}
        title="删除指标记录"
        message="确定删除这条指标检测记录吗?此操作不可恢复。"
        confirmLabel="确认删除"
        onConfirm={confirmRemovePoint}
        onCancel={() => setConfirmDeleteId(null)}
      />
    </div>
  );
}

type EditObservation = {
  id: string; indicator_id: string; observed_at: string; value: string; unit: string;
  reference_low: number | null; reference_high: number | null;
  hospital_or_lab: string | null; encounter_id: string | null;
};

function EntryModal({ member, indicators, defaultIndicatorId, observation, onClose, onSaved }: {
  member: Member | null; indicators: Indicator[]; defaultIndicatorId?: string;
  observation?: EditObservation; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({
    member_id: member?.id ?? "",
    indicator_id: observation?.indicator_id ?? defaultIndicatorId ?? "",
    observed_at: observation?.observed_at.slice(0, 10) ?? "",
    value: observation?.value ?? "",
    unit: observation?.unit ?? "",
    ref_low: observation?.reference_low != null ? String(observation.reference_low) : "",
    ref_high: observation?.reference_high != null ? String(observation.reference_high) : "",
    hospital: observation?.hospital_or_lab ?? "",
    encounter_id: observation?.encounter_id ?? "",
  });
  const [encounters, setEncounters] = useState<{ id: string; label: string }[]>([]);
  const [msg, setMsg] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const memberId = member?.id ?? "";

  useEffect(() => {
    if (!memberId) return;
    api.get<{ id: string; encounter_date: string | null; hospital: string | null }[]>(
      `/api/encounters?member_id=${memberId}`)
      .then((list) => setEncounters(list.map((e) => ({
        id: e.id, label: `${e.encounter_date ?? "未定日期"} ${e.hospital ?? ""}`.trim(),
      }))))
      .catch(() => {});
  }, [memberId]);

  async function save() {
    setBusy(true);
    setMsg(null);
    try {
      const rawVal = form.value.trim();
      let numVal: number | null = null;
      let textVal: string | null = null;
      if (rawVal !== "") {
        const ineqMatch = /^([<>≤≥])\s*([-+]?\d+(?:\.\d+)?)$/.exec(rawVal);
        if (ineqMatch) {
          numVal = Number(ineqMatch[2]);
          textVal = rawVal;
        } else if (Number.isFinite(Number(rawVal))) {
          numVal = Number(rawVal);
          textVal = null;
        } else {
          textVal = rawVal;
        }
      }
      const payload = {
        member_id: form.member_id, indicator_id: form.indicator_id,
        encounter_id: form.encounter_id || null,
        observed_at: form.observed_at,
        value_numeric: numVal,
        value_text: textVal,
        unit: form.unit || null,
        reference_low: form.ref_low ? Number(form.ref_low) : null,
        reference_high: form.ref_high ? Number(form.ref_high) : null,
        hospital_or_lab: form.hospital || null,
      };
      if (observation) await api.patch(`/api/observations/${observation.id}`, payload);
      else await api.post("/api/observations", payload);
      toast(observation ? "指标记录已更新" : "指标已录入");
      onSaved();
    } catch (e) {
      setMsg(errorMessage(e, "保存失败"));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Modal title={observation ? "编辑指标记录" : "录入指标(手工录入即确认)"} onClose={onClose}>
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
          <Field label="数值或文本结果">
            <input className={inputCls} placeholder="如 7.2 或 阴性" value={form.value}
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
          <Field label="关联就诊(可选)">
            <select className={inputCls} value={form.encounter_id}
              onChange={(e) => setForm({ ...form, encounter_id: e.target.value })}>
              <option value="">不关联</option>
              {encounters.map((e) => <option key={e.id} value={e.id}>{e.label}</option>)}
            </select>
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
          <Button onClick={save} disabled={busy}>{busy ? "保存中…" : "保存"}</Button>
        </div>
      </div>
    </Modal>
  );
}

function DictModal({ categories, indicators, onClose, onChange, onSeed }: {
  categories: Category[]; indicators: Indicator[];
  onClose: () => void; onChange: () => void; onSeed: () => void;
}) {
  const [catName, setCatName] = useState("");
  const [indName, setIndName] = useState("");
  const [indAliases, setIndAliases] = useState("");
  const [indCat, setIndCat] = useState("");
  const [editingInd, setEditingInd] = useState<Indicator | null>(null);
  const [editingCat, setEditingCat] = useState<Category | null>(null);

  async function act(fn: () => Promise<unknown>, msg: string) {
    try {
      await fn();
      toast(msg);
      onChange();
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  return (
    <Modal title="指标字典" onClose={onClose} wide>
      <div className="space-y-4 text-sm">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <p className="text-xs text-ink-secondary">别名用于把报告中的不同写法(如 Cr / 血肌酐)归一到同一指标。</p>
          <Button variant="subtle" className="!px-2.5 !py-1 text-xs" onClick={onSeed}>载入常用指标</Button>
        </div>

        <div>
          <h4 className="mb-1 text-xs font-semibold text-ink-secondary">类别</h4>
          <div className="mb-2 flex flex-wrap gap-1.5">
            {categories.map((c) => (
              <span key={c.id} className="inline-flex items-center gap-1 rounded-lg bg-gray-100 px-2 py-1 text-xs">
                {editingCat?.id === c.id ? (
                  <>
                    <input className="w-24 rounded border border-line px-1" value={editingCat.name}
                      onChange={(e) => setEditingCat({ ...editingCat, name: e.target.value })} />
                    <button className="text-primary" onClick={() => act(async () => {
                      await api.patch(`/api/indicator-categories/${c.id}`, { name: editingCat.name.trim() });
                      setEditingCat(null);
                    }, "类别已改名")}>存</button>
                    <button onClick={() => setEditingCat(null)}>取消</button>
                  </>
                ) : (
                  <>
                    <button onClick={() => setEditingCat(c)} title="点击改名">{c.name}</button>
                    <button className="text-gray-400 hover:text-red-600" aria-label={`删除类别${c.name}`}
                      onClick={() => act(() => api.delete(`/api/indicator-categories/${c.id}`), "类别已删除")}>✕</button>
                  </>
                )}
              </span>
            ))}
          </div>
          <div className="flex gap-2">
            <input className={inputCls} placeholder="新增类别,如:肾功能" value={catName}
              onChange={(e) => setCatName(e.target.value)} />
            <Button variant="ghost" onClick={() => {
              if (!catName.trim()) return;
              act(async () => {
                await api.post("/api/indicator-categories", { name: catName.trim() });
                setCatName("");
              }, "类别已添加");
            }}>添加类别</Button>
          </div>
        </div>

        <div className="rounded-xl border border-line p-3">
          <h4 className="mb-2 text-xs font-semibold text-ink-secondary">{editingInd ? "编辑指标" : "新增指标"}</h4>
          <div className="grid grid-cols-1 gap-2 sm:grid-cols-4">
            <select aria-label="所属类别" className={inputCls} value={indCat} onChange={(e) => setIndCat(e.target.value)}>
              <option value="">所属类别…</option>
              {categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
            <input className={inputCls} placeholder="标准名" value={indName}
              onChange={(e) => setIndName(e.target.value)} />
            <input className={inputCls} placeholder="别名,逗号分隔" value={indAliases}
              onChange={(e) => setIndAliases(e.target.value)} />
            <div className="flex gap-1">
              <Button variant="ghost" onClick={() => {
                if (!indName.trim()) return;
                const payload = {
                  canonical_name: indName.trim(), category_id: indCat || null,
                  aliases: indAliases.split(/[,，]/).map((s) => s.trim()).filter(Boolean),
                  is_active: editingInd?.is_active ?? true,
                };
                act(async () => {
                  if (editingInd) await api.patch(`/api/indicators/${editingInd.id}`, payload);
                  else await api.post("/api/indicators", payload);
                  setIndName(""); setIndAliases(""); setIndCat(""); setEditingInd(null);
                }, editingInd ? "指标已更新" : "指标已添加");
              }}>{editingInd ? "保存" : "添加"}</Button>
              {editingInd && (
                <Button variant="subtle" onClick={() => { setEditingInd(null); setIndName(""); setIndAliases(""); setIndCat(""); }}>
                  取消
                </Button>
              )}
            </div>
          </div>
        </div>

        <div className="max-h-64 overflow-y-auto rounded-lg border border-line">
          <TableWrap>
            <table className="w-full min-w-120 text-sm">
              <thead>
                <tr className="border-b border-line bg-gray-50 text-left text-xs text-ink-secondary">
                  <th className="px-3 py-2 font-medium">标准名</th>
                  <th className="font-medium">类别</th>
                  <th className="font-medium">别名</th>
                  <th className="font-medium">状态</th>
                  <th className="font-medium">操作</th>
                </tr>
              </thead>
              <tbody>
                {indicators.map((i) => (
                  <tr key={i.id} className="border-b border-line last:border-0">
                    <td className="whitespace-nowrap px-3 py-2 font-medium">{i.canonical_name}</td>
                    <td className="whitespace-nowrap text-ink-secondary">
                      {categories.find((c) => c.id === i.category_id)?.name ?? "—"}
                    </td>
                    <td className="text-ink-secondary">{i.aliases.join("、") || "—"}</td>
                    <td>
                      <button className="text-xs text-primary hover:underline"
                        onClick={() => act(() => api.patch(`/api/indicators/${i.id}`, {
                          canonical_name: i.canonical_name, category_id: i.category_id,
                          aliases: i.aliases, is_active: !i.is_active,
                        }), i.is_active ? "已停用" : "已启用")}>
                        {i.is_active ? "启用中" : "已停用"}
                      </button>
                    </td>
                    <td className="whitespace-nowrap">
                      <button className="mr-2 text-xs text-primary hover:underline"
                        onClick={() => {
                          setEditingInd(i); setIndName(i.canonical_name);
                          setIndAliases(i.aliases.join(", ")); setIndCat(i.category_id ?? "");
                        }}>编辑</button>
                      <button className="text-xs text-red-600 hover:underline"
                        onClick={() => act(() => api.delete(`/api/indicators/${i.id}`), "指标已删除")}>删除</button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableWrap>
        </div>
      </div>
    </Modal>
  );
}

function UnitChart({ group }: { group: Trend["unit_groups"][number] }) {
  if (group.points.length === 0) return null;
  return (
    <Suspense fallback={<div className="mt-2 flex h-56 items-center justify-center text-xs text-ink-secondary">图表加载中…</div>}>
      <TrendChart unit={group.unit} points={group.points} />
    </Suspense>
  );
}
