import { useEffect, useState } from "react";
import { api, downloadFile, errorMessage, type Member } from "../api";
import { Badge, Button, Card, ConfirmDialog, Field, inputCls, Modal, PageHeader, StatusDot, toast } from "../ui";

type Meta = {
  archive_backend: string;
  medical_analysis_provider: string;
  fhir_mapping_version: string;
  ai: { enabled: boolean; provider: string; remote_allowed: boolean };
};

type SystemInfo = {
  version: string;
  archive: { backend: string; ok: boolean; detail: string | null };
  analysis: { active_provider: string; medme_available: boolean };
  storage: {
    db_size_bytes: number | null; disk_free_bytes: number | null;
    documents: number; encounters: number; observations: number;
  };
  demo_loaded: boolean;
};

type AIConfig = {
  enabled: boolean; provider: string; base_url: string; model: string;
  allow_remote: boolean; has_api_key: boolean; api_key_masked: string; source: string;
};

const PRESETS: Record<string, { label: string; base_url: string; model: string; hint: string }> = {
  none: { label: "关闭 AI", base_url: "", model: "", hint: "所有核心功能均可在无 AI 下正常使用。" },
  kimi: { label: "Kimi (Moonshot)", base_url: "https://api.moonshot.cn/v1", model: "kimi-k2-0905-preview", hint: "远程调用需勾选授权,病历文本将发送至 Moonshot。" },
  deepseek: { label: "DeepSeek", base_url: "https://api.deepseek.com", model: "deepseek-flash", hint: "远程调用需勾选授权,病历文本将发送至 DeepSeek;请确保账户有余额(HTTP 402 表示余额不足)。" },
  openai: { label: "OpenAI", base_url: "https://api.openai.com/v1", model: "gpt-4o-mini", hint: "远程调用需勾选授权,病历文本将发送至 OpenAI。" },
  custom: { label: "本地 Ollama / 自定义", base_url: "http://host.docker.internal:11434/v1", model: "qwen3:8b", hint: "本机或局域网地址无需远程授权;容器内访问宿主机 Ollama 请用 host.docker.internal(Mac/Windows)或宿主机局域网 IP。" },
};

function formatBytes(n: number | null): string {
  if (n == null) return "—";
  if (n >= 1024 ** 3) return `${(n / 1024 ** 3).toFixed(1)} GB`;
  if (n >= 1024 ** 2) return `${(n / 1024 ** 2).toFixed(1)} MB`;
  return `${(n / 1024).toFixed(1)} KB`;
}

export function isRemoteEndpoint(rawUrl: string): boolean {
  let host: string;
  try {
    host = new URL(rawUrl).hostname.toLowerCase();
  } catch {
    return true;
  }
  if (["localhost", "127.0.0.1", "::1", "[::1]", "ollama", "host.docker.internal"].includes(host)
    || host.endsWith(".internal")) return false;
  if (/^10\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(host)) return false;
  if (/^192\.168\.\d{1,3}\.\d{1,3}$/.test(host)) return false;
  if (/^172\.(1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3}$/.test(host)) return false;
  if (/^127\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(host)) return false;
  return true;
}

export default function Settings({ members, onMembersChange }: {
  members: Member[]; onMembersChange: (m: Member[]) => void;
}) {
  const [meta, setMeta] = useState<Meta | null>(null);
  const [sysInfo, setSysInfo] = useState<SystemInfo | null>(null);

  async function refreshMeta() {
    try {
      const [m, s] = await Promise.all([
        api.get<Meta>("/api/meta"),
        api.get<SystemInfo>("/api/system/info"),
      ]);
      setMeta(m);
      setSysInfo(s);
    } catch {
      /* ignore */
    }
  }
  useEffect(() => { refreshMeta(); }, []);

  return (
    <div>
      <PageHeader title="设置" desc="家庭成员、AI 接入、系统状态、备份与演示数据" />
      <div className="space-y-5">
        <MembersCard members={members} onChange={onMembersChange} />
        <AICard onSaved={refreshMeta} />
        {meta && <SystemCard meta={meta} info={sysInfo} />}
        <PasswordCard />
        <BackupCard info={sysInfo} onChanged={(list) => {
          if (list) onMembersChange(list);
          refreshMeta();
        }} />
      </div>
    </div>
  );
}

