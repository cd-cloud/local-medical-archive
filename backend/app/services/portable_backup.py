"""lma-portable-v1:与 iOS 独立版双向互通的备份包(.lma-backup)导出/导入。

格式见 docs/portable-backup-format.md:
- ZIP(Stored):manifest.json + (data.json | data.enc) + originals/<file> + checksums.txt;
- 加密:100,000 轮 SHA-256 口令拉伸 + HKDF-SHA256(info="lma-backup-v1") → AES-256-GCM;
- 导入按 UUID 与原件 SHA-256 幂等合并,新原件写入唯一活动归档后端(Paperless)。
"""
from __future__ import annotations

import hashlib
import io
import json
import os
import uuid
import zipfile
from datetime import datetime, timezone
from pathlib import Path

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from sqlalchemy.orm import Session

from .. import APP_VERSION
from ..adapters.archive.base import ArchiveDocumentMeta, DocumentArchiveAdapter
from ..models import (
    ActionItem,
    AnalysisRun,
    Condition,
    DocumentCondition,
    DocumentRef,
    Encounter,
    EncounterCondition,
    Expense,
    FamilyMember,
    Indicator,
    IndicatorCategory,
    Observation,
)

FORMAT = "lma-portable-v1"
KDF_INFO = b"lma-backup-v1"
KDF_NAME = "HKDF-SHA256-128bit-info-lma-backup-v1"
MAX_ZIP_ENTRIES = 5000
MAX_BACKUP_BYTES = 2 * 1024 * 1024 * 1024


class PortableBackupError(ValueError):
    pass


def _iso(dt: datetime | None) -> str | None:
    if dt is None:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.isoformat(timespec="milliseconds").replace("+00:00", "Z")


def _date(dt: datetime | None) -> str | None:
    return dt.date().isoformat() if dt else None


def _parse_dt(raw: str | None) -> datetime | None:
    if not raw:
        return None
    try:
        return datetime.fromisoformat(raw.replace("Z", "+00:00")).replace(tzinfo=None)
    except ValueError:
        return None


def _derive_key(password: str, salt: bytes) -> bytes:
    material = hashlib.sha256(password.encode("utf-8")).digest()
    for _ in range(100_000):
        material = hashlib.sha256(material + salt).digest()
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=salt, info=KDF_INFO).derive(material)


def _safe_name(name: str) -> str:
    return "".join(c if c.isalnum() or c in "._-" else "_" for c in name) or "document"


def _opt_str(v) -> str | None:
    return None if v is None else str(v)


def _from_portable_candidate(cand: dict) -> dict:
    """把 iOS 导出的 ParsedCandidate(camelCase)转换回桌面 AnalysisRun 候选结构。"""
    kind = cand.get("kind") or ""
    value: dict = {}
    if kind == "document_type":
        value["document_type"] = cand.get("documentType")
    elif kind == "date":
        value["date"] = cand.get("dateString")
    elif kind == "hospital":
        value["hospital"] = cand.get("hospital")
    elif kind == "observation":
        value = {
            "name": cand.get("name"),
            "raw_name": cand.get("rawName"),
            "value_numeric": cand.get("valueNumeric"),
            "value_text": cand.get("valueText"),
            "unit": cand.get("unit"),
            "reference_low": cand.get("referenceLow"),
            "reference_high": cand.get("referenceHigh"),
            "reference_text": cand.get("referenceText"),
            "loinc": cand.get("loinc"),
            "flag": cand.get("flag"),
        }
    elif kind == "expense":
        value = {
            "amount_yuan": cand.get("amountYuan"),
            "self_pay_yuan": cand.get("selfPayYuan"),
            "insurance_paid_yuan": cand.get("insurancePaidYuan"),
        }
    elif kind == "condition_link":
        value["name"] = cand.get("name")
    return {
        "kind": kind,
        "value": value,
        "provider": cand.get("provider") or "ios_import",
        "provider_version": "portable-v1",
        "confidence": None,
        "source": {"page": None, "snippet": cand.get("snippet")},
    }


