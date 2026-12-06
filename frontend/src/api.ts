/** API 客户端:同源请求,CSRF Token 存内存(sessionStorage 备份)。 */

let csrfToken: string | null = sessionStorage.getItem("lma_csrf");

export function setCsrf(token: string | null) {
  csrfToken = token;
  if (token) sessionStorage.setItem("lma_csrf", token);
  else sessionStorage.removeItem("lma_csrf");
}

export class ApiError extends Error {
  status: number;
  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

async function request<T>(path: string, options: RequestInit = {}): Promise<T> {
  const headers: Record<string, string> = {
    ...(options.headers as Record<string, string>),
  };
  if (options.method && options.method !== "GET") {
    if (csrfToken) headers["X-CSRF-Token"] = csrfToken;
  }
  if (options.body && typeof options.body === "string") {
    headers["Content-Type"] = "application/json";
  }
  const resp = await fetch(path, { ...options, headers, credentials: "same-origin" });
  if (resp.status === 401) {
    // 会话过期:清 CSRF 并广播,App 监听后回到登录页
    setCsrf(null);
    window.dispatchEvent(new Event("lma:unauthorized"));
  }
  if (!resp.ok) {
    let detail = `HTTP ${resp.status}`;
    try {
      const data = await resp.json();
      if (data.detail) detail = data.detail;
    } catch {
      /* ignore */
    }
    throw new ApiError(resp.status, detail);
  }
  return resp.json();
}

async function readError(resp: Response): Promise<never> {
  let detail = `HTTP ${resp.status}`;
  try {
    const data = await resp.json();
    if (data.detail) detail = typeof data.detail === "string" ? data.detail : JSON.stringify(data.detail);
  } catch {
    /* ignore */
  }
  throw new ApiError(resp.status, detail);
}

export async function downloadFile(
  path: string,
  fallbackName: string,
  options?: { method?: "GET" | "POST"; body?: unknown },
): Promise<void> {
  const method = options?.method ?? "GET";
  const headers: Record<string, string> = {};
  let body: string | undefined;
  if (method !== "GET") {
    if (csrfToken) headers["X-CSRF-Token"] = csrfToken;
    if (options?.body !== undefined) {
      headers["Content-Type"] = "application/json";
      body = JSON.stringify(options.body);
    }
  }
  const resp = await fetch(path, { method, headers, body, credentials: "same-origin" });
  if (resp.status === 401) {
    setCsrf(null);
    window.dispatchEvent(new Event("lma:unauthorized"));
  }
  if (!resp.ok) await readError(resp);
  const blob = await resp.blob();
  const disp = resp.headers.get("Content-Disposition") ?? "";
  const match = /filename\*=UTF-8''([^;]+)/i.exec(disp) ?? /filename="?([^";]+)"?/i.exec(disp);
  const filename = match ? decodeURIComponent(match[1]) : fallbackName;
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

export function errorMessage(e: unknown, fallback = "操作失败"): string {
  return e instanceof Error ? e.message : fallback;
}

export const api = {
  get: <T>(path: string) => request<T>(path),
  post: <T>(path: string, body?: unknown) =>
    request<T>(path, { method: "POST", body: body ? JSON.stringify(body) : undefined }),
  put: <T>(path: string, body: unknown) =>
    request<T>(path, { method: "PUT", body: JSON.stringify(body) }),
  patch: <T>(path: string, body: unknown) =>
    request<T>(path, { method: "PATCH", body: JSON.stringify(body) }),
  delete: <T>(path: string) => request<T>(path, { method: "DELETE" }),
  upload: <T>(path: string, form: FormData) =>
    request<T>(path, { method: "POST", body: form }),
};

export type Member = {
  id: string;
  display_name: string;
  birth_year: number | null;
  notes: string | null;
  archived_at?: string | null;
};

export type Medication = {
  id: string;
  member_id: string;
  encounter_id: string | null;
  document_id: string | null;
  drug_name: string;
  dosage: string | null;
  frequency: string | null;
  duration_text: string | null;
  start_date: string | null;
  is_active: boolean;
  notes: string | null;
  source_type?: string;
  is_confirmed?: boolean;
};

export type DocumentRef = {
  id: string;
  archive_backend: string;
  archive_document_id: string | null;
  member_id: string | null;
  encounter_id: string | null;
  title: string | null;
  document_type: string | null;
  document_date: string | null;
  hospital: string | null;
  original_filename: string | null;
  mime_type: string | null;
  sha256: string | null;
  ingest_status: string;
  ocr_status: string;
  analysis_status: string;
  duplicate_of_ref_id?: string | null;
  created_at: string | null;
};

export type Encounter = {
  id: string;
  member_id: string;
  encounter_date: string | null;
  hospital: string | null;
  department: string | null;
  encounter_type: string;
  diagnosis_text: string | null;
  summary_text: string | null;
  source_type: string;
  document_count: number | null;
  documents?: DocumentRef[];
};

export const DOC_TYPE_LABELS: Record<string, string> = {
  outpatient_record: "门诊病历",
  emergency_record: "急诊病历",
  discharge_summary: "住院/出院资料",
  prescription: "医嘱/处方",
  lab_report: "检验报告",
  imaging_report: "检查/影像报告",
  pathology_report: "病理报告",
  invoice: "发票/费用清单",
  reimbursement: "报销材料",
  guidance: "导引/申请单",
  other: "其他",
};

export const STATUS_LABELS: Record<string, string> = {
  pending: "待处理",
  uploaded: "已上传,等待归档",
  consumed: "已归档",
  failed: "失败",
  failed_needs_reupload: "失败,需重新上传",
  done: "完成",
};
