"""PaperlessAdapter:默认归档后端,封装 Paperless-ngx REST API。

约束:
- API Token 仅存在于后端,经 Authorization 头发送,绝不写入日志或返回前端;
- Paperless 特有概念(correspondent/tag/custom field)只在本文件内转换;
- 以部署版本的官方 API 为准,不伪造成功结果;非预期 HTTP 错误统一转领域异常。
"""
from __future__ import annotations

import re
from typing import BinaryIO

import httpx

from .base import (
    ArchiveDocument,
    ArchiveDocumentMeta,
    ArchiveUnavailableError,
    BackendHealth,
    DuplicateDocumentError,
    SearchResult,
    TaskStatus,
    UploadReceipt,
)

_TASK_STATE = {"pending": "pending", "started": "running", "success": "success", "failure": "failure"}
_WHOOSH_SPECIAL = re.compile(r'([+\-&|!(){}\[\]^"~*?:\\/])')
_DUP_PK_RE = re.compile(r"\(#(\d+)\)")
_DOC_TYPE_LABELS = {
    "outpatient_record": "门诊病历",
    "emergency_record": "急诊病历",
    "discharge_summary": "住院/出院资料",
    "prescription": "医嘱/处方",
    "lab_report": "检验报告",
    "imaging_report": "检查/影像报告",
    "pathology_report": "病理报告",
    "invoice": "发票/费用清单",
    "reimbursement": "报销材料",
    "guidance": "导引/申请单",
    "other": "其他",
}


def escape_whoosh_query(query: str) -> str:
    """转义 Whoosh 查询保留字符,避免用户输入括号/引号/通配符导致后端 400。"""
    return _WHOOSH_SPECIAL.sub(r"\\\1", query)


