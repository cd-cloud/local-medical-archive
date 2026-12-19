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


def test_medications_crud_search_lifecycle_and_encrypted_roundtrip(ctx):
    mom = ctx.post("/api/members", json={"display_name": "用药妈妈"}).json()
    dad = ctx.post("/api/members", json={"display_name": "用药爸爸"}).json()
    e1 = ctx.post("/api/encounters", json={
        "member_id": mom["id"], "encounter_date": "2026-12-05", "hospital": "北医三院"}).json()
    e2 = ctx.post("/api/encounters", json={
        "member_id": mom["id"], "encounter_date": "2026-12-05", "hospital": "北医三院"}).json()
    doc_resp = ctx.post("/api/documents/upload", params={"member_id": mom["id"], "encounter_id": e1["id"]},
                        files=[("files", ("rx.pdf", io.BytesIO(b"%PDF-rx"), "application/pdf"))])
    doc_id = doc_resp.json()["results"][0]["document"]["id"]

    # 跨成员关联必须拒绝
    bad = ctx.post("/api/medications", json={
        "member_id": dad["id"], "encounter_id": e1["id"], "drug_name": "盐酸二甲双胍缓释片"})
    assert bad.status_code == 400
    blank = ctx.post("/api/medications", json={"member_id": mom["id"], "drug_name": "   "})
    assert blank.status_code == 400

    med = ctx.post("/api/medications", json={
        "member_id": mom["id"], "encounter_id": e1["id"], "document_id": doc_id,
        "drug_name": " 盐酸二甲双胍缓释片 ", "dosage": "0.5g", "frequency": "每日2次 口服",
        "duration_text": "长期", "start_date": "2026-12-05"}).json()
    assert med["drug_name"] == "盐酸二甲双胍缓释片"

    # 就诊详情与统一药名搜索可见
    summary = ctx.get(f"/api/encounters/{e1['id']}/summary").json()
    assert [m["id"] for m in summary["medications"]] == [med["id"]]
    hits = ctx.get("/api/search", params={"q": "二甲双胍", "member_id": mom["id"]}).json()
    assert [m["id"] for m in hits["structured"]["medications"]] == [med["id"]]
    dad_hits = ctx.get("/api/search", params={"q": "二甲双胍", "member_id": dad["id"]}).json()
    assert dad_hits["structured"]["medications"] == []

    # 移出就诊、拆分、合并与停药编辑
    ctx.patch(f"/api/documents/{doc_id}", json={"encounter_id": None})
    assert ctx.get(f"/api/medications?encounter_id={e1['id']}").json() == []
    ctx.patch(f"/api/documents/{doc_id}", json={"encounter_id": e1["id"]})
    split = ctx.post(f"/api/encounters/{e1['id']}/split", json={"document_ids": [doc_id]}).json()
    new_id = split["new_encounter"]["id"]
    assert ctx.get(f"/api/medications?encounter_id={new_id}").json()[0]["id"] == med["id"]
    ctx.post(f"/api/encounters/{e2['id']}/merge", json={"source_encounter_id": new_id})
    null_active = ctx.patch(f"/api/medications/{med['id']}", json={"is_active": None}).json()
    assert null_active["is_active"] is True
    stopped = ctx.patch(f"/api/medications/{med['id']}", json={"is_active": False}).json()
    assert stopped["is_active"] is False
    assert ctx.get(f"/api/medications?encounter_id={e2['id']}&active_only=true").json() == []

    # 电脑端加密导出 -> 全新库导入 -> 再导出仍保留用药,且重复导入幂等
    blob = ctx.post("/api/system/backup/export-portable", json={"password": "med-pw"}).content
    engine = make_engine("sqlite:///:memory:", poolclass=StaticPool)
    Base.metadata.create_all(engine)
    S2 = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)
    db2 = S2()
    fake2 = FakeAdapter()
    first = pb.import_portable(db2, fake2, blob, password="med-pw")
    assert first["records_imported"] >= 1
    restored = db2.query(pb.Medication).all()
    assert len(restored) == 1 and restored[0].drug_name == "盐酸二甲双胍缓释片"
    assert restored[0].is_active is False and restored[0].encounter_id is not None
    reexported = pb.export_portable(db2, fake2, password="med-pw-2")
    again = pb.import_portable(db2, fake2, blob, password="med-pw")
    assert again["records_imported"] == 0
    db2.rollback()
    db2.close()

    engine3 = make_engine("sqlite:///:memory:", poolclass=StaticPool)
    Base.metadata.create_all(engine3)
    S3 = sessionmaker(bind=engine3, autoflush=False, expire_on_commit=False)
    db3 = S3()
    pb.import_portable(db3, FakeAdapter(), reexported, password="med-pw-2")
    assert len(db3.query(pb.Medication).all()) == 1
    db3.close()

    # 删除成员级联清理用药
    assert ctx.delete(f"/api/members/{mom['id']}").status_code == 200
    assert ctx.get("/api/medications").json() == []


