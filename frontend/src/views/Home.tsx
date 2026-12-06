import { useCallback, useEffect, useState } from "react";
import { api, type Member } from "../api";
import PendingReview from "../components/PendingReview";
import { navigate } from "../router";
import { Badge, Button, Card, EmptyState, ListSkeleton, PageHeader } from "../ui";

type Todo = {
  id: string; title: string; action_type: string; status: string;
  due_at: string | null; overdue: boolean;
};

type HomeData = {
  recent_encounters: { id: string; encounter_date: string | null; hospital: string | null; department: string | null; diagnosis_text: string | null }[];
  overdue_todos: Todo[];
  upcoming_todos: Todo[];
  inbox_count: number;
  pending_confirmations: { observations: number; condition_links: number; expenses: number; medications?: number; total: number };
  year_expense: { year: number; total_cents: number; self_pay_cents: number; count: number };
};

const TODO_TYPE: Record<string, string> = {
  followup: "复诊", exam: "检查/检验", document: "资料补办",
  reimbursement: "报销", other: "其他",
};

export default function Home({ member, members, onAddMember }: {
  member: Member | null; members: Member[]; onAddMember?: () => void;
}) {
  const [data, setData] = useState<HomeData | null>(null);
  const [showPending, setShowPending] = useState(false);
  const memberId = member?.id ?? "";

  const refresh = useCallback(() => {
    if (!memberId) return;
    api.get<HomeData>(`/api/home?member_id=${memberId}`).then(setData).catch(() => {});
  }, [memberId]);

  useEffect(() => { refresh(); }, [refresh]);

  if (!member) {
    return (
      <EmptyState title="先添加一位家庭成员"
        hint="所有就诊资料都挂在成员名下。添加自己或家人后即可开始上传单据。"
        action={<Button onClick={() => (onAddMember ? onAddMember() : navigate("settings"))}>添加家庭成员</Button>} />
    );
  }
  if (!data) return <ListSkeleton rows={4} />;

  const empty = data.recent_encounters.length === 0 && data.inbox_count === 0;

  return (
    <div>
      <PageHeader
        title={`${member.display_name} 的档案`}
        desc="就诊资料的总览与今日事项"
        actions={<Button onClick={() => navigate("inbox")}>上传单据</Button>}
      />

      {empty && (
        <div className="mb-5">
          <EmptyState
            title="还没有任何资料"
            hint={`第一步:上传 ${member.display_name} 的就诊单据(PDF/照片);第二步:等待自动 OCR 与分析;第三步:在收件箱核对候选并归并成就诊记录。`}
            action={<Button onClick={() => navigate("inbox")}>去上传第一份单据</Button>}
          />
        </div>
      )}

      <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatCard label="待整理单据" value={data.inbox_count} tone={data.inbox_count > 0 ? "amber" : "gray"}
          onClick={() => navigate("inbox")} />
        <StatCard label="待确认记录" value={data.pending_confirmations.total}
          tone={data.pending_confirmations.total > 0 ? "amber" : "gray"}
          onClick={() => setShowPending(true)} />
        <StatCard label="逾期待办" value={data.overdue_todos.length}
          tone={data.overdue_todos.length > 0 ? "red" : "gray"} onClick={() => navigate("todos")} />
        <StatCard label={`${data.year_expense.year} 年费用`}
          value={`¥${(data.year_expense.total_cents / 100).toFixed(2)}`} tone="teal"
          onClick={() => navigate("expenses")} />
      </div>

      <div className="mt-5 grid grid-cols-1 gap-5 lg:grid-cols-2">
        <Card className="p-5">
          <div className="mb-3 flex items-center justify-between">
            <h2 className="text-sm font-semibold">待办事项</h2>
            <Button variant="subtle" className="!px-2 !py-1 text-xs" onClick={() => navigate("todos")}>
              全部待办 →
            </Button>
          </div>
          {data.overdue_todos.length === 0 && data.upcoming_todos.length === 0 ? (
            <p className="py-4 text-center text-sm text-ink-secondary">暂无待办</p>
          ) : (
            <ul className="divide-y divide-line">
              {[...data.overdue_todos, ...data.upcoming_todos].slice(0, 6).map((t) => (
                <li key={t.id} className="flex items-center gap-2 py-2.5 text-sm">
                  <Badge tone={t.overdue ? "red" : "gray"}>{TODO_TYPE[t.action_type] ?? t.action_type}</Badge>
                  <span className="flex-1">{t.title}</span>
                  {t.due_at && (
                    <span className={`tnum text-xs ${t.overdue ? "font-medium text-red-600" : "text-ink-secondary"}`}>
                      {t.overdue ? "已逾期 " : ""}{t.due_at}
                    </span>
                  )}
                </li>
              ))}
            </ul>
          )}
        </Card>

        <Card className="p-5">
          <div className="mb-3 flex items-center justify-between">
            <h2 className="text-sm font-semibold">近期就诊</h2>
            <Button variant="subtle" className="!px-2 !py-1 text-xs" onClick={() => navigate("encounters")}>
              全部就诊 →
            </Button>
          </div>
          {data.recent_encounters.length === 0 ? (
            <p className="py-4 text-center text-sm text-ink-secondary">暂无就诊记录</p>
          ) : (
            <ul className="divide-y divide-line">
              {data.recent_encounters.map((e) => (
                <li key={e.id}>
                  <button className="flex w-full items-center gap-3 py-2.5 text-left text-sm hover:bg-gray-50"
                    onClick={() => navigate("encounter", e.id)}>
                    <span className="tnum w-20 shrink-0 text-ink-secondary">{e.encounter_date ?? "未定"}</span>
                    <span className="flex-1 truncate">{e.hospital ?? "未知医院"} · {e.department ?? ""}</span>
                    {e.diagnosis_text && (
                      <span className="hidden max-w-40 truncate text-xs text-ink-secondary md:block">
                        {e.diagnosis_text}
                      </span>
                    )}
                  </button>
                </li>
              ))}
            </ul>
          )}
        </Card>
      </div>
      {showPending && (
        <PendingReview member={member} onClose={() => setShowPending(false)} onChanged={refresh} />
      )}
    </div>
  );
}

function StatCard({ label, value, tone, onClick }: {
  label: string; value: number | string; tone: "gray" | "amber" | "red" | "teal"; onClick: () => void;
}) {
  const tones = {
    gray: "text-ink",
    amber: "text-amber-600",
    red: "text-red-600",
    teal: "text-primary",
  };
  return (
    <button onClick={onClick}
      className="rounded-xl border border-line bg-surface p-4 text-left shadow-sm transition-colors hover:border-primary">
      <div className="text-xs text-ink-secondary">{label}</div>
      <div className={`tnum mt-1.5 text-2xl font-semibold ${tones[tone]}`}>{value}</div>
    </button>
  );
}