function MembersCard({ members, onChange }: { members: Member[]; onChange: (m: Member[]) => void }) {
  const [name, setName] = useState("");
  const [birthYear, setBirthYear] = useState("");
  const [editing, setEditing] = useState<Member | null>(null);

  async function refreshMembers() {
    onChange(await api.get<Member[]>("/api/members"));
  }

  return (
    <Card className="p-5">
      <h2 className="mb-1 text-sm font-semibold">家庭成员</h2>
      <p className="mb-3 text-xs text-ink-secondary">家庭成员是档案主体,不是登录账号。所有资料按成员独立归档。</p>
      {members.length === 0 && (
        <p className="mb-3 rounded-lg bg-amber-50 px-3 py-2 text-sm text-amber-800">
          还没有成员。先添加一位,才能上传单据和创建就诊。
        </p>
      )}
      <ul className="mb-3 divide-y divide-line">
        {members.map((m) => (
          <li key={m.id} className="flex items-center gap-2 py-2 text-sm">
            <span className="font-medium">{m.display_name}</span>
            {m.birth_year && <span className="text-xs text-ink-secondary">{m.birth_year} 年生</span>}
            {m.notes && <span className="truncate text-xs text-gray-400">{m.notes}</span>}
            <span className="flex-1" />
            <button className="text-xs text-primary hover:underline" onClick={() => setEditing(m)}>编辑</button>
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
          try {
            await api.post("/api/members", {
              display_name: name.trim(),
              birth_year: birthYear ? Number(birthYear) : null,
            });
            setName(""); setBirthYear("");
            await refreshMembers();
            toast("成员已添加");
          } catch (e) {
            toast(errorMessage(e), "error");
          }
        }}>添加</Button>
      </div>
      {editing && (
        <MemberEditModal member={editing} totalMembers={members.length} onClose={() => setEditing(null)}
          onSaved={() => { setEditing(null); refreshMembers(); }} />
      )}
    </Card>
  );
}

function MemberEditModal({ member, totalMembers, onClose, onSaved }: {
  member: Member; totalMembers: number; onClose: () => void; onSaved: () => void;
}) {
  const [name, setName] = useState(member.display_name);
  const [birthYear, setBirthYear] = useState(member.birth_year ? String(member.birth_year) : "");
  const [notes, setNotes] = useState(member.notes ?? "");
  const [error, setError] = useState<string | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [busy, setBusy] = useState(false);

  async function save() {
    setBusy(true);
    setError(null);
    try {
      await api.patch(`/api/members/${member.id}`, {
        display_name: name.trim(),
        birth_year: birthYear ? Number(birthYear) : null,
        notes: notes.trim() || null,
      });
      toast("成员信息已更新");
      onSaved();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setBusy(false);
    }
  }

  async function removeMember() {
    setBusy(true);
    try {
      await api.delete(`/api/members/${member.id}`);
      toast("成员及本地记录已删除");
      setConfirmDelete(false);
      onSaved();
    } catch (e) {
      setError(errorMessage(e));
      setConfirmDelete(false);
    } finally {
      setBusy(false);
    }
  }

  return (
    <Modal title="编辑家庭成员" onClose={onClose}>
      <div className="space-y-3">
        <Field label="姓名/称呼">
          <input className={inputCls} value={name} onChange={(e) => setName(e.target.value)} />
        </Field>
        <Field label="出生年份">
          <input className={inputCls} value={birthYear} onChange={(e) => setBirthYear(e.target.value)} />
        </Field>
        <Field label="备注(如过敏史、血型等,可选)">
          <textarea className={inputCls} rows={2} value={notes} onChange={(e) => setNotes(e.target.value)} />
        </Field>
        {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
        <div className="flex items-center justify-between gap-2 pt-1">
          {totalMembers > 1 ? (
            <Button variant="danger" className="!px-2.5 text-xs" onClick={() => setConfirmDelete(true)} disabled={busy}>
              删除成员
            </Button>
          ) : <span />}
          <div className="flex gap-2">
            <Button variant="ghost" onClick={onClose} disabled={busy}>取消</Button>
            <Button onClick={save} disabled={busy}>保存</Button>
          </div>
        </div>
      </div>
      <ConfirmDialog
        open={confirmDelete}
        title="删除家庭成员"
        message={`确定删除「${member.display_name}」吗?\n该成员名下的本地就诊、指标、待办与费用记录将一并删除;归档库中的原件文件不会删除。`}
        confirmLabel="确定删除"
        busy={busy}
        onConfirm={removeMember}
        onCancel={() => setConfirmDelete(false)}
      />
    </Modal>
  );
}

function AICard({ onSaved }: { onSaved: () => void }) {
  const [loaded, setLoaded] = useState(false);
  const [form, setForm] = useState({
    enabled: false, provider: "none", base_url: "", model: "",
    api_key: "", allow_remote: false,
  });
  const [saved, setSaved] = useState<AIConfig | null>(null);
  const [busy, setBusy] = useState<"save" | "test" | null>(null);
  const [resultMsg, setResultMsg] = useState<{ ok: boolean; text: string } | null>(null);

  useEffect(() => {
    api.get<AIConfig>("/api/ai/config").then((cfg) => {
      setSaved(cfg);
      const provider = cfg.provider || "none";
      setForm({
        enabled: cfg.enabled,
        provider,
        base_url: cfg.base_url || PRESETS[provider]?.base_url || "",
        model: cfg.model || PRESETS[provider]?.model || "",
        api_key: "",
        allow_remote: cfg.allow_remote,
      });
      setLoaded(true);
    }).catch(() => setLoaded(true));
  }, []);

  function switchProvider(p: string) {
    const preset = PRESETS[p] ?? PRESETS.custom;
    setForm({
      ...form,
      provider: p,
      enabled: p !== "none",
      base_url: p === "none" ? "" : preset.base_url,
      model: p === "none" ? "" : preset.model,
      api_key: "",
    });
    setResultMsg(p !== saved?.provider && p !== "none"
      ? { ok: true, text: "已切换提供方,请填写该服务对应的 API Key(旧密钥不会跨服务复用)。" }
      : null);
  }

  function payload() {
    return {
      enabled: form.enabled && form.provider !== "none",
      provider: form.provider,
      base_url: form.base_url,
      model: form.model,
      api_key: form.api_key || null,
      allow_remote: form.allow_remote,
    };
  }

  async function testConnection() {
    setBusy("test");
    setResultMsg(null);
    try {
      const r = await api.post<{ ok: boolean; model: string; elapsed_ms: number }>("/api/ai/test", payload());
      setResultMsg({ ok: true, text: `连接成功(${r.model},${r.elapsed_ms} ms)` });
    } catch (e) {
      setResultMsg({ ok: false, text: errorMessage(e, "连接失败") });
    } finally {
      setBusy(null);
    }
  }

  async function saveConfig() {
    setBusy("save");
    setResultMsg(null);
    try {
      const cfg = await api.put<AIConfig>("/api/ai/config", payload());
      setSaved(cfg);
      setForm((f) => ({ ...f, api_key: "", enabled: cfg.enabled }));
      toast("AI 配置已保存,无需重启容器");
      onSaved();
    } catch (e) {
      setResultMsg({ ok: false, text: errorMessage(e, "保存失败") });
    } finally {
      setBusy(null);
    }
  }

  if (!loaded) return null;
  const isRemote = isRemoteEndpoint(form.base_url);

  return (
    <Card className="p-5">
      <div className="mb-3 flex items-center gap-2">
        <h2 className="text-sm font-semibold">AI 接入</h2>
        {saved?.enabled ? <Badge tone="green">已启用</Badge> : <Badge tone="gray">未启用</Badge>}
      </div>
      <p className="mb-3 text-xs text-ink-secondary">
        支持单据类型/日期/指标/费用/待办结构化提取、就诊摘要草稿与已归档就诊批量整理;所有 AI 输出均需人工确认后才写入正式记录。
      </p>
      <div className="space-y-3">
        <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
          <Field label="提供方">
            <select className={inputCls} value={form.provider} onChange={(e) => switchProvider(e.target.value)}>
              {Object.entries(PRESETS).map(([k, v]) => <option key={k} value={k}>{v.label}</option>)}
            </select>
          </Field>
          <Field label="模型名称">
            <input className={inputCls} placeholder="如 kimi-k2-0905-preview / deepseek-flash / qwen3:8b"
              disabled={form.provider === "none"} value={form.model}
              onChange={(e) => setForm({ ...form, model: e.target.value })} />
          </Field>
        </div>
        {form.provider !== "none" && (
          <>
            <Field label="API 地址(Base URL)">
              <input className={inputCls} value={form.base_url}
                onChange={(e) => setForm({ ...form, base_url: e.target.value })} />
            </Field>
            <Field label={`API Key ${saved?.has_api_key ? `(已保存:${saved.api_key_masked},留空保持不变)` : ""}`}>
              <input type="password" className={inputCls} autoComplete="new-password"
                placeholder={isRemote ? "远程服务必填,仅存于后端本地数据库" : "本地服务可留空"}
                value={form.api_key} onChange={(e) => setForm({ ...form, api_key: e.target.value })} />
            </Field>
            {isRemote && (
              <label className="flex items-start gap-2 rounded-lg bg-amber-50 px-3 py-2 text-xs text-amber-800">
                <input type="checkbox" className="mt-0.5 accent-primary" checked={form.allow_remote}
                  onChange={(e) => setForm({ ...form, allow_remote: e.target.checked })} />
                <span>我授权将单据 OCR 文本发送至该远程服务(病历内容将离开本机)</span>
              </label>
            )}
            <p className="text-xs text-gray-400">{PRESETS[form.provider]?.hint}</p>
          </>
        )}
        {resultMsg && (
          <p className={`rounded-lg px-3 py-2 text-sm ${resultMsg.ok ? "bg-green-50 text-green-700" : "bg-red-50 text-red-600"}`}>
            {resultMsg.text}
          </p>
        )}
        <div className="flex flex-wrap gap-2">
          {form.provider !== "none" && (
            <Button variant="ghost" disabled={busy !== null} onClick={testConnection}>
              {busy === "test" ? "测试中…" : "测试连接"}
            </Button>
          )}
          <Button disabled={busy !== null} onClick={saveConfig}>
            {busy === "save" ? "保存中…" : "保存 AI 设置"}
          </Button>
        </div>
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
            setOk(true); setMsg("密码已修改,其他设备会话已注销"); setOldPw(""); setNewPw("");
          } catch (e) {
            setMsg(errorMessage(e, "修改失败"));
          }
        }}>修改</Button>
      </div>
      {msg && <p className={`mt-2 text-sm ${ok ? "text-green-700" : "text-red-600"}`}>{msg}</p>}
      <p className="mt-2 text-xs text-gray-400">
        忘记密码或连续失败被锁定时,可在本机项目目录执行 <code className="rounded bg-gray-100 px-1">scripts/reset_password.sh</code>
        {" "}或 <code className="rounded bg-gray-100 px-1">scripts/unlock_login.sh</code>。
      </p>
    </Card>
  );
}

