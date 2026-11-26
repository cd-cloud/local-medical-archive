"""lma-portable-v1 桌面导出/导入与 iOS 跨平台互通测试。"""
import hashlib
import io
import json
import zipfile

import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.archive.fake import FakeAdapter
from app.db import Base, get_db, make_engine
from app.deps import get_archive_adapter
from app.main import app
from app.services import portable_backup as pb

PASSWORD = "test-password-123"


@pytest.fixture()
def ctx():
    engine = make_engine("sqlite:///:memory:", poolclass=StaticPool)
    Base.metadata.create_all(engine)
    TestingSession = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)

    def override_db():
        db = TestingSession()
        try:
            yield db
        finally:
            db.close()

    fake = FakeAdapter()
    app.dependency_overrides[get_db] = override_db
    app.dependency_overrides[get_archive_adapter] = lambda: fake
    with TestClient(app) as c:
        r = c.post("/api/auth/setup", json={"password": PASSWORD})
        c.headers["X-CSRF-Token"] = r.json()["csrf_token"]
        c.fake_adapter = fake  # type: ignore[attr-defined]
        yield c
    app.dependency_overrides.clear()


def test_desktop_encrypted_export_and_ios_style_import_roundtrip(ctx):
    # 1. 桌面造数据并导出加密 .lma-backup
    m = ctx.post("/api/members", json={"display_name": "妈妈"}).json()
    enc = ctx.post("/api/encounters", json={
        "member_id": m["id"], "encounter_date": "2026-11-20", "hospital": "市一医院"}).json()
    ctx.post("/api/expenses", json={
        "encounter_id": enc["id"], "expense_date": "2026-11-20",
        "total_amount_cents": 48650, "self_pay_amount_cents": 17450})
    r = ctx.post("/api/documents/upload", params={"member_id": m["id"], "encounter_id": enc["id"]},
                 files=[("files", ("a.pdf", io.BytesIO(b"%PDF-portable"), "application/pdf"))])
    assert r.json()["results"][0]["document"]

    export_resp = ctx.get("/api/system/backup/export-portable", params={"password": "pw-2026"})
    assert export_resp.status_code == 200
    blob = export_resp.content
    with zipfile.ZipFile(io.BytesIO(blob)) as zf:
        names = zf.namelist()
        assert "data.enc" in names and "data.json" not in names
        assert "manifest.json" in names and "checksums.txt" in names

    # 2. 在全新库会话中验证导入(错误密码拒绝,正确密码恢复且幂等)
    engine = make_engine("sqlite:///:memory:", poolclass=StaticPool)
    Base.metadata.create_all(engine)
    S2 = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)
    db2 = S2()
    fake2 = FakeAdapter()
    with pytest.raises(pb.PortableBackupError):
        pb.import_portable(db2, fake2, blob, password="bad-pw")
    res = pb.import_portable(db2, fake2, blob, password="pw-2026")
    assert res["documents_imported"] == 1
    assert res["records_imported"] >= 1
    # 原件已写入新归档后端且可下载
    docs = db2.query(pb.DocumentRef).all()
    assert len(docs) == 1
    stream, _ = fake2.stream_original_or_archive(docs[0].archive_document_id)
    assert stream.read() == b"%PDF-portable"
    exp = db2.query(pb.Expense).first()
    assert exp.total_amount_cents == 48650 and exp.self_pay_amount_cents == 17450

    # 再次导入幂等
    res2 = pb.import_portable(db2, fake2, blob, password="pw-2026")
    assert res2["documents_imported"] == 0 and res2["records_imported"] == 0
    db2.close()


def test_import_ios_plaintext_json_payload_via_api(ctx):
    payload = {
        "format": "lma-portable-v1", "createdAt": "2026-11-26T09:00:00.000Z", "source": "ios",
        "members": [{"id": "11111111-1111-1111-1111-111111111111", "displayName": "iPhone成员",
                     "birthYear": 1958, "notes": None, "createdAt": "2026-11-20T09:00:00.000Z"}],
        "encounters": [], "conditions": [], "indicators": [],
        "documents": [{
            "id": "22222222-2222-2222-2222-222222222222",
            "memberId": "11111111-1111-1111-1111-111111111111",
            "encounterId": None, "title": "手机拍照", "documentType": "lab_report",
            "documentDate": "2026-11-20", "hospital": "测试医院",
            "archiveFile": "originals/abc.jpg", "originalFilename": "IMG_01.jpg",
            "mimeType": "image/jpeg", "sha256": hashlib.sha256(b"jpeg-bytes").hexdigest(),
            "ocrText": "肌酐 87 umol/L", "ocrEngine": "apple_vision", "isReady": True,
            "confirmedIndices": [], "rejectedIndices": [], "createdAt": "2026-11-20T09:00:00.000Z",
        }],
        "observations": [], "actionItems": [], "expenses": [],
    }
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr("data.json", json.dumps(payload))
        zf.writestr("originals/abc.jpg", b"jpeg-bytes")
    r = ctx.post("/api/system/backup/import-portable",
                 files={"file": ("ios.lma-backup", buf.getvalue(), "application/zip")},
                 data={"password": ""})
    assert r.status_code == 200
    assert r.json()["documents_imported"] == 1
    members = ctx.get("/api/members").json()
    assert any(m["display_name"] == "iPhone成员" for m in members)
