import { useEffect, useState } from "react";
import { api, setCsrf, type Member } from "./api";
import Onboarding from "./components/Onboarding";
import { navigate, useRoute } from "./router";
import { StatusDot, ToastHost, toast } from "./ui";
import Login from "./views/Login";
import Home from "./views/Home";
import Inbox from "./views/Inbox";
import Encounters from "./views/Encounters";
import EncounterDetail from "./views/EncounterDetail";
import Conditions from "./views/Conditions";
import Indicators from "./views/Indicators";
import Todos from "./views/Todos";
import Expenses from "./views/Expenses";
import Search from "./views/Search";
import Settings from "./views/Settings";

const NAV = [
  { name: "home", label: "首页", icon: "M3 12l9-8 9 8M5 10v10h5v-6h4v6h5V10" },
  { name: "inbox", label: "收件箱", icon: "M4 4h16v12h-5l-2 3h-2l-2-3H4V4z" },
  { name: "encounters", label: "就诊", icon: "M12 8v4l3 2M12 21a9 9 0 110-18 9 9 0 010 18z" },
  { name: "conditions", label: "疾病", icon: "M12 4v16M8 8h8M6 16h12" },
  { name: "indicators", label: "指标", icon: "M4 19V5M4 15l5-5 4 4 7-8" },
  { name: "todos", label: "待办", icon: "M5 13l4 4L19 7" },
  { name: "expenses", label: "费用", icon: "M12 3v18M17 6H9.5a3 3 0 000 6h5a3 3 0 010 6H6" },
  { name: "search", label: "搜索", icon: "M11 19a8 8 0 110-16 8 8 0 010 16zm10 2l-4-4" },
  { name: "settings", label: "设置", icon: "M12 15a3 3 0 100-6 3 3 0 000 6zm8-3a8 8 0 01-.2 1.7l2 1.6-2 3.4-2.4-1a8 8 0 01-1.5.9L15.5 21h-7l-.4-2.4a8 8 0 01-1.5-.9l-2.4 1-2-3.4 2-1.6A8 8 0 014 12" },
];

