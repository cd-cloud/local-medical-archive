import { useEffect, useState } from "react";
import { api, type Member } from "../api";

type Todo = {
  id: string; title: string; action_type: string; status: string;
  due_at: string | null; overdue: boolean;
};

type HomeData = {
  recent_encounters: { id: string; encounter_date: string | null; hospital: string | null; department: string | null; diagnosis_text: string | null }[];
  overdue_todos: Todo[];
  upcoming_todos: Todo[];
  inbox_count: number;
  pending_confirmations: { observations: number; condition_links: number; expenses: number; total: number };
  year_expense: { year: number; total_cents: number; self_pay_cents: number; count: number };
};

const TODO_TYPE: Record<string, string> = {
  followup: "复诊", exam: "检查/检验", document: "资料补办",
  reimbursement: "报销", other: "其他",
};

/** 首页:近期就诊、待办、待整理、待确认、本年费用、快捷上传。 */
export default function Home({ members, onNavigate }: {
  members: Member[];
  onNavigate: (view: string) => void;
}) {
  const [memberId, setMemberId] = useState("");
  const [data, setData] = useState<HomeData | null>(null);

  useEffect(() => {
    const q = memberId ? `?member_id=${memberId}` : "";
    api.get<HomeData>(`/api/home${q}`).then(setData).catch(() => {});
  }, [memberId]);

  if (!data) return <p className="text-sm text-gray-500">加载中…</p>;

  return (
    <div className="space-y-4">
      <div className="flex items-center gap-2">
        <h2 className="text-lg font-semibold">首页</h2>
        <span className="flex-1" />
        <select className="rounded border p-1 text-sm" value={memberId}
          onChange={(e) => setMemberId(e.target.value)}>
          <option value="">全部成员</option>
          {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
        </select>
        <button className="rounded bg-blue-600 px-3 py-1 text-sm text-white"
          onClick={() => onNavigate("upload")}>
          上传单据
        </button>
      </div>

      <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        <StatCard label="待整理单据" value={data.inbox_count} warn={data.inbox_count > 0}
          onClick={() => onNavigate("upload")} />
        <StatCard label="待确认记录" value={data.pending_confirmations.total}
          warn={data.pending_confirmations.total > 0} onClick={() => onNavigate("upload")} />
        <StatCard label="逾期待办" value={data.overdue_todos.length}
          warn={data.overdue_todos.length > 0} onClick={() => onNavigate("todos")} />
        <StatCard label={`${data.year_expense.year} 年费用`}
          value={`¥${(data.year_expense.total_cents / 100).toFixed(2)}`}
          onClick={() => onNavigate("expenses")} />
      </div>

      {data.overdue_todos.length > 0 && (
        <section className="rounded border border-red-200 bg-red-50 p-4">
          <h3 className="font-semibold text-red-800">逾期待办</h3>
          <ul className="mt-1 text-sm">
            {data.overdue_todos.map((t) => (
              <li key={t.id} className="py-0.5">
                <span className="mr-1 rounded bg-red-100 px-1 text-xs text-red-700">
                  {TODO_TYPE[t.action_type] ?? t.action_type}
                </span>
                {t.title} <span className="text-xs text-red-600">截止 {t.due_at}</span>
              </li>
            ))}
          </ul>
        </section>
      )}

      <section className="rounded border bg-white p-4">
        <h3 className="font-semibold">近期就诊</h3>
        {data.recent_encounters.length === 0 ? (
          <p className="mt-1 text-sm text-gray-500">还没有就诊记录。</p>
        ) : (
          <ul className="mt-1 text-sm">
            {data.recent_encounters.map((e) => (
              <li key={e.id} className="py-1">
                {e.encounter_date ?? "未定日期"} · {e.hospital} · {e.department}
                {e.diagnosis_text && <span className="text-gray-500"> — {e.diagnosis_text}</span>}
              </li>
            ))}
          </ul>
        )}
      </section>

      <section className="rounded border bg-white p-4">
        <h3 className="font-semibold">近期事项</h3>
        {data.upcoming_todos.length === 0 ? (
          <p className="mt-1 text-sm text-gray-500">暂无待办。</p>
        ) : (
          <ul className="mt-1 text-sm">
            {data.upcoming_todos.map((t) => (
              <li key={t.id} className="py-1">
                <span className="mr-1 rounded bg-gray-100 px-1 text-xs">
                  {TODO_TYPE[t.action_type] ?? t.action_type}
                </span>
                {t.title} {t.due_at && <span className="text-xs text-gray-500">截止 {t.due_at}</span>}
              </li>
            ))}
          </ul>
        )}
      </section>
    </div>
  );
}

function StatCard({ label, value, warn, onClick }: {
  label: string; value: number | string; warn?: boolean; onClick?: () => void;
}) {
  return (
    <button
      className={`rounded border p-3 text-left hover:border-blue-400 ${
        warn ? "border-amber-300 bg-amber-50" : "bg-white"
      }`}
      onClick={onClick}
    >
      <div className="text-xs text-gray-500">{label}</div>
      <div className="mt-1 text-xl font-semibold">{value}</div>
    </button>
  );
}