class PaperlessAdapter:
    backend_name = "paperless"

    def __init__(self, base_url: str, api_token: str, timeout: float = 30.0):
        self._base_url = base_url.rstrip("/")
        self._meta_cache: dict[tuple[str, str], int] = {}
        self._client = httpx.Client(
            base_url=self._base_url,
            headers={"Authorization": f"Token {api_token}"},
            timeout=timeout,
        )

    # ---- 内部转换 ----

    def _to_document(self, payload: dict) -> ArchiveDocument:
        return ArchiveDocument(
            archive_backend=self.backend_name,
            archive_document_id=str(payload["id"]),
            title=payload.get("title"),
            document_date=payload.get("created_date") or payload.get("created"),
            correspondent=(payload.get("correspondent") or {}).get("name")
            if isinstance(payload.get("correspondent"), dict)
            else payload.get("correspondent"),
            document_type=(payload.get("document_type") or {}).get("name")
            if isinstance(payload.get("document_type"), dict)
            else payload.get("document_type"),
            tags=payload.get("tags") or [],
            original_filename=payload.get("original_file_name"),
            mime_type=payload.get("mime_type"),
            sha256=payload.get("checksum"),
            ocr_done=bool(payload.get("content")),
            page_count=payload.get("page_count"),
        )

    def _check_status(self, resp: httpx.Response) -> httpx.Response:
        if resp.status_code in (401, 403):
            raise ArchiveUnavailableError(
                "paperless 认证失败:请检查 PAPERLESS_API_TOKEN(可用 quickstart.sh 重新引导)"
            )
        if resp.status_code == 404:
            raise KeyError("paperless 文档不存在")
        if resp.status_code == 409:
            raise DuplicateDocumentError("paperless 报告重复文件")
        if resp.status_code >= 500:
            raise ArchiveUnavailableError(f"paperless 服务端错误: HTTP {resp.status_code}")
        if resp.status_code >= 400:
            raise ArchiveUnavailableError(f"paperless 请求被拒绝: HTTP {resp.status_code}")
        return resp

    def _request(self, method: str, url: str, **kwargs) -> httpx.Response:
        try:
            resp = self._client.request(method, url, **kwargs)
        except httpx.HTTPError as exc:
            raise ArchiveUnavailableError(f"paperless 请求失败: {type(exc).__name__}") from exc
        return self._check_status(resp)

    # ---- 契约方法 ----

    def healthcheck(self) -> BackendHealth:
        try:
            resp = self._request("GET", "/api/status/")
            return BackendHealth(
                backend=self.backend_name, ok=resp.status_code == 200, detail=None
            )
        except ArchiveUnavailableError as exc:
            return BackendHealth(backend=self.backend_name, ok=False, detail=str(exc))

    def _get_or_create_meta_id(self, endpoint: str, name: str) -> int | None:
        """查找或创建 Paperless 元数据(医院/单据类型);任何失败不阻塞原件上传。"""
        cleaned = name.strip()
        if not cleaned:
            return None
        key = (endpoint, cleaned.casefold())
        if key in self._meta_cache:
            return self._meta_cache[key]
        try:
            resp = self._request("GET", f"/api/{endpoint}/", params={"name__iexact": cleaned})
            results = resp.json().get("results", [])
            if results:
                meta_id = int(results[0]["id"])
            else:
                created = self._request("POST", f"/api/{endpoint}/", json={"name": cleaned})
                meta_id = int(created.json()["id"])
            self._meta_cache[key] = meta_id
            return meta_id
        except Exception:
            return None

    def reprocess_document(self, document_id: str) -> None:
        """让 Paperless 基于原始文件按当前 OCR 配置重新提取文本(用于老单据升级 OCR)。"""
        self._request("POST", "/api/documents/bulk_edit/", json={
            "documents": [int(document_id)], "method": "reprocess", "parameters": {},
        })

    def upload_document(
        self, file: BinaryIO, filename: str, mime_type: str, metadata: ArchiveDocumentMeta
    ) -> UploadReceipt:
        data: dict[str, str] = {}
        if metadata.title:
            data["title"] = metadata.title
        if metadata.document_date:
            data["created"] = metadata.document_date
        if metadata.correspondent:
            cid = self._get_or_create_meta_id("correspondents", metadata.correspondent)
            if cid is not None:
                data["correspondent"] = str(cid)
        if metadata.document_type:
            type_label = _DOC_TYPE_LABELS.get(metadata.document_type, metadata.document_type)
            tid = self._get_or_create_meta_id("document_types", type_label)
            if tid is not None:
                data["document_type"] = str(tid)
        resp = self._request(
            "POST",
            "/api/documents/post_document/",
            data=data,
            files={"document": (filename, file, mime_type)},
        )
        # 返回值为异步任务 UUID(新版本也可能返回任务 UUID 列表)
        payload = resp.json()
        task_uuid = payload[0] if isinstance(payload, list) and payload else payload
        return UploadReceipt(
            archive_backend=self.backend_name,
            task_id=str(task_uuid).strip('"'),
        )

    def get_document(self, document_id: str) -> ArchiveDocument:
        resp = self._request("GET", f"/api/documents/{document_id}/")
        return self._to_document(resp.json())

    def get_task_status(self, task_id: str) -> TaskStatus:
        resp = self._request("GET", "/api/tasks/", params={"task_id": task_id})
        payload = resp.json()
        results = payload.get("results", []) if isinstance(payload, dict) else payload
        if not results:
            return TaskStatus(task_id=task_id, state="unknown")
        task = results[0]
        related = task.get("related_document")
        if isinstance(related, list):
            doc_id = str(related[0]) if related else None
        else:
            doc_id = str(related) if related else None
        state = _TASK_STATE.get(str(task.get("status", "")).lower(), "unknown")
        message = task.get("result") or task.get("message")
        duplicate_of = None
        if state == "failure" and message:
            m = _DUP_PK_RE.search(str(message))
            if m and "duplicate" in str(message).lower():
                duplicate_of = m.group(1)
        return TaskStatus(
            task_id=task_id,
            state=state,
            archive_document_id=doc_id,
            message=message,
            duplicate_of=duplicate_of,
        )

    def find_by_checksum(self, sha256: str) -> ArchiveDocument | None:
        resp = self._request("GET", "/api/documents/", params={"checksum__iexact": sha256})
        results = resp.json().get("results", [])
        return self._to_document(results[0]) if results else None

    def search_documents(self, query: str, filters: dict | None = None) -> SearchResult:
        # M0 实测:Paperless(whoosh)默认按整词匹配,中文连续文本无空格时召回差;
        # 转义保留字符后用 *关键词* 通配获得子串匹配。
        if query:
            escaped = escape_whoosh_query(query.strip())
            query = f"*{escaped}*" if any("一" <= ch <= "鿿" for ch in escaped) else escaped
        params: dict = {"query": query} if query else {}
        params.update(filters or {})
        resp = self._request("GET", "/api/documents/", params=params)
        payload = resp.json()
        items = [self._to_document(d) for d in payload.get("results", [])]
        return SearchResult(items=items, total=payload.get("count", len(items)), backend=self.backend_name)

    def get_document_metadata(self, document_id: str) -> ArchiveDocument:
        return self.get_document(document_id)

    def stream_original_or_archive(self, document_id: str) -> tuple[BinaryIO, str]:
        import io

        resp = self._request("GET", f"/api/documents/{document_id}/download/", timeout=60.0)
        mime = resp.headers.get("content-type", "application/octet-stream")
        return io.BytesIO(resp.content), mime

    def reconcile_document(self, document_id: str) -> ArchiveDocument:
        return self.get_document(document_id)

    def get_ocr_text(self, document_id: str) -> str | None:
        resp = self._request("GET", f"/api/documents/{document_id}/")
        return resp.json().get("content") or None

    def export_for_migration(self, document_id: str) -> dict:
        doc = self.get_document(document_id)
        return {
            "archive_backend": self.backend_name,
            "archive_document_id": doc.archive_document_id,
            "title": doc.title,
            "document_date": doc.document_date,
            "correspondent": doc.correspondent,
            "document_type": doc.document_type,
            "sha256": doc.sha256,
        }
