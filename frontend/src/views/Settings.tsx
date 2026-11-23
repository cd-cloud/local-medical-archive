import { useEffect, useState } from "react";
import { api, type Member } from "../api";
import { useAIStatus } from "../components/AIPanel";
import { Badge, Button, Card, Field, inputCls, PageHeader } from "../ui";

type Meta = {
  archive_backend: string;
  medical_analysis_provider: string;
  fhir_mapping_version: string;
  ai: { enabled: boolean; provider: string; remote_allowed: boolean };
};

export default function Settings({ members, onMembersChange }: {
  members: Member[]; onMembersChange: (m: Member[]) => void;
}) {
  const [meta, setMeta] = useState<Meta | null>(null);
  useEffect(() => { api.get<Meta>("/api/meta").then(setMeta).catch(() => {}); }, []);

  return (
    <div>
      <PageHeader title="设置" desc="家庭成员、系统状态、安全与备份" />
      <div className="space-y-5">
        <MembersCard members={members} onChange={onMembersChange} />
        <PasswordCard />
        {meta && <SystemCard meta={meta} />}
        <AICard />
        <Card className="p-5 text-sm">
          <h2 className="mb-2 text-sm font-semibold">备份与安全</h2>
          <ul className="list-inside list-disc space-y-1 text-ink-secondary">
            <li>备份:项目目录运行 <code className="rounded bg-gray-100 px-1">scripts/backup.sh</code>,恢复用 <code className="rounded bg-gray-100 px-1">scripts/restore.sh</code></li>
            <li>本地保存 ≠ 自动加密:建议启用 FileVault/BitLocker 与加密离线备份</li>
            <li>密钥与 .env 不纳入备份,请用密码管理器另行保管</li>
            <li>第三方组件与许可证:见项目 THIRD_PARTY.md</li>
          </ul>
        </Card>
      </div>
    </div>
  );
}

function MembersCard({ members, onChange }: { members: Member[]; onChange: (m: Member[]) => void }) {
  const [name, setName] = useState("");
  const [birthYear, setBirthYear] = useState("");

  return (
    <Card className="p-5">
      <h2 className="mb-1 text-sm font-semibold">家庭成员</h2>
      <p className="mb-3 text-xs text-ink-secondary">家庭成员是档案主体,不是登录账号。</p>
      {members.length === 0 && (
        <p className="mb-3 rounded-lg bg-amber-50 px-3 py-2 text-sm text-amber-800">
          还没有成员。先添加一位,才能上传单据和创建就诊。
        </p>
      )}
      <ul className="mb-3 divide-y divide-line">
        {members.map((m) => (
          <li key={m.id} className="flex items-center py-2 text-sm">
            <span className="font-medium">{m.display_name}</span>
            {m.birth_year && <span className="ml-2 text-xs text-ink-secondary">{m.birth_year} 年生</span>}
          </li>
        ))}
      </ul>
      <div className="flex flex-wrap gap-2">
        <input className={inputCls + " !w-40"} placeholder="姓名/称呼" value={name}
          onChange={(e) => setName(e.target.value)} />
        <input className={inputCls + " !w-32"} placeholder="出生年(可选)" value={birthYear}
          onChange={(e) => setBirthYear(e.target.value)} />
        <Button onClick={async () => {
          if (!name.trim()) return;
          await api.post("/api/members", {
            display_name: name.trim(),
            birth_year: birthYear ? Number(birthYear) : null,
          });
          setName(""); setBirthYear("");
          onChange(await api.get<Member[]>("/api/members"));
        }}>添加</Button>
      </div>
    </Card>
  );
}

function PasswordCard() {
  const [oldPw, setOldPw] = useState("");
  const [newPw, setNewPw] = useState("");
  const [msg, setMsg] = useState<string | null>(null);
  const [ok, setOk] = useState(false);

  return (
    <Card className="p-5">
      <h2 className="mb-3 text-sm font-semibold">修改管理员密码</h2>
      <div className="flex flex-wrap items-end gap-2">
        <Field label="原密码">
          <input type="password" className={inputCls + " !w-48"} value={oldPw}
            onChange={(e) => setOldPw(e.target.value)} />
        </Field>
        <Field label="新密码(至少 8 位)">
          <input type="password" className={inputCls + " !w-48"} value={newPw}
            onChange={(e) => setNewPw(e.target.value)} />
        </Field>
        <Button onClick={async () => {
          setMsg(null); setOk(false);
          try {
            await api.post("/api/auth/change-password", {
              old_password: oldPw, new_password: newPw,
            });
            setOk(true); setMsg("密码已修改"); setOldPw(""); setNewPw("");
          } catch (e) {
            setMsg(e instanceof Error ? e.message : "修改失败");
          }
        }}>修改</Button>
      </div>
      {msg && <p className={`mt-2 text-sm ${ok ? "text-green-700" : "text-red-600"}`}>{msg}</p>}
    </Card>
  );
}

function SystemCard({ meta }: { meta: Meta }) {
  return (
    <Card className="p-5">
      <h2 className="mb-3 text-sm font-semibold">系统状态</h2>
      <dl className="space-y-2.5 text-sm">
        <Row label="归档后端" value={meta.archive_backend} />
        <Row label="医疗分析" value={meta.medical_analysis_provider} />
        <Row label="FHIR 映射版本" value={meta.fhir_mapping_version} />
        <div className="flex items-center justify-between">
          <dt className="text-ink-secondary">AI</dt>
          <dd>{meta.ai.enabled ? <Badge tone="green">已启用</Badge> : <Badge tone="gray">未启用</Badge>}</dd>
        </div>
      </dl>

    </Card>
  );
}

function Row({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex items-center justify-between">
      <dt className="text-ink-secondary">{label}</dt>
      <dd className="font-medium">{value}</dd>
    </div>
  );
}

function AICard() {
  const status = useAIStatus();
  if (!status) return null;
  return (
    <Card className="p-5">
      <h2 className="mb-3 text-sm font-semibold">AI 接入</h2>
      <dl className="space-y-2.5 text-sm">
        <div className="flex items-center justify-between">
          <dt className="text-ink-secondary">状态</dt>
          <dd>{status.enabled ? <Badge tone="green">已启用</Badge> : <Badge tone="gray">未启用</Badge>}</dd>
        </div>
        {status.enabled && (
          <>
            <div className="flex items-center justify-between">
              <dt className="text-ink-secondary">提供方 / 模型</dt>
              <dd className="font-medium">{status.provider}{status.model ? ` · ${status.model}` : ""}</dd>
            </div>
            <div className="flex items-center justify-between">
              <dt className="text-ink-secondary">远程调用授权</dt>
              <dd>{status.remote_allowed ? <Badge tone="amber">已授权(内容出机)</Badge> : <Badge tone="gray">仅本机/内网</Badge>}</dd>
            </div>
          </>
        )}
      </dl>
      {status.error && (
        <p className="mt-2 rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{status.error}</p>
      )}
      <p className="mt-3 text-xs text-gray-400">
        {status.note} 支持 Kimi / OpenAI 及自定义 OpenAI 兼容端点;API Key 只存后端 .env,
        不进入前端与日志。AI 建议一律经人工确认才写入正式记录。
      </p>
    </Card>
  );
}
