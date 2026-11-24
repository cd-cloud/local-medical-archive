import { useState } from "react";
import { api, DOC_TYPE_LABELS, errorMessage, type DocumentRef } from "../api";
import { Button, Field, inputCls, Modal, toast } from "../ui";

export default function DocumentEditModal({ doc, onClose, onSaved }: {
  doc: DocumentRef; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({
    title: doc.title ?? "",
    document_date: doc.document_date ?? "",
    hospital: doc.hospital ?? "",
    document_type: doc.document_type ?? "",
  });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function save() {
    setBusy(true);
    setError(null);
    try {
      await api.patch(`/api/documents/${doc.id}`, {
        title: form.title.trim() || null,
        document_date: form.document_date || null,
        hospital: form.hospital.trim() || null,
        document_type: form.document_type || null,
      });
      toast("单据信息已保存");
      onSaved();
      onClose();
    } catch (e) {
      setError(errorMessage(e, "保存失败"));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Modal title="编辑单据信息" onClose={onClose}>
      <div className="space-y-3">
        <Field label="标题">
          <input className={inputCls} value={form.title}
            onChange={(e) => setForm({ ...form, title: e.target.value })} />
        </Field>
        <div className="grid grid-cols-2 gap-3">
          <Field label="单据日期">
            <input type="date" className={inputCls} value={form.document_date}
              onChange={(e) => setForm({ ...form, document_date: e.target.value })} />
          </Field>
          <Field label="单据类型">
            <select className={inputCls} value={form.document_type}
              onChange={(e) => setForm({ ...form, document_type: e.target.value })}>
              <option value="">未分类</option>
              {Object.entries(DOC_TYPE_LABELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </Field>
        </div>
        <Field label="医院">
          <input className={inputCls} value={form.hospital}
            onChange={(e) => setForm({ ...form, hospital: e.target.value })} />
        </Field>
        {error && <p className="rounded-lg bg-red-50 px-3 py-2 text-sm text-red-600">{error}</p>}
        <div className="flex justify-end gap-2 pt-1">
          <Button variant="ghost" onClick={onClose}>取消</Button>
          <Button onClick={save} disabled={busy}>{busy ? "保存中…" : "保存"}</Button>
        </div>
      </div>
    </Modal>
  );
}