def test_ios_medication_and_action_candidates_roundtrip_and_invalid_backup_rollback(ctx):
    from datetime import datetime

    from app.models import AnalysisRun
    from app.services.analysis import confirm_candidate

    member = ctx.post("/api/members", json={"display_name": "候选用药"}).json()
    doc_resp = ctx.post("/api/documents/upload", params={"member_id": member["id"]},
                        files=[("files", ("rx.pdf", io.BytesIO(b"%PDF-cand"), "application/pdf"))])
    doc_id = doc_resp.json()["results"][0]["document"]["id"]
    ios_cands = [
        {"kind": "medication", "provider": "swift_rules", "name": "阿莫西林胶囊",
         "dosage": "0.5g", "frequency": "每日3次 口服", "durationText": "7天", "snippet": "阿莫西林"},
        {"kind": "action_item", "provider": "swift_rules", "name": "7天后复诊",
         "actionType": "followup", "dateString": "2026-12-12"},
    ]
    desktop_cands = [pb._from_portable_candidate(c) for c in ios_cands]
    back = [pb._to_portable_candidate(c) for c in desktop_cands]
    assert back[0]["name"] == "阿莫西林胶囊" and back[0]["durationText"] == "7天"
    assert back[1]["name"] == "7天后复诊" and back[1]["dateString"] == "2026-12-12"

    db = next(ctx.app.dependency_overrides[get_db]())
    run = AnalysisRun(id="med-run", document_id=doc_id, provider="test", status="success",
                      output_json={"candidates": desktop_cands}, created_at=datetime.now())
    db.add(run)
    db.commit()
    created = confirm_candidate(db, run, 0)
    assert created["created"] == "medication"
    todo_created = confirm_candidate(db, run, 1)
    assert todo_created["created"] == "action_item"
    saved_med = db.get(pb.Medication, created["id"])
    assert saved_med is not None and saved_med.drug_name == "阿莫西林胶囊"
    assert saved_med.duration_text == "7天" and saved_med.document_id == doc_id
    saved_todo = db.get(pb.ActionItem, todo_created["id"])
    assert saved_todo is not None and saved_todo.title == "7天后复诊"
    db.close()

    payload = _plain_payload()
    payload["members"] = [{"id": "rollback-member", "displayName": "不应落库"}]
    payload["medications"] = [{"id": "bad-med", "drugName": "测试药", "startDate": "not-a-date"}]
    archive = pb._write_zip({"data.json": json.dumps(payload).encode()})
    resp = ctx.post("/api/system/backup/import-portable", files={
        "file": ("bad-med.lma-backup", archive, "application/zip")})
    assert resp.status_code == 400
    assert all(m["id"] != "rollback-member" for m in ctx.get("/api/members").json())


def test_medications_alembic_upgrade_downgrade_upgrade(tmp_path, monkeypatch):
    from alembic import command
    from alembic.config import Config
    from sqlalchemy import inspect

    from app.config import get_settings

    db_path = tmp_path / "migration.db"
    url = f"sqlite:///{db_path}"
    monkeypatch.setenv("APP_DATABASE_URL", url)
    get_settings.cache_clear()
    try:
        cfg = Config(str(pb.Path(__file__).resolve().parents[1] / "alembic.ini"))
        cfg.set_main_option("sqlalchemy.url", url)
        cfg.set_main_option("script_location", str(pb.Path(__file__).resolve().parents[1] / "alembic"))
        command.upgrade(cfg, "head")
        engine = make_engine(url)
        try:
            assert "medications" in inspect(engine).get_table_names()
            command.downgrade(cfg, "b4f8d2c7e190")
            assert "medications" not in inspect(engine).get_table_names()
            command.upgrade(cfg, "head")
            assert "medications" in inspect(engine).get_table_names()
        finally:
            engine.dispose()
    finally:
        get_settings.cache_clear()


def test_medication_backup_cross_member_link_rolls_back(ctx):
    mom = ctx.post("/api/members", json={"display_name": "成员甲"}).json()
    dad = ctx.post("/api/members", json={"display_name": "成员乙"}).json()
    dad_enc = ctx.post("/api/encounters", json={
        "member_id": dad["id"], "encounter_date": "2026-12-05"}).json()
    payload = _plain_payload()
    payload["members"] = [{"id": "brand-new-member", "displayName": "不应残留的新成员"}]
    payload["medications"] = [{
        "id": "cross-med", "memberId": mom["id"], "encounterId": dad_enc["id"],
        "drugName": "测试药", "startDate": "2026-12-05",
    }]
    archive = pb._write_zip({"data.json": json.dumps(payload).encode()})
    resp = ctx.post("/api/system/backup/import-portable", files={
        "file": ("cross.lma-backup", archive, "application/zip")})
    assert resp.status_code == 400
    assert all(m["id"] != "brand-new-member" for m in ctx.get("/api/members").json())
    assert ctx.get("/api/medications").json() == []


