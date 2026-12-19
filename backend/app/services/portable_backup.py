"""lma-portable-v1:与 iOS 独立版双向互通的备份包(.lma-backup)导出/导入。

格式见 docs/portable-backup-format.md:
- v2 加密 ZIP:manifest.json + payload.enc(完整内层 ZIP) + checksums.txt;
- 明文及旧 v1 导入兼容: data.json / data.enc + originals/<file>;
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
from ..validation import validate_observation_values
from ..adapters.archive.base import ArchiveDocumentMeta, DocumentArchiveAdapter
from ..models import (
    ActionItem,
    AnalysisRun,
    Condition,
    DocumentCondition,
    DocumentRef,
    ENCOUNTER_TYPES,
    Encounter,
    EncounterCondition,
    Expense,
    FamilyMember,
    Indicator,
    IndicatorCategory,
    Medication,
    Observation,
)

FORMAT = "lma-portable-v1"
ENCRYPTED_FORMAT = "lma-portable-v2"
LEGACY_WARNING = "旧版加密备份的原始单据未受密码保护；请重新导出新版加密备份并妥善处理旧包。"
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
        # 数据库 naive datetime 代表患者本地就诊墙钟时间：附带本机时区偏移导出，
        # 避免误标 UTC(Z) 导致 iOS 导入时额外偏移（如东八区 +8 小时）
        dt = dt.astimezone()
    return dt.isoformat(timespec="milliseconds").replace("+00:00", "Z")


def _date(dt: datetime | None) -> str | None:
    return dt.date().isoformat() if dt else None


def _parse_dt(raw: str | None) -> datetime | None:
    if not raw:
        return None
    try:
        parsed = datetime.fromisoformat(raw.replace("Z", "+00:00"))
        if parsed.tzinfo is not None:
            # 医疗记录时间戳代表患者本地就诊时间：带时区偏移的时间戳先换算回本机时区再存为本地 naive datetime，
            # 避免将中国时区 2026-11-20 00:00+08:00（UTC 2026-11-19T16:00Z）误截为 11-19。
            return parsed.astimezone().replace(tzinfo=None)
        return parsed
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


def _id_key(raw: str | None) -> str:
    """跨端统一 ID 比较键：合法 UUID 归一为小写标准格式（iOS UUID.uuidString 输出大写），旧式非 UUID 标识原样保留。"""
    if raw is None:
        return ""
    text = str(raw).strip()
    try:
        return str(uuid.UUID(text))
    except (ValueError, AttributeError, TypeError):
        return text


def _index_by_id(rows: list, label: str) -> dict:
    indexed: dict = {}
    for row in rows:
        key = _id_key(row.id)
        if key in indexed and indexed[key].id != row.id:
            raise PortableBackupError(f"本地{label}存在同一 UUID 大小写不同的重复记录（{indexed[key].id} / {row.id}），请先核对合并后再导入")
        indexed[key] = row
    return indexed


def _original_path_candidates(archive_file: str) -> list[str]:
    rel = (archive_file or "").strip()
    if not rel or rel.startswith("/") or "\\" in rel or ".." in rel or rel.startswith("originals/documents/"):
        raise PortableBackupError("备份包内原件路径非法")
    if rel.startswith("originals/"):
        bare = rel[len("originals/"):]
        if not bare:
            raise PortableBackupError("备份包内原件路径非法")
        cands = [rel, f"documents/{bare}"]
        if "/" not in bare:
            cands.append(bare)
        return cands
    if rel.startswith("documents/"):
        bare = rel[len("documents/"):]
        if not bare:
            raise PortableBackupError("备份包内原件路径非法")
        cands = [rel, f"originals/{bare}"]
        if "/" not in bare:
            cands.append(bare)
        return cands
    if "/" in rel:
        raise PortableBackupError("备份包内原件路径非法")
    return [f"originals/{rel}", f"documents/{rel}", rel]


def _resolve_original_path(archive_file: str, files: dict[str, bytes]) -> tuple[str, bytes]:
    matches = [name for name in _original_path_candidates(archive_file) if name in files]
    if not matches:
        raise PortableBackupError("备份缺少原始单据，未导入任何档案")
    first = files[matches[0]]
    if any(files[name] != first for name in matches[1:]):
        raise PortableBackupError("备份包内原件路径存在歧义")
    return matches[0], first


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
    elif kind == "action_item":
        value = {
            "title": cand.get("name") or cand.get("title"),
            "action_type": cand.get("actionType"),
            "due_date": cand.get("dateString"),
        }
    elif kind == "medication":
        value = {
            "name": cand.get("name"),
            "dosage": cand.get("dosage"),
            "frequency": cand.get("frequency"),
            "duration_text": cand.get("durationText"),
        }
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
        "dateString": v.get("date") or (v.get("due_date") if cand.get("kind") == "action_item" else None),
        "hospital": v.get("hospital"),
        "name": v.get("name") or (v.get("title") if cand.get("kind") == "action_item" else None),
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
        "actionType": v.get("action_type"),
        "dosage": v.get("dosage"),
        "frequency": v.get("frequency"),
        "durationText": v.get("duration_text"),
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
    medications = db.query(Medication).all()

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
        from .ingest import resolve_archive_document_id
        archive_doc_id = resolve_archive_document_id(db, d)
        if not archive_doc_id:
            raise PortableBackupError("有单据尚未完成归档，请完成后再导出完整备份")
        if arc_rel not in files:
            try:
                stream, _ = adapter.stream_original_or_archive(archive_doc_id)
                try:
                    files[arc_rel] = stream.read()
                finally:
                    stream.close()
            except Exception as exc:
                raise PortableBackupError("原始单据读取失败，未生成不完整备份") from exc
            if hashlib.sha256(files[arc_rel]).hexdigest() != d.sha256:
                raise PortableBackupError("原始单据与档案哈希不一致，未生成备份")
        ocr_text = None
        if archive_doc_id and hasattr(adapter, "get_ocr_text"):
            try:
                ocr_text = adapter.get_ocr_text(archive_doc_id)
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
        "medications": [
            {"id": m.id, "memberId": m.member_id, "encounterId": m.encounter_id,
             "documentId": m.document_id, "drugName": m.drug_name,
             "dosage": m.dosage, "frequency": m.frequency, "durationText": m.duration_text,
             "startDate": _date(m.start_date), "isActive": bool(m.is_active),
             "notes": m.notes, "sourceSnippet": m.source_snippet,
             "sourceType": m.source_type, "isConfirmed": bool(m.is_confirmed)}
            for m in medications
        ],
    }
    json_bytes = json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")

    files["data.json"] = json_bytes
    encrypted = bool(password)
    salt_hex = None
    if encrypted:
        salt = os.urandom(16)
        key = _derive_key(password, salt)
        nonce = os.urandom(12)
        # Encrypt the entire inner archive, including every original and filename.
        inner = _write_zip(_with_checksums(files))
        files = {"payload.enc": nonce + AESGCM(key).encrypt(nonce, inner, None)}
        salt_hex = salt.hex()
    manifest = {
        "format": ENCRYPTED_FORMAT if encrypted else FORMAT,
        "createdAt": now, "appVersion": APP_VERSION,
        "encrypted": encrypted, "kdf": KDF_NAME if encrypted else None,
        "saltHex": salt_hex, "documentsCount": len(docs),
    }
    files["manifest.json"] = json.dumps(manifest, ensure_ascii=False, sort_keys=True).encode("utf-8")
    return _write_zip(_with_checksums(files))


def _with_checksums(files: dict[str, bytes]) -> dict[str, bytes]:
    return {**files, "checksums.txt": (
        "\n".join(f"{hashlib.sha256(b).hexdigest()}  {k}" for k, b in sorted(files.items())) + "\n"
    ).encode("utf-8")}


def _write_zip(files: dict[str, bytes]) -> bytes:
    if len(files) > MAX_ZIP_ENTRIES or sum(len(content) for content in files.values()) > MAX_BACKUP_BYTES:
        raise PortableBackupError("备份包内文件数量或大小超过限制")
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_STORED) as zf:
        for name, content in files.items():
            zf.writestr(name, content)
    blob = buf.getvalue()
    if len(blob) > MAX_BACKUP_BYTES:
        raise PortableBackupError("备份包超过大小限制")
    return blob


def _read_zip(blob: bytes) -> dict[str, bytes]:
    if len(blob) > MAX_BACKUP_BYTES:
        raise PortableBackupError("备份包超过大小限制")
    try:
        with zipfile.ZipFile(io.BytesIO(blob)) as zf:
            infos = [i for i in zf.infolist() if not i.is_dir()]
            if len(infos) > MAX_ZIP_ENTRIES or sum(i.file_size for i in infos) > MAX_BACKUP_BYTES:
                raise PortableBackupError("备份包内文件数量或大小异常")
            names = [i.filename for i in infos]
            if len(names) != len(set(names)) or any(
                n.startswith("/") or ".." in n or "\\" in n for n in names
            ):
                raise PortableBackupError("备份包内文件路径无效或重复")
            return {i.filename: zf.read(i) for i in infos}
    except (zipfile.BadZipFile, RuntimeError, NotImplementedError, EOFError) as exc:
        raise PortableBackupError("备份包不是有效的 ZIP 文件") from exc


def _verify_checksums(files: dict[str, bytes], required: bool = False) -> None:
    if "checksums.txt" not in files:
        if required:
            raise PortableBackupError("备份包缺少完整性清单")
        return  # Legacy plaintext packages did not always include a checksum list.
    listed = set()
    try:
        lines = files["checksums.txt"].decode("utf-8").splitlines()
    except UnicodeError as exc:
        raise PortableBackupError("备份包校验清单无效") from exc
    for line in lines:
        parts = line.split(maxsplit=1)
        if len(parts) != 2:
            raise PortableBackupError("备份包校验清单无效")
        digest, name = parts[0], parts[1].strip()
        if name in listed or name not in files or hashlib.sha256(files[name]).hexdigest() != digest:
            raise PortableBackupError("备份包文件缺失或校验和不匹配")
        listed.add(name)
    if listed != set(files) - {"checksums.txt"}:
        raise PortableBackupError("备份包校验清单不完整")


def import_portable(db: Session, adapter: DocumentArchiveAdapter,
                    archive_bytes: bytes, password: str = "") -> dict:
    files = _read_zip(archive_bytes)
    _verify_checksums(files)
    warnings = []
    try:
        manifest = json.loads(files.get("manifest.json", b"{}"))
        if not isinstance(manifest, dict):
            raise ValueError("manifest must be an object")
    except (ValueError, UnicodeError) as exc:
        raise PortableBackupError("备份清单格式无效") from exc
    encrypted_entry = "payload.enc" if "payload.enc" in files else "data.enc"
    if encrypted_entry in files:
        salt_hex = manifest.get("saltHex")
        if not password or not salt_hex:
            raise PortableBackupError("该备份包已加密,请输入正确的备份密码")
        try:
            salt = bytes.fromhex(salt_hex)
            if len(salt) != 16:
                raise ValueError("invalid salt")
            key = _derive_key(password, salt)
            blob = files[encrypted_entry]
            decrypted = AESGCM(key).decrypt(blob[:12], blob[12:], None)
        except Exception as exc:
            raise PortableBackupError("备份密码不正确或数据已损坏") from exc
        if encrypted_entry == "payload.enc":
            if manifest.get("format") != ENCRYPTED_FORMAT:
                raise PortableBackupError("不支持的加密备份版本")
            files = _read_zip(decrypted)
            _verify_checksums(files, required=True)
            json_bytes = files.get("data.json")
        else:
            warnings.append(LEGACY_WARNING)
            json_bytes = decrypted
    else:
        json_bytes = files.get("data.json")
    if json_bytes is None:
        raise PortableBackupError("备份包中缺少数据文件")
    try:
        backup = json.loads(json_bytes)
    except (ValueError, UnicodeError) as exc:
        raise PortableBackupError("备份档案数据格式无效") from exc
    if not isinstance(backup, dict) or backup.get("format") != FORMAT:
        raise PortableBackupError("不支持的备份包格式版本")
    for collection in ("members", "encounters", "documents", "indicators", "conditions", "observations", "actionItems", "expenses", "medications"):
        rows = backup.get(collection, [])
        if not isinstance(rows, list) or any(not isinstance(row, dict) or not row.get("id") for row in rows):
            raise PortableBackupError("备份档案条目格式无效")
        keys = [_id_key(row["id"]) for row in rows]
        if len(keys) != len(set(keys)):
            raise PortableBackupError(f"备份集合 {collection} 内存在重复的记录 ID")
    # Validate every original before touching any database row or external archive.
    for dto in backup.get("documents", []):
        _, blob = _resolve_original_path(dto.get("archiveFile") or "", files)
        if dto.get("sha256") and hashlib.sha256(blob).hexdigest() != dto["sha256"]:
            raise PortableBackupError("原始单据与档案哈希不一致")

    # 写入前统一校验包内跨实体成员归属（键经 UUID 规范化）
    member_dtos = {_id_key(m["id"]): m for m in backup.get("members", [])}
    enc_dtos = {_id_key(e["id"]): e for e in backup.get("encounters", [])}
    doc_dtos = {_id_key(d["id"]): d for d in backup.get("documents", [])}
    for dto in doc_dtos.values():
        if dto.get("memberId") and _id_key(dto.get("encounterId")) in enc_dtos:
            if _id_key(enc_dtos[_id_key(dto["encounterId"])].get("memberId")) != _id_key(dto["memberId"]):
                raise PortableBackupError("备份中单据与就诊的成员归属不一致")
    for coll in ("observations", "medications"):
        for dto in backup.get(coll, []):
            mid = _id_key(dto.get("memberId"))
            if _id_key(dto.get("encounterId")) in enc_dtos and _id_key(enc_dtos[_id_key(dto.get("encounterId"))].get("memberId")) != mid:
                raise PortableBackupError("备份中记录与关联就诊的成员不一致")
            if _id_key(dto.get("documentId")) in doc_dtos:
                doc_mid = _id_key(doc_dtos[_id_key(dto["documentId"])].get("memberId"))
                if doc_mid and doc_mid != mid:
                    raise PortableBackupError("备份中记录与关联单据的成员不一致")
    for dto in backup.get("expenses", []):
        if _id_key(dto.get("encounterId")) in enc_dtos and _id_key(dto.get("documentId")) in doc_dtos:
            enc_mid = _id_key(enc_dtos[_id_key(dto.get("encounterId"))].get("memberId"))
            doc_mid = _id_key(doc_dtos[_id_key(dto.get("documentId"))].get("memberId"))
            if enc_mid and doc_mid and enc_mid != doc_mid:
                raise PortableBackupError("备份中费用关联的就诊与单据成员不一致")

    for dto in backup.get("observations", []):
        if not isinstance(dto.get("observedAt"), str) or _parse_dt(dto.get("observedAt")) is None:
            raise PortableBackupError("备份中指标检测时间缺失或无效")
        try:
            validate_observation_values(dto.get("valueNumeric"), dto.get("valueText"),
                                        dto.get("referenceLow"), dto.get("referenceHigh"))
        except ValueError as exc:
            raise PortableBackupError(str(exc)) from exc
    for dto in backup.get("expenses", []):
        for field in ("totalAmountCents", "selfPayAmountCents", "insurancePaidAmountCents", "reimbursedAmountCents"):
            value = dto.get(field)
            if value is not None and (type(value) is not int or not 0 <= value <= 100_000_000_000):
                raise PortableBackupError("备份中费用超出支持范围")
    for dto in backup.get("medications", []):
        drug_name = dto.get("drugName")
        if not isinstance(drug_name, str) or not drug_name.strip() or len(drug_name.strip()) > 120:
            raise PortableBackupError("备份中药品名称无效")
        for field in ("dosage", "frequency", "durationText"):
            value = dto.get(field)
            if value is not None and (not isinstance(value, str) or len(value) > 100):
                raise PortableBackupError("备份中用药剂量或用法字段过长")
        for field in ("isActive", "isConfirmed"):
            if field in dto and dto[field] is not None and not isinstance(dto[field], bool):
                raise PortableBackupError("备份中用药状态字段无效")
        start_raw = dto.get("startDate")
        if start_raw is not None:
            if not isinstance(start_raw, str) or _parse_dt(start_raw) is None:
                raise PortableBackupError("备份中用药开始日期无效")

    local_members = _index_by_id(db.query(FamilyMember).all(), "成员")
    local_encs = _index_by_id(db.query(Encounter).all(), "就诊")
    local_docs = _index_by_id(db.query(DocumentRef).all(), "单据")
    member_map: dict[str, FamilyMember] = dict(local_members)
    member_by_name: dict[str, list[FamilyMember]] = {}
    for m in local_members.values():
        member_by_name.setdefault(m.display_name.strip().lower(), []).append(m)
    enc_map: dict[str, Encounter] = dict(local_encs)

    def _enc_content_key(member_id: str | None, date_val, hospital: str | None, dept: str | None) -> tuple | None:
        h = (hospital or "").strip().lower()
        d = (dept or "").strip().lower()
        day = _date(date_val)
        if not member_id or not h or not day:
            return None
        return (_id_key(member_id), day, h, d)

    enc_by_content: dict[tuple, list[Encounter]] = {}
    for enc in local_encs.values():
        key = _enc_content_key(enc.member_id, enc.encounter_date, enc.hospital, enc.department)
        if key is not None:
            enc_by_content.setdefault(key, []).append(enc)

    doc_map: dict[str, DocumentRef | None] = dict(local_docs)
    # 按「内容摘要 + 归属成员」配对：不同成员的独立单据即使字节相同也各自保留独立引用，绝不跨成员共用或静默跳过
    doc_by_hash: dict[tuple[str, str | None], DocumentRef] = {}
    for d in sorted(local_docs.values(), key=lambda x: x.id):
        if d.sha256:
            key = (d.sha256, _id_key(d.member_id))
            if key not in doc_by_hash:
                doc_by_hash[key] = d
    local_hashes_by_member: dict[str, set[str]] = {}
    local_hashes_by_enc: dict[str, set[str]] = {}
    for d in local_docs.values():
        if d.sha256 and d.member_id:
            local_hashes_by_member.setdefault(_id_key(d.member_id), set()).add(d.sha256)
        if d.sha256 and d.encounter_id:
            local_hashes_by_enc.setdefault(_id_key(d.encounter_id), set()).add(d.sha256)
    backup_hashes_by_member: dict[str, set[str]] = {}
    backup_hashes_by_enc: dict[str, set[str]] = {}
    doc_blobs: dict[str, tuple[bytes, str]] = {}
    for d in backup.get("documents", []):
        did = _id_key(d["id"])
        _, blob = _resolve_original_path(d.get("archiveFile") or "", files)
        sha = d.get("sha256") or hashlib.sha256(blob).hexdigest()
        doc_blobs[did] = (blob, sha)
        if d.get("memberId"):
            backup_hashes_by_member.setdefault(_id_key(d["memberId"]), set()).add(sha)
        if d.get("encounterId"):
            backup_hashes_by_enc.setdefault(_id_key(d["encounterId"]), set()).add(sha)
    ind_map = _index_by_id(db.query(Indicator).all(), "指标")
    cond_map = _index_by_id(db.query(Condition).all(), "疾病")
    cat_by_name = {c.name: c for c in db.query(IndicatorCategory).all()}
    obs_rows = db.query(Observation).all()
    todo_rows = db.query(ActionItem).all()
    exp_rows = db.query(Expense).all()
    med_rows = db.query(Medication).all()
    obs_ids = {_id_key(o.id) for o in obs_rows}
    todo_ids = {_id_key(t.id) for t in todo_rows}
    exp_ids = {_id_key(x.id) for x in exp_rows}
    med_ids = {_id_key(m.id) for m in med_rows}
    # 指纹纳入完整检测时间(精确到秒)、医院、参考范围与映射后的单据/就诊 ID；仅用于与本地已有记录去重，
    # 同包内不同 ID 的独立记录各自完整保留，绝不用本轮刚插入的记录抵消下一条
    obs_fp = {
        (_id_key(o.member_id), _id_key(o.indicator_id), o.value_numeric, o.value_text, o.unit or "",
         o.observed_at.replace(microsecond=0).isoformat() if o.observed_at else "",
         _id_key(o.document_id), _id_key(o.encounter_id),
         o.reference_low, o.reference_high, o.reference_text or "", o.hospital_or_lab or "")
        for o in obs_rows
    }
    todo_fp = {(_id_key(t.member_id), t.title.strip(), _date(t.due_at)) for t in todo_rows}
    exp_fp = {
        (_id_key(x.encounter_id), _id_key(x.document_id), x.total_amount_cents if x.total_amount_cents is not None else -1,
         x.self_pay_amount_cents if x.self_pay_amount_cents is not None else -1,
         x.insurance_paid_amount_cents if x.insurance_paid_amount_cents is not None else -1, _date(x.expense_date) or "")
        for x in exp_rows
    }
    med_fp = {
        (_id_key(m.member_id), m.drug_name.strip(), m.dosage or "", m.frequency or "", _date(m.start_date) or "", _id_key(m.document_id), _id_key(m.encounter_id))
        for m in med_rows
    }
    valid_reimbursement_statuses = {"not_submitted", "processing", "reimbursed", "partial", "not_required"}

    def _mid(raw: str | None) -> str | None:
        m = member_map.get(_id_key(raw)) if raw else None
        return m.id if m else None

    def _eid(raw: str | None) -> str | None:
        e = enc_map.get(_id_key(raw)) if raw else None
        return e.id if e else None

    def _did(raw: str | None) -> str | None:
        d = doc_map.get(_id_key(raw)) if raw else None
        return d.id if d else None

    try:
        for dto in backup.get("indicators", []):
            iid = _id_key(dto["id"])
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

        # R7 第一阶段：先为包内所有精确 ID 预留本地成员，消除备份成员顺序对配对结果的影响
        paired_local_members: set[str] = set()
        unmatched_member_dtos: list[dict] = []
        for dto in backup.get("members", []):
            mid = _id_key(dto["id"])
            if mid in local_members:
                paired_local_members.add(local_members[mid].id)
            else:
                unmatched_member_dtos.append(dto)

        # R7 第二阶段：仅在未预留对象中匹配；若多名未匹配成员争用同一本地成员，全部保持独立并提示冲突
        candidate_matches: dict[str, list[FamilyMember]] = {}
        claimants_by_local: dict[str, list[str]] = {}
        for dto in unmatched_member_dtos:
            mid = _id_key(dto["id"])
            name_key = (dto.get("displayName") or "").strip().lower()
            incoming_by = dto.get("birthYear")
            shared_hashes = backup_hashes_by_member.get(mid, set())
            cands = []
            if name_key and shared_hashes:
                cands = [
                    cand for cand in member_by_name.get(name_key, [])
                    if cand.id not in paired_local_members
                    and (cand.birth_year is None or incoming_by is None or cand.birth_year == incoming_by)
                    and (local_hashes_by_member.get(cand.id, set()) & shared_hashes)
                ]
            candidate_matches[mid] = cands
            for cand in cands:
                claimants_by_local.setdefault(cand.id, []).append(mid)

        paired_by_mid: dict[str, FamilyMember] = {}
        for dto in sorted(unmatched_member_dtos, key=lambda d: _id_key(d["id"])):
            mid = _id_key(dto["id"])
            cands = [
                c for c in candidate_matches[mid]
                if c.id not in paired_local_members and len(claimants_by_local.get(c.id, [])) == 1
            ]
            if len(cands) == 1:
                paired_local_members.add(cands[0].id)
                paired_by_mid[mid] = cands[0]
            elif candidate_matches[mid]:
                warnings.append(f"同名成员「{dto.get('displayName')}」存在多成员共享原件冲突，已保留为独立成员，请人工核对")

        for dto in backup.get("members", []):
            mid = _id_key(dto["id"])
            incoming_by = dto.get("birthYear")
            existing = paired_by_mid.get(mid) or local_members.get(mid)
            if existing is None:
                existing = FamilyMember(
                    id=mid, display_name=dto["displayName"],
                    birth_year=incoming_by, notes=dto.get("notes"),
                )
                db.add(existing)
                db.flush()
            else:
                if existing.birth_year is None and incoming_by is not None:
                    existing.birth_year = incoming_by
                if not existing.notes and dto.get("notes"):
                    existing.notes = dto["notes"]
            member_map[mid] = existing

        # 就诊同样分两阶段：先预留精确 ID（若本地已有同 ID 就诊却属于其他成员，立即中止，绝不跨成员串联）
        paired_local_encs: set[str] = set()
        unmatched_enc_dtos: list[dict] = []
        for dto in backup.get("encounters", []):
            eid = _id_key(dto["id"])
            if eid in local_encs:
                local_enc = local_encs[eid]
                mapped_mid = _mid(dto.get("memberId"))
                if mapped_mid and local_enc.member_id and _id_key(local_enc.member_id) != _id_key(mapped_mid):
                    raise PortableBackupError(f"就诊 {eid} 在本地属于其他成员，与备份归属冲突，已中止导入")
                paired_local_encs.add(local_enc.id)
            else:
                unmatched_enc_dtos.append(dto)

        enc_candidate_matches: dict[str, list[Encounter]] = {}
        enc_claimants: dict[str, list[str]] = {}
        for dto in unmatched_enc_dtos:
            eid = _id_key(dto["id"])
            mapped_mid = _mid(dto.get("memberId"))
            content_key = _enc_content_key(mapped_mid, _parse_dt(dto.get("encounterDate")), dto.get("hospital"), dto.get("department"))
            shared_hashes = backup_hashes_by_enc.get(eid, set())
            cands = []
            if content_key is not None and shared_hashes:
                cands = [
                    enc for enc in enc_by_content.get(content_key, [])
                    if enc.id not in paired_local_encs and (local_hashes_by_enc.get(enc.id, set()) & shared_hashes)
                ]
            enc_candidate_matches[eid] = cands
            for enc in cands:
                enc_claimants.setdefault(enc.id, []).append(eid)

        paired_enc_by_id: dict[str, Encounter] = {}
        for dto in sorted(unmatched_enc_dtos, key=lambda d: _id_key(d["id"])):
            eid = _id_key(dto["id"])
            cands = [
                enc for enc in enc_candidate_matches[eid]
                if enc.id not in paired_local_encs and len(enc_claimants.get(enc.id, [])) == 1
            ]
            if len(cands) == 1:
                paired_local_encs.add(cands[0].id)
                paired_enc_by_id[eid] = cands[0]

        for dto in backup.get("encounters", []):
            eid = _id_key(dto["id"])
            mapped_mid = _mid(dto.get("memberId"))
            if mapped_mid is None:
                continue
            existing_enc = paired_enc_by_id.get(eid) or local_encs.get(eid)
            if existing_enc is not None:
                if not existing_enc.diagnosis_text and dto.get("diagnosisText"):
                    existing_enc.diagnosis_text = dto["diagnosisText"]
                if not existing_enc.summary_text and dto.get("summaryText"):
                    existing_enc.summary_text = dto["summaryText"]
                enc_map[eid] = existing_enc
            else:
                raw_type = dto.get("encounterType") or "outpatient"
                safe_type = raw_type if isinstance(raw_type, str) and raw_type in ENCOUNTER_TYPES else "other"
                e = Encounter(
                    id=eid, member_id=mapped_mid,
                    encounter_date=_parse_dt(dto.get("encounterDate")),
                    hospital=dto.get("hospital"), department=dto.get("department"),
                    encounter_type=safe_type,
                    diagnosis_text=dto.get("diagnosisText"), summary_text=dto.get("summaryText"),
                    source_type=dto.get("sourceType") or "manual",
                )
                db.add(e)
                db.flush()
                enc_map[eid] = e

        # R6/R4：在上传任何原件前，先确定每份单据的最终去向并校验全部记录的实际成员归属
        doc_actions: dict[str, tuple] = {}
        planned_doc_owner: dict[str, str | None] = {}
        for dto in backup.get("documents", []):
            did = _id_key(dto["id"])
            _, sha = doc_blobs[did]
            target_mid = _mid(dto.get("memberId"))
            mapped_eid = _eid(dto.get("encounterId"))
            if mapped_eid and target_mid:
                enc = enc_map.get(_id_key(mapped_eid))
                if enc is not None and enc.member_id and _id_key(enc.member_id) != _id_key(target_mid):
                    raise PortableBackupError(f"单据 {did} 与关联就诊的实际成员不一致，已中止导入")

            existing_by_id = local_docs.get(did)
            if existing_by_id is not None and (existing_by_id.sha256 or "") == sha:
                if existing_by_id.member_id and target_mid and _id_key(existing_by_id.member_id) != _id_key(target_mid):
                    raise PortableBackupError(f"单据 {did} 在本地属于其他成员，与备份归属冲突")
                fill_mid = target_mid if existing_by_id.member_id is None else None
                owner = target_mid if fill_mid else existing_by_id.member_id
                fill_eid = None
                if existing_by_id.encounter_id is None and mapped_eid is not None:
                    enc = enc_map.get(_id_key(mapped_eid))
                    if enc is not None and (owner is None or enc.member_id is None or _id_key(enc.member_id) == _id_key(owner)):
                        fill_eid = mapped_eid
                doc_actions[did] = ("reuse", existing_by_id, fill_mid, fill_eid)
                planned_doc_owner[did] = owner
                continue

            if existing_by_id is not None and (existing_by_id.sha256 or "") != sha:
                warnings.append(f"单据《{dto.get('title') or '单据'}》检测到版本冲突（同一单据 ID 内容摘要不同），已保留本地原件并另存新版，请核对")

            same_hash = doc_by_hash.get((sha, _id_key(target_mid))) if sha else None
            if same_hash is None and sha and target_mid is None:
                same_hash = doc_by_hash.get((sha, None))
            if same_hash is not None:
                fill_mid = target_mid if same_hash.member_id is None else None
                owner = target_mid if fill_mid else same_hash.member_id
                fill_eid = None
                if same_hash.encounter_id is None and mapped_eid is not None:
                    enc = enc_map.get(_id_key(mapped_eid))
                    if enc is not None and (owner is None or enc.member_id is None or _id_key(enc.member_id) == _id_key(owner)):
                        fill_eid = mapped_eid
                doc_actions[did] = ("reuse", same_hash, fill_mid, fill_eid)
                planned_doc_owner[did] = owner
                continue

            new_doc_id = did if existing_by_id is None else str(uuid.uuid5(uuid.NAMESPACE_URL, f"lma-doc-version:{did}:{sha}"))
            new_title = dto.get("title") if existing_by_id is None else f"{dto.get('title') or '单据'}（新版另存）"
            doc_actions[did] = ("upload", new_doc_id, sha, new_title)
            planned_doc_owner[did] = target_mid

        for coll in ("observations", "medications", "actionItems"):
            for dto in backup.get(coll, []):
                rec_mid = _mid(dto.get("memberId"))
                if rec_mid is None:
                    continue
                eid = _eid(dto.get("encounterId"))
                enc = enc_map.get(_id_key(eid)) if eid else None
                if enc is not None and enc.member_id and _id_key(enc.member_id) != _id_key(rec_mid):
                    raise PortableBackupError(f"记录 {dto['id']} 与关联就诊 {eid} 的实际成员不一致，已中止导入")
                raw_did = _id_key(dto.get("documentId"))
                if raw_did:
                    owner = planned_doc_owner.get(raw_did)
                    if raw_did not in doc_actions and doc_map.get(raw_did) is not None:
                        owner = doc_map[raw_did].member_id
                    if owner and _id_key(owner) != _id_key(rec_mid):
                        raise PortableBackupError(f"记录 {dto['id']} 与关联单据 {raw_did} 的实际成员不一致，已中止导入")
        for dto in backup.get("expenses", []):
            eid = _eid(dto.get("encounterId"))
            enc = enc_map.get(_id_key(eid)) if eid else None
            raw_did = _id_key(dto.get("documentId"))
            owner = planned_doc_owner.get(raw_did) if raw_did else None
            if raw_did and raw_did not in doc_actions and doc_map.get(raw_did) is not None:
                owner = doc_map[raw_did].member_id
            if enc is not None and enc.member_id and owner and _id_key(enc.member_id) != _id_key(owner):
                raise PortableBackupError(f"费用 {dto['id']} 关联的就诊与单据实际成员不一致，已中止导入")

        imported_docs = 0
        for dto in backup.get("documents", []):
            did = _id_key(dto["id"])
            action = doc_actions[did]
            if action[0] == "skip":
                doc_map[did] = None
                continue
            if action[0] == "reuse":
                _, existing_doc, fill_mid, fill_eid = action
                if fill_mid is not None:
                    existing_doc.member_id = fill_mid
                if fill_eid is not None:
                    existing_doc.encounter_id = fill_eid
                doc_map[did] = existing_doc
                continue
            _, new_doc_id, sha, new_title = action
            blob, _ = doc_blobs[did]
            receipt = adapter.upload_document(
                io.BytesIO(blob), dto.get("originalFilename") or "document",
                dto.get("mimeType") or "application/octet-stream",
                ArchiveDocumentMeta(
                    title=new_title, document_date=dto.get("documentDate"),
                    correspondent=dto.get("hospital"), document_type=dto.get("documentType"),
                ),
            )
            archive_id = receipt.archive_document_id
            task_id = receipt.task_id
            resolved_duplicate_of: str | None = None
            if not archive_id and task_id:
                # 归档端对重复字节可能立即返回已存在原件：先查一次任务状态，避免留下未绑定归档 ID 的半成品引用
                st = adapter.get_task_status(task_id)
                resolved_id = st.archive_document_id or (st.duplicate_of if st.state == "failure" else None)
                if resolved_id:
                    existing_arc = db.query(DocumentRef).filter(
                        DocumentRef.archive_backend == adapter.backend_name,
                        DocumentRef.archive_document_id == resolved_id,
                    ).first()
                    if existing_arc is not None:
                        resolved_duplicate_of = existing_arc.id
                        task_id = None
                    elif st.state == "success":
                        archive_id = resolved_id
                        task_id = None
            has_ocr = bool(dto.get("ocrText"))
            cands_raw = dto.get("candidates") or []
            doc = DocumentRef(
                id=new_doc_id, archive_backend=adapter.backend_name, archive_document_id=archive_id,
                archive_task_id=task_id, member_id=_mid(dto.get("memberId")),
                encounter_id=_eid(dto.get("encounterId")), title=new_title,
                document_type=dto.get("documentType"), document_date=_parse_dt(dto.get("documentDate")),
                hospital=dto.get("hospital"), original_filename=dto.get("originalFilename"),
                mime_type=dto.get("mimeType"), sha256=sha,
                ingest_status="duplicate" if resolved_duplicate_of else ("uploaded" if task_id else "consumed"),
                ocr_status="done" if (resolved_duplicate_of or not task_id or has_ocr) else "pending",
                analysis_status="done" if cands_raw else "pending",
                backend_metadata_json={"duplicate_of_ref_id": resolved_duplicate_of} if resolved_duplicate_of else None,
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
                doc_by_hash[(sha, _id_key(doc.member_id))] = doc
            imported_docs += 1

        for dto in backup.get("conditions", []):
            cid = _id_key(dto["id"])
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
                mapped_did = _did(raw_did)
                if mapped_did and not db.query(DocumentCondition).filter_by(
                    document_id=mapped_did, condition_id=cond.id
                ).first():
                    db.add(DocumentCondition(
                        document_id=mapped_did, condition_id=cond.id,
                        source_type="portable_import", is_confirmed=True,
                    ))

        imported_records = 0
        for dto in backup.get("observations", []):
            oid = _id_key(dto["id"])
            mapped_mid = _mid(dto.get("memberId"))
            ind = ind_map.get(_id_key(dto.get("indicatorId")))
            if oid in obs_ids or mapped_mid is None or ind is None:
                continue
            observed = _parse_dt(dto.get("observedAt"))
            if observed is None:
                raise PortableBackupError("备份中指标检测时间缺失或无效")
            mapped_did = _did(dto.get("documentId"))
            mapped_eid = _eid(dto.get("encounterId"))
            fp = (_id_key(mapped_mid), _id_key(ind.id), dto.get("valueNumeric"), dto.get("valueText"), dto.get("unit") or "",
                  observed.replace(microsecond=0).isoformat(), _id_key(mapped_did), _id_key(mapped_eid),
                  dto.get("referenceLow"), dto.get("referenceHigh"), dto.get("referenceText") or "", dto.get("hospitalOrLab") or "")
            if fp in obs_fp:
                continue
            obs_ids.add(oid)
            db.add(Observation(
                id=oid, member_id=mapped_mid, encounter_id=mapped_eid,
                indicator_id=ind.id, document_id=mapped_did,
                observed_at=observed,
                value_numeric=dto.get("valueNumeric"), value_text=dto.get("valueText"),
                unit=dto.get("unit"), reference_low=dto.get("referenceLow"),
                reference_high=dto.get("referenceHigh"), reference_text=dto.get("referenceText"),
                hospital_or_lab=dto.get("hospitalOrLab"), source_snippet=dto.get("sourceSnippet"),
                source_type=dto.get("sourceType") or "ios_import", is_confirmed=dto.get("isConfirmed", True),
            ))
            imported_records += 1

        for dto in backup.get("actionItems", []):
            tid = _id_key(dto["id"])
            mapped_mid = _mid(dto.get("memberId"))
            if tid in todo_ids or mapped_mid is None:
                continue
            due = _parse_dt(dto.get("dueAt"))
            title = (dto.get("title") or "").strip()
            if not title:
                continue
            fp = (_id_key(mapped_mid), title, _date(due))
            if fp in todo_fp:
                continue
            todo_fp.add(fp)
            db.add(ActionItem(
                id=tid, member_id=mapped_mid, encounter_id=_eid(dto.get("encounterId")),
                source_document_id=_did(dto.get("documentId")), action_type=dto.get("actionType") or "other",
                title=title, instructions_text=dto.get("instructionsText"),
                due_at=due, status=dto.get("status") or "pending",
                source_snippet=dto.get("sourceSnippet"), source_type=dto.get("sourceType") or "ios_import",
                is_confirmed=True,
            ))
            imported_records += 1

        for dto in backup.get("expenses", []):
            xid = _id_key(dto["id"])
            if xid in exp_ids:
                continue
            mapped_eid = _eid(dto.get("encounterId"))
            mapped_did = _did(dto.get("documentId"))
            exp_date = _parse_dt(dto.get("expenseDate"))
            fp = (
                _id_key(mapped_eid), _id_key(mapped_did),
                dto["totalAmountCents"] if dto.get("totalAmountCents") is not None else -1,
                dto["selfPayAmountCents"] if dto.get("selfPayAmountCents") is not None else -1,
                dto["insurancePaidAmountCents"] if dto.get("insurancePaidAmountCents") is not None else -1,
                _date(exp_date) or "",
            )
            if fp in exp_fp:
                continue
            exp_ids.add(xid)
            raw_status = dto.get("reimbursementStatus")
            db.add(Expense(
                id=xid, encounter_id=mapped_eid, document_id=mapped_did,
                expense_date=exp_date,
                total_amount_cents=dto.get("totalAmountCents"),
                self_pay_amount_cents=dto.get("selfPayAmountCents"),
                insurance_paid_amount_cents=dto.get("insurancePaidAmountCents"),
                reimbursed_amount_cents=dto.get("reimbursedAmountCents"),
                reimbursement_status=raw_status if raw_status in valid_reimbursement_statuses else "not_required",
                notes=dto.get("notes"), source_type=dto.get("sourceType") or "ios_import",
                is_confirmed=dto.get("isConfirmed", True),
            ))
            imported_records += 1

        for dto in backup.get("medications", []):
            med_id = _id_key(dto["id"])
            mapped_mid = _mid(dto.get("memberId"))
            if med_id in med_ids or mapped_mid is None:
                continue
            name = dto["drugName"].strip()
            mapped_eid = _eid(dto.get("encounterId"))
            mapped_did = _did(dto.get("documentId"))
            linked_enc = enc_map.get(_id_key(mapped_eid)) if mapped_eid else None
            linked_doc = doc_map.get(_id_key(mapped_did)) if mapped_did else None
            if (linked_enc is not None and linked_enc.member_id and _id_key(linked_enc.member_id) != _id_key(mapped_mid)) or (
                linked_doc is not None and linked_doc.member_id is not None and _id_key(linked_doc.member_id) != _id_key(mapped_mid)
            ):
                raise PortableBackupError("备份中用药与关联就诊或单据的成员不一致")
            dosage = (dto.get("dosage") or "").strip() or None
            frequency = (dto.get("frequency") or "").strip() or None
            start = _parse_dt(dto.get("startDate"))
            fp = (_id_key(mapped_mid), name, dosage or "", frequency or "", _date(start) or "", _id_key(mapped_did), _id_key(mapped_eid))
            if fp in med_fp:
                continue
            med_ids.add(med_id)
            db.add(Medication(
                id=med_id, member_id=mapped_mid, encounter_id=mapped_eid,
                document_id=mapped_did, drug_name=name,
                dosage=dosage, frequency=frequency,
                duration_text=(dto.get("durationText") or "").strip() or None,
                start_date=start, is_active=dto.get("isActive", True),
                notes=(dto.get("notes") or "").strip() or None,
                source_snippet=dto.get("sourceSnippet"),
                source_type=dto.get("sourceType") or "ios_import",
                is_confirmed=dto.get("isConfirmed", True),
            ))
            imported_records += 1

        db.commit()
    except Exception:
        db.rollback()
        raise
    return {"ok": True, "documents_imported": imported_docs, "warnings": warnings, "records_imported": imported_records}
