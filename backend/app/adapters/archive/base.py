"""DocumentArchiveAdapter:业务层依赖的唯一归档接口。

任何 Paperless/Papra 特有概念都必须限制在具体适配器内部,
此模块只定义本项目领域对象。同一部署只能有一个活动归档后端。
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import BinaryIO, Protocol, runtime_checkable


@dataclass
class ArchiveDocumentMeta:
    """写入归档后端的通用元数据。"""

    title: str | None = None
    document_date: str | None = None  # ISO 日期
    correspondent: str | None = None  # 医院
    document_type: str | None = None  # 单据类型名
    tags: list[str] = field(default_factory=list)  # 家庭成员、就诊关联等标签名
    custom_fields: dict[str, str] = field(default_factory=dict)


@dataclass
class ArchiveDocument:
    """归档后端返回的通用文档视图。"""

    archive_backend: str
    archive_document_id: str
    title: str | None = None
    document_date: str | None = None
    correspondent: str | None = None
    document_type: str | None = None
    tags: list[str] = field(default_factory=list)
    original_filename: str | None = None
    mime_type: str | None = None
    sha256: str | None = None
    ocr_done: bool = False
    page_count: int | None = None
    raw_extras: dict = field(default_factory=dict)  # 后端特有信息,仅限后端内部使用


@dataclass
class UploadReceipt:
    """上传回执:归档后端通常异步消费,可能只返回任务 ID。"""

    archive_backend: str
    task_id: str | None = None
    archive_document_id: str | None = None
    accepted: bool = True
    detail: str | None = None


@dataclass
class TaskStatus:
    task_id: str
    state: str  # pending / running / success / failure / unknown
    archive_document_id: str | None = None
    message: str | None = None
    duplicate_of: str | None = None  # 归档后端判定重复时,已存在的原件 ID


@dataclass
class SearchResult:
    items: list[ArchiveDocument]
    total: int
    backend: str


@dataclass
class BackendHealth:
    backend: str
    ok: bool
    detail: str | None = None


class ArchiveUnavailableError(Exception):
    """归档后端不可用/超时;业务层据此降级,不得丢失本地结构化数据。"""


class DuplicateDocumentError(Exception):
    """归档后端报告重复文件。"""

    def __init__(self, message: str, existing_document_id: str | None = None):
        super().__init__(message)
        self.existing_document_id = existing_document_id


@runtime_checkable
class DocumentArchiveAdapter(Protocol):
    """归档后端契约。实现:FakeAdapter(测试)、PaperlessAdapter(默认)、PapraAdapter(未来)。"""

    backend_name: str

    def healthcheck(self) -> BackendHealth: ...

    def upload_document(
        self, file: BinaryIO, filename: str, mime_type: str, metadata: ArchiveDocumentMeta
    ) -> UploadReceipt: ...

    def get_document(self, document_id: str) -> ArchiveDocument: ...

    def get_task_status(self, task_id: str) -> TaskStatus: ...

    def search_documents(self, query: str, filters: dict | None = None) -> SearchResult: ...

    def get_document_metadata(self, document_id: str) -> ArchiveDocument: ...

    def stream_original_or_archive(self, document_id: str) -> tuple[BinaryIO, str]:
        """返回 (文件流, mime_type)。调用方负责关闭流。"""
        ...

    def get_ocr_text(self, document_id: str) -> str | None:
        """返回归档后端的 OCR 全文;没有则返回 None。医疗分析的唯一文本来源。"""
        ...

    def reconcile_document(self, document_id: str) -> ArchiveDocument:
        """重新拉取后端状态,用于手动重新同步。"""
        ...

    def export_for_migration(self, document_id: str) -> dict:
        """导出迁移所需信息(通用元数据 + 后端标识),不导出其他后端的专有格式。"""
        ...