def _to_portable_candidate(cand: dict) -> dict:
    """把桌面 AnalysisRun 候选(snake_case value)转换为 iOS ParsedCandidate 兼容结构。"""
    v = cand.get("value") or {}
    src = cand.get("source") or {}
    return {
        "id": str(uuid.uuid4()),
        "kind": cand.get("kind"),
        "provider": cand.get("provider") or "rule",
        "documentType": v.get("document_type"),
        "dateString": v.get("date"),
        "hospital": v.get("hospital"),
        "name": v.get("name"),
        "rawName": v.get("raw_name"),
        "valueNumeric": v.get("value_numeric"),
        "valueText": v.get("value_text"),
        "unit": v.get("unit"),
        "referenceLow": v.get("reference_low"),
        "referenceHigh": v.get("reference_high"),
        "referenceText": v.get("reference_text"),
        "loinc": v.get("loinc"),
        "flag": v.get("flag"),
        "amountYuan": _opt_str(v.get("amount_yuan")),
        "selfPayYuan": _opt_str(v.get("self_pay_yuan")),
        "insurancePaidYuan": _opt_str(v.get("insurance_paid_yuan")),
        "snippet": src.get("snippet"),
    }


def export_portable(db: Session, adapter: DocumentArchiveAdapter, password: str = "") -> bytes:
    now = datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
    members = db.query(FamilyMember).all()
    encounters = db.query(Encounter).all()
    docs = db.query(DocumentRef).all()
    conditions = db.query(Condition).all()
    categories = {c.id: c.name for c in db.query(IndicatorCategory).all()}
    indicators = db.query(Indicator).all()
    observations = db.query(Observation).all()
    todos = db.query(ActionItem).all()
    expenses = db.query(Expense).all()

    enc_cond = db.query(EncounterCondition).all()
    doc_cond = db.query(DocumentCondition).all()

    latest_runs: dict[str, AnalysisRun] = {}
    for r in db.query(AnalysisRun).order_by(AnalysisRun.created_at.desc()).all():
        if r.document_id not in latest_runs and r.status == "success" and r.output_json:
            latest_runs[r.document_id] = r

    files: dict[str, bytes] = {}
    doc_dtos = []
    for d in docs:
        ext = Path(d.original_filename or "").suffix.lstrip(".").lower() or "bin"
        arc_rel = f"originals/{d.sha256}.{ext}"
        if arc_rel not in files and d.archive_document_id:
            try:
                stream, _ = adapter.stream_original_or_archive(d.archive_document_id)
                files[arc_rel] = stream.read()
                stream.close()
            except Exception:
                arc_rel = ""
        ocr_text = None
        if d.archive_document_id and hasattr(adapter, "get_ocr_text"):
            try:
                ocr_text = adapter.get_ocr_text(d.archive_document_id)
            except Exception:
                ocr_text = None
        run = latest_runs.get(d.id)
        out_json = run.output_json if run is not None else {}
        candidates = [_to_portable_candidate(c) for c in out_json.get("candidates", [])]
        doc_dtos.append({
            "id": d.id, "memberId": d.member_id, "encounterId": d.encounter_id,
            "title": d.title or d.original_filename or "单据", "documentType": d.document_type,
            "documentDate": _date(d.document_date), "hospital": d.hospital,
            "archiveFile": arc_rel, "originalFilename": d.original_filename or "document",
            "mimeType": d.mime_type or "application/octet-stream", "sha256": d.sha256 or "",
            "ocrText": ocr_text, "ocrEngine": "paperless" if ocr_text else "none",
            "isReady": d.ingest_status == "consumed", "candidates": candidates,
            "confirmedIndices": out_json.get("confirmed_indices") or [],
            "rejectedIndices": out_json.get("rejected_indices") or [],
            "createdAt": _iso(d.created_at),
        })

    payload = {
        "format": FORMAT, "createdAt": now, "source": "desktop",
        "members": [
            {"id": m.id, "displayName": m.display_name, "birthYear": m.birth_year,
             "notes": m.notes, "createdAt": _iso(m.created_at)} for m in members
        ],
        "encounters": [
            {"id": e.id, "memberId": e.member_id, "encounterDate": _date(e.encounter_date),
             "hospital": e.hospital, "department": e.department, "encounterType": e.encounter_type,
             "diagnosisText": e.diagnosis_text, "summaryText": e.summary_text,
             "sourceType": e.source_type, "createdAt": _iso(e.created_at)} for e in encounters
        ],
        "documents": doc_dtos,
        "conditions": [
            {"id": c.id, "name": c.name, "aliases": c.aliases or [], "isActive": bool(c.is_active),
             "encounterIds": [l.encounter_id for l in enc_cond if l.condition_id == c.id],
             "documentIds": [l.document_id for l in doc_cond if l.condition_id == c.id]}
            for c in conditions
        ],
        "indicators": [
            {"id": i.id, "categoryName": categories.get(i.category_id, "未分类"),
             "canonicalName": i.canonical_name, "aliases": i.aliases or [],
             "commonUnits": i.common_units or [], "loinc": None, "isActive": bool(i.is_active)}
            for i in indicators
        ],
        "observations": [
            {"id": o.id, "memberId": o.member_id, "encounterId": o.encounter_id,
             "indicatorId": o.indicator_id, "documentId": o.document_id,
             "observedAt": _iso(o.observed_at),
             "valueNumeric": float(o.value_numeric) if o.value_numeric is not None else None,
             "valueText": o.value_text, "unit": o.unit,
             "referenceLow": float(o.reference_low) if o.reference_low is not None else None,
             "referenceHigh": float(o.reference_high) if o.reference_high is not None else None,
             "referenceText": o.reference_text, "hospitalOrLab": o.hospital_or_lab,
             "sourceSnippet": o.source_snippet, "sourceType": o.source_type,
             "isConfirmed": bool(o.is_confirmed)} for o in observations
        ],
        "actionItems": [
            {"id": t.id, "memberId": t.member_id, "encounterId": t.encounter_id,
             "documentId": t.source_document_id, "actionType": t.action_type, "title": t.title,
             "instructionsText": t.instructions_text, "dueAt": _date(t.due_at),
             "status": t.status, "sourceSnippet": t.source_snippet, "sourceType": t.source_type}
            for t in todos
        ],
        "expenses": [
            {"id": x.id, "encounterId": x.encounter_id, "documentId": x.document_id,
             "expenseDate": _date(x.expense_date), "totalAmountCents": x.total_amount_cents,
             "selfPayAmountCents": x.self_pay_amount_cents,
             "insurancePaidAmountCents": x.insurance_paid_amount_cents,
             "reimbursedAmountCents": x.reimbursed_amount_cents,
             "reimbursementStatus": x.reimbursement_status, "notes": x.notes,
             "sourceType": x.source_type, "isConfirmed": bool(x.is_confirmed)}
            for x in expenses
        ],
    }
    json_bytes = json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")

    encrypted = bool(password)
    salt_hex = None
    if encrypted:
        salt = os.urandom(16)
        key = _derive_key(password, salt)
        nonce = os.urandom(12)
        files["data.enc"] = nonce + AESGCM(key).encrypt(nonce, json_bytes, None)
        salt_hex = salt.hex()
    else:
        files["data.json"] = json_bytes

    manifest = {
        "format": FORMAT, "createdAt": now, "appVersion": APP_VERSION,
        "encrypted": encrypted, "kdf": KDF_NAME if encrypted else None,
        "saltHex": salt_hex, "documentsCount": len(docs),
    }
    files["manifest.json"] = json.dumps(manifest, ensure_ascii=False, sort_keys=True).encode("utf-8")
    files["checksums.txt"] = (
        "\n".join(f"{hashlib.sha256(b).hexdigest()}  {k}" for k, b in sorted(files.items())) + "\n"
    ).encode("utf-8")

    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_STORED) as zf:
        for name, content in files.items():
            info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
            info.flag_bits |= 0x800
            zf.writestr(info, content)
    return buf.getvalue()


