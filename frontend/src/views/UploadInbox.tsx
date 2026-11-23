import { useEffect, useRef, useState } from "react";
import { api, DOC_TYPE_LABELS, STATUS_LABELS, type DocumentRef, type Member } from "../api";
import AnalysisPanel from "../components/AnalysisPanel";

type UploadResult = {
  filename: string;
  document?: DocumentRef;
  duplicate?: boolean;
  existing_id?: string;
  error?: string;
  message?: string;
};

/** 上传 + 收件箱:批量拖拽上传、状态跟踪、重复处理、就诊分组。 */
export default function UploadInbox({ members }: { members: Member[] }) {
  const [memberId, setMemberId] = useState("");
  const [docDate, setDocDate] = useState("");
  const [hospital, setHospital] = useState("");
  const [results, setResults] = useState<UploadResult[]>([]);
  const [inbox, setInbox] = useState<DocumentRef[]>([]);
  const [encounters, setEncounters] = useState<{ id: string; label: string }[]>([]);
  const [backendDown, setBackendDown] = useState(false);
  const [dragOver, setDragOver] = useState(false);
  const [analyzingDoc, setAnalyzingDoc] = useState<string | null>(null);
  const fileInput = useRef<HTMLInputElement>(null);

  async function refresh() {
    try {
      setInbox(await api.get<DocumentRef[]>("/api/documents?inbox=true"));
      const encs = await api.get<{ id: string; encounter_date: string | null; hospital: string | null }[]>(
        "/api/encounters"
      );
      setEncounters(
        encs.map((e) => ({
          id: e.id,
          label: `${e.encounter_date ?? "未定日期"} ${e.hospital ?? ""}`.trim(),
        }))
      );
      setBackendDown(false);
    } catch {
      setBackendDown(true);
    }
  }

  useEffect(() => {
    refresh();
    const t = setInterval(refresh, 10000); // 跟踪 OCR/归档状态
    return () => clearInterval(t);
  }, []);

  async function doUpload(files: FileList | File[]) {
    if (!files.length) return;
    const form = new FormData();
    Array.from(files).forEach((f) => form.append("files", f));
    const params = new URLSearchParams();
    if (memberId) params.set("member_id", memberId);
    if (docDate) params.set("document_date", docDate);
    if (hospital) params.set("hospital", hospital);
    try {
      const r = await api.upload<{ results: UploadResult[] }>(
        `/api/documents/upload?${params}`,
        form
      );
      setResults((prev) => [...r.results, ...prev]);
      refresh();
    } catch (e) {
      setResults((prev) => [
        { filename: "(批量)", error: e instanceof Error ? e.message : "上传失败" },
        ...prev,
      ]);
    }
  }

  async function keepDuplicate(filename: string, file: File) {
    const form = new FormData();
    form.append("files", file);
    const params = new URLSearchParams({ allow_duplicate: "true" });
    if (memberId) params.set("member_id", memberId);
    await api.upload(`/api/documents/upload?${params}`, form);
    refresh();
  }

  async function assign(docId: string, encounterId: string | null) {
    await api.patch(`/api/documents/${docId}`, { encounter_id: encounterId });
    refresh();
  }

  async function retry(docId: string) {
    await api.post(`/api/documents/${docId}/retry`);
    refresh();
  }

  return (
    <div className="space-y-6">
      {backendDown && (
        <p className="rounded bg-amber-50 p-3 text-sm text-amber-800">
          归档后端暂不可用:上传、预览与全文搜索暂不可用,已有结构化数据不受影响。
        </p>
      )}

      <section className="rounded border bg-white p-4">
        <h2 className="font-semibold">批量上传</h2>
        <div className="mt-3 grid grid-cols-1 gap-2 sm:grid-cols-3">
          <select
            className="rounded border p-2 text-sm"
            value={memberId}
            onChange={(e) => setMemberId(e.target.value)}
          >
            <option value="">选择家庭成员…</option>
            {members.map((m) => (
              <option key={m.id} value={m.id}>{m.display_name}</option>
            ))}
          </select>
          <input
            type="date"
            className="rounded border p-2 text-sm"
            value={docDate}
            onChange={(e) => setDocDate(e.target.value)}
          />
          <input
            className="rounded border p-2 text-sm"
            placeholder="医院(可选)"
            value={hospital}
            onChange={(e) => setHospital(e.target.value)}
          />
        </div>
        <div
          className={`mt-3 rounded border-2 border-dashed p-8 text-center text-sm ${
            dragOver ? "border-blue-500 bg-blue-50" : "border-gray-300"
          }`}
          onDragOver={(e) => { e.preventDefault(); setDragOver(true); }}
          onDragLeave={() => setDragOver(false)}
          onDrop={(e) => {
            e.preventDefault();
            setDragOver(false);
            doUpload(e.dataTransfer.files);
          }}
        >
          拖拽 PDF / JPG / PNG 到此处,或
          <button
            className="ml-1 text-blue-600 underline"
            onClick={() => fileInput.current?.click()}
          >
            选择文件
          </button>
          <input
            ref={fileInput}
            type="file"
            multiple
            accept=".pdf,.jpg,.jpeg,.png"
            className="hidden"
            onChange={(e) => e.target.files && doUpload(e.target.files)}
          />
        </div>
      </section>

      {results.length > 0 && (
        <section className="rounded border bg-white p-4">
          <h2 className="font-semibold">本次上传</h2>
          <ul className="mt-2 space-y-1 text-sm">
            {results.map((r, i) => (
              <li key={i} className="flex items-center justify-between">
                <span>{r.filename}</span>
                {r.error && <span className="text-red-600">{r.error}</span>}
                {r.duplicate && (
                  <span className="text-amber-700">
                    重复文件(已存在相同内容)
                    <button className="ml-2 text-blue-600 underline" onClick={refresh}>
                      跳过
                    </button>
                  </span>
                )}
                {r.document && (
                  <span className="text-green-700">
                    {STATUS_LABELS[r.document.ingest_status] ?? r.document.ingest_status}
                  </span>
                )}
              </li>
            ))}
          </ul>
        </section>
      )}

      <section className="rounded border bg-white p-4">
        <div className="flex items-center justify-between">
          <h2 className="font-semibold">待整理收件箱({inbox.length})</h2>
          <button className="text-sm text-blue-600 underline" onClick={refresh}>刷新状态</button>
        </div>
        {inbox.length === 0 && <p className="mt-2 text-sm text-gray-500">收件箱为空。</p>}
        <ul className="mt-2 divide-y text-sm">
          {inbox.map((d) => (
            <li key={d.id} className="flex flex-wrap items-center gap-2 py-2">
              <span className="font-medium">{d.title ?? d.original_filename}</span>
              <span className="text-xs text-gray-500">
                {d.document_type ? DOC_TYPE_LABELS[d.document_type] ?? d.document_type : "未分类"}
                {" · "}
                {STATUS_LABELS[d.ingest_status] ?? d.ingest_status}
              </span>
              {d.ingest_status.startsWith("failed") && (
                <button className="text-xs text-red-600 underline" onClick={() => retry(d.id)}>
                  重试
                </button>
              )}
              <span className="flex-1" />
              <button className="text-xs text-blue-600 underline"
                onClick={() => setAnalyzingDoc(d.id)}>
                分析
              </button>
              <a
                className="text-xs text-blue-600 underline"
                href={`/api/documents/${d.id}/preview`}
                target="_blank"
                rel="noreferrer"
              >
                预览
              </a>
              <select
                className="rounded border p-1 text-xs"
                value=""
                onChange={(e) => e.target.value && assign(d.id, e.target.value)}
              >
                <option value="">移入就诊…</option>
                {encounters.map((e) => (
                  <option key={e.id} value={e.id}>{e.label}</option>
                ))}
              </select>
            </li>
          ))}
        </ul>
      </section>

      {analyzingDoc && (
        <AnalysisPanel docId={analyzingDoc} onClose={() => { setAnalyzingDoc(null); refresh(); }} />
      )}
    </div>
  );
}
