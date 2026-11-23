import { useEffect, useState } from "react";
import { api, setCsrf, type Member } from "./api";
import Login from "./views/Login";
import Home from "./views/Home";
import UploadInbox from "./views/UploadInbox";
import Timeline from "./views/Timeline";
import Conditions from "./views/Conditions";
import Indicators from "./views/Indicators";
import Search from "./views/Search";
import Todos from "./views/Todos";
import Expenses from "./views/Expenses";

type View = "home" | "timeline" | "upload" | "conditions" | "indicators" | "search" | "todos" | "expenses" | "members" | "settings";

type Meta = {
  archive_backend: string;
  medical_analysis_provider: string;
  fhir_mapping_version: string;
  ai: { enabled: boolean };
};

export default function App() {
  const [authed, setAuthed] = useState<boolean | null>(null);
  const [view, setView] = useState<View>("home");
  const [members, setMembers] = useState<Member[]>([]);
  const [meta, setMeta] = useState<Meta | null>(null);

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
    api.get<Member[]>("/api/members").then(setMembers).catch(() => {});
    api.get<Meta>("/api/meta").then(setMeta).catch(() => {});
  }, [authed, view]);

  if (authed === null) return <main className="p-8">加载中…</main>;
  if (!authed) return <Login onLogin={() => setAuthed(true)} />;

  const tabs: { key: View; label: string }[] = [
    { key: "home", label: "首页" },
    { key: "timeline", label: "就诊时间线" },
    { key: "upload", label: "上传 / 收件箱" },
    { key: "todos", label: "待办" },
    { key: "expenses", label: "费用" },
    { key: "conditions", label: "疾病档案" },
    { key: "indicators", label: "指标档案" },
    { key: "search", label: "搜索" },
    { key: "members", label: "家庭成员" },
    { key: "settings", label: "设置" },
  ];

  return (
    <main className="mx-auto max-w-4xl p-4">
      <header className="mb-4 flex items-center gap-4 border-b pb-3">
        <h1 className="text-lg font-bold">本地就诊档案</h1>
        <nav className="flex gap-1">
          {tabs.map((t) => (
            <button
              key={t.key}
              className={`rounded px-3 py-1 text-sm ${
                view === t.key ? "bg-blue-600 text-white" : "hover:bg-gray-100"
              }`}
              onClick={() => setView(t.key)}
            >
              {t.label}
            </button>
          ))}
        </nav>
        <span className="flex-1" />
        <button
          className="text-sm text-gray-500 underline"
          onClick={async () => {
            await api.post("/api/auth/logout");
            setCsrf(null);
            setAuthed(false);
          }}
        >
          退出
        </button>
      </header>

      {view === "home" && <Home members={members} onNavigate={(v) => setView(v as View)} />}
      {view === "timeline" && <Timeline members={members} />}
      {view === "upload" && <UploadInbox members={members} />}
      {view === "todos" && <Todos members={members} />}
      {view === "expenses" && <Expenses members={members} />}
      {view === "conditions" && <Conditions />}
      {view === "indicators" && <Indicators members={members} />}
      {view === "search" && <Search members={members} />}
      {view === "members" && <Members members={members} onChange={setMembers} />}
      {view === "settings" && meta && <Settings meta={meta} />}

      <footer className="mt-8 border-t pt-3 text-xs text-gray-400">
        数据仅保存在本机 · 本系统不提供医疗建议 · 演示数据均为虚构
      </footer>
    </main>
  );
}

function Members({ members, onChange }: { members: Member[]; onChange: (m: Member[]) => void }) {
  const [name, setName] = useState("");
  const [birthYear, setBirthYear] = useState("");

  async function add() {
    if (!name.trim()) return;
    await api.post("/api/members", {
      display_name: name.trim(),
      birth_year: birthYear ? Number(birthYear) : null,
    });
    setName("");
    setBirthYear("");
    onChange(await api.get<Member[]>("/api/members"));
  }

  return (
    <section className="rounded border bg-white p-4">
      <h2 className="font-semibold">家庭成员</h2>
      <p className="mt-1 text-xs text-gray-500">家庭成员是档案主体,不是登录账号。</p>
      <ul className="mt-3 divide-y text-sm">
        {members.map((m) => (
          <li key={m.id} className="py-2">
            {m.display_name}
            {m.birth_year && <span className="text-gray-500">({m.birth_year} 年生)</span>}
          </li>
        ))}
      </ul>
      <div className="mt-3 flex gap-2">
        <input className="rounded border p-2 text-sm" placeholder="姓名/称呼"
          value={name} onChange={(e) => setName(e.target.value)} />
        <input className="w-28 rounded border p-2 text-sm" placeholder="出生年(可选)"
          value={birthYear} onChange={(e) => setBirthYear(e.target.value)} />
        <button className="rounded bg-blue-600 px-3 py-1 text-sm text-white" onClick={add}>
          添加
        </button>
      </div>
    </section>
  );
}

function Settings({ meta }: { meta: Meta }) {
  return (
    <section className="rounded border bg-white p-4 text-sm">
      <h2 className="font-semibold">设置</h2>
      <dl className="mt-3 space-y-2">
        <div className="flex justify-between"><dt>归档后端</dt><dd>{meta.archive_backend}</dd></div>
        <div className="flex justify-between"><dt>医疗分析</dt><dd>{meta.medical_analysis_provider}</dd></div>
        <div className="flex justify-between"><dt>FHIR 映射版本</dt><dd>{meta.fhir_mapping_version}</dd></div>
        <div className="flex justify-between">
          <dt>AI</dt><dd>{meta.ai.enabled ? "已启用" : "未启用(首版不启用)"}</dd>
        </div>
      </dl>
      <p className="mt-4 text-xs text-gray-500">
        备份与恢复、第三方组件说明、数据安全说明见项目 README 与 docs/。
      </p>
    </section>
  );
}