function SystemCard({ meta, info }: { meta: Meta; info: SystemInfo | null }) {
  const analyzerLabel = !info
    ? "检测中…"
    : info.analysis.active_provider === "medme+rules"
      ? "智能增强模式(本地医疗解析 + 规则)"
      : "基础模式(本地规则识别)";
  return (
    <Card className="p-5">
      <h2 className="mb-3 text-sm font-semibold">运行状态</h2>
      <dl className="space-y-2.5 text-sm">
        <div className="flex items-center justify-between">
          <dt className="text-ink-secondary">原件存储与全文检索</dt>
          <dd className="flex items-center gap-1.5">
            <StatusDot ok={info ? info.archive.ok : null} />
            {info ? (info.archive.ok ? "运行正常" : "连接异常,请重跑启动脚本") : "检测中…"}
          </dd>
        </div>
        <Row label="单据自动识别" value={analyzerLabel} />
        <Row label="已保存资料"
          value={info ? `${info.storage.documents} 份单据 · ${info.storage.encounters} 次就诊 · ${info.storage.observations} 条指标` : "—"} />
        <Row label="磁盘剩余空间" value={info ? formatBytes(info.storage.disk_free_bytes) : "—"} />
      </dl>
      <details className="mt-3 border-t border-line pt-2 text-xs text-ink-secondary">
        <summary className="cursor-pointer select-none">技术信息(供排查问题时查看)</summary>
        <dl className="mt-2 space-y-1.5">
          <Row label="应用版本" value={info?.version ?? "—"} />
          <Row label="归档后端" value={meta.archive_backend} />
          <Row label="分析提供方" value={info?.analysis.active_provider ?? meta.medical_analysis_provider} />
          <Row label="FHIR 映射版本" value={meta.fhir_mapping_version} />
          {info?.archive.detail && <Row label="后端详情" value={info.archive.detail} />}
        </dl>
      </details>
    </Card>
  );
}

