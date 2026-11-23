"""PaperlessAdapter:默认归档后端,封装 Paperless-ngx REST API。

约束:
- API Token 仅存在于后端,经 Authorization 头发送,绝不写入日志或返回前端;
- Paperless 特有概念(correspondent/tag/custom field)只在本文件内转换;
- 以部署版本的官方 API 为准,不伪造成功结果。
"""
from __future__ import annotations

from typing import BinaryIO

import httpx

from .base import (
    ArchiveDocument,
    ArchiveDocumentMeta,
    ArchiveUnavailableError,
    BackendHealth,
    SearchResult,
    TaskStatus,
    UploadReceipt,
)

# Paperless 消费任务状态映射
_TASK_STATE = {"pending": "pending", "started": "running", "success": "success", "failure": "failure"}


class PaperlessAdapter:
    backend_name = "paperless"

    def __init__(self, base_url: str, api_token: str, timeout: float = 30.0):
        self._base_url = base_url.rstrip("/")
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

    def _request(self, method: str, url: str, **kwargs) -> httpx.Response:
        try:
            resp = self._client.request(method, url, **kwargs)
        except httpx.HTTPError as exc:
            raise ArchiveUnavailableError(f"paperless 请求失败: {type(exc).__name__}") from exc
        if resp.status_code in (401, 403):
            raise ArchiveUnavailableError(
                "paperless 认证失败:请检查 PAPERLESS_API_TOKEN(可用 scripts/setup_paperless_token.py 生成)"
            )
        if resp.status_code == 404:
            raise KeyError(f"paperless 文档不存在: {url}")
        if resp.status_code == 409:
            from .base import DuplicateDocumentError

            raise DuplicateDocumentError("paperless 报告重复文件")
        if resp.status_code >= 500:
            raise ArchiveUnavailableError(f"paperless 服务端错误: {resp.status_code}")
        return resp

    # ---- 契约方法 ----

    def healthcheck(self) -> BackendHealth:
        try:
            resp = self._request("GET", "/api/status/")
            return BackendHealth(
                backend=self.backend_name, ok=resp.status_code == 200, detail=None
            )
        except ArchiveUnavailableError as exc:
            return BackendHealth(backend=self.backend_name, ok=False, detail=str(exc))

    def upload_document(
        self, file: BinaryIO, filename: str, mime_type: str, metadata: ArchiveDocumentMeta
    ) -> UploadReceipt:
        data: dict[str, str] = {}
        if metadata.title:
            data["title"] = metadata.title
        if metadata.document_date:
            data["created"] = metadata.document_date
        resp = self._request(
            "POST",
            "/api/documents/post_document/",
            data=data,
            files={"document": (filename, file, mime_type)},
        )
        if resp.status_code == 409:
            from .base import DuplicateDocumentError

            raise DuplicateDocumentError("paperless 报告重复文件")
        resp.raise_for_status()
        # 返回值为异步任务 UUID
        task_uuid = resp.json()
        return UploadReceipt(
            archive_backend=self.backend_name,
            task_id=str(task_uuid).strip('"'),
        )

    def get_document(self, document_id: str) -> ArchiveDocument:
        resp = self._request("GET", f"/api/documents/{document_id}/")
        resp.raise_for_status()
        return self._to_document(resp.json())

    def get_task_status(self, task_id: str) -> TaskStatus:
        resp = self._request("GET", "/api/tasks/", params={"task_id": task_id})
        resp.raise_for_status()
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
        return TaskStatus(
            task_id=task_id,
            state=_TASK_STATE.get(str(task.get("status", "")).lower(), "unknown"),
            archive_document_id=doc_id,
            message=task.get("result") or task.get("message"),
        )

    def search_documents(self, query: str, filters: dict | None = None) -> SearchResult:
        # M0 实测:Paperless(whoosh)默认按整词匹配,中文连续文本无空格时召回差;
        # 用 *关键词* 通配获得子串匹配(个人档案量级下性能可接受)。
        if query and any("一" <= ch <= "鿿" for ch in query):
            query = f"*{query}*"
        params: dict = {"query": query} if query else {}
        params.update(filters or {})
        resp = self._request("GET", "/api/documents/", params=params)
        resp.raise_for_status()
        payload = resp.json()
        items = [self._to_document(d) for d in payload.get("results", [])]
        return SearchResult(items=items, total=payload.get("count", len(items)), backend=self.backend_name)

    def get_document_metadata(self, document_id: str) -> ArchiveDocument:
        return self.get_document(document_id)

    def stream_original_or_archive(self, document_id: str) -> tuple[BinaryIO, str]:
        try:
            resp = self._client.get(f"/api/documents/{document_id}/download/", timeout=60.0)
        except httpx.HTTPError as exc:
            raise ArchiveUnavailableError(f"paperless 下载失败: {type(exc).__name__}") from exc
        resp.raise_for_status()
        import io

        mime = resp.headers.get("content-type", "application/octet-stream")
        return io.BytesIO(resp.content), mime

    def reconcile_document(self, document_id: str) -> ArchiveDocument:
        return self.get_document(document_id)

    def get_ocr_text(self, document_id: str) -> str | None:
        resp = self._request("GET", f"/api/documents/{document_id}/")
        resp.raise_for_status()
        content = resp.json().get("content")
        return content or None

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