def test_expense_document_only_and_partial_update_ref_validation(ctx):
    mom = ctx.post("/api/members", json={"display_name": "费用妈妈"}).json()
    dad = ctx.post("/api/members", json={"display_name": "费用爸爸"}).json()
    e1 = ctx.post("/api/encounters", json={
        "member_id": mom["id"], "encounter_date": "2026-12-05", "hospital": "市一医院"}).json()
    e2 = ctx.post("/api/encounters", json={
        "member_id": mom["id"], "encounter_date": "2026-12-06", "hospital": "市二医院"}).json()
    dad_enc = ctx.post("/api/encounters", json={
        "member_id": dad["id"], "encounter_date": "2026-12-05"}).json()
    doc_resp = ctx.post("/api/documents/upload", params={"member_id": mom["id"], "encounter_id": e1["id"]},
                        files=[("files", ("bill.pdf", io.BytesIO(b"%PDF-bill"), "application/pdf"))])
    doc_id = doc_resp.json()["results"][0]["document"]["id"]

    # 只给单据、不传就诊时不得 500,应自动继承单据所属就诊与日期
    created_resp = ctx.post("/api/expenses", json={"document_id": doc_id, "total_amount_cents": 12850})
    assert created_resp.status_code == 201
    created = created_resp.json()
    assert created["encounter_id"] == e1["id"]
    assert created["expense_date"] == "2026-12-05"

    # 部分更新只改就诊、不重传单据时,仍须校验已有单据不得跨就诊或跨成员
    conflict = ctx.patch(f"/api/expenses/{created['id']}", json={"encounter_id": e2["id"]})
    assert conflict.status_code == 400
    cross_member = ctx.patch(f"/api/expenses/{created['id']}", json={"encounter_id": dad_enc["id"]})
    assert cross_member.status_code == 400
    unchanged = ctx.get("/api/expenses").json()[0]
    assert unchanged["encounter_id"] == e1["id"] and unchanged["document_id"] == doc_id

    # 只改报销状态不受影响
    ok = ctx.patch(f"/api/expenses/{created['id']}", json={"reimbursement_status": "reimbursed"})
    assert ok.status_code == 200 and ok.json()["reimbursement_status"] == "reimbursed"


def test_unconfirmed_medication_import_counts_pending_and_can_be_confirmed(ctx):
    member = ctx.post("/api/members", json={"display_name": "待确认用药成员"}).json()
    enc = ctx.post("/api/encounters", json={
        "member_id": member["id"], "encounter_date": "2026-12-05"}).json()
    payload = _plain_payload()
    payload["medications"] = [{
        "id": "pending-med-1", "memberId": member["id"], "encounterId": enc["id"],
        "drugName": "阿莫西林胶囊", "dosage": "0.5g", "frequency": "每日3次 口服",
        "startDate": "2026-12-05", "isConfirmed": False,
    }]
    archive = pb._write_zip({"data.json": json.dumps(payload).encode()})
    resp = ctx.post("/api/system/backup/import-portable", files={
        "file": ("pending-med.lma-backup", archive, "application/zip")})
    assert resp.status_code == 200

    home = ctx.get("/api/home", params={"member_id": member["id"]}).json()
    assert home["pending_confirmations"]["medications"] == 1
    assert home["pending_confirmations"]["total"] == 1
    pending = ctx.get("/api/medications", params={"confirmed": "false"}).json()
    assert [m["id"] for m in pending] == ["pending-med-1"]
    summary = ctx.get(f"/api/encounters/{enc['id']}/summary").json()
    assert summary["medications"][0]["is_confirmed"] is False

    confirmed = ctx.post("/api/medications/pending-med-1/confirm")
    assert confirmed.status_code == 200 and confirmed.json()["is_confirmed"] is True
    home_after = ctx.get("/api/home", params={"member_id": member["id"]}).json()
    assert home_after["pending_confirmations"]["medications"] == 0
    assert home_after["pending_confirmations"]["total"] == 0
    assert ctx.get("/api/medications", params={"confirmed": "false"}).json() == []


def _make_plain_backup(payload: dict, files: dict[str, bytes]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr("data.json", json.dumps(payload, ensure_ascii=False))
        for k, v in files.items():
            zf.writestr(k, v)
    return buf.getvalue()


def _fresh_session():
    engine = make_engine("sqlite:///:memory:", poolclass=StaticPool)
    Base.metadata.create_all(engine)
    return sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)()


def test_import_same_name_members_stay_independent_and_conflicting_birth_year_not_merged():
    base = _plain_payload()
    for by1, by2 in ((1950, 1980), (1958, 1958), (None, None)):
        payload = {
            **base,
            "members": [
                {"id": f"m1-{by1}-{by2}", "displayName": "妈妈", "birthYear": by1, "notes": None, "createdAt": "2026-12-01T00:00:00Z"},
                {"id": f"m2-{by1}-{by2}", "displayName": "妈妈", "birthYear": by2, "notes": None, "createdAt": "2026-12-01T00:00:00Z"},
            ],
        }
        db = _fresh_session()
        try:
            pb.import_portable(db, FakeAdapter(), _make_plain_backup(payload, {}))
            members = db.query(pb.FamilyMember).all()
            assert len(members) == 2, f"同包同名成员({by1},{by2})不得合并"
            assert len({m.id for m in members}) == 2
            pb.import_portable(db, FakeAdapter(), _make_plain_backup(payload, {}))
            assert db.query(pb.FamilyMember).count() == 2, "重复导入必须幂等"
        finally:
            db.close()

    db = _fresh_session()
    try:
        db.add(pb.FamilyMember(id="local-mom", display_name="妈妈", birth_year=1950))
        db.commit()
        conflict = {
            **base,
            "members": [{"id": "other-mom", "displayName": " 妈妈 ", "birthYear": 1980, "notes": None, "createdAt": "2026-12-01T00:00:00Z"}],
        }
        pb.import_portable(db, FakeAdapter(), _make_plain_backup(conflict, {}))
        assert db.query(pb.FamilyMember).count() == 2, "出生年份冲突禁止自动合并"
    finally:
        db.close()


