import { useEffect, useState } from "react";
import { api, setCsrf } from "../api";

export default function Login({ onLogin }: { onLogin: () => void }) {
  const [initialized, setInitialized] = useState<boolean | null>(null);
  const [password, setPassword] = useState("");
  const [confirm, setConfirm] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    api
      .get<{ initialized: boolean }>("/api/auth/status")
      .then((s) => setInitialized(s.initialized))
      .catch(() => setError("无法连接后端"));
  }, []);

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setError(null);
    if (!initialized && password !== confirm) {
      setError("两次输入的密码不一致");
      return;
    }
    setBusy(true);
    try {
      const r = await api.post<{ csrf_token: string }>(
        initialized ? "/api/auth/login" : "/api/auth/setup",
        { password }
      );
      setCsrf(r.csrf_token);
      onLogin();
    } catch (err) {
      setError(err instanceof Error ? err.message : "操作失败");
    } finally {
      setBusy(false);
    }
  }

  if (initialized === null) return <main className="p-8">加载中…</main>;

  return (
    <main className="mx-auto mt-24 max-w-sm p-6">
      <h1 className="text-2xl font-bold">本地就诊档案</h1>
      <p className="mt-1 text-sm text-gray-600">
        {initialized ? "请输入管理员密码登录" : "首次使用:请创建本地管理员密码"}
      </p>
      <form onSubmit={submit} className="mt-6 space-y-4">
        <input
          type="password"
          className="w-full rounded border p-2"
          placeholder="密码(至少 8 位)"
          value={password}
          onChange={(e) => setPassword(e.target.value)}
          minLength={8}
          required
        />
        {!initialized && (
          <input
            type="password"
            className="w-full rounded border p-2"
            placeholder="再次输入密码"
            value={confirm}
            onChange={(e) => setConfirm(e.target.value)}
            required
          />
        )}
        {error && <p className="text-sm text-red-600">{error}</p>}
        <button
          type="submit"
          disabled={busy}
          className="w-full rounded bg-blue-600 p-2 text-white disabled:opacity-50"
        >
          {initialized ? "登录" : "创建并登录"}
        </button>
      </form>
      <p className="mt-4 text-xs text-gray-500">
        数据仅保存在本机;密码以 Argon2 哈希存储,不开放注册。
      </p>
    </main>
  );
}
