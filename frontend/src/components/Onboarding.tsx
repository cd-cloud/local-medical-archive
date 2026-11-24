import { useState } from "react";
import { api, errorMessage, type Member } from "../api";
import { Button, Field, inputCls, Modal } from "../ui";

export default function Onboarding({ onDone, onSkip }: {
  onDone: (members: Member[], selectedId: string) => void;
  onSkip: () => void;
}) {
  const [name, setName] = useState("");
  const [birthYear, setBirthYear] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  async function createMember() {
    if (!name.trim()) {
      setError("请填写姓名或称呼");
      return;
    }
    setBusy(true);
    setError(null);
    try {
      const year = birthYear ? Number(birthYear) : null;
      if (year !== null && (!Number.isInteger(year) || year < 1900 || year > new Date().getFullYear())) {
        setError("请输入有效的出生年份(如 1985)");
        setBusy(false);
        return;
      }
      const m = await api.post<Member>("/api/members", {
        display_name: name.trim(), birth_year: year,
      });
      onDone([m], m.id);
    } catch (e) {
      setError(errorMessage(e, "创建失败"));
    } finally {
      setBusy(false);
    }
  }

  async function loadDemo() {
    setBusy(true);
    setError(null);
    try {
      await api.post("/api/system/demo", { action: "load" });
      const list = await api.get<Member[]>("/api/members");
      const demo = list.find((m) => m.display_name.includes("演示")) ?? list[0];
      onDone(list, demo?.id ?? "");
    } catch (e) {
      setError(errorMessage(e, "载入演示数据失败"));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Modal title="欢迎使用本地就诊档案" onClose={onSkip}>
      <p className="mb-4 text-sm text-ink-secondary">
        先添加一位家庭成员(自己或家人),所有就诊单据、指标趋势与费用都会按成员独立归档。
      </p>
      <div className="space-y-3">
        <Field label="姓名或称呼">
          <input className={inputCls} placeholder="如:本人 / 爸爸 / 妈妈" value={name} autoFocus
            onChange={(e) => setName(e.target.value)}
            onKeyDown={(e) => e.key === "Enter" && createMember()} />
        </Field>
        <Field label="出生年份(可选)">
          <input className={inputCls} placeholder="如:1985" inputMode="numeric" value={birthYear}
            onChange={(e) => setBirthYear(e.target.value)} />
        </Field>
        {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
        <Button className="w-full" disabled={busy} onClick={createMember}>
          {busy ? "处理中…" : "创建并开始使用"}
        </Button>
        <div className="relative py-2 text-center text-xs text-gray-400">
          <span className="bg-surface px-2">或先体验一下</span>
        </div>
        <Button variant="ghost" className="w-full" disabled={busy} onClick={loadDemo}>
          载入虚构演示数据看看效果
        </Button>
        <p className="text-center text-xs text-gray-400">
          演示数据全部为虚构人物与医院,之后可在「设置」中一键清除。
        </p>
      </div>
    </Modal>
  );
}
