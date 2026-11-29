import { ReactNode, useEffect, useState } from "react";

export type ToastTone = "success" | "error" | "info";
type ToastItem = { id: number; message: string; tone: ToastTone };
let toastSeq = 0;

export function toast(message: string, tone: ToastTone = "success") {
  const id = ++toastSeq;
  window.dispatchEvent(new CustomEvent<ToastItem>("lma:toast", { detail: { id, message, tone } }));
}

export function ToastHost() {
  const [items, setItems] = useState<ToastItem[]>([]);
  useEffect(() => {
    const timers = new Map<number, ReturnType<typeof setTimeout>>();
    const onToast = (e: Event) => {
      const item = (e as CustomEvent<ToastItem>).detail;
      setItems((prev) => [...prev.slice(-3), item]);
      const t = setTimeout(() => {
        setItems((prev) => prev.filter((x) => x.id !== item.id));
        timers.delete(item.id);
      }, item.tone === "error" ? 5000 : 3000);
      timers.set(item.id, t);
    };
    window.addEventListener("lma:toast", onToast);
    return () => {
      window.removeEventListener("lma:toast", onToast);
      timers.forEach(clearTimeout);
    };
  }, []);
  if (items.length === 0) return null;
  const toneCls: Record<ToastTone, string> = {
    success: "border-primary/40 bg-primary-soft text-primary",
    error: "border-red-300 bg-red-50 text-red-700",
    info: "border-line bg-surface text-ink",
  };
  return (
    <div className="pointer-events-none fixed inset-x-0 top-4 z-50 flex flex-col items-center gap-2 px-4">
      {items.map((t) => (
        <div key={t.id} role={t.tone === "error" ? "alert" : "status"}
          className={`pointer-events-auto max-w-md rounded-xl border px-4 py-2.5 text-sm shadow-lg ${toneCls[t.tone]}`}>
          {t.message}
        </div>
      ))}
    </div>
  );
}

/** 共享 UI 基元:统一卡片、按钮、徽章、空状态、弹窗、确认框、骨架屏、页头。 */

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
    gray: "bg-gray-100 text-ink-secondary",
    green: "bg-green-50 text-green-700",
    amber: "bg-amber-50 text-amber-700",
    red: "bg-red-50 text-red-700",
    blue: "bg-blue-500/15 text-blue-600 dark:text-blue-300",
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
      {hint && <p className="mt-1 max-w-sm text-xs text-ink-secondary/80">{hint}</p>}
      {action && <div className="mt-4">{action}</div>}
    </div>
  );
}

export function Modal({ title, onClose, children, wide, size }: {
  title: string; onClose: () => void; children: ReactNode;
  wide?: boolean; size?: "md" | "wide" | "xl";
}) {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [onClose]);
  const widthCls = size === "xl" ? "max-w-6xl" : size === "wide" || wide ? "max-w-3xl" : "max-w-md";
  return (
    <div className="fixed inset-0 z-30 flex items-center justify-center bg-black/50 p-3 sm:p-4"
      onClick={(e) => e.target === e.currentTarget && onClose()}>
      <div className={`max-h-[92vh] w-full overflow-y-auto rounded-xl border border-line bg-surface p-5 shadow-xl sm:p-6 ${widthCls}`}>
        <div className="mb-4 flex items-center justify-between">
          <h3 className="text-base font-semibold">{title}</h3>
          <button className="rounded-lg p-1 text-ink-secondary hover:bg-gray-100 hover:text-ink"
            onClick={onClose} aria-label="关闭">
            ✕
          </button>
        </div>
        {children}
      </div>
    </div>
  );
}

export function ConfirmDialog({
  open,
  title,
  message,
  confirmLabel = "确认",
  danger = true,
  busy = false,
  onConfirm,
  onCancel,
}: {
  open: boolean;
  title: string;
  message: string;
  confirmLabel?: string;
  danger?: boolean;
  busy?: boolean;
  onConfirm: () => void;
  onCancel: () => void;
}) {
  if (!open) return null;
  return (
    <Modal title={title} onClose={onCancel}>
      <p className="whitespace-pre-line text-sm text-ink-secondary">{message}</p>
      <div className="mt-5 flex justify-end gap-2">
        <Button variant="ghost" onClick={onCancel} disabled={busy}>取消</Button>
        <Button
          variant={danger ? "danger" : "primary"}
          className={danger ? "border border-red-300 bg-red-600 !text-white hover:bg-red-700" : ""}
          onClick={onConfirm}
          disabled={busy}
        >
          {busy ? "处理中…" : confirmLabel}
        </Button>
      </div>
    </Modal>
  );
}

export function ListSkeleton({ rows = 3 }: { rows?: number }) {
  return (
    <div className="space-y-2.5" aria-busy="true" aria-label="加载中">
      {Array.from({ length: rows }).map((_, i) => (
        <div key={i} className="animate-pulse rounded-xl border border-line bg-surface p-4">
          <div className="h-4 w-1/3 rounded bg-gray-100" />
          <div className="mt-2 h-3 w-2/3 rounded bg-gray-100" />
        </div>
      ))}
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
  "w-full rounded-lg border border-line bg-surface px-3 py-2 text-sm text-ink outline-none focus:border-primary focus:ring-2 focus:ring-primary/15";

export function Spinner({ text = "加载中…" }: { text?: string }) {
  return <p className="py-8 text-center text-sm text-ink-secondary">{text}</p>;
}

export function StatusDot({ ok }: { ok: boolean | null }) {
  return (
    <span className={`inline-block h-2 w-2 rounded-full ${
      ok === null ? "bg-gray-300" : ok ? "bg-green-500" : "bg-red-500"}`} />
  );
}

export function TableWrap({ children }: { children: ReactNode }) {
  return <div className="-mx-1 overflow-x-auto px-1">{children}</div>;
}