def test_observation_same_day_distinct_times_and_local_tz_roundtrip(monkeypatch):
    import time
    from datetime import datetime

    monkeypatch.setenv("TZ", "Asia/Shanghai")
    if hasattr(time, "tzset"):
        time.tzset()
    db = _fresh_session()
    try:
        db.add(pb.FamilyMember(id="m-1", display_name="本人", birth_year=1990))
        db.add(pb.IndicatorCategory(id="cat-1", name="血常规"))
        db.flush()
        db.add(pb.Indicator(id="ind-1", category_id="cat-1", canonical_name="空腹血糖", aliases=[], common_units=["mmol/L"], is_active=True))
        db.flush()
        db.add_all([
            pb.Observation(id="obs-08", member_id="m-1", indicator_id="ind-1", observed_at=datetime(2026, 12, 5, 8, 0), value_numeric=5.6, unit="mmol/L", is_confirmed=True),
            pb.Observation(id="obs-10", member_id="m-1", indicator_id="ind-1", observed_at=datetime(2026, 12, 5, 10, 0), value_numeric=5.6, unit="mmol/L", is_confirmed=True),
        ])
        db.commit()
        blob = pb.export_portable(db, FakeAdapter(), password="")
        with zipfile.ZipFile(io.BytesIO(blob)) as zf:
            exported = json.loads(zf.read("data.json"))
        stamps = {o["id"]: o["observedAt"] for o in exported["observations"]}
        assert stamps["obs-08"].startswith("2026-12-05T08:00:00") and "+08:00" in stamps["obs-08"]
        assert stamps["obs-10"].startswith("2026-12-05T10:00:00") and "+08:00" in stamps["obs-10"]

        db2 = _fresh_session()
        try:
            res = pb.import_portable(db2, FakeAdapter(), blob)
            assert res["records_imported"] == 2, "同日 08:00 与 10:00 同值记录必须全部保留"
            times = sorted(o.observed_at.strftime("%H:%M") for o in db2.query(pb.Observation).all())
            assert times == ["08:00", "10:00"]
            again = pb.import_portable(db2, FakeAdapter(), blob)
            assert again["records_imported"] == 0
        finally:
            db2.close()

        bad = {
            **_plain_payload(),
            "members": [{"id": "m-1", "displayName": "本人", "birthYear": 1990, "notes": None, "createdAt": "2026-12-01T00:00:00Z"}],
            "indicators": [{"id": "ind-1", "categoryName": "血常规", "canonicalName": "空腹血糖", "aliases": [], "commonUnits": ["mmol/L"], "loinc": None, "isActive": True}],
            "observations": [{"id": "bad-obs", "memberId": "m-1", "indicatorId": "ind-1", "observedAt": "not-a-date", "valueNumeric": 5.6, "unit": "mmol/L", "isConfirmed": True}],
        }
        db3 = _fresh_session()
        try:
            with pytest.raises(pb.PortableBackupError):
                pb.import_portable(db3, FakeAdapter(), _make_plain_backup(bad, {}))
            assert db3.query(pb.Observation).count() == 0
        finally:
            db3.close()
    finally:
        db.close()


def test_import_legacy_android_documents_prefix_bare_name_and_rejects_ambiguous():
    pdf = b"%PDF-android-legacy"
    sha = hashlib.sha256(pdf).hexdigest()
    for arc_file, entry_name in (("documents/demo.pdf", "documents/demo.pdf"), ("bare.pdf", "originals/bare.pdf")):
        payload = {
            **_plain_payload(),
            "members": [{"id": "m-1", "displayName": "本人", "birthYear": 1990, "notes": None, "createdAt": "2026-12-01T00:00:00Z"}],
            "documents": [{
                "id": f"doc-{arc_file}", "memberId": "m-1", "encounterId": None, "title": "单据",
                "documentType": "lab_report", "documentDate": "2026-12-01", "hospital": None,
                "archiveFile": arc_file, "originalFilename": "demo.pdf", "mimeType": "application/pdf",
                "sha256": sha, "ocrText": None, "ocrEngine": "none", "isReady": False,
                "confirmedIndices": [], "rejectedIndices": [], "createdAt": "2026-12-01T00:00:00Z",
            }],
        }
        db = _fresh_session()
        fake = FakeAdapter()
        try:
            res = pb.import_portable(db, fake, _make_plain_backup(payload, {entry_name: pdf}))
            assert res["documents_imported"] == 1
        finally:
            db.close()

    ambiguous = {
        **_plain_payload(),
        "members": [{"id": "m-1", "displayName": "本人", "birthYear": 1990, "notes": None, "createdAt": "2026-12-01T00:00:00Z"}],
        "documents": [{
            "id": "doc-amb", "memberId": "m-1", "encounterId": None, "title": "单据",
            "documentType": "lab_report", "documentDate": "2026-12-01", "hospital": None,
            "archiveFile": "documents/demo.pdf", "originalFilename": "demo.pdf", "mimeType": "application/pdf",
            "sha256": sha, "ocrText": None, "ocrEngine": "none", "isReady": False,
            "confirmedIndices": [], "rejectedIndices": [], "createdAt": "2026-12-01T00:00:00Z",
        }],
    }
    db = _fresh_session()
    try:
        with pytest.raises(pb.PortableBackupError):
            pb.import_portable(db, FakeAdapter(), _make_plain_backup(ambiguous, {"documents/demo.pdf": pdf, "originals/demo.pdf": b"%PDF-different"}))
        assert db.query(pb.DocumentRef).count() == 0
        ok = pb.import_portable(db, FakeAdapter(), _make_plain_backup(ambiguous, {"documents/demo.pdf": pdf, "originals/demo.pdf": pdf}))
        assert ok["documents_imported"] == 1
    finally:
        db.close()


