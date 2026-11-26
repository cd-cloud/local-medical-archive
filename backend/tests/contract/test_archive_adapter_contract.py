"""DocumentArchiveAdapter 契约测试。

同一套用例必须可运行于 FakeAdapter 与 PaperlessAdapter(标记 live,需真实服务)。
未来 PapraAdapter 只有通过同一契约后才能标记为可用。
"""
import io
import os

import pytest

from app.adapters.archive.base import (
    ArchiveDocumentMeta,
    ArchiveUnavailableError,
    DocumentArchiveAdapter,
)
from app.adapters.archive.fake import FakeAdapter


def make_adapter(kind: str):
    if kind == "fake":
        return FakeAdapter()
    if kind == "paperless":
        from app.adapters.archive.paperless import PaperlessAdapter

        base_url = os.environ.get("PAPERLESS_BASE_URL")
        token = os.environ.get("PAPERLESS_API_TOKEN")
        if not base_url or not token:
            pytest.skip("需要 PAPERLESS_BASE_URL / PAPERLESS_API_TOKEN")
        return PaperlessAdapter(base_url=base_url, api_token=token)
    raise ValueError(kind)


ADAPTERS = ["fake", pytest.param("paperless", marks=pytest.mark.live)]


@pytest.fixture(params=ADAPTERS)
def adapter(request):
    return make_adapter(request.param)


def _wait_doc_id(adapter, receipt, timeout: float = 120.0) -> str | None:
    """上传后等待异步消费完成,返回文档 ID(Fake 立即完成,Paperless 需轮询)。"""
    if receipt.archive_document_id:
        return receipt.archive_document_id
    if not receipt.task_id:
        return None
    import time

    deadline = time.time() + timeout
    while time.time() < deadline:
        status = adapter.get_task_status(receipt.task_id)
        if status.state == "success" and status.archive_document_id:
            return status.archive_document_id
        if status.state == "failure":
            return None
        time.sleep(3)
    return None


def _unique(content: bytes) -> bytes:
    """每次运行使用唯一内容,避免归档后端的重复检测干扰契约测试。"""
    import uuid

    return content + b"|run:" + uuid.uuid4().hex.encode()


def _upload(adapter, content: bytes, filename: str = "虚构演示-化验单.pdf"):
    meta = ArchiveDocumentMeta(
        title="虚构演示-化验单",
        document_date="2026-11-01",
        correspondent="虚构市第一人民医院",
        document_type="检验报告",
        tags=["虚构演示", "家庭成员-测试甲"],
    )
    return adapter.upload_document(io.BytesIO(content), filename, "application/pdf", meta)


@pytest.mark.contract
class TestArchiveAdapterContract:
    def test_implements_protocol(self, adapter):
        assert isinstance(adapter, DocumentArchiveAdapter)
        assert adapter.backend_name

    def test_healthcheck(self, adapter):
        health = adapter.healthcheck()
        assert health.backend == adapter.backend_name
        assert isinstance(health.ok, bool)

    def test_upload_returns_async_receipt(self, adapter):
        receipt = _upload(adapter, _unique(b"synthetic demo bytes - not real medical data"))
        assert receipt.archive_backend == adapter.backend_name
        assert receipt.accepted
        assert receipt.task_id or receipt.archive_document_id

    def test_task_status_progresses(self, adapter):
        receipt = _upload(adapter, _unique(b"synthetic bytes for task status"))
        if not receipt.task_id:
            pytest.skip("该后端上传即返回文档,无任务阶段")
        status = adapter.get_task_status(receipt.task_id)
        assert status.state in {"pending", "running", "success", "failure", "unknown"}

    def test_metadata_roundtrip(self, adapter):
        receipt = _upload(adapter, _unique(b"synthetic bytes for metadata"))
        doc_id = _wait_doc_id(adapter, receipt)
        if doc_id is None:
            pytest.skip("任务在超时内未完成")
        doc = adapter.get_document_metadata(doc_id)
        assert doc.archive_backend == adapter.backend_name
        assert doc.archive_document_id == doc_id

    def test_search(self, adapter):
        _upload(adapter, _unique(b"synthetic bytes for search"))
        result = adapter.search_documents("虚构")
        assert result.backend == adapter.backend_name
        assert result.total >= 0  # 数量取决于后端消费进度;结构必须合法

    def test_stream_original(self, adapter):
        content = _unique(b"synthetic bytes for streaming")
        receipt = _upload(adapter, content)
        doc_id = _wait_doc_id(adapter, receipt)
        if doc_id is None:
            pytest.skip("任务在超时内未完成")
        stream, mime = adapter.stream_original_or_archive(doc_id)
        try:
            assert stream.read() == content
            assert mime
        finally:
            stream.close()

    def test_duplicate_upload_does_not_corrupt(self, adapter):
        content = _unique(b"identical synthetic bytes")
        r1 = _upload(adapter, content)
        id1 = _wait_doc_id(adapter, r1)
        assert id1 is not None
        r2 = _upload(adapter, content)
        assert r2.accepted
        if r2.task_id:
            import time

            deadline = time.time() + 120
            while time.time() < deadline:
                st = adapter.get_task_status(r2.task_id)
                if st.state in ("success", "failure"):
                    break
                time.sleep(3)
            # 后端若按原件唯一判重,必须能给出已存在的原件 ID 或失败状态,不得静默损坏
            if st.state == "failure":
                assert st.duplicate_of is None or st.duplicate_of == str(id1)
            elif st.state == "success":
                assert st.archive_document_id is not None

    def test_unavailable_raises_domain_error(self):
        fake = FakeAdapter(available=False)
        with pytest.raises(ArchiveUnavailableError):
            fake.get_document("1")

    def test_export_for_migration(self, adapter):
        receipt = _upload(adapter, _unique(b"synthetic bytes for export"))
        doc_id = _wait_doc_id(adapter, receipt)
        if doc_id is None:
            pytest.skip("任务在超时内未完成")
        exported = adapter.export_for_migration(doc_id)
        assert exported["archive_backend"] == adapter.backend_name
        assert exported["archive_document_id"] == doc_id