def import_portable(db: Session, adapter: DocumentArchiveAdapter,
                    archive_bytes: bytes, password: str = "") -> dict:
    try:
        with zipfile.ZipFile(io.BytesIO(archive_bytes)) as zf:
            infos = [i for i in zf.infolist() if not i.is_dir()]
            if len(infos) > MAX_ZIP_ENTRIES:
                raise PortableBackupError("备份包内文件数量异常")
            if sum(i.file_size for i in infos) > MAX_BACKUP_BYTES:
                raise PortableBackupError("备份包超过大小限制")
            files = {i.filename: zf.read(i) for i in infos}
    except zipfile.BadZipFile as exc:
        raise PortableBackupError("备份包不是有效的 ZIP 文件") from exc

    if "checksums.txt" in files:
        for line in files["checksums.txt"].decode("utf-8").splitlines():
            parts = line.split()
            if len(parts) >= 2:
                rel = parts[-1]
                if rel in files and hashlib.sha256(files[rel]).hexdigest() != parts[0]:
                    raise PortableBackupError(f"校验和不匹配: {rel}")

    if "data.enc" in files:
        manifest = json.loads(files.get("manifest.json", b"{}"))
        salt_hex = manifest.get("saltHex")
        if not password or not salt_hex:
            raise PortableBackupError("该备份包已加密,请输入正确的备份密码")
        try:
            key = _derive_key(password, bytes.fromhex(salt_hex))
            blob = files["data.enc"]
            json_bytes = AESGCM(key).decrypt(blob[:12], blob[12:], None)
        except Exception as exc:
            raise PortableBackupError("备份密码不正确或数据已损坏") from exc
    elif "data.json" in files:
        json_bytes = files["data.json"]
    else:
        raise PortableBackupError("备份包中缺少数据文件")

    backup = json.loads(json_bytes)
    if backup.get("format") != FORMAT:
        raise PortableBackupError("不支持的备份包格式版本")

    member_map = {m.id: m for m in db.query(FamilyMember).all()}
    member_by_name = {m.display_name.strip().lower(): m for m in member_map.values()}
    enc_map = {e.id: e for e in db.query(Encounter).all()}
    doc_map = {d.id: d for d in db.query(DocumentRef).all()}
    doc_by_hash = {d.sha256: d for d in doc_map.values() if d.sha256}
    ind_map = {i.id: i for i in db.query(Indicator).all()}
    cond_map = {c.id: c for c in db.query(Condition).all()}
    cat_by_name = {c.name: c for c in db.query(IndicatorCategory).all()}
    obs_rows = db.query(Observation).all()
    todo_rows = db.query(ActionItem).all()
    exp_rows = db.query(Expense).all()
    obs_ids = {o.id for o in obs_rows}
    todo_ids = {t.id for t in todo_rows}
    exp_ids = {x.id for x in exp_rows}
    obs_fp = {
        (o.member_id, o.indicator_id, o.value_numeric, o.value_text, _date(o.observed_at))
        for o in obs_rows
    }
    todo_fp = {(t.member_id, t.title.strip(), _date(t.due_at)) for t in todo_rows}
    exp_fp = {(x.encounter_id, x.total_amount_cents, _date(x.expense_date)) for x in exp_rows}

    def _mid(raw: str | None) -> str | None:
        m = member_map.get(raw) if raw else None
        return m.id if m else None

    def _eid(raw: str | None) -> str | None:
        e = enc_map.get(raw) if raw else None
        return e.id if e else None

    def _did(raw: str | None) -> str | None:
        d = doc_map.get(raw) if raw else None
        return d.id if d else None

    for dto in backup.get("indicators", []):
        iid = dto["id"]
        existing = ind_map.get(iid) or next(
            (i for i in ind_map.values() if i.canonical_name.lower() == dto["canonicalName"].lower()), None
        )
        if existing is None:
            cat_name = dto.get("categoryName") or "未分类"
            if cat_name not in cat_by_name:
                cat = IndicatorCategory(name=cat_name)
                db.add(cat)
                db.flush()
                cat_by_name[cat_name] = cat
            existing = Indicator(
                id=iid, category_id=cat_by_name[cat_name].id,
                canonical_name=dto["canonicalName"], aliases=dto.get("aliases") or [],
                common_units=dto.get("commonUnits") or [], is_active=dto.get("isActive", True),
            )
            db.add(existing)
            db.flush()
        else:
            merged = sorted({*(existing.aliases or []), *(dto.get("aliases") or [])})
            existing.aliases = merged
        ind_map[iid] = existing

    for dto in backup.get("members", []):
        mid = dto["id"]
        name_key = (dto.get("displayName") or "").strip().lower()
        existing = member_map.get(mid) or (member_by_name.get(name_key) if name_key else None)
        if existing is None:
            existing = FamilyMember(
                id=mid, display_name=dto["displayName"],
                birth_year=dto.get("birthYear"), notes=dto.get("notes"),
            )
            db.add(existing)
            db.flush()
        else:
            if existing.birth_year is None and dto.get("birthYear") is not None:
                existing.birth_year = dto["birthYear"]
            if not existing.notes and dto.get("notes"):
                existing.notes = dto["notes"]
        member_map[mid] = existing
        if name_key:
            member_by_name[name_key] = existing

    for dto in backup.get("encounters", []):
        mapped_mid = _mid(dto.get("memberId"))
        if dto["id"] not in enc_map and mapped_mid is not None:
            e = Encounter(
                id=dto["id"], member_id=mapped_mid,
                encounter_date=_parse_dt(dto.get("encounterDate")),
                hospital=dto.get("hospital"), department=dto.get("department"),
                encounter_type=dto.get("encounterType") or "outpatient",
                diagnosis_text=dto.get("diagnosisText"), summary_text=dto.get("summaryText"),
                source_type=dto.get("sourceType") or "manual",
            )
            db.add(e)
            db.flush()
            enc_map[e.id] = e

    imported_docs = 0
    for dto in backup.get("documents", []):
        did = dto["id"]
        if did in doc_map:
            continue
        sha = dto.get("sha256") or ""
        if sha and sha in doc_by_hash:
            existing_doc = doc_by_hash[sha]
            if existing_doc.encounter_id is None:
                existing_doc.encounter_id = _eid(dto.get("encounterId"))
            if existing_doc.member_id is None:
                existing_doc.member_id = _mid(dto.get("memberId"))
            doc_map[did] = existing_doc
            continue
        rel = dto.get("archiveFile") or ""
        if rel and not rel.startswith("originals/"):
            rel = f"originals/{rel}"
        blob = files.get(rel)
        if blob is None:
            continue
        if not sha:
            sha = hashlib.sha256(blob).hexdigest()
        receipt = adapter.upload_document(
            io.BytesIO(blob), dto.get("originalFilename") or "document",
            dto.get("mimeType") or "application/octet-stream",
            ArchiveDocumentMeta(
                title=dto.get("title"), document_date=dto.get("documentDate"),
                correspondent=dto.get("hospital"), document_type=dto.get("documentType"),
            ),
        )
        archive_id = receipt.archive_document_id
        task_id = receipt.task_id
        has_ocr = bool(dto.get("ocrText"))
        cands_raw = dto.get("candidates") or []
        doc = DocumentRef(
            id=did, archive_backend=adapter.backend_name, archive_document_id=archive_id,
            archive_task_id=task_id, member_id=_mid(dto.get("memberId")),
            encounter_id=_eid(dto.get("encounterId")), title=dto.get("title"),
            document_type=dto.get("documentType"), document_date=_parse_dt(dto.get("documentDate")),
            hospital=dto.get("hospital"), original_filename=dto.get("originalFilename"),
            mime_type=dto.get("mimeType"), sha256=sha,
            ingest_status="uploaded" if task_id else "consumed",
            ocr_status="done" if (not task_id or has_ocr) else "pending",
            analysis_status="done" if cands_raw else "pending",
        )
        db.add(doc)
        db.flush()
        if cands_raw:
            now_dt = datetime.now(timezone.utc)
            db.add(AnalysisRun(
                id=str(uuid.uuid4()),
                document_id=doc.id,
                provider="ios_import",
                provider_version=FORMAT,
                analysis_profile="default",
                status="success",
                output_json={
                    "status": "success",
                    "candidates": [_from_portable_candidate(c) for c in cands_raw],
                    "warnings": [],
                    "error_code": None,
                    "confirmed_indices": list(dto.get("confirmedIndices") or []),
                    "rejected_indices": list(dto.get("rejectedIndices") or []),
                },
                started_at=now_dt,
                completed_at=now_dt,
            ))
        doc_map[did] = doc
        if sha:
            doc_by_hash[sha] = doc
        imported_docs += 1

    for dto in backup.get("conditions", []):
        cid = dto["id"]
        cond = cond_map.get(cid) or next(
            (c for c in cond_map.values() if c.name.lower() == dto["name"].lower()), None
        )
        if cond is None:
            cond = Condition(id=cid, name=dto["name"], aliases=dto.get("aliases") or [],
                             is_active=dto.get("isActive", True))
            db.add(cond)
            db.flush()
        cond_map[cid] = cond
        for raw_eid in dto.get("encounterIds", []):
            eid = _eid(raw_eid)
            if eid and not db.query(EncounterCondition).filter_by(
                encounter_id=eid, condition_id=cond.id
            ).first():
                db.add(EncounterCondition(
                    encounter_id=eid, condition_id=cond.id,
                    source_type="portable_import", is_confirmed=True,
                ))
        for raw_did in dto.get("documentIds", []):
            did = _did(raw_did)
            if did and not db.query(DocumentCondition).filter_by(
                document_id=did, condition_id=cond.id
            ).first():
                db.add(DocumentCondition(
                    document_id=did, condition_id=cond.id,
                    source_type="portable_import", is_confirmed=True,
                ))

    imported_records = 0
    for dto in backup.get("observations", []):
        mapped_mid = _mid(dto.get("memberId"))
        ind = ind_map.get(dto.get("indicatorId") or "")
        if dto["id"] in obs_ids or mapped_mid is None or ind is None:
            continue
        observed = _parse_dt(dto.get("observedAt")) or datetime.now()
        fp = (mapped_mid, ind.id, dto.get("valueNumeric"), dto.get("valueText"), _date(observed))
        if fp in obs_fp:
            continue
        obs_fp.add(fp)
        db.add(Observation(
            id=dto["id"], member_id=mapped_mid, encounter_id=_eid(dto.get("encounterId")),
            indicator_id=ind.id, document_id=_did(dto.get("documentId")),
            observed_at=observed,
            value_numeric=dto.get("valueNumeric"), value_text=dto.get("valueText"),
            unit=dto.get("unit"), reference_low=dto.get("referenceLow"),
            reference_high=dto.get("referenceHigh"), reference_text=dto.get("referenceText"),
            hospital_or_lab=dto.get("hospitalOrLab"), source_snippet=dto.get("sourceSnippet"),
            source_type=dto.get("sourceType") or "ios_import", is_confirmed=dto.get("isConfirmed", True),
        ))
        imported_records += 1

    for dto in backup.get("actionItems", []):
        mapped_mid = _mid(dto.get("memberId"))
        if dto["id"] in todo_ids or mapped_mid is None:
            continue
        due = _parse_dt(dto.get("dueAt"))
        title = (dto.get("title") or "").strip()
        if not title:
            continue
        fp = (mapped_mid, title, _date(due))
        if fp in todo_fp:
            continue
        todo_fp.add(fp)
        db.add(ActionItem(
            id=dto["id"], member_id=mapped_mid, encounter_id=_eid(dto.get("encounterId")),
            source_document_id=_did(dto.get("documentId")), action_type=dto.get("actionType") or "other",
            title=title, instructions_text=dto.get("instructionsText"),
            due_at=due, status=dto.get("status") or "pending",
            source_snippet=dto.get("sourceSnippet"), source_type=dto.get("sourceType") or "ios_import",
            is_confirmed=True,
        ))
        imported_records += 1

    for dto in backup.get("expenses", []):
        if dto["id"] in exp_ids:
            continue
        mapped_eid = _eid(dto.get("encounterId"))
        exp_date = _parse_dt(dto.get("expenseDate"))
        fp = (mapped_eid, dto.get("totalAmountCents"), _date(exp_date))
        if mapped_eid is not None and fp in exp_fp:
            continue
        exp_fp.add(fp)
        db.add(Expense(
            id=dto["id"], encounter_id=mapped_eid, document_id=_did(dto.get("documentId")),
            expense_date=exp_date,
            total_amount_cents=dto.get("totalAmountCents"),
            self_pay_amount_cents=dto.get("selfPayAmountCents"),
            insurance_paid_amount_cents=dto.get("insurancePaidAmountCents"),
            reimbursed_amount_cents=dto.get("reimbursedAmountCents"),
            reimbursement_status=dto.get("reimbursementStatus") or "not_submitted",
            notes=dto.get("notes"), source_type=dto.get("sourceType") or "ios_import",
            is_confirmed=dto.get("isConfirmed", True),
        ))
        imported_records += 1

    db.commit()
    return {"ok": True, "documents_imported": imported_docs, "records_imported": imported_records}