def test_r7_member_pairing_is_order_independent_and_flags_competition():
    pdf = b"%PDF-r7-shared"
    sha = hashlib.sha256(pdf).hexdigest()
    for order in (("local-a", "other-b"), ("other-b", "local-a")):
        db = _fresh_session()
        fake = FakeAdapter()
        try:
            db.add(pb.FamilyMember(id="local-a", display_name="妈妈", birth_year=None))
            db.flush()
            rec = fake.upload_document(io.BytesIO(pdf), "a.pdf", "application/pdf", pb.ArchiveDocumentMeta(title="化验单"))
            fake.get_task_status(rec.task_id)
            db.add(pb.DocumentRef(
                id="doc-local", archive_backend="fake", archive_document_id=rec.archive_document_id,
                member_id="local-a", title="化验单", original_filename="a.pdf",
                mime_type="application/pdf", sha256=sha, ingest_status="consumed",
            ))
            db.commit()

            members = [
                {"id": "local-a", "displayName": "妈妈", "birthYear": None, "notes": None, "createdAt": "2026-12-01T00:00:00Z"},
                {"id": "other-b", "displayName": "妈妈", "birthYear": None, "notes": None, "createdAt": "2026-12-01T00:00:00Z"},
            ]
            encounters = [
                {"id": "enc-a", "memberId": "local-a", "encounterDate": "2026-12-01", "hospital": "甲医院", "department": None, "encounterType": "outpatient", "diagnosisText": "A的就诊", "summaryText": None, "sourceType": "manual", "createdAt": "2026-12-01T00:00:00Z"},
                {"id": "enc-b", "memberId": "other-b", "encounterDate": "2026-12-01", "hospital": "乙医院", "department": None, "encounterType": "outpatient", "diagnosisText": "B的就诊", "summaryText": None, "sourceType": "manual", "createdAt": "2026-12-01T00:00:00Z"},
            ]
            member_by_id = {m["id"]: m for m in members}
            payload = {
                **_plain_payload(),
                "members": [member_by_id[mid] for mid in order],
                "encounters": encounters,
                "documents": [{
                    "id": "doc-b", "memberId": "other-b", "encounterId": "enc-b", "title": "化验单",
                    "documentType": "lab_report", "documentDate": "2026-12-01", "hospital": None,
                    "archiveFile": f"originals/{sha}.pdf", "originalFilename": "a.pdf", "mimeType": "application/pdf",
                    "sha256": sha, "ocrText": None, "ocrEngine": "none", "isReady": False,
                    "confirmedIndices": [], "rejectedIndices": [], "createdAt": "2026-12-01T00:00:00Z",
                }],
            }
            pb.import_portable(db, fake, _make_plain_backup(payload, {f"originals/{sha}.pdf": pdf}))
            assert db.query(pb.FamilyMember).count() == 2, f"顺序 {order} 必须保留两位独立成员"
            enc_b = next(e for e in db.query(pb.Encounter).all() if e.diagnosis_text == "B的就诊")
            assert enc_b.member_id == "other-b", f"顺序 {order} 下 B 的就诊不得挂到 A 名下"
        finally:
            db.close()


def test_r4_desktop_existing_encounter_owned_by_other_member_aborts_before_upload():
    pdf = b"%PDF-r4-new"
    sha = hashlib.sha256(pdf).hexdigest()
    db = _fresh_session()
    fake = FakeAdapter()
    try:
        db.add_all([
            pb.FamilyMember(id="m-jia", display_name="甲", birth_year=1960),
            pb.FamilyMember(id="m-yi", display_name="乙", birth_year=1962),
        ])
        db.flush()
        # 本地 enc-shared 已归乙所有
        db.add(pb.Encounter(id="enc-shared", member_id="m-yi", encounter_type="outpatient"))
        db.commit()

        payload = {
            **_plain_payload(),
            "members": [{"id": "m-jia", "displayName": "甲", "birthYear": 1960, "notes": None, "createdAt": "2026-12-01T00:00:00Z"}],
            "encounters": [{"id": "enc-shared", "memberId": "m-jia", "encounterDate": "2026-12-02", "hospital": "某医院", "department": None, "encounterType": "outpatient", "diagnosisText": None, "summaryText": None, "sourceType": "manual", "createdAt": "2026-12-01T00:00:00Z"}],
            "indicators": [{"id": "ind-1", "categoryName": "血常规", "canonicalName": "空腹血糖", "aliases": [], "commonUnits": ["mmol/L"], "loinc": None, "isActive": True}],
            "documents": [{
                "id": "doc-new", "memberId": "m-jia", "encounterId": None, "title": "新单据",
                "documentType": "lab_report", "documentDate": "2026-12-02", "hospital": None,
                "archiveFile": f"originals/{sha}.pdf", "originalFilename": "new.pdf", "mimeType": "application/pdf",
                "sha256": sha, "ocrText": None, "ocrEngine": "none", "isReady": False,
                "confirmedIndices": [], "rejectedIndices": [], "createdAt": "2026-12-01T00:00:00Z",
            }],
            "observations": [{"id": "obs-conflict", "memberId": "m-jia", "encounterId": "enc-shared", "indicatorId": "ind-1", "observedAt": "2026-12-02T08:00:00+08:00", "valueNumeric": 5.6, "unit": "mmol/L", "isConfirmed": True}],
        }
        with pytest.raises(pb.PortableBackupError):
            pb.import_portable(db, fake, _make_plain_backup(payload, {f"originals/{sha}.pdf": pdf}))
        db.rollback()
        assert db.query(pb.Observation).count() == 0
        assert db.query(pb.DocumentRef).count() == 0, "冲突中止时不得写入新单据"
        assert fake._blobs == {}, "冲突中止前不得向归档库上传任何原件"
    finally:
        db.close()


