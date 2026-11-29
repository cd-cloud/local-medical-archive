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
  { name: "home", label: "首页", mobileLabel: "首页", desc: "档案总览与今日事项", icon: "M3 12l9-8 9 8M5 10v10h5v-6h4v6h5V10" },
  { name: "inbox", label: "收件箱", mobileLabel: "收件箱", desc: "上传与整理单据", icon: "M4 4h16v12h-5l-2 3h-2l-2-3H4V4z" },
  { name: "encounters", label: "就诊", mobileLabel: "就诊", desc: "按时间查看就诊记录", icon: "M12 8v4l3 2M12 21a9 9 0 110-18 9 9 0 010 18z" },
  { name: "indicators", label: "指标", mobileLabel: "指标", desc: "化验指标长期趋势", icon: "M4 19V5M4 15l5-5 4 4 7-8" },
  { name: "conditions", label: "疾病", mobileLabel: "疾病档案", desc: "按疾病串联资料", icon: "M12 4v16M8 8h8M6 16h12" },
  { name: "todos", label: "待办", mobileLabel: "待办事项", desc: "复诊、检查与报销提醒", icon: "M5 13l4 4L19 7" },
  { name: "expenses", label: "费用", mobileLabel: "费用报销", desc: "医疗花费与报销记录", icon: "M12 3v18M17 6H9.5a3 3 0 000 6h5a3 3 0 010 6H6" },
  { name: "search", label: "搜索", mobileLabel: "统一搜索", desc: "查医院、药名、指标", icon: "M11 19a8 8 0 110-16 8 8 0 010 16zm10 2l-4-4" },
  { name: "settings", label: "设置", mobileLabel: "系统设置", desc: "成员、AI、备份与安全", icon: "M12 15a3 3 0 100-6 3 3 0 000 6zm8-3a8 8 0 01-.2 1.7l2 1.6-2 3.4-2.4-1a8 8 0 01-1.5.9L15.5 21h-7l-.4-2.4a8 8 0 01-1.5-.9l-2.4 1-2-3.4 2-1.6A8 8 0 014 12" },
];

const MOBILE_PRIMARY = ["home", "inbox", "encounters", "indicators"];
const MOBILE_MORE = ["conditions", "todos", "expenses", "search", "settings"];

function NavIcon({ d, className = "h-5 w-5" }: { d: string; className?: string }) {
  return (
    <svg className={`${className} shrink-0`} viewBox="0 0 24 24" fill="none"
      stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">
      <path d={d} />
    </svg>
  );
}

type ThemeMode = "auto" | "light" | "dark";

function applyTheme(mode: ThemeMode) {
  const root = document.documentElement;
  if (mode === "auto") root.removeAttribute("data-theme");
  else root.setAttribute("data-theme", mode);
}

const THEME_LABELS: Record<ThemeMode, string> = {
  auto: "外观:跟随系统",
  light: "外观:浅色",
  dark: "外观:深色",
};

