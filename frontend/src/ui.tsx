import { ReactNode, useEffect } from "react";

/** 共享 UI 基元:统一卡片、按钮、徽章、空状态、弹窗、页头。 */

export function Card({ children, className = "" }: { children: ReactNode; className?: string }) {
  return (
    <div className={`rounded-xl border border-line bg-surface shadow-sm ${className}`}>
      {children}
    </div>
  );
}

export function PageHeader({ title, desc, actions }: {
  title: string; desc?: string; actions?: ReactNode;
}) {
  return (
    <div className="mb-5 flex flex-wrap items-end justify-between gap-3">
      <div>
        <h1 className="text-xl font-semibold">{title}</h1>
        {desc && <p className="mt-1 text-sm text-ink-secondary">{desc}</p>}
      </div>
      {actions && <div className="flex items-center gap-2">{actions}</div>}
    </div>
  );
}

type BtnVariant = "primary" | "ghost" | "danger" | "subtle";
export function Button({ variant = "primary", className = "", ...props }: {
  variant?: BtnVariant;
} & React.ButtonHTMLAttributes<HTMLButtonElement>) {
  const styles: Record<BtnVariant, string> = {
    primary: "bg-primary text-white hover:bg-primary-hover",
    ghost: "border border-line bg-surface hover:border-primary hover:text-primary",
    danger: "text-red-600 hover:bg-red-50",
    subtle: "text-primary hover:bg-primary-soft",
  };
  return (
    <button
      className={`rounded-lg px-3.5 py-2 text-sm font-medium transition-colors disabled:opacity-40 ${styles[variant]} ${className}`}
      {...props}
    />
  );
}

type BadgeTone = "gray" | "green" | "amber" | "red" | "blue" | "teal";
export function Badge({ tone = "gray", children }: { tone?: BadgeTone; children: ReactNode }) {
  const tones: Record<BadgeTone, string> = {
    gray: "bg-gray-100 text-gray-600",
    green: "bg-green-100 text-green-700",
    amber: "bg-amber-100 text-amber-700",
    red: "bg-red-100 text-red-700",
    blue: "bg-blue-100 text-blue-700",
    teal: "bg-primary-soft text-primary",
  };
  return (
    <span className={`inline-flex items-center rounded-md px-1.5 py-0.5 text-xs font-medium ${tones[tone]}`}>
      {children}
    </span>
  );
}

export function EmptyState({ title, hint, action }: {
  title: string; hint?: string; action?: ReactNode;
}) {
  return (
    <div className="flex flex-col items-center justify-center rounded-xl border border-dashed border-line bg-surface px-6 py-12 text-center">
      <p className="text-sm font-medium text-ink-secondary">{title}</p>
      {hint && <p className="mt-1 max-w-sm text-xs text-gray-400">{hint}</p>}
      {action && <div className="mt-4">{action}</div>}
    </div>
  );
}

export function Modal({ title, onClose, children, wide }: {
  title: string; onClose: () => void; children: ReactNode; wide?: boolean;
}) {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);
  return (
    <div className="fixed inset-0 z-20 flex items-center justify-center bg-black/40 p-4"
      onClick={(e) => e.target === e.currentTarget && onClose()}>
      <div className={`max-h-[88vh] w-full overflow-y-auto rounded-xl bg-surface p-6 shadow-xl ${wide ? "max-w-3xl" : "max-w-md"}`}>
        <div className="mb-4 flex items-center justify-between">
          <h3 className="text-base font-semibold">{title}</h3>
          <button className="rounded-lg p-1 text-gray-400 hover:bg-gray-100 hover:text-gray-600"
            onClick={onClose} aria-label="关闭">
            ✕
          </button>
        </div>
        {children}
      </div>
    </div>
  );
}

export function Field({ label, children }: { label: string; children: ReactNode }) {
  return (
    <label className="block">
      <span className="mb-1 block text-xs font-medium text-ink-secondary">{label}</span>
      {children}
    </label>
  );
}

export const inputCls =
  "w-full rounded-lg border border-line bg-surface px-3 py-2 text-sm outline-none focus:border-primary focus:ring-2 focus:ring-primary/15";

export function Spinner({ text = "加载中…" }: { text?: string }) {
  return <p className="py-8 text-center text-sm text-ink-secondary">{text}</p>;
}

export function StatusDot({ ok }: { ok: boolean | null }) {
  return (
    <span className={`inline-block h-2 w-2 rounded-full ${
      ok === null ? "bg-gray-300" : ok ? "bg-green-500" : "bg-red-500"}`} />
  );
}