def test_r5_uuid_case_normalization_across_roundtrip_without_duplicate_member():
    db = _fresh_session()
    try:
        lower_id = "11111111-1111-4111-8111-11111111111a"
        db.add(pb.FamilyMember(id=lower_id, display_name="无附件成员", birth_year=1970))
        db.commit()
        blob = pb.export_portable(db, FakeAdapter(), password="")
        with zipfile.ZipFile(io.BytesIO(blob)) as zf:
            payload = json.loads(zf.read("data.json"))
        # 模拟 iOS UUID.uuidString 大写导出
        upper_id = lower_id.upper()
        payload["members"][0]["id"] = upper_id
        res = pb.import_portable(db, FakeAdapter(), _make_plain_backup(payload, {}))
        assert db.query(pb.FamilyMember).count() == 1, "同一 UUID 大小写往返不得生成重复成员"
        assert res["records_imported"] == 0
    finally:
        db.close()


def test_r6_same_document_id_with_changed_content_saves_new_version_and_remaps_records():
    v1 = b"%PDF-v1-single-page"
    v2 = b"%PDF-v2-merged-two-pages"
    sha1, sha2 = hashlib.sha256(v1).hexdigest(), hashlib.sha256(v2).hexdigest()

    def payload_for(content_sha: str, obs_id: str):
        return {
            **_plain_payload(),
            "members": [{"id": "m-1", "displayName": "本人", "birthYear": 1990, "notes": None, "createdAt": "2026-12-01T00:00:00Z"}],
            "indicators": [{"id": "ind-1", "categoryName": "血常规", "canonicalName": "空腹血糖", "aliases": [], "commonUnits": ["mmol/L"], "loinc": None, "isActive": True}],
            "documents": [{
                "id": "doc-merge", "memberId": "m-1", "encounterId": None, "title": "检验单",
                "documentType": "lab_report", "documentDate": "2026-12-01", "hospital": None,
                "archiveFile": f"originals/{content_sha}.pdf", "originalFilename": "lab.pdf", "mimeType": "application/pdf",
                "sha256": content_sha, "ocrText": None, "ocrEngine": "none", "isReady": False,
                "confirmedIndices": [], "rejectedIndices": [], "createdAt": "2026-12-01T00:00:00Z",
            }],
            "observations": [{"id": obs_id, "memberId": "m-1", "documentId": "doc-merge", "indicatorId": "ind-1", "observedAt": "2026-12-01T08:00:00+08:00", "valueNumeric": 5.6, "unit": "mmol/L", "isConfirmed": True}],
        }

    db = _fresh_session()
    fake = FakeAdapter()
    try:
        pb.import_portable(db, fake, _make_plain_backup(payload_for(sha1, "obs-v1"), {f"originals/{sha1}.pdf": v1}))
        assert db.query(pb.DocumentRef).count() == 1
        res2 = pb.import_portable(db, fake, _make_plain_backup(payload_for(sha2, "obs-v2"), {f"originals/{sha2}.pdf": v2}))
        docs = db.query(pb.DocumentRef).all()
        assert len(docs) == 2, "同 ID 异摘要应保留本地旧件并另存新版"
        assert {d.sha256 for d in docs} == {sha1, sha2}
        assert any("版本" in w or "冲突" in w for w in res2.get("warnings", [])), "应返回版本冲突提示"
        obs_v2 = db.query(pb.Observation).filter_by(id="obs-v2").one()
        linked_doc = db.query(pb.DocumentRef).filter_by(id=obs_v2.document_id).one()
        assert linked_doc.sha256 == sha2, "新版指标必须关联到新版单据"
        again = pb.import_portable(db, fake, _make_plain_backup(payload_for(sha2, "obs-v2"), {f"originals/{sha2}.pdf": v2}))
        assert again["records_imported"] == 0 and again["documents_imported"] == 0
        assert db.query(pb.DocumentRef).count() == 2
    finally:
        db.close()