export default function App() {
  const [authed, setAuthed] = useState<boolean | null>(null);
  const [members, setMembers] = useState<Member[]>([]);
  const [memberId, setMemberId] = useState<string>(
    () => localStorage.getItem("lma_member") ?? ""
  );
  const [backendOk, setBackendOk] = useState<boolean | null>(null);
  const [onboardingDismissed, setOnboardingDismissed] = useState(false);
  const route = useRoute();

  useEffect(() => {
    const onUnauthorized = () => setAuthed(false);
    window.addEventListener("lma:unauthorized", onUnauthorized);
    return () => window.removeEventListener("lma:unauthorized", onUnauthorized);
  }, []);

  useEffect(() => {
    api
      .get<{ authenticated: boolean; csrf_token: string | null }>("/api/auth/status")
      .then((s) => {
        if (s.authenticated && s.csrf_token) setCsrf(s.csrf_token);
        setAuthed(s.authenticated);
      })
      .catch(() => setAuthed(false));
  }, []);

  useEffect(() => {
    if (!authed) return;
    api.get<Member[]>("/api/members").then((list) => {
      setMembers(list);
      // 当前成员失效(被删除)或未选择时,回退到第一个成员
      if (!list.find((m) => m.id === memberId)) {
        const next = list[0]?.id ?? "";
        setMemberId(next);
        localStorage.setItem("lma_member", next);
      }
    }).catch(() => {});
    api.get("/api/health").then(() => setBackendOk(true)).catch(() => setBackendOk(false));
  }, [authed, route.name]);

  function switchMember(id: string) {
    setMemberId(id);
    localStorage.setItem("lma_member", id);
  }

  if (authed === null) return <div className="p-10 text-center text-sm text-ink-secondary">加载中…</div>;
  if (!authed) {
    return (
      <>
        <ToastHost />
        <Login onLogin={() => setAuthed(true)} />
      </>
    );
  }

  const active = route.name === "encounter" ? "encounters" : route.name;
  const currentMember = members.find((m) => m.id === memberId) ?? null;
  const showOnboarding = members.length === 0 && !onboardingDismissed && route.name !== "settings";

  return (
    <div className="flex min-h-screen">
      <ToastHost />
      {/* 侧边栏 */}
      <aside className="fixed inset-y-0 left-0 z-10 flex w-16 flex-col border-r border-line bg-surface sm:w-52">
        <div className="flex h-14 items-center gap-2 border-b border-line px-4">
          <span className="flex h-7 w-7 items-center justify-center rounded-lg bg-primary text-sm font-bold text-white">档</span>
          <span className="hidden text-sm font-semibold sm:block">本地就诊档案</span>
        </div>
        {/* 当前档案主体:所有页面围绕该成员工作 */}
        <div className="border-b border-line p-2">
          <select
            className="w-full rounded-lg border border-line bg-surface px-2 py-1.5 text-sm"
            value={memberId}
            onChange={(e) => switchMember(e.target.value)}
          >
            {members.length === 0 && <option value="">请先添加成员</option>}
            {members.map((m) => (
              <option key={m.id} value={m.id}>{m.display_name}</option>
            ))}
          </select>
        </div>
        <nav className="flex-1 space-y-0.5 overflow-y-auto p-2">
          {NAV.map((n) => (
            <button
              key={n.name}
              onClick={() => navigate(n.name)}
              className={`flex w-full items-center gap-3 rounded-lg px-3 py-2 text-sm transition-colors ${
                active === n.name
                  ? "bg-primary-soft font-medium text-primary"
                  : "text-ink-secondary hover:bg-gray-50 hover:text-ink"
              }`}
            >
              <svg className="h-4.5 w-4.5 shrink-0" viewBox="0 0 24 24" fill="none"
                stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">
                <path d={n.icon} />
              </svg>
              <span className="hidden sm:block">{n.label}</span>
            </button>
          ))}
        </nav>
        <div className="border-t border-line p-3">
          <div className="mb-2 hidden items-center gap-2 px-1 text-xs text-ink-secondary sm:flex">
            <StatusDot ok={backendOk} />
            {backendOk === false ? "后端连接异常" : "本地运行中"}
          </div>
          <button
            className="w-full rounded-lg px-3 py-1.5 text-left text-xs text-ink-secondary hover:bg-gray-50"
            onClick={async () => {
              await api.post("/api/auth/logout");
              setCsrf(null);
              setAuthed(false);
            }}
          >
            退出登录
          </button>
        </div>
      </aside>

      {/* 内容区 */}
      <main className="ml-16 flex-1 px-4 py-6 sm:ml-52 sm:px-8">
        <div className="mx-auto max-w-5xl">
          {route.name === "home" && (
            <Home member={currentMember} members={members}
              onAddMember={() => setOnboardingDismissed(false)} />
          )}
          {route.name === "inbox" && <Inbox member={currentMember} members={members} />}
          {route.name === "encounters" && <Encounters member={currentMember} members={members} />}
          {route.name === "encounter" && route.param && (
            <EncounterDetail id={route.param} members={members} />
          )}
          {route.name === "conditions" && <Conditions members={members} memberId={memberId} />}
          {route.name === "indicators" && <Indicators member={currentMember} />}
          {route.name === "todos" && <Todos member={currentMember} members={members} />}
          {route.name === "expenses" && <Expenses member={currentMember} />}
          {route.name === "search" && <Search members={members} defaultMemberId={memberId} />}
          {route.name === "settings" && <Settings members={members} onMembersChange={setMembers} />}
          <footer className="mt-10 border-t border-line pt-4 text-xs text-gray-400">
            数据仅保存在本机 · 本系统不提供医疗建议 · 演示数据均为虚构
          </footer>
        </div>
      </main>
      {showOnboarding && (
        <Onboarding
          onSkip={() => setOnboardingDismissed(true)}
          onDone={(list, selectedId) => {
            setMembers(list);
            switchMember(selectedId);
            setOnboardingDismissed(true);
            toast("准备就绪,可以开始上传单据了");
          }}
        />
      )}
    </div>
  );
}
