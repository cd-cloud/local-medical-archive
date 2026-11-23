import { useEffect, useState } from "react";
import { api, setCsrf } from "../api";
import { Button, Card, Field, inputCls } from "../ui";

export default function Login({ onLogin }: { onLogin: () => void }) {
  const [initialized, setInitialized] = useState<boolean | null>(null);
  const [password, setPassword] = useState("");
  const [confirm, setConfirm] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    api.get<{ initialized: boolean }>("/api/auth/status")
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
        initialized ? "/api/auth/login" : "/api/auth/setup", { password });
      setCsrf(r.csrf_token);
      onLogin();
    } catch (err) {
      setError(err instanceof Error ? err.message : "操作失败");
    } finally {
      setBusy(false);
    }
  }

  if (initialized === null) return <div className="p-10 text-center text-sm text-ink-secondary">加载中…</div>;

  return (
    <div className="flex min-h-screen items-center justify-center p-4">
      <Card className="w-full max-w-sm p-8">
        <div className="mb-6 flex items-center gap-3">
          <span className="flex h-10 w-10 items-center justify-center rounded-xl bg-primary text-lg font-bold text-white">档</span>
          <div>
            <h1 className="text-lg font-semibold">本地就诊档案</h1>
            <p className="text-xs text-ink-secondary">数据仅保存在本机</p>
          </div>
        </div>
        <p className="mb-4 text-sm text-ink-secondary">
          {initialized ? "请输入管理员密码登录" : "首次使用,请创建本地管理员密码"}
        </p>
        <form onSubmit={submit} className="space-y-4">
          <Field label="密码(至少 8 位)">
            <input type="password" className={inputCls} value={password}
              onChange={(e) => setPassword(e.target.value)} minLength={8} required autoFocus />
          </Field>
          {!initialized && (
            <Field label="再次输入密码">
              <input type="password" className={inputCls} value={confirm}
                onChange={(e) => setConfirm(e.target.value)} required />
            </Field>
          )}
          {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
          <Button type="submit" disabled={busy} className="w-full">
            {busy ? "请稍候…" : initialized ? "登录" : "创建并登录"}
          </Button>
        </form>
        <p className="mt-4 text-xs text-gray-400">
          密码以 Argon2 哈希存储,不开放注册;连续失败 5 次将锁定 10 分钟。
        </p>
      </Card>
    </div>
  );
}