def test_cross_member_same_hash_document_preserves_independent_member_references():
    pdf = b"%PDF-shared-report-between-dad-and-mom"
    sha = hashlib.sha256(pdf).hexdigest()
    ind = {"id": "ind-glu", "categoryName": "生化", "canonicalName": "空腹血糖", "aliases": [], "commonUnits": ["mmol/L"], "loinc": None, "isActive": True}

    def doc_dto(did: str, mid: str, title: str):
        return {
            "id": did, "memberId": mid, "encounterId": None, "title": title,
            "documentType": "lab_report", "documentDate": "2026-12-01", "hospital": "某医院",
            "archiveFile": f"originals/{sha}.pdf", "originalFilename": "lab.pdf", "mimeType": "application/pdf",
            "sha256": sha, "ocrText": "空腹血糖 6.2 mmol/L", "ocrEngine": "vision", "isReady": True,
            "confirmedIndices": [], "rejectedIndices": [], "createdAt": "2026-12-01T08:00:00Z",
        }

    def obs_dto(oid: str, mid: str, did: str):
        return {
            "id": oid, "memberId": mid, "documentId": did, "indicatorId": "ind-glu",
            "observedAt": "2026-12-01T08:00:00+08:00", "valueNumeric": 6.2, "unit": "mmol/L", "isConfirmed": True,
        }

    for order in ("dad-local-first", "same-package-both"):
        db = _fresh_session()
        fake = FakeAdapter()
        try:
            members = [
                {"id": "m-dad", "displayName": "爸爸", "birthYear": 1960, "notes": None, "createdAt": "2026-12-01T00:00:00Z"},
                {"id": "m-mom", "displayName": "妈妈", "birthYear": 1962, "notes": None, "createdAt": "2026-12-01T00:00:00Z"},
            ]
            if order == "dad-local-first":
                dad_backup = {
                    **_plain_payload(), "members": [members[0]], "indicators": [ind],
                    "documents": [doc_dto("doc-dad", "m-dad", "爸爸化验单")],
                    "observations": [obs_dto("obs-dad", "m-dad", "doc-dad")],
                }
                pb.import_portable(db, fake, _make_plain_backup(dad_backup, {f"originals/{sha}.pdf": pdf}))
                mom_backup = {
                    **_plain_payload(), "members": [members[1]], "indicators": [ind],
                    "documents": [doc_dto("doc-mom", "m-mom", "妈妈化验单")],
                    "observations": [obs_dto("obs-mom", "m-mom", "doc-mom")],
                }
                blob = _make_plain_backup(mom_backup, {f"originals/{sha}.pdf": pdf})
            else:
                both_backup = {
                    **_plain_payload(), "members": members, "indicators": [ind],
                    "documents": [doc_dto("doc-dad", "m-dad", "爸爸化验单"), doc_dto("doc-mom", "m-mom", "妈妈化验单")],
                    "observations": [obs_dto("obs-dad", "m-dad", "doc-dad"), obs_dto("obs-mom", "m-mom", "doc-mom")],
                }
                blob = _make_plain_backup(both_backup, {f"originals/{sha}.pdf": pdf})

            pb.import_portable(db, fake, blob)
            dad_obs = db.query(pb.Observation).filter_by(id="obs-dad").one()
            mom_obs = db.query(pb.Observation).filter_by(id="obs-mom").one()
            assert dad_obs.document_id is not None, f"{order}: 爸爸指标原件链接丢失"
            assert mom_obs.document_id is not None, f"{order}: 妈妈指标原件链接不得为空"
            assert dad_obs.document_id != mom_obs.document_id, f"{order}: 不同成员应各自持有独立单据引用"
            mom_doc = db.query(pb.DocumentRef).filter_by(id=mom_obs.document_id).one()
            dad_doc = db.query(pb.DocumentRef).filter_by(id=dad_obs.document_id).one()
            assert mom_doc.member_id == mom_obs.member_id and dad_doc.member_id == dad_obs.member_id
            from app.services.ingest import resolve_archive_document_id
            mom_arc_id = resolve_archive_document_id(db, mom_doc)
            assert mom_arc_id is not None
            stream, _ = fake.stream_original_or_archive(mom_arc_id)
            assert stream.read() == pdf
            reexported = pb.export_portable(db, fake, password="pw-reexport")
            assert len(reexported) > 0, "恢复后含跨成员同内容引用时仍应可完整再导出备份"
            again = pb.import_portable(db, fake, blob)
            assert again["documents_imported"] == 0 and again["records_imported"] == 0
            assert db.query(pb.DocumentRef).count() == 2
        finally:
            db.close()


def test_same_package_distinct_observation_ids_with_different_hospitals_and_ranges_preserved():
    payload = {
        **_plain_payload(),
        "members": [{"id": "m-1", "displayName": "本人", "birthYear": 1990, "notes": None, "createdAt": "2026-12-01T00:00:00Z"}],
        "indicators": [{"id": "ind-glu", "categoryName": "生化", "canonicalName": "空腹血糖", "aliases": [], "commonUnits": ["mmol/L"], "loinc": None, "isActive": True}],
        "observations": [
            {"id": "obs-hosp-a", "memberId": "m-1", "indicatorId": "ind-glu", "observedAt": "2026-12-01T08:00:00+08:00",
             "valueNumeric": 5.8, "unit": "mmol/L", "referenceHigh": 5.0, "hospitalOrLab": "甲医院", "isConfirmed": True},
            {"id": "obs-hosp-b", "memberId": "m-1", "indicatorId": "ind-glu", "observedAt": "2026-12-01T08:00:00+08:00",
             "valueNumeric": 5.8, "unit": "mmol/L", "referenceHigh": 7.0, "hospitalOrLab": "乙医院", "isConfirmed": True},
        ],
    }
    db = _fresh_session()
    fake = FakeAdapter()
    try:
        blob = _make_plain_backup(payload, {})
        res = pb.import_portable(db, fake, blob)
        assert res["records_imported"] == 2, "同包不同 ID 的独立指标记录必须全部保留"
        rows = {o.id: o for o in db.query(pb.Observation).all()}
        assert set(rows) == {"obs-hosp-a", "obs-hosp-b"}
        assert rows["obs-hosp-a"].hospital_or_lab == "甲医院" and float(rows["obs-hosp-a"].reference_high) == 5.0
        assert rows["obs-hosp-b"].hospital_or_lab == "乙医院" and float(rows["obs-hosp-b"].reference_high) == 7.0
        again = pb.import_portable(db, fake, blob)
        assert again["records_imported"] == 0
        assert db.query(pb.Observation).count() == 2
    finally:
        db.close()