function BackupCard({ info, onChanged }: {
  info: SystemInfo | null; onChanged: (members?: Member[]) => void;
}) {
  const [exporting, setExporting] = useState(false);
  const [portablePw, setPortablePw] = useState("");
  const [importFile, setImportFile] = useState<File | null>(null);
  const [importPw, setImportPw] = useState("");
  const [importing, setImporting] = useState(false);
  const [confirmClearDemo, setConfirmClearDemo] = useState(false);

  async function exportZip() {
    setExporting(true);
    try {
      await downloadFile("/api/system/backup/export", "local-medical-archive-backup.zip");
      toast("备份包已开始下载");
    } catch (e) {
      toast(errorMessage(e, "备份导出失败"), "error");
    } finally {
      setExporting(false);
    }
  }

  async function exportPortable() {
    try {
      await downloadFile("/api/system/backup/export-portable", "local-medical-archive.lma-backup", {
        method: "POST",
        body: { password: portablePw },
      });
      toast("互通备份包已导出,可通过 AirDrop / 文件发送到 iPhone");
    } catch (e) {
      toast(errorMessage(e, "导出失败"), "error");
    }
  }

  async function importPortable() {
    if (!importFile) return;
    setImporting(true);
    try {
      const fd = new FormData();
      fd.append("file", importFile);
      fd.append("password", importPw);
      const r = await api.upload<{ documents_imported: number; records_imported: number; warnings?: string[] }>(
        "/api/system/backup/import-portable", fd);
      toast(`导入完成:新增 ${r.documents_imported} 份单据、${r.records_imported} 条记录${r.warnings?.length ? "。" + r.warnings.join("；") : ""}`);
      setImportFile(null);
      onChanged(await api.get<Member[]>("/api/members"));
    } catch (e) {
      toast(errorMessage(e, "导入失败"), "error");
    } finally {
      setImporting(false);
    }
  }

  async function toggleDemo(action: "load" | "clear") {
    try {
      await api.post("/api/system/demo", { action });
      const members = await api.get<Member[]>("/api/members");
      onChanged(members);
      toast(action === "load" ? "演示数据已载入" : "演示数据已清除");
    } catch (e) {
      toast(errorMessage(e), "error");
    }
  }

  return (
    <Card className="p-5 text-sm">
      <h2 className="mb-2 text-sm font-semibold">备份、手机互传与安全</h2>
      <div className="mb-1 flex flex-wrap gap-2">
        <Button onClick={exportZip} disabled={exporting}>
          {exporting ? "正在打包原件与数据库…" : "下载整机备份 (.zip)"}
        </Button>
        {info?.demo_loaded ? (
          <Button variant="ghost" onClick={() => setConfirmClearDemo(true)}>清除演示数据</Button>
        ) : (
          <Button variant="ghost" onClick={() => toggleDemo("load")}>载入虚构演示数据</Button>
        )}
      </div>
      <p className="mb-4 text-xs text-amber-700">
        注意:整机 ZIP 未加密(已自动剔除 AI Key),仅用于离线存档;跨设备传输请使用下方带密码的 .lma-backup。
      </p>

      <div className="space-y-3 rounded-xl border border-line bg-gray-50 p-4">
        <h3 className="text-xs font-semibold">与 iPhone 独立版互传(.lma-backup)</h3>
        <div className="flex flex-wrap items-center gap-2">
          <input type="password" className={inputCls + " !w-52"} placeholder="备份密码(可选,AES 加密)"
            value={portablePw} onChange={(e) => setPortablePw(e.target.value)} />
          <Button variant="ghost" onClick={exportPortable}>导出到 iPhone</Button>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <input type="file" accept=".lma-backup,.zip" className="text-xs"
            aria-label="选择 iPhone 备份包"
            onChange={(e) => setImportFile(e.target.files?.[0] ?? null)} />
          <input type="password" className={inputCls + " !w-40"} placeholder="备份密码(如有)"
            value={importPw} onChange={(e) => setImportPw(e.target.value)} />
          <Button variant="ghost" disabled={!importFile || importing} onClick={importPortable}>
            {importing ? "导入中…" : "从 iPhone 导入"}
          </Button>
        </div>
      </div>

      <ul className="mt-3 list-inside list-disc space-y-1 text-xs text-ink-secondary">
        <li>备份包包含全部档案数据与原始单据、manifest 与 SHA-256 校验和,请保存到加密离线介质。</li>
        <li>定时自动备份可在服务器上使用 <code className="rounded bg-gray-100 px-1">scripts/backup.sh</code>,整机恢复用 <code className="rounded bg-gray-100 px-1">scripts/restore.sh</code>。</li>
        <li>本地保存 ≠ 自动加密:建议启用 FileVault / BitLocker;密钥不纳入备份,请用密码管理器另行保管。</li>
        <li>第三方组件与许可证见仓库 <code className="rounded bg-gray-100 px-1">THIRD_PARTY.md</code>。</li>
      </ul>
      <ConfirmDialog
        open={confirmClearDemo}
        title="清除虚构演示数据"
        message="确定清除虚构演示成员及其就诊、指标与待办吗?你自己的真实家庭数据不受影响。"
        confirmLabel="清除演示数据"
        onConfirm={() => { setConfirmClearDemo(false); toggleDemo("clear"); }}
        onCancel={() => setConfirmClearDemo(false)}
      />
    </Card>
  );
}

function Row({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex items-center justify-between gap-4">
      <dt className="shrink-0 text-ink-secondary">{label}</dt>
      <dd className="truncate font-medium">{value}</dd>
    </div>
  );
}
