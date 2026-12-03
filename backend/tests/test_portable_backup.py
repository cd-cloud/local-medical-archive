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

    export_resp = ctx.post("/api/system/backup/export-portable", json={"password": "pw-2026"})
    assert export_resp.status_code == 200
    blob = export_resp.content
    with zipfile.ZipFile(io.BytesIO(blob)) as zf:
        names = zf.namelist()
        assert set(names) == {"payload.enc", "manifest.json", "checksums.txt"}
        assert json.loads(zf.read("manifest.json"))["format"] == "lma-portable-v2"
        # A passwordless ZIP reader must not be able to recover the uploaded PDF.
        assert all(b"%PDF-portable" not in zf.read(name) for name in names)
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


def _plain_payload():
    return {"format": pb.FORMAT, "createdAt": "2026-12-03T00:00:00Z", "source": "ios",
            "members": [], "documents": [], "encounters": [], "conditions": [],
            "indicators": [], "observations": [], "expenses": [], "actionItems": []}


@pytest.mark.parametrize("malformation", ["missing-original", "wrong-hash", "missing-listed", "extra-unlisted", "invalid-json", "invalid-manifest"])
def test_invalid_backup_rejected_before_database_or_archive_mutation(ctx, malformation):
    payload = _plain_payload()
    payload["members"] = [{"id": "new-member", "displayName": "不得写入"}]
    files = {"data.json": json.dumps(payload).encode()}
    if malformation in {"missing-original", "wrong-hash"}:
        payload["documents"] = [{"id": "new-doc", "archiveFile": "originals/a.pdf", "sha256": "0" * 64}]
        files["data.json"] = json.dumps(payload).encode()
        if malformation == "wrong-hash":
            files["originals/a.pdf"] = b"PDF-wrong"
    elif malformation == "missing-listed":
        files["checksums.txt"] = b"0" * 64 + b"  originals/missing.pdf\n"
    elif malformation == "extra-unlisted":
        files = pb._with_checksums(files)
        files["extra.txt"] = b"unexpected"
    elif malformation == "invalid-json":
        files["data.json"] = b"[]"
    else:
        files["manifest.json"] = b"[]"
    before = ctx.get("/api/members").json()
    response = ctx.post("/api/system/backup/import-portable", files={
        "file": ("bad.lma-backup", pb._write_zip(files), "application/zip")})
    assert response.status_code == 400
    assert ctx.get("/api/members").json() == before
    assert not ctx.fake_adapter._blobs


def test_export_fails_when_original_is_unavailable(ctx):
    member = ctx.post("/api/members", json={"display_name": "测试"}).json()
    ctx.post("/api/documents/upload", params={"member_id": member["id"]},
             files=[("files", ("a.pdf", io.BytesIO(b"%PDF-missing"), "application/pdf"))])
    ctx.fake_adapter._blobs.clear()
    response = ctx.post("/api/system/backup/export-portable", json={"password": "secret"})
    assert response.status_code == 400
    assert "备份" in response.json()["detail"]


def test_legacy_encrypted_import_warns_and_remains_compatible(ctx):
    payload = json.dumps(_plain_payload()).encode()
    salt = bytes(range(16))
    nonce = bytes(range(12))
    cipher = nonce + pb.AESGCM(pb._derive_key("old", salt)).encrypt(nonce, payload, None)
    manifest = {"format": pb.FORMAT, "saltHex": salt.hex(), "encrypted": True}
    archive = pb._write_zip(pb._with_checksums({"data.enc": cipher, "manifest.json": json.dumps(manifest).encode()}))
    response = ctx.post("/api/system/backup/import-portable", data={"password": "old"}, files={
        "file": ("old.lma-backup", archive, "application/zip")})
    assert response.status_code == 200
    assert response.json()["warnings"] == [pb.LEGACY_WARNING]


@pytest.mark.parametrize("fields", [{"value_numeric": "nan"}, {"value_numeric": "inf"},
                                    {"value_numeric": "1e309"}, {"reference_low": "nan"},
                                    {"reference_low": 10, "reference_high": 1}])
def test_invalid_medical_values_are_rejected_without_persistence(ctx, fields):
    member = ctx.post("/api/members", json={"display_name": "数值测试"}).json()
    indicator = ctx.post("/api/indicators", json={"canonical_name": "测试指标"}).json()
    payload = {"member_id": member["id"], "indicator_id": indicator["id"],
               "observed_at": "2026-12-03", "value_numeric": 7.2, **fields}
    response = ctx.post("/api/observations", json=payload)
    assert response.status_code == 400
    assert ctx.get("/api/observations").json() == []


def test_reference_change_requires_review_and_updates_same_record(db_session):
    from app.models import AnalysisRun, DocumentRef, FamilyMember, Observation
    from app.services.analysis import candidate_fingerprint, confirm_candidate, _inherit_review_state
    from datetime import datetime, timedelta

    member = FamilyMember(display_name="参考区间测试")
    db_session.add(member)
    db_session.flush()
    document = DocumentRef(member_id=member.id, archive_backend="fake")
    db_session.add(document)
    db_session.flush()
    candidate = {"kind": "observation", "provider": "test", "value": {
        "name": "血糖", "value_numeric": 7.2, "unit": "mmol/L", "reference_high": 6.1}}
    run = AnalysisRun(document_id=document.id, provider="test", status="success",
                      output_json={"candidates": [candidate]}, created_at=datetime.now() - timedelta(seconds=1))
    db_session.add(run)
    db_session.commit()
    result = confirm_candidate(db_session, run, 0)
    changed = {**candidate, "value": {**candidate["value"], "reference_high": 7.8}}
    assert candidate_fingerprint(changed) != candidate_fingerprint(candidate)
    output = _inherit_review_state(db_session, document.id, {"candidates": [changed]})
    assert not output.get("confirmed_indices")
    run2 = AnalysisRun(document_id=document.id, provider="test", status="success", output_json=output)
    db_session.add(run2)
    db_session.commit()
    again = confirm_candidate(db_session, run2, 0)
    assert again["id"] == result["id"]
    records = db_session.query(Observation).all()
    assert len(records) == 1 and float(records[0].reference_high) == 7.8


@pytest.mark.parametrize("amount", [-1, 100_000_000_001, 999999999999999999999999])
def test_expense_amount_limits_are_enforced_before_sqlite_conversion(ctx, amount):
    response = ctx.post("/api/expenses", json={"total_amount_cents": amount})
    assert response.status_code == 422
    assert ctx.get("/api/expenses").json() == []