def test_exam_encounter_type_crud_and_ios_backup_restore_edit(ctx):
    # 桌面端直接创建与编辑 exam 类型
    m = ctx.post("/api/members", json={"display_name": "桌面成员"}).json()
    created = ctx.post("/api/encounters", json={
        "member_id": m["id"], "encounter_date": "2026-12-12", "hospital": "市一医院",
        "encounter_type": "exam"})
    assert created.status_code == 201, created.text
    assert created.json()["encounter_type"] == "exam"
    assert ctx.post("/api/encounters", json={
        "member_id": m["id"], "encounter_type": "not_a_type"}).status_code == 400

    # iOS 含 exam 就诊的纯文本备份恢复后，可正常编辑保存（不被类型白名单 400 拒绝）且导出仍保留 exam
    payload = _plain_payload()
    payload["members"] = [{
        "id": "33333333-3333-3333-3333-333333333333", "displayName": "iPhone妈妈",
        "birthYear": None, "notes": None, "createdAt": "2026-12-10T08:00:00Z",
    }]
    payload["encounters"] = [{
        "id": "44444444-4444-4444-4444-444444444444", "memberId": "33333333-3333-3333-3333-333333333333",
        "encounterDate": "2026-12-12", "hospital": "北京大学人民医院", "department": None,
        "encounterType": "exam", "diagnosisText": "血常规提示轻度贫血", "summaryText": None,
        "sourceType": "manual", "createdAt": "2026-12-12T09:00:00Z",
    }]
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr("data.json", json.dumps(payload))
    r = ctx.post("/api/system/backup/import-portable",
                 files={"file": ("ios-exam.lma-backup", buf.getvalue(), "application/zip")},
                 data={"password": ""})
    assert r.status_code == 200, r.text

    encs = [e for e in ctx.get("/api/encounters").json() if e["hospital"] == "北京大学人民医院"]
    assert len(encs) == 1 and encs[0]["encounter_type"] == "exam"
    eid = encs[0]["id"]
    patched = ctx.patch(f"/api/encounters/{eid}", json={
        "member_id": encs[0]["member_id"], "encounter_date": "2026-12-12",
        "hospital": "北京大学人民医院", "department": None, "encounter_type": "exam",
        "diagnosis_text": "复查后血红蛋白回升", "summary_text": None,
    })
    assert patched.status_code == 200, patched.text
    assert patched.json()["encounter_type"] == "exam"
    assert patched.json()["diagnosis_text"] == "复查后血红蛋白回升"

    # 未来版本的未知 encounterType 导入时回退为 other，避免落库成后续无法通过白名单编辑的值
    payload["encounters"] = [{
        "id": "55555555-5555-5555-5555-555555555555", "memberId": "33333333-3333-3333-3333-333333333333",
        "encounterDate": "2026-12-13", "hospital": "未来类型机构", "department": None,
        "encounterType": "future_unknown_type", "diagnosisText": None, "summaryText": None,
        "sourceType": "manual", "createdAt": "2026-12-13T09:00:00Z",
    }]
    buf2 = io.BytesIO()
    with zipfile.ZipFile(buf2, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr("data.json", json.dumps(payload))
    r2 = ctx.post("/api/system/backup/import-portable",
                  files={"file": ("ios-future.lma-backup", buf2.getvalue(), "application/zip")},
                  data={"password": ""})
    assert r2.status_code == 200, r2.text
    future_enc = [e for e in ctx.get("/api/encounters").json() if e["hospital"] == "未来类型机构"]
    assert len(future_enc) == 1 and future_enc[0]["encounter_type"] == "other"

    # 畸形非字符串 encounterType（如数组）不应触发不可哈希 500，回退为 other
    payload["encounters"] = [{
        "id": "66666666-6666-6666-6666-666666666666", "memberId": "33333333-3333-3333-3333-333333333333",
        "encounterDate": "2026-12-14", "hospital": "畸形类型机构", "department": None,
        "encounterType": ["exam"], "diagnosisText": None, "summaryText": None,
        "sourceType": "manual", "createdAt": "2026-12-14T09:00:00Z",
    }]
    buf3 = io.BytesIO()
    with zipfile.ZipFile(buf3, "w", compression=zipfile.ZIP_STORED) as zf:
        zf.writestr("data.json", json.dumps(payload))
    r3 = ctx.post("/api/system/backup/import-portable",
                  files={"file": ("ios-badtype.lma-backup", buf3.getvalue(), "application/zip")},
                  data={"password": ""})
    assert r3.status_code == 200, r3.text
    bad_enc = [e for e in ctx.get("/api/encounters").json() if e["hospital"] == "畸形类型机构"]
    assert len(bad_enc) == 1 and bad_enc[0]["encounter_type"] == "other"