export default function App() {
  const [authed, setAuthed] = useState<boolean | null>(null);
  const [members, setMembers] = useState<Member[]>([]);
  const [membersLoaded, setMembersLoaded] = useState(false);
  const [memberId, setMemberId] = useState<string>(
    () => localStorage.getItem("lma_member") ?? ""
  );
  const [theme, setTheme] = useState<ThemeMode>(() => {
    const saved = localStorage.getItem("lma_theme");
    return saved === "light" || saved === "dark" ? saved : "auto";
  });
  const [backendOk, setBackendOk] = useState<boolean | null>(null);
  const [onboardingDismissed, setOnboardingDismissed] = useState(false);
  const [showMore, setShowMore] = useState(false);
  const route = useRoute();

  useEffect(() => {
    applyTheme(theme);
    localStorage.setItem("lma_theme", theme);
  }, [theme]);

  function cycleTheme() {
    setTheme((t) => (t === "auto" ? "dark" : t === "dark" ? "light" : "auto"));
  }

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

  // 仅在登录态变化时加载成员与健康检查,避免每次切页重复发请求
  useEffect(() => {
    if (!authed) {
      setMembersLoaded(false);
      return;
    }
    api.get<Member[]>("/api/members")
      .then((list) => { setMembers(list); setMembersLoaded(true); })
      .catch(() => {});
    api.get("/api/health").then(() => setBackendOk(true)).catch(() => setBackendOk(false));
  }, [authed]);

  useEffect(() => {
    if (!authed) return;
    if (!members.find((m) => m.id === memberId)) {
      const next = members[0]?.id ?? "";
      setMemberId(next);
      localStorage.setItem("lma_member", next);
    }
  }, [authed, members, memberId]);

  useEffect(() => { setShowMore(false); }, [route.name]);

  function switchMember(id: string) {
    setMemberId(id);
    localStorage.setItem("lma_member", id);
  }

  async function logout() {
    await api.post("/api/auth/logout");
    setCsrf(null);
    setAuthed(false);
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
  const showOnboarding = membersLoaded && members.length === 0 && !onboardingDismissed && route.name !== "settings";
  const moreActive = MOBILE_MORE.includes(active);

  return (
    <div className="min-h-screen">
      <ToastHost />

      {/* 手机端顶栏:标题 + 成员切换 */}
      <header className="sticky top-0 z-10 flex h-14 items-center justify-between gap-3 border-b border-line bg-surface px-4 sm:hidden">
        <div className="flex items-center gap-2">
          <span className="flex h-7 w-7 items-center justify-center rounded-lg bg-primary text-sm font-bold text-white">档</span>
          <span className="text-sm font-semibold">本地就诊档案</span>
        </div>
        <select aria-label="当前家庭成员"
          className="max-w-36 truncate rounded-lg border border-line bg-surface px-2 py-1.5 text-sm"
          value={memberId} onChange={(e) => switchMember(e.target.value)}>
          {members.length === 0 && <option value="">请先添加成员</option>}
          {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
        </select>
      </header>

      {/* 桌面端侧边栏 */}
      <aside className="fixed inset-y-0 left-0 z-10 hidden w-52 flex-col border-r border-line bg-surface sm:flex">
        <div className="flex h-14 items-center gap-2 border-b border-line px-4">
          <span className="flex h-7 w-7 items-center justify-center rounded-lg bg-primary text-sm font-bold text-white">档</span>
          <span className="text-sm font-semibold">本地就诊档案</span>
        </div>
        <div className="border-b border-line p-2">
          <select aria-label="当前家庭成员"
            className="w-full rounded-lg border border-line bg-surface px-2 py-1.5 text-sm"
            value={memberId} onChange={(e) => switchMember(e.target.value)}>
            {members.length === 0 && <option value="">请先添加成员</option>}
            {members.map((m) => <option key={m.id} value={m.id}>{m.display_name}</option>)}
          </select>
        </div>
        <nav className="flex-1 space-y-0.5 overflow-y-auto p-2">
          {NAV.map((n) => (
            <button key={n.name} aria-label={n.label} onClick={() => navigate(n.name)}
              className={`flex w-full items-center gap-3 rounded-lg px-3 py-2 text-sm transition-colors ${
                active === n.name ? "bg-primary-soft font-medium text-primary" : "text-ink-secondary hover:bg-gray-50 hover:text-ink"
              }`}>
              <NavIcon d={n.icon} className="h-4.5 w-4.5" />
              <span>{n.label}</span>
            </button>
          ))}
        </nav>
        <div className="border-t border-line p-3">
          <div className="mb-2 flex items-center gap-2 px-1 text-xs text-ink-secondary">
            <StatusDot ok={backendOk} />
            {backendOk === false ? "服务连接异常" : "本地运行中"}
          </div>
          <button className="mb-1 w-full rounded-lg px-3 py-1.5 text-left text-xs text-ink-secondary hover:bg-gray-50"
            onClick={cycleTheme}>
            {THEME_LABELS[theme]}
          </button>
          <button className="w-full rounded-lg px-3 py-1.5 text-left text-xs text-ink-secondary hover:bg-gray-50"
            onClick={logout}>
            退出登录
          </button>
        </div>
      </aside>

      {/* 内容区 */}
      <main className="px-4 pb-24 pt-4 sm:ml-52 sm:px-8 sm:py-6 sm:pb-6">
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
          {route.name === "settings" && (
            <Settings members={members} onMembersChange={(list) => { setMembers(list); setMembersLoaded(true); }} />
          )}
          <footer className="mt-10 border-t border-line pt-4 text-xs text-gray-400">
            数据仅保存在本机 · 本系统不提供医疗建议 · 演示数据均为虚构
          </footer>
        </div>
      </main>

      {/* 手机端底部文字导航 */}
      <nav aria-label="底部导航"
        className="fixed inset-x-0 bottom-0 z-20 grid grid-cols-5 border-t border-line bg-surface pb-[env(safe-area-inset-bottom)] sm:hidden">
        {MOBILE_PRIMARY.map((name) => {
          const n = NAV.find((x) => x.name === name)!;
          const isActive = active === name;
          return (
            <button key={name} aria-label={n.label} onClick={() => navigate(name)}
              className={`flex flex-col items-center justify-center gap-1 py-2 text-[11px] ${
                isActive ? "font-medium text-primary" : "text-ink-secondary"
              }`}>
              <NavIcon d={n.icon} />
              <span>{n.mobileLabel}</span>
            </button>
          );
        })}
        <button aria-label="更多" onClick={() => setShowMore(true)}
          className={`flex flex-col items-center justify-center gap-1 py-2 text-[11px] ${
            moreActive ? "font-medium text-primary" : "text-ink-secondary"
          }`}>
          <svg className="h-5 w-5" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round">
            <circle cx="5" cy="12" r="1.5" /><circle cx="12" cy="12" r="1.5" /><circle cx="19" cy="12" r="1.5" />
          </svg>
          <span>更多</span>
        </button>
      </nav>

      {/* 手机端「更多」抽屉 */}
      {showMore && (
        <div className="fixed inset-0 z-30 flex items-end bg-black/40 sm:hidden" onClick={(e) => e.target === e.currentTarget && setShowMore(false)}>
          <div className="w-full rounded-t-2xl bg-surface p-5 pb-8 shadow-xl">
            <div className="mb-4 flex items-center justify-between">
              <h2 className="text-base font-semibold">全部功能</h2>
              <button aria-label="关闭" className="rounded-lg p-1 text-gray-400" onClick={() => setShowMore(false)}>✕</button>
            </div>
            <div className="grid grid-cols-3 gap-3">
              {MOBILE_MORE.map((name) => {
                const n = NAV.find((x) => x.name === name)!;
                return (
                  <button key={name} aria-label={n.label} onClick={() => navigate(name)}
                    className={`flex flex-col items-center gap-2 rounded-xl border px-2 py-4 text-xs ${
                      active === name ? "border-primary bg-primary-soft text-primary" : "border-line text-ink"
                    }`}>
                    <NavIcon d={n.icon} className="h-6 w-6" />
                    <span className="font-medium">{n.mobileLabel}</span>
                  </button>
                );
              })}
            </div>
            <div className="mt-5 flex items-center justify-between gap-2 border-t border-line pt-4 text-xs text-ink-secondary">
              <span className="flex items-center gap-1.5">
                <StatusDot ok={backendOk} />{backendOk === false ? "服务连接异常" : "数据仅保存在本机"}
              </span>
              <div className="flex items-center gap-1">
                <button className="rounded-lg px-2.5 py-1.5 hover:bg-gray-50" onClick={cycleTheme}>{THEME_LABELS[theme]}</button>
                <button className="rounded-lg px-3 py-1.5 text-red-600 hover:bg-red-50" onClick={logout}>退出登录</button>
              </div>
            </div>
          </div>
        </div>
      )}

      {showOnboarding && (
        <Onboarding
          onSkip={() => setOnboardingDismissed(true)}
          onDone={(list, selectedId) => {
            setMembers(list);
            setMembersLoaded(true);
            switchMember(selectedId);
            setOnboardingDismissed(true);
            toast("准备就绪,可以开始上传单据了");
          }}
        />
      )}
    </div>
  );
}
