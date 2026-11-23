import { useEffect, useState } from "react";

type Meta = {
  archive_backend: string;
  medical_analysis_provider: string;
  fhir_mapping_version: string;
  ai: { enabled: boolean; provider: string; remote_allowed: boolean };
};

/** M0 骨架首页:确认后端连通与关键开关状态。业务页面自 M1 起实现。 */
export default function App() {
  const [meta, setMeta] = useState<Meta | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    fetch("/api/meta")
      .then((r) => (r.ok ? r.json() : Promise.reject(new Error(`HTTP ${r.status}`))))
      .then(setMeta)
      .catch((e) => setError(String(e)));
  }, []);

  return (
    <main className="mx-auto max-w-2xl p-6 font-sans">
      <h1 className="text-2xl font-bold">本地就诊档案</h1>
      <p className="mt-2 text-sm text-gray-600">
        M0 工程骨架 · 数据仅保存在本机 · AI 功能默认关闭
      </p>
      {error && (
        <p className="mt-4 rounded bg-red-50 p-3 text-red-700">
          后端连接失败:{error}
        </p>
      )}
      {meta && (
        <dl className="mt-6 space-y-2 rounded border bg-white p-4 text-sm">
          <div className="flex justify-between">
            <dt>归档后端</dt>
            <dd>{meta.archive_backend}</dd>
          </div>
          <div className="flex justify-between">
            <dt>医疗分析</dt>
            <dd>{meta.medical_analysis_provider}</dd>
          </div>
          <div className="flex justify-between">
            <dt>FHIR 映射版本</dt>
            <dd>{meta.fhir_mapping_version}</dd>
          </div>
          <div className="flex justify-between">
            <dt>AI</dt>
            <dd>{meta.ai.enabled ? "已启用" : "未启用"}</dd>
          </div>
        </dl>
      )}
    </main>
  );
}
