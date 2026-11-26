"""内存 FakeAdapter:契约测试与无 Docker 环境开发使用。不持久化、不联网。"""
from __future__ import annotations

import hashlib
import io
import itertools
import time
from typing import BinaryIO

from .base import (
    ArchiveDocument,
    ArchiveDocumentMeta,
    ArchiveUnavailableError,
    BackendHealth,
    DocumentArchiveAdapter,
    SearchResult,
    TaskStatus,
    UploadReceipt,
)


class FakeAdapter:
    backend_name = "fake"

    def __init__(self, task_completes_after: int = 1, available: bool = True):
        self._docs: dict[str, ArchiveDocument] = {}
        self._blobs: dict[str, bytes] = {}
        self._tasks: dict[str, dict] = {}
        self._ids = itertools.count(1)
        self._task_polls: dict[str, int] = {}
        self._task_completes_after = task_completes_after
        self.available = available
        self._checksums: dict[str, str] = {}
        self._ocr_texts: dict[str, str] = {}

    def _check(self):
        if not self.available:
            raise ArchiveUnavailableError("fake backend unavailable")

    def healthcheck(self) -> BackendHealth:
        return BackendHealth(backend=self.backend_name, ok=self.available)

    def upload_document(
        self, file: BinaryIO, filename: str, mime_type: str, metadata: ArchiveDocumentMeta
    ) -> UploadReceipt:
        self._check()
        data = file.read()
        checksum = hashlib.sha256(data).hexdigest()
        if checksum in self._checksums:
            # 模拟归档后端的重复检测:仍接受,但提示已有文档
            existing = self._checksums[checksum]
            task_id = f"task-{next(self._ids)}"
            self._tasks[task_id] = {
                "state": "success",
                "doc": existing,
                "duplicate": True,
            }
            return UploadReceipt(
                archive_backend=self.backend_name,
                task_id=task_id,
                accepted=True,
                detail="duplicate",
            )
        doc_id = str(next(self._ids))
        task_id = f"task-{next(self._ids)}"
        self._checksums[checksum] = doc_id
        self._blobs[doc_id] = data
        self._tasks[task_id] = {"state": "pending", "doc": doc_id}
        self._docs[doc_id] = ArchiveDocument(
            archive_backend=self.backend_name,
            archive_document_id=doc_id,
            title=metadata.title or filename,
            document_date=metadata.document_date,
            correspondent=metadata.correspondent,
            document_type=metadata.document_type,
            tags=list(metadata.tags),
            original_filename=filename,
            mime_type=mime_type,
            sha256=checksum,
            ocr_done=False,
        )
        return UploadReceipt(
            archive_backend=self.backend_name, task_id=task_id, archive_document_id=doc_id
        )

    def get_document(self, document_id: str) -> ArchiveDocument:
        self._check()
        try:
            return self._docs[document_id]
        except KeyError:
            raise KeyError(f"document not found: {document_id}") from None

    def get_task_status(self, task_id: str) -> TaskStatus:
        self._check()
        task = self._tasks.get(task_id)
        if task is None:
            return TaskStatus(task_id=task_id, state="unknown")
        if task["state"] == "pending":
            polls = self._task_polls.get(task_id, 0) + 1
            self._task_polls[task_id] = polls
            if polls >= self._task_completes_after:
                task["state"] = "success"
                self._docs[task["doc"]].ocr_done = True
        return TaskStatus(
            task_id=task_id,
            state=task["state"],
            archive_document_id=task["doc"] if task["state"] == "success" else None,
            duplicate_of=task["doc"] if task.get("duplicate") else None,
        )

    def search_documents(self, query: str, filters: dict | None = None) -> SearchResult:
        self._check()
        items = [
            d
            for d in self._docs.values()
            if not query or query in (d.title or "") or query in (d.correspondent or "")
        ]
        return SearchResult(items=items, total=len(items), backend=self.backend_name)

    def get_document_metadata(self, document_id: str) -> ArchiveDocument:
        return self.get_document(document_id)

    def stream_original_or_archive(self, document_id: str) -> tuple[BinaryIO, str]:
        self._check()
        doc = self.get_document(document_id)
        return io.BytesIO(self._blobs[doc.archive_document_id]), doc.mime_type or (
            "application/octet-stream"
        )

    def reconcile_document(self, document_id: str) -> ArchiveDocument:
        return self.get_document(document_id)

    def get_ocr_text(self, document_id: str) -> str | None:
        # Fake 不真正 OCR;测试可通过 upload 时的文本内容模拟
        doc = self.get_document(document_id)
        text = self._ocr_texts.get(doc.archive_document_id)
        return text

    def set_ocr_text(self, document_id: str, text: str) -> None:
        """测试辅助:为已上传文档设置 OCR 文本。"""
        self._ocr_texts[document_id] = text

    def export_for_migration(self, document_id: str) -> dict:
        doc = self.get_document(document_id)
        return {
            "archive_backend": self.backend_name,
            "archive_document_id": doc.archive_document_id,
            "title": doc.title,
            "document_date": doc.document_date,
            "correspondent": doc.correspondent,
            "document_type": doc.document_type,
            "tags": doc.tags,
            "sha256": doc.sha256,
            "exported_at": time.time(),
        }


assert isinstance(FakeAdapter(), DocumentArchiveAdapter)
