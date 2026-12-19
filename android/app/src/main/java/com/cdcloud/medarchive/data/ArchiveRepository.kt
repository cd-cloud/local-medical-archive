package com.cdcloud.medarchive.data

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.pdf.PdfDocument
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.room.withTransaction
import com.cdcloud.medarchive.core.backup.BackupArchiveCodec
import com.cdcloud.medarchive.core.backup.BackupIdMapper
import com.cdcloud.medarchive.core.backup.OriginalPathResolver
import com.cdcloud.medarchive.core.merge.CandidateMerger
import com.cdcloud.medarchive.core.model.*
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.graphics.image.LosslessFactory
import com.cdcloud.medarchive.core.parser.MedicalTextParser
import com.cdcloud.medarchive.core.parser.MoneyParser
import com.cdcloud.medarchive.core.parser.ObservationValueParser
import com.cdcloud.medarchive.core.parser.SharedResources
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.time.*
import java.time.format.DateTimeFormatter
import java.util.UUID

class ArchiveRepository(private val context: Context) {
    private val db = AppDatabase.get(context)
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private val parser = MedicalTextParser()
    private val docsDir = File(context.filesDir, "documents").apply { mkdirs() }

    val members = db.memberDao().observeAll()
    val encounters = db.encounterDao().observeAll()
    val documents = db.documentDao().observeAll()
    val indicators = db.indicatorDao().observeAll()
    val observations = db.observationDao().observeConfirmed()
    val expenses = db.expenseDao().observeConfirmed()
    val medications = db.medicationDao().observeConfirmed()
    val conditions = db.conditionDao().observeActive()

    fun decodeCandidates(doc: DocumentEntity): List<ParsedCandidate> =
        CandidateListCodec.decode(doc.candidatesJson, doc.confirmedIndices, doc.rejectedIndices).candidates

    fun encodeCandidates(list: List<ParsedCandidate>): String = CandidateListCodec.encode(list)

    /** 手动记一次看病：完整保存类型、日期、医院、科室、诊断与摘要，来源标记为 manual */
    suspend fun createManualEncounter(
        memberId: String, dateMillis: Long?, hospital: String, department: String,
        encounterType: String, diagnosis: String, summary: String
    ): EncounterEntity = withContext(Dispatchers.IO) {
        val enc = EncounterEntity(
            memberId = memberId,
            encounterDate = dateMillis ?: com.cdcloud.medarchive.core.backup.CalendarDates.todayUtcMillis(),
            hospital = hospital.trim().ifEmpty { null },
            department = department.trim().ifEmpty { null },
            encounterType = encounterType,
            diagnosisText = diagnosis.trim().ifEmpty { null },
            summaryText = summary.trim().ifEmpty { null },
            sourceType = "manual"
        )
        db.encounterDao().upsert(enc)
        enc
    }

    /** 手动记一项指标：直接入库，若指定就诊则校验归属；绝不生成空就诊 */
    suspend fun addManualObservation(
        memberId: String, indicatorName: String, value: String, unit: String,
        low: String, high: String, dateMillis: Long, encounterId: String?
    ): IndicatorEntity = withContext(Dispatchers.IO) {
        val parsed = ObservationValueParser.validated(value, low, high)
        if (encounterId != null) {
            val enc = db.encounterDao().byId(encounterId)
            require(enc != null && enc.memberId == memberId) { "就诊记录不存在或不属于当前成员" }
        }
        db.withTransaction {
            val ind = findOrCreateIndicator(indicatorName)
            db.observationDao().upsert(
                ObservationEntity(
                    memberId = memberId, encounterId = encounterId, indicatorId = ind.id, observedAt = dateMillis,
                    valueNumeric = parsed.numeric, valueText = parsed.text, unit = unit.trim().ifEmpty { null },
                    referenceLow = parsed.low, referenceHigh = parsed.high
                )
            )
            ind
        }
    }

    suspend fun ensureSeedIndicators() = withContext(Dispatchers.IO) {
        if (db.indicatorDao().all().isNotEmpty()) return@withContext
        for (seed in SharedResources.indicators) {
            db.indicatorDao().insertIgnore(
                IndicatorEntity(
                    categoryName = seed.category, canonicalName = seed.canonical,
                    aliases = seed.aliases, commonUnits = seed.units, loinc = seed.loinc
                )
            )
        }
    }

    suspend fun createMember(name: String, birthYear: Int? = null, notes: String? = null, isDemo: Boolean = false): MemberEntity =
        withContext(Dispatchers.IO) {
            val m = MemberEntity(displayName = name.trim(), birthYear = birthYear, notes = notes, isDemo = isDemo)
            db.memberDao().upsert(m)
            m
        }

    /** 演示数据本身不带任何单据；挂在演示成员名下的单据都是用户真实导入的文件（R1） */
    suspend fun countRealDocsInDemo(): Int = withContext(Dispatchers.IO) {
        db.memberDao().all().filter { it.isDemo }.sumOf { db.documentDao().forMember(it.id).size }
    }

    suspend fun deleteMember(member: MemberEntity) =
        deleteMemberInternal(member, keepDocs = member.isDemo, targetMid = null)

    private suspend fun deleteMemberInternal(member: MemberEntity, keepDocs: Boolean, targetMid: String?) = withContext(Dispatchers.IO) {
        val docs = db.documentDao().forMember(member.id)
        val docIds = docs.map { it.id }.toSet()
        if (keepDocs) {
            for (doc in docs) {
                db.documentDao().update(doc.copy(memberId = targetMid, encounterId = null))
            }
            for (docId in docIds) {
                db.observationDao().forDocument(docId).forEach { o ->
                    if (targetMid != null) db.observationDao().upsert(o.copy(memberId = targetMid, encounterId = null))
                    else db.observationDao().delete(o)
                }
                db.medicationDao().forDocument(docId).forEach { m ->
                    if (targetMid != null) db.medicationDao().upsert(m.copy(memberId = targetMid, encounterId = null))
                    else db.medicationDao().delete(m)
                }
                db.expenseDao().forDocument(docId).forEach { x ->
                    db.expenseDao().upsert(x.copy(memberId = targetMid, encounterId = null))
                }
            }
        }
        db.observationDao().forMember(member.id).forEach { db.observationDao().delete(it) }
        db.medicationDao().all().filter { it.memberId == member.id }.forEach { db.medicationDao().delete(it) }
        db.expenseDao().all().filter { it.memberId == member.id }.forEach { db.expenseDao().delete(it) }
        if (!keepDocs) {
            docs.forEach {
                File(docsDir, it.storedFileName).delete()
                db.documentDao().delete(it)
            }
        }
        val encIDs = db.encounterDao().forMember(member.id).map { it.id }.toSet()
        db.encounterDao().forMember(member.id).forEach { db.encounterDao().delete(it) }
        db.conditionDao().all().forEach { c ->
            val remainingDocs = if (keepDocs) c.documentIds else c.documentIds - docIds
            db.conditionDao().upsert(c.copy(encounterIds = c.encounterIds - encIDs, documentIds = remainingDocs))
        }
        db.memberDao().delete(member)
    }

    suspend fun clearDemoAndCreateOwn(name: String, migrateDemoDocs: Boolean = true): Pair<MemberEntity, Int> {
        val own = createMember(name)
        var migrated = 0
        for (demo in membersSnapshot().filter { it.isDemo }) {
            if (migrateDemoDocs) migrated += db.documentDao().forMember(demo.id).size
            deleteMemberInternal(demo, keepDocs = migrateDemoDocs, targetMid = if (migrateDemoDocs) own.id else null)
        }
        return own to migrated
    }

    private suspend fun membersSnapshot() = db.memberDao().all()

    sealed interface IngestOutcome {
        data class Added(
            val doc: DocumentEntity,
            val attachedEncounterId: String? = null,
            val targetMissing: Boolean = false
        ) : IngestOutcome
        data class Existing(val doc: DocumentEntity) : IngestOutcome
        data class CrossMemberConflict(val existingDocId: String, val ownerMemberId: String, val ownerName: String) : IngestOutcome
    }

    private class DuplicateShaRollback : Exception()

    suspend fun ingestBytesDetailed(
        data: ByteArray,
        fileName: String,
        mime: String,
        memberId: String,
        encounterId: String? = null
    ): IngestOutcome = withContext(Dispatchers.IO) {
        suspend fun mapExisting(existing: DocumentEntity): IngestOutcome {
            val existingOwner = existing.memberId
            if (existingOwner != null && existingOwner != memberId) {
                val owner = db.memberDao().byId(existingOwner)?.displayName ?: "另一位家人"
                return IngestOutcome.CrossMemberConflict(existing.id, existingOwner, owner)
            }
            return IngestOutcome.Existing(existing)
        }

        // 成员已删除时不允许落到其他成员、按已有冲突结算或吞掉暂存源文件，统一在查重前失败并交由上层提示重选归属
        if (db.memberDao().byId(memberId) == null) {
            throw IllegalArgumentException("目标家庭成员已不存在，请重新选择归属")
        }

        val sha = BackupArchiveCodec.sha256Hex(data)
        db.documentDao().bySha(sha)?.let { existing -> return@withContext mapExisting(existing) }

        val stored = "${UUID.randomUUID()}.${if (mime == "application/pdf") "pdf" else "jpg"}"
        val file = File(docsDir, stored)
        try {
            file.writeBytes(data)
            var attachedEncId: String? = null
            var targetMissing = false
            val outcome = try {
                db.withTransaction {
                    val m = db.memberDao().byId(memberId)
                        ?: throw IllegalArgumentException("目标家庭成员已不存在，请重新选择归属")
                    var encId: String? = null
                    if (encounterId != null) {
                        val enc = db.encounterDao().byId(encounterId)
                        if (enc != null && enc.memberId == m.id) encId = enc.id else targetMissing = true
                    }
                    // 报告日期尚未识别前先留空，避免把「导入当天」误当成报告日期；识别或核对后再补
                    val doc = DocumentEntity(
                        memberId = m.id, encounterId = encId, title = "新保存的单据", documentDate = null,
                        storedFileName = stored, originalFilename = fileName, mimeType = mime, sha256 = sha
                    )
                    val rowId = db.documentDao().insert(doc)
                    if (rowId == -1L) throw DuplicateShaRollback()
                    attachedEncId = encId
                    IngestOutcome.Added(doc, attachedEncounterId = encId, targetMissing = targetMissing)
                }
            } catch (dup: DuplicateShaRollback) {
                null
            }
            if (outcome != null) return@withContext outcome

            // 并发重复插入被 IGNORE：清理本次刚写且未被引用的独占文件，复用库中已有原件
            file.delete()
            val existing = db.documentDao().bySha(sha)
            if (existing != null) return@withContext mapExisting(existing)
            throw IllegalStateException("文件保存未完成，请重试")
        } catch (e: kotlinx.coroutines.CancellationException) {
            file.delete()
            throw e
        } catch (e: Exception) {
            file.delete()
            throw e
        }
    }

    suspend fun ingestBytes(data: ByteArray, fileName: String, mime: String, memberId: String, encounterId: String? = null): DocumentEntity? =
        (ingestBytesDetailed(data, fileName, mime, memberId, encounterId) as? IngestOutcome.Added)?.doc

    suspend fun markRecognitionPending(docId: String) = withContext(Dispatchers.IO) {
        db.documentDao().markPending(docId)
    }

    suspend fun saveRecognition(docId: String, text: String?, engine: String, error: String?) = withContext(Dispatchers.IO) {
        if (text != null && text.isNotBlank()) {
            val cands = parser.parse(text)
            val typeCand = cands.firstOrNull { it.kind == CandidateKind.DOCUMENT_TYPE }
            val dateCand = cands.firstOrNull { it.kind == CandidateKind.DATE }
            val hospCand = cands.firstOrNull { it.kind == CandidateKind.HOSPITAL }
            val parsedKind = DocumentKind.fromRaw(typeCand?.documentType)
            val parsedDateMillis = dateCand?.dateString?.let { parseIsoMillis(it) }
            val parsedHospital = hospCand?.hospital
            db.withTransaction {
                val doc = db.documentDao().byId(docId) ?: return@withTransaction
                val finalTypeRaw = doc.documentType ?: parsedKind?.raw
                val finalKind = DocumentKind.fromRaw(finalTypeRaw)
                val finalDateMillis = doc.documentDate ?: parsedDateMillis
                val finalHospital = doc.hospital ?: parsedHospital
                val dateLabel = finalDateMillis?.let { formatDate(it) } ?: "日期待补"
                db.documentDao().updateRecognitionSuccess(
                    docId = docId, ocrText = text, engine = engine,
                    candidatesJson = encodeCandidates(cands), docType = finalTypeRaw,
                    dateMillis = finalDateMillis, hospital = finalHospital,
                    title = listOf(dateLabel, finalKind?.label ?: "单据").joinToString(" · ")
                )
            }
        } else {
            db.documentDao().updateRecognitionFailure(docId, "failed", error ?: "未识别到文字，可重试或手动补录")
        }
    }

    suspend fun setCandidateIgnored(docId: String, index: Int, ignored: Boolean, updatedCandidates: List<ParsedCandidate>) =
        withContext(Dispatchers.IO) {
            db.withTransaction {
                val doc = db.documentDao().byId(docId) ?: return@withTransaction
                val rejected = if (ignored) (doc.rejectedIndices + index).distinct().sorted()
                else doc.rejectedIndices - index
                db.documentDao().updateCandidatesAndRejected(docId, encodeCandidates(updatedCandidates), rejected)
            }
        }

    suspend fun saveDrafts(docId: String, updatedCandidates: List<ParsedCandidate>) = withContext(Dispatchers.IO) {
        db.withTransaction {
            val doc = db.documentDao().byId(docId) ?: return@withTransaction
            // 识别尚未完成时绝不用空草稿覆盖库中内容；判断与写回同事务，避免与后台 OCR 完成写入交错
            if (!doc.isReady && updatedCandidates.isEmpty()) return@withTransaction
            db.documentDao().updateCandidatesJson(docId, encodeCandidates(updatedCandidates))
        }
    }

    /** 按单据当前字段与未忽略 OCR 候选生成高把握就诊预填（被忽略候选一律不用，跨单据冲突不猜值） */
    fun encounterPrefillFor(docs: List<DocumentEntity>, referenceDate: java.time.LocalDate = java.time.LocalDate.now()): EncounterPrefill {
        val inputs = docs.map { d ->
            val decoded = CandidateListCodec.decode(d.candidatesJson, d.confirmedIndices, d.rejectedIndices)
            val rejected = decoded.rejectedIndices.toSet()
            val keptCands = decoded.candidates.filterIndexed { idx, _ -> idx !in rejected }
            EncounterPrefillInput(
                documentDateISO = d.documentDate?.let { formatDate(it) },
                hospitalField = d.hospital,
                kindRaw = d.documentType,
                ocrText = d.ocrText,
                candidateDatesISO = keptCands.filter { it.kind == CandidateKind.DATE }.mapNotNull { it.dateString },
                candidateHospitals = keptCands.filter { it.kind == CandidateKind.HOSPITAL }.mapNotNull { it.hospital },
                candidateKindRaws = keptCands.filter { it.kind == CandidateKind.DOCUMENT_TYPE }.mapNotNull { it.documentType }
            )
        }
        return EncounterPrefill.make(inputs, referenceDate)
    }

    fun isReviewComplete(doc: DocumentEntity): Boolean {
        if (!doc.isReady) return false
        return CandidateListCodec.isReviewComplete(decodeCandidates(doc).size, doc.confirmedIndices, doc.rejectedIndices)
    }

    /**
     * 确认当前单据全部待核对候选：先全量预校验，再在同一 Room 事务内原子写入指标（同单同名同值同单位去重）、费用、用药与疾病标签，
     * 任一环节失败整体回滚，绝不留下半截已确认数据。
     */
    suspend fun confirmAll(docId: String, candidates: List<ParsedCandidate>): String? = withContext<String?>(Dispatchers.IO) {
        val doc = db.documentDao().byId(docId) ?: return@withContext null
        val confirmed = doc.confirmedIndices.toMutableSet()
        val order = listOf(CandidateKind.DOCUMENT_TYPE, CandidateKind.DATE, CandidateKind.HOSPITAL)
        val pending = candidates.indices.filter { it !in confirmed && it !in doc.rejectedIndices }
            .sortedWith(compareBy({ order.indexOf(candidates[it].kind).let { i -> if (i < 0) 99 else i } }, { it }))

        // 1. 预校验：有校验错误时直接返回，不做任何写库
        for (idx in pending) {
            val cand = candidates[idx]
            when (cand.kind) {
                CandidateKind.OBSERVATION -> {
                    if (doc.memberId == null) return@withContext "请先选择家庭成员"
                    if (cand.valueNumeric == null && cand.valueText.isNullOrBlank()) {
                        return@withContext "「${cand.name ?: "指标"}」内容未填全，点这里定位 ›"
                    }
                    val lo = cand.referenceLow
                    val hi = cand.referenceHigh
                    if (lo != null && hi != null && lo > hi) {
                        return@withContext "「${cand.name ?: "指标"}」参考范围反了，点这里定位 ›"
                    }
                }
                CandidateKind.EXPENSE -> {
                    if (MoneyParser.toCents(cand.amountYuan) == null) return@withContext "费用金额未填全，点这里定位 ›"
                }
                CandidateKind.MEDICATION -> {
                    if (doc.memberId == null) return@withContext "请先选择家庭成员"
                    if (cand.name.isNullOrBlank()) return@withContext "药品名称未填全，点这里定位 ›"
                }
                else -> Unit
            }
        }

        // 2. 事务写入：事务内重读最新单据，派生记录与归属以事务内最新 memberId/encounterId 为准
        try {
            val txError = db.withTransaction<String?> {
                val freshDoc = db.documentDao().byId(docId) ?: return@withTransaction "单据已被删除"
                val freshMemberId = freshDoc.memberId
                if (pending.isNotEmpty() && freshMemberId == null &&
                    pending.any { candidates[it].kind == CandidateKind.OBSERVATION || candidates[it].kind == CandidateKind.MEDICATION }
                ) return@withTransaction "请先选择家庭成员"
                val freshEncId = freshDoc.encounterId
                val confirmed = freshDoc.confirmedIndices.toMutableSet()
                val txPending = candidates.indices.filter {
                    it !in confirmed && it !in freshDoc.rejectedIndices
                }
                val existingObs = db.observationDao().forDocument(docId).toMutableList()
                val existingExp = db.expenseDao().forDocument(docId).toMutableList()
                val existingMed = db.medicationDao().forDocument(docId).toMutableList()
                val allConds = db.conditionDao().all().toMutableList()
                var dateMillis = freshDoc.documentDate
                var hospital = freshDoc.hospital
                var kind = DocumentKind.fromRaw(freshDoc.documentType)

                for (idx in txPending) {
                    val cand = candidates[idx]
                    when (cand.kind) {
                        CandidateKind.DOCUMENT_TYPE -> DocumentKind.fromRaw(cand.documentType)?.let { kind = it }
                        CandidateKind.DATE -> cand.dateString?.let { parseIsoMillis(it) }?.let { dateMillis = it }
                        CandidateKind.HOSPITAL -> hospital = cand.hospital?.trim()?.ifEmpty { null }
                        CandidateKind.OBSERVATION -> {
                            if (freshMemberId == null) return@withTransaction "请先选择家庭成员"
                            if (cand.valueNumeric == null && cand.valueText.isNullOrBlank()) return@withTransaction "「${cand.name ?: "指标"}」内容未填全，点这里定位 ›"
                            val lo = cand.referenceLow
                            val hi = cand.referenceHigh
                            if (lo != null && hi != null && lo > hi) return@withTransaction "「${cand.name ?: "指标"}」参考范围反了，点这里定位 ›"
                            val ind = findOrCreateIndicator(cand.name ?: "未命名指标")
                            val dup = existingObs.firstOrNull {
                                it.indicatorId == ind.id && it.valueNumeric == cand.valueNumeric &&
                                    it.valueText == cand.valueText && (it.unit ?: "") == (cand.unit ?: "")
                            }
                            if (dup != null) {
                                val updated = dup.copy(referenceLow = lo, referenceHigh = hi, referenceText = cand.referenceText)
                                db.observationDao().upsert(updated)
                                existingObs[existingObs.indexOf(dup)] = updated
                            } else {
                                val obsAt = dateMillis?.let {
                                    com.cdcloud.medarchive.core.backup.CalendarDates.utcMillisToLocalDate(it)
                                        .atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli()
                                } ?: System.currentTimeMillis()
                                val obs = ObservationEntity(
                                    memberId = freshMemberId, encounterId = freshEncId, indicatorId = ind.id, documentId = freshDoc.id,
                                    observedAt = obsAt,
                                    valueNumeric = cand.valueNumeric, valueText = cand.valueText, unit = cand.unit,
                                    referenceLow = lo, referenceHigh = hi, referenceText = cand.referenceText,
                                    hospitalOrLab = hospital, sourceSnippet = cand.snippet, sourceType = cand.provider
                                )
                                db.observationDao().upsert(obs)
                                existingObs.add(obs)
                            }
                        }
                        CandidateKind.EXPENSE -> {
                            val total = MoneyParser.toCents(cand.amountYuan) ?: return@withTransaction "费用金额未填全，点这里定位 ›"
                            val exp = ExpenseEntity(
                                memberId = freshMemberId, encounterId = freshEncId, documentId = freshDoc.id,
                                expenseDate = dateMillis, totalAmountCents = total,
                                selfPayAmountCents = MoneyParser.toCents(cand.selfPayYuan),
                                insurancePaidAmountCents = MoneyParser.toCents(cand.insurancePaidYuan), sourceType = cand.provider
                            )
                            if (existingExp.none { it.totalAmountCents == total }) {
                                db.expenseDao().upsert(exp)
                                existingExp.add(exp)
                            }
                        }
                        CandidateKind.CONDITION_LINK -> {
                            val name = cand.name?.trim().orEmpty()
                            if (name.isNotEmpty()) {
                                val pos = allConds.indexOfFirst { it.name.equals(name, ignoreCase = true) }
                                val existing = if (pos >= 0) allConds[pos] else ConditionEntity(name = name)
                                val updated = existing.copy(
                                    documentIds = (existing.documentIds + freshDoc.id).distinct(),
                                    encounterIds = if (freshEncId != null) (existing.encounterIds + freshEncId).distinct() else existing.encounterIds
                                )
                                db.conditionDao().upsert(updated)
                                if (pos >= 0) allConds[pos] = updated else allConds.add(updated)
                            }
                        }
                        CandidateKind.MEDICATION -> {
                            if (freshMemberId == null) return@withTransaction "请先选择家庭成员"
                            if (cand.name.isNullOrBlank()) return@withTransaction "药品名称未填全，点这里定位 ›"
                            val name = cand.name!!.trim()
                            if (existingMed.none { it.drugName == name && (it.dosage ?: "") == (cand.dosage ?: "") }) {
                                val med = MedicationEntity(
                                    memberId = freshMemberId, encounterId = freshEncId, documentId = freshDoc.id,
                                    drugName = name, dosage = cand.dosage, frequency = cand.frequency,
                                    durationText = cand.durationText, startDate = dateMillis, sourceSnippet = cand.snippet
                                )
                                db.medicationDao().upsert(med)
                                existingMed.add(med)
                            }
                        }
                        CandidateKind.ACTION_ITEM, CandidateKind.UNKNOWN -> Unit
                    }
                    confirmed.add(idx)
                }
                val dateLabel = dateMillis?.let { formatDate(it) } ?: "未定日期"
                db.documentDao().updateConfirmState(
                    docId = docId,
                    candidatesJson = encodeCandidates(candidates),
                    confirmedIndices = confirmed.sorted(),
                    documentType = kind?.raw ?: freshDoc.documentType,
                    documentDate = dateMillis,
                    hospital = hospital,
                    title = listOfNotNull(dateLabel, kind?.label).joinToString(" · ")
                )
                null
            }
            txError
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            e.message ?: "保存未完成，已撤回修改"
        }
    }

    suspend fun addManualCandidate(docId: String, kind: CandidateKind): List<ParsedCandidate>? = withContext(Dispatchers.IO) {
        db.withTransaction<List<ParsedCandidate>?> {
            val doc = db.documentDao().byId(docId) ?: return@withTransaction null
            val fresh = when (kind) {
                CandidateKind.OBSERVATION -> ParsedCandidate(kind = kind, provider = "manual_add", name = "", valueText = "")
                CandidateKind.MEDICATION -> ParsedCandidate(kind = kind, provider = "manual_add", name = "")
                CandidateKind.EXPENSE -> ParsedCandidate(kind = kind, provider = "manual_add", amountYuan = "")
                CandidateKind.CONDITION_LINK -> ParsedCandidate(kind = kind, provider = "manual_add", name = "")
                CandidateKind.DOCUMENT_TYPE -> ParsedCandidate(kind = kind, provider = "manual_add", documentType = doc.documentType ?: DocumentKind.OTHER.raw)
                CandidateKind.DATE -> ParsedCandidate(kind = kind, provider = "manual_add", dateString = todayIso())
                CandidateKind.HOSPITAL -> ParsedCandidate(kind = kind, provider = "manual_add", hospital = doc.hospital ?: "")
                CandidateKind.ACTION_ITEM, CandidateKind.UNKNOWN -> ParsedCandidate(kind = kind, provider = "manual_add", name = "")
            }
            val list = decodeCandidates(doc) + fresh
            db.documentDao().updateManualCandidateJson(docId, encodeCandidates(list))
            list
        }
    }

    suspend fun updateDocumentKind(docId: String, kind: DocumentKind) = withContext(Dispatchers.IO) {
        db.withTransaction {
            val doc = db.documentDao().byId(docId) ?: return@withTransaction
            val dateLabel = doc.documentDate?.let { formatDate(it) } ?: "未定日期"
            db.documentDao().updatePickedKind(docId, kind.raw, "$dateLabel · ${kind.label}")
        }
    }

    enum class AttachStatus { ADDED, ALREADY_IN_TARGET, FAILED }

    data class AttachToken(
        val tokenId: String = UUID.randomUUID().toString(),
        val memberId: String,
        val encounterId: String,
        val addedDocIds: List<String>,
        val newConditionIds: List<String> = emptyList(),
        val createdEncounter: Boolean = false
    )

    data class AttachResult(
        val status: AttachStatus,
        val memberId: String,
        val encounterId: String,
        val addedDocIds: List<String> = emptyList(),
        val alreadyDocIds: List<String> = emptyList(),
        val token: AttachToken? = null,
        val message: String
    ) {
        val isSuccess: Boolean get() = status == AttachStatus.ADDED && addedDocIds.isNotEmpty()
    }

    private class AttachAbortException(message: String) : Exception(message)

    suspend fun attachDocuments(memberId: String, encounterId: String, docIds: List<String>): AttachResult =
        withContext(Dispatchers.IO) {
            try {
                db.withTransaction {
                    attachDocumentsTx(memberId, encounterId, docIds, createdEncounter = false)
                }
            } catch (e: AttachAbortException) {
                AttachResult(AttachStatus.FAILED, memberId, encounterId, message = e.message ?: "添加失败，已撤回本次操作")
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                AttachResult(AttachStatus.FAILED, memberId, encounterId, message = "添加未完成，已撤回本次更改：${e.message ?: "请稍后重试"}")
            }
        }

    private suspend fun attachDocumentsTx(
        memberId: String, encounterId: String, docIds: List<String>, createdEncounter: Boolean
    ): AttachResult {
        val ids = docIds.distinct()
        if (ids.isEmpty()) throw AttachAbortException("请先选择要添加的文件")
        val target = db.encounterDao().byId(encounterId)
            ?: throw AttachAbortException("目标就诊已不存在，未添加任何文件")
        if (target.memberId != memberId) throw AttachAbortException("目标就诊不属于该家庭成员，未添加任何文件")

        val already = ArrayList<String>()
        val toAdd = ArrayList<String>()
        val expectedOldEnc = HashMap<String, String?>()
        for (id in ids) {
            val doc = db.documentDao().byId(id) ?: throw AttachAbortException("部分文件已不存在，未添加任何文件，请刷新后重选")
            if (doc.memberId != memberId) throw AttachAbortException("部分文件不属于该家庭成员，未添加任何文件")
            val oldEncId = doc.encounterId
            expectedOldEnc[id] = oldEncId
            when {
                oldEncId == encounterId -> already.add(id)
                // 仅当原就诊在库中真实存在时才算「已归其他就诊」；悬挂失效引用按未归档安全重挂
                oldEncId != null && db.encounterDao().byId(oldEncId) != null ->
                    throw AttachAbortException("部分文件已归入其他就诊，不会自动移动；请刷新后重选")
                else -> toAdd.add(id)
            }
        }
        if (toAdd.isEmpty()) {
            return AttachResult(
                AttachStatus.ALREADY_IN_TARGET, memberId, encounterId,
                addedDocIds = emptyList(), alreadyDocIds = already,
                message = if (already.size == 1) "该文件已在本次就诊" else "所选 ${already.size} 份文件已在本次就诊"
            )
        }

        val addedSet = toAdd.toSet()
        for (id in toAdd) {
            if (db.documentDao().attachDocIfExpected(id, memberId, expectedOldEnc[id], encounterId) != 1) {
                throw AttachAbortException("文件归属刚刚发生变化，已撤回本次添加")
            }
            db.observationDao().forDocument(id).forEach { o ->
                if (o.encounterId == null) db.observationDao().upsert(o.copy(encounterId = encounterId))
            }
            db.expenseDao().forDocument(id).forEach { x ->
                if (x.encounterId == null) db.expenseDao().upsert(x.copy(encounterId = encounterId, memberId = x.memberId ?: memberId))
            }
            db.medicationDao().forDocument(id).forEach { m ->
                if (m.encounterId == null) db.medicationDao().upsert(m.copy(encounterId = encounterId))
            }
        }
        val newCondIds = ArrayList<String>()
        for (cond in db.conditionDao().all()) {
            if (cond.documentIds.any { it in addedSet } && encounterId !in cond.encounterIds) {
                db.conditionDao().upsert(cond.copy(encounterIds = (cond.encounterIds + encounterId).distinct()))
                newCondIds.add(cond.id)
            }
        }
        val token = AttachToken(
            memberId = memberId, encounterId = encounterId,
            addedDocIds = toAdd, newConditionIds = newCondIds, createdEncounter = createdEncounter
        )
        return AttachResult(
            AttachStatus.ADDED, memberId, encounterId,
            addedDocIds = toAdd, alreadyDocIds = already, token = token,
            message = "已添加 ${toAdd.size} 份文件" + if (already.isNotEmpty()) "（另 ${already.size} 份已在本次就诊）" else ""
        )
    }

    /** 新建就诊并关联：同一 Room 事务完成；关联校验失败时新建分组一并回滚 */
    suspend fun createAndAttach(
        memberId: String, docIds: List<String>, dateMillis: Long?, hospital: String?,
        department: String?, encounterType: String, diagnosis: String?, summary: String? = null
    ): AttachResult = withContext(Dispatchers.IO) {
        try {
            db.withTransaction {
                if (db.memberDao().byId(memberId) == null) throw AttachAbortException("目标家庭成员已不存在，请重新选择归属")
                val enc = EncounterEntity(
                    memberId = memberId,
                    encounterDate = dateMillis ?: com.cdcloud.medarchive.core.backup.CalendarDates.todayUtcMillis(),
                    hospital = hospital?.trim()?.ifEmpty { null },
                    department = department?.trim()?.ifEmpty { null },
                    encounterType = encounterType,
                    diagnosisText = diagnosis?.trim()?.ifEmpty { null },
                    summaryText = summary?.trim()?.ifEmpty { null },
                    sourceType = "manual"
                )
                db.encounterDao().upsert(enc)
                attachDocumentsTx(memberId, enc.id, docIds, createdEncounter = true)
            }
        } catch (e: AttachAbortException) {
            AttachResult(AttachStatus.FAILED, memberId, "", message = e.message ?: "新建并添加失败")
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            AttachResult(AttachStatus.FAILED, memberId, "", message = "新建并添加未完成，已撤回：${e.message ?: "请稍后重试"}")
        }
    }

    /**
     * 撤销某次 attach：只解除该 token 新增且当前仍属于该就诊的关联；
     * 已改放其他就诊、原件删除、手录记录与其他来源支撑的标签均保留。
     */
    suspend fun undoAttach(token: AttachToken): String = withContext(Dispatchers.IO) {
        db.withTransaction {
            val detachedIds = LinkedHashSet<String>()
            for (id in token.addedDocIds.distinct()) {
                if (db.documentDao().detachFromEncounter(id, token.memberId, token.encounterId) == 1) {
                    detachedIds.add(id)
                }
            }
            for (id in detachedIds) {
                db.observationDao().forDocument(id).forEach { o ->
                    if (o.encounterId == token.encounterId) db.observationDao().upsert(o.copy(encounterId = null))
                }
                db.expenseDao().forDocument(id).forEach { x ->
                    if (x.encounterId == token.encounterId) db.expenseDao().upsert(x.copy(encounterId = null))
                }
                db.medicationDao().forDocument(id).forEach { m ->
                    if (m.encounterId == token.encounterId) db.medicationDao().upsert(m.copy(encounterId = null))
                }
            }
            if (detachedIds.isNotEmpty() && token.newConditionIds.isNotEmpty()) {
                val remainingInEnc = db.documentDao().all()
                    .filter { it.encounterId == token.encounterId }
                    .map { it.id }.toSet()
                for (cid in token.newConditionIds.distinct()) {
                    val cond = db.conditionDao().all().firstOrNull { it.id == cid } ?: continue
                    if (token.encounterId !in cond.encounterIds) continue
                    if (cond.documentIds.isEmpty()) continue // 来源不明确的手动标签保留
                    val stillSupported = cond.documentIds.any { it in remainingInEnc }
                    if (!stillSupported) {
                        db.conditionDao().upsert(cond.copy(encounterIds = cond.encounterIds - token.encounterId))
                    }
                }
            }
            val suffix = if (token.createdEncounter) "；新建的就诊分组仍保留，可手动删除" else ""
            when {
                detachedIds.isNotEmpty() -> "已撤销，${detachedIds.size} 份文件退回待整理（原件与指标保留）$suffix"
                token.createdEncounter -> "文件已不在该就诊；新建的就诊分组仍保留$suffix"
                else -> "这些文件当前不在该就诊，无需撤销"
            }
        }
    }

    /** 从本次就诊移出：退回待整理并解除派生记录的本次就诊归属，保留原件与手动维护的疾病标签 */
    suspend fun moveOutFromEncounter(memberId: String, encounterId: String, docIds: List<String>): Int =
        withContext(Dispatchers.IO) {
            db.withTransaction {
                val moved = LinkedHashSet<String>()
                for (id in docIds.distinct()) {
                    if (db.documentDao().detachFromEncounter(id, memberId, encounterId) == 1) moved.add(id)
                }
                for (id in moved) {
                    db.observationDao().forDocument(id).forEach { o ->
                        if (o.encounterId == encounterId) db.observationDao().upsert(o.copy(encounterId = null))
                    }
                    db.expenseDao().forDocument(id).forEach { x ->
                        if (x.encounterId == encounterId) db.expenseDao().upsert(x.copy(encounterId = null))
                    }
                    db.medicationDao().forDocument(id).forEach { m ->
                        if (m.encounterId == encounterId) db.medicationDao().upsert(m.copy(encounterId = null))
                    }
                }
                moved.size
            }
        }

    suspend fun organizeDocuments(
        docIds: List<String>, memberId: String, dateMillis: Long?, hospital: String?, diagnosis: String?,
        existingEncounterId: String? = null, encounterType: String = "outpatient"
    ): EncounterEntity? = withContext(Dispatchers.IO) {
        val docsToOrganize = docIds.mapNotNull { db.documentDao().byId(it) }
        for (doc in docsToOrganize) {
            require(doc.memberId == null || doc.memberId == memberId) { "单据归属成员不一致，已停止归档" }
        }
        val enc = if (existingEncounterId != null) {
            val existing = db.encounterDao().byId(existingEncounterId) ?: return@withContext null
            require(existing.memberId == memberId) { "目标看病记录不属于当前成员" }
            existing
        } else {
            EncounterEntity(
                memberId = memberId, encounterDate = dateMillis,
                hospital = hospital?.ifBlank { null }, diagnosisText = diagnosis?.ifBlank { null },
                encounterType = encounterType, sourceType = "scan"
            ).also { db.encounterDao().upsert(it) }
        }
        val conds = db.conditionDao().all()
        for (doc in docsToOrganize) {
            val id = doc.id
            db.documentDao().update(doc.copy(encounterId = enc.id, memberId = memberId))
            db.observationDao().forDocument(id).forEach { db.observationDao().upsert(it.copy(encounterId = enc.id, memberId = memberId)) }
            db.expenseDao().forDocument(id).forEach { db.expenseDao().upsert(it.copy(encounterId = enc.id, memberId = memberId)) }
            db.medicationDao().forDocument(id).forEach { db.medicationDao().upsert(it.copy(encounterId = enc.id, memberId = memberId)) }
            conds.filter { id in it.documentIds }.forEach { c ->
                db.conditionDao().upsert(c.copy(encounterIds = (c.encounterIds + enc.id).distinct()))
            }
        }
        if (existingEncounterId == null) {
            for (cond in conds) {
                if (cond.documentIds.any { it in docIds }) {
                    db.conditionDao().upsert(cond.copy(encounterIds = (cond.encounterIds + enc.id).distinct()))
                }
            }
        }
        enc
    }

    suspend fun deleteDocument(docId: String) = withContext(Dispatchers.IO) {
        val doc = db.documentDao().byId(docId) ?: return@withContext
        File(docsDir, doc.storedFileName).delete()
        db.documentDao().delete(doc)
    }

    suspend fun countMemberData(memberId: String): Triple<Int, Int, Int> = withContext(Dispatchers.IO) {
        val docs = db.documentDao().forMember(memberId).size
        val encs = db.encounterDao().forMember(memberId).size
        val obs = db.observationDao().forMember(memberId).size
        Triple(docs, encs, obs)
    }

    suspend fun updateMember(id: String, displayName: String, birthYear: Int?, notes: String?) = withContext(Dispatchers.IO) {
        val existing = db.memberDao().byId(id) ?: throw IllegalArgumentException("成员不存在")
        val name = displayName.trim()
        require(name.isNotEmpty()) { "称呼不能为空" }
        require(birthYear == null || birthYear in 1900..2100) { "出生年份需在 1900–2100 之间" }
        db.memberDao().upsert(existing.copy(displayName = name, birthYear = birthYear, notes = notes?.trim()?.ifEmpty { null }))
    }

    suspend fun updateEncounter(
        id: String, dateMillis: Long?, hospital: String, department: String,
        encounterType: String, diagnosis: String, summary: String
    ) = withContext(Dispatchers.IO) {
        val existing = db.encounterDao().byId(id) ?: throw IllegalArgumentException("看病记录不存在")
        require(encounterType in listOf("outpatient", "emergency", "inpatient", "exam", "checkup")) { "无效的就诊类型" }
        db.encounterDao().upsert(
            existing.copy(
                encounterDate = dateMillis,
                hospital = hospital.trim().ifEmpty { null },
                department = department.trim().ifEmpty { null },
                encounterType = encounterType,
                diagnosisText = diagnosis.trim().ifEmpty { null },
                summaryText = summary.trim().ifEmpty { null }
            )
        )
    }

    /**
     * 删除一次看病记录：默认保留用户原件与临床数据——原单据退回待整理，关联指标/用药/费用解除就诊关联，
     * 绝不因删错一个分组而连带删掉病历照片；疾病标签同步移除该就诊引用。
     */
    suspend fun deleteEncounterKeepingData(id: String) = withContext(Dispatchers.IO) {
        val existing = db.encounterDao().byId(id) ?: return@withContext
        db.withTransaction {
            for (doc in db.documentDao().all().filter { it.encounterId == id }) {
                db.documentDao().update(doc.copy(encounterId = null))
            }
            for (obs in db.observationDao().all().filter { it.encounterId == id }) {
                db.observationDao().upsert(obs.copy(encounterId = null))
            }
            for (med in db.medicationDao().all().filter { it.encounterId == id }) {
                db.medicationDao().upsert(med.copy(encounterId = null))
            }
            for (exp in db.expenseDao().all().filter { it.encounterId == id }) {
                db.expenseDao().upsert(exp.copy(encounterId = null))
            }
            for (c in db.conditionDao().all().filter { id in it.encounterIds }) {
                db.conditionDao().upsert(c.copy(encounterIds = c.encounterIds - id))
            }
            db.encounterDao().delete(existing)
        }
    }

    suspend fun updateObservation(
        id: String, value: String, unit: String, low: String, high: String,
        observedAtMillis: Long, encounterId: String?
    ) = withContext(Dispatchers.IO) {
        val existing = db.observationDao().byId(id) ?: throw IllegalArgumentException("指标记录不存在")
        val parsed = ObservationValueParser.validated(value, low, high)
        if (encounterId != null) {
            val enc = db.encounterDao().byId(encounterId)
            require(enc != null && enc.memberId == existing.memberId) { "就诊记录不存在或不属于当前成员" }
        }
        db.observationDao().upsert(
            existing.copy(
                valueNumeric = parsed.numeric, valueText = parsed.text,
                unit = unit.trim().ifEmpty { null }, referenceLow = parsed.low, referenceHigh = parsed.high,
                observedAt = observedAtMillis, encounterId = encounterId
            )
        )
    }

    suspend fun deleteObservation(id: String) = withContext(Dispatchers.IO) {
        db.observationDao().byId(id)?.let { db.observationDao().delete(it) }
    }

    suspend fun updateExpense(
        id: String, totalCents: Long?, selfPayCents: Long?, insuranceCents: Long?,
        reimbursedCents: Long?, reimbursementStatus: String, expenseDateMillis: Long?
    ) = withContext(Dispatchers.IO) {
        val existing = db.expenseDao().byId(id) ?: throw IllegalArgumentException("费用记录不存在")
        for (amt in listOfNotNull(totalCents, selfPayCents, insuranceCents, reimbursedCents)) {
            require(amt >= 0 && amt <= 100_000_000_000L) { "金额超出有效范围" }
        }
        require(reimbursementStatus in listOf("not_required", "pending", "partial", "reimbursed")) { "无效的报销状态" }
        db.expenseDao().upsert(
            existing.copy(
                totalAmountCents = totalCents, selfPayAmountCents = selfPayCents,
                insurancePaidAmountCents = insuranceCents, reimbursedAmountCents = reimbursedCents,
                reimbursementStatus = reimbursementStatus, expenseDate = expenseDateMillis
            )
        )
    }

    suspend fun deleteExpense(id: String) = withContext(Dispatchers.IO) {
        db.expenseDao().byId(id)?.let { db.expenseDao().delete(it) }
    }

    suspend fun updateMedication(
        id: String, drugName: String, dosage: String, frequency: String, durationText: String, startDateMillis: Long?
    ) = withContext(Dispatchers.IO) {
        val existing = db.medicationDao().byId(id) ?: throw IllegalArgumentException("用药记录不存在")
        require(drugName.trim().isNotEmpty()) { "药品名称不能为空" }
        db.medicationDao().upsert(
            existing.copy(
                drugName = drugName.trim(), dosage = dosage.trim().ifEmpty { null },
                frequency = frequency.trim().ifEmpty { null }, durationText = durationText.trim().ifEmpty { null },
                startDate = startDateMillis
            )
        )
    }

    suspend fun deleteMedication(id: String) = withContext(Dispatchers.IO) {
        db.medicationDao().byId(id)?.let { db.medicationDao().delete(it) }
    }

    /**
     * 与上一张合并：先校验两份单据归属与全部输入文件可读性，使用 PDFBox 原生合并（保留电子 PDF 文字层），
     * 输出后重新打开核对总页数一致，提交事务成功后才清理旧文件；任一失败两份原单据与关联保持原样。
     */
    suspend fun mergeDocument(sourceId: String, targetId: String): DocumentEntity? = withContext(Dispatchers.IO) {
        if (sourceId == targetId) return@withContext null
        val source = db.documentDao().byId(sourceId) ?: return@withContext null
        val target = db.documentDao().byId(targetId) ?: return@withContext null
        if (source.memberId != target.memberId || source.encounterId != target.encounterId) {
            throw IllegalArgumentException("只能合并属于同一位家人、同一次看病的单据")
        }
        val targetFile = originalFile(target)
        val sourceFile = originalFile(source)
        val mergedBytes = combineToPdfPreservingNative(listOf(targetFile, sourceFile))
        val newSha = BackupArchiveCodec.sha256Hex(mergedBytes)

        val tText = target.ocrText?.trim().orEmpty()
        val sText = source.ocrText?.trim().orEmpty()
        val mergedText = when {
            tText.isEmpty() -> sText
            sText.isEmpty() -> tText
            else -> "$tText\n\n$sText"
        }
        val cm = CandidateMerger.merge(
            decodeCandidates(target), target.confirmedIndices, target.rejectedIndices,
            decodeCandidates(source), source.confirmedIndices, source.rejectedIndices
        )

        val newStored = "${UUID.randomUUID()}.pdf"
        val staged = File(docsDir, ".$newStored.tmp")
        staged.writeBytes(mergedBytes)
        var committed = false
        try {
            db.withTransaction {
                for (obs in db.observationDao().forDocument(sourceId)) db.observationDao().upsert(obs.copy(documentId = targetId))
                for (exp in db.expenseDao().forDocument(sourceId)) db.expenseDao().upsert(exp.copy(documentId = targetId))
                for (med in db.medicationDao().forDocument(sourceId)) db.medicationDao().upsert(med.copy(documentId = targetId))
                db.documentDao().delete(source)
                db.documentDao().update(
                    target.copy(
                        storedFileName = newStored, sha256 = newSha, mimeType = "application/pdf",
                        originalFilename = "合并单据.pdf", ocrText = mergedText,
                        isReady = target.isReady || source.isReady,
                        candidatesJson = encodeCandidates(cm.candidates),
                        confirmedIndices = cm.confirmedIndices, rejectedIndices = cm.rejectedIndices
                    )
                )
                val finalFile = File(docsDir, newStored)
                if (!staged.renameTo(finalFile)) {
                    staged.copyTo(finalFile, overwrite = true)
                    staged.delete()
                }
                if (!finalFile.exists() || BackupArchiveCodec.sha256Hex(finalFile.readBytes()) != newSha) {
                    error("合并文件落盘校验失败")
                }
                committed = true
            }
        } finally {
            if (!committed) {
                staged.delete()
                File(docsDir, newStored).delete()
            }
        }
        if (sourceFile.exists()) sourceFile.delete()
        if (targetFile.exists() && targetFile.name != newStored) targetFile.delete()
        db.documentDao().byId(targetId)
    }

    private fun combineToPdfPreservingNative(files: List<File>): ByteArray {
        PDFBoxResourceLoader.init(context.applicationContext)
        var expectedPages = 0
        // 1. 先逐个校验全部输入可读并统计预期页数，任一损坏立即中止，不生成半成品
        for (file in files) {
            require(file.exists() && file.canRead()) { "原件缺失，无法合并：${file.name}" }
            if (file.extension.lowercase() == "pdf") {
                PDDocument.load(file).use { doc ->
                    require(!doc.isEncrypted) { "加密 PDF 请先解锁后再合并" }
                    require(doc.numberOfPages > 0) { "PDF 没有页面：${file.name}" }
                    expectedPages += doc.numberOfPages
                }
            } else {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(file.absolutePath, bounds)
                require(bounds.outWidth > 0 && bounds.outHeight > 0) { "图片已损坏，无法合并：${file.name}" }
                expectedPages += 1
            }
        }

        // 2. PDF 直接原生拼接保留文字层；图片作为新页追加。
        // 注意：源 PDDocument 必须保持打开直到 out.save() 写完，否则 PDFBox 写流时会抛 COSStream has been closed。
        val out = PDDocument()
        val openSources = ArrayList<PDDocument>()
        try {
            for (file in files) {
                if (file.extension.lowercase() == "pdf") {
                    val src = PDDocument.load(file)
                    openSources.add(src)
                    for (page in src.pages) out.addPage(page)
                } else {
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(file.absolutePath, bounds)
                    var sample = 1
                    while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= 2400) sample *= 2
                    val bmp = BitmapFactory.decodeFile(file.absolutePath, BitmapFactory.Options().apply { inSampleSize = sample })
                        ?: error("图片解码失败：${file.name}")
                    try {
                        val page = PDPage(PDRectangle(bmp.width.toFloat(), bmp.height.toFloat()))
                        out.addPage(page)
                        val image = LosslessFactory.createFromImage(out, bmp)
                        PDPageContentStream(out, page).use { stream ->
                            stream.drawImage(image, 0f, 0f, bmp.width.toFloat(), bmp.height.toFloat())
                        }
                    } finally {
                        bmp.recycle()
                    }
                }
            }
            val bos = ByteArrayOutputStream()
            out.save(bos)
            val bytes = bos.toByteArray()
            // 3. 重新打开输出文件核对总页数与每页可读性
            PDDocument.load(bytes).use { verify ->
                check(verify.numberOfPages == expectedPages) { "合并后页数（${verify.numberOfPages}）与预期（$expectedPages）不一致" }
                for (i in 0 until verify.numberOfPages) {
                    verify.getPage(i).contents.use { it.readBytes() }
                }
            }
            return bytes
        } finally {
            out.close()
            openSources.forEach { runCatching { it.close() } }
        }
    }

    suspend fun findOrCreateIndicator(rawName: String): IndicatorEntity {
        val seed = MedicalTextParser.matchIndicatorSeed(null, rawName)
        val name = seed?.canonical ?: rawName.trim()
        val all = db.indicatorDao().all()
        all.firstOrNull { it.canonicalName.equals(name, ignoreCase = true) }?.let { return it }
        val created = IndicatorEntity(
            categoryName = seed?.category ?: "未分类", canonicalName = name,
            aliases = seed?.aliases ?: emptyList(), commonUnits = seed?.units ?: emptyList(), loinc = seed?.loinc
        )
        db.indicatorDao().upsert(created)
        return created
    }

    suspend fun loadDemoIfNeeded(): MemberEntity = withContext(Dispatchers.IO) {
        db.memberDao().all().firstOrNull { it.isDemo }?.let { return@withContext it }
        ensureSeedIndicators()
        val m = MemberEntity(displayName = "妈妈(演示)", birthYear = 1958, notes = "虚构演示数据", isDemo = true)
        db.memberDao().upsert(m)
        val hba1c = findOrCreateIndicator("糖化血红蛋白")
        val glu = findOrCreateIndicator("空腹血糖")
        val cr = findOrCreateIndicator("肌酐")
        val tc = findOrCreateIndicator("总胆固醇")
        val ldl = findOrCreateIndicator("低密度脂蛋白胆固醇")
        val tg = findOrCreateIndicator("甘油三酯")
        val ua = findOrCreateIndicator("尿酸")

        suspend fun addVisit(date: String, hospital: String, dept: String, type: String, diag: String?, summary: String): EncounterEntity {
            val e = EncounterEntity(
                memberId = m.id, encounterDate = parseIsoMillis(date), hospital = hospital, department = dept,
                encounterType = type, diagnosisText = diag, summaryText = summary
            )
            db.encounterDao().upsert(e)
            return e
        }
        suspend fun addObs(enc: EncounterEntity, ind: IndicatorEntity, date: String, v: Double, unit: String, lo: Double?, hi: Double?) {
            db.observationDao().upsert(
                ObservationEntity(
                    memberId = m.id, encounterId = enc.id, indicatorId = ind.id,
                    observedAt = com.cdcloud.medarchive.core.backup.CalendarDates.isoToLocalStartMillis(date)!!,
                    valueNumeric = v, unit = unit, referenceLow = lo, referenceHigh = hi, hospitalOrLab = enc.hospital
                )
            )
        }
        val v1 = addVisit("2026-05-12", "虚构市协和第一医院", "内分泌科", "outpatient", "2型糖尿病; 高血压2级", "体检发现血糖偏高，首次来内分泌科就诊。")
        val v2 = addVisit("2026-08-15", "虚构市协和第一医院", "内分泌科", "outpatient", "2型糖尿病", "规律服药 3 个月，空腹血糖较初诊下降。")
        val v3 = addVisit("2026-11-20", "虚构市协和第一医院", "内分泌科", "outpatient", "2型糖尿病; 高血压2级", "规律服药，3 个月后复查糖化血红蛋白。")
        for ((enc, d, a1c, g, c) in listOf(
            listOf(v1, "2026-05-12", 8.4, 9.6, 70.2),
            listOf(v2, "2026-08-15", 8.1, 9.1, 69.4),
            listOf(v3, "2026-11-20", 7.4, 7.9, 68.5)
        )) {
            @Suppress("UNCHECKED_CAST")
            val date = d as String
            addObs(enc as EncounterEntity, hba1c, date, a1c as Double, "%", 4.0, 6.0)
            addObs(enc, glu, date, g as Double, "mmol/L", 3.9, 6.1)
            addObs(enc, cr, date, c as Double, "umol/L", 41.0, 81.0)
        }
        db.expenseDao().upsert(ExpenseEntity(memberId = m.id, encounterId = v3.id, expenseDate = v3.encounterDate, totalAmountCents = 48650, selfPayAmountCents = 17450, insurancePaidAmountCents = 31200, reimbursedAmountCents = 8000, reimbursementStatus = "reimbursed"))

        val c1 = addVisit("2025-11-18", "虚构市美年健康体检中心", "健康管理中心", "checkup", "高脂血症", "总胆固醇、低密度脂蛋白偏高，建议控制饮食并加强运动。")
        val c2 = addVisit("2026-11-15", "虚构市美年健康体检中心", "健康管理中心", "checkup", null, "血脂较前明显改善，已恢复至参考范围；尿酸轻度偏高，注意多饮水。")
        for ((ind, pv, cv, lo, hi, u) in listOf(
            CheckupRow(tc, 6.20, 4.85, 2.8, 5.2, "mmol/L"),
            CheckupRow(ldl, 3.95, 3.12, null, 3.4, "mmol/L"),
            CheckupRow(tg, 1.65, 1.52, 0.45, 1.70, "mmol/L"),
            CheckupRow(ua, 308.0, 428.0, 155.0, 357.0, "umol/L")
        )) {
            addObs(c1, ind, "2025-11-18", pv, u, lo, hi)
            addObs(c2, ind, "2026-11-15", cv, u, lo, hi)
        }
        db.conditionDao().upsert(ConditionEntity(name = "2型糖尿病", encounterIds = listOf(v1.id, v2.id, v3.id)))
        db.conditionDao().upsert(ConditionEntity(name = "高血压", encounterIds = listOf(v1.id, v3.id)))
        m
    }

    private data class CheckupRow(val ind: IndicatorEntity, val pv: Double, val cv: Double, val lo: Double?, val hi: Double?, val unit: String)

    suspend fun exportBackup(password: String): ByteArray = withContext(Dispatchers.IO) {
        ensureSeedIndicators()
        val originals = LinkedHashMap<String, ByteArray>()
        val problems = ArrayList<String>()
        val allDocs = db.documentDao().all()
        val docDtos = allDocs.mapNotNull { d ->
            val path = OriginalPathResolver.canonicalExportPath(d.storedFileName)
            val file = File(docsDir, d.storedFileName)
            if (!file.exists() || !file.canRead()) {
                problems.add("${d.title}（原件缺失）")
                return@mapNotNull null
            }
            val bytes = runCatching { file.readBytes() }.getOrElse {
                problems.add("${d.title}（原件无法读取）")
                return@mapNotNull null
            }
            if (d.sha256.isNotEmpty() && BackupArchiveCodec.sha256Hex(bytes) != d.sha256) {
                problems.add("${d.title}（原件内容已变更）")
                return@mapNotNull null
            }
            originals[path] = bytes
            DocumentDTO(
                id = d.id, memberId = d.memberId, encounterId = d.encounterId, title = d.title,
                documentType = d.documentType, documentDate = d.documentDate?.let { formatDate(it) }, hospital = d.hospital,
                archiveFile = path, originalFilename = d.originalFilename, mimeType = d.mimeType, sha256 = d.sha256,
                ocrText = d.ocrText, ocrEngine = d.ocrEngine, isReady = d.isReady,
                candidates = decodeCandidates(d), confirmedIndices = d.confirmedIndices, rejectedIndices = d.rejectedIndices,
                createdAt = isoInstant(d.createdAt)
            )
        }
        if (problems.isNotEmpty()) {
            val shown = problems.take(5).joinToString("；")
            val more = if (problems.size > 5) " 等 ${problems.size} 份单据" else ""
            throw BackupArchiveCodec.BackupException("已中止导出，以下单据原件异常：$shown$more")
        }
        val backup = PortableBackup(
            createdAt = isoInstant(System.currentTimeMillis()),
            members = db.memberDao().all().map { MemberDTO(it.id, it.displayName, it.birthYear, it.notes, isoInstant(it.createdAt)) },
            encounters = db.encounterDao().all().map {
                EncounterDTO(it.id, it.memberId, it.encounterDate?.let { d -> formatDate(d) }, it.hospital, it.department, it.encounterType, it.diagnosisText, it.summaryText, it.sourceType, isoInstant(it.createdAt))
            },
            documents = docDtos,
            conditions = db.conditionDao().all().map { ConditionDTO(it.id, it.name, it.aliases, it.isActive, it.encounterIds, it.documentIds) },
            indicators = db.indicatorDao().all().map { IndicatorDTO(it.id, it.categoryName, it.canonicalName, it.aliases, it.commonUnits, it.loinc, it.isActive) },
            observations = db.observationDao().all().map {
                ObservationDTO(it.id, it.memberId, it.encounterId, it.indicatorId, it.documentId, isoInstant(it.observedAt), it.valueNumeric, it.valueText, it.unit, it.referenceLow, it.referenceHigh, it.referenceText, it.hospitalOrLab, it.sourceSnippet, it.sourceType, it.isConfirmed)
            },
            expenses = db.expenseDao().all().map {
                ExpenseDTO(it.id, it.encounterId, it.documentId, it.expenseDate?.let { d -> formatDate(d) }, it.totalAmountCents, it.selfPayAmountCents, it.insurancePaidAmountCents, it.reimbursedAmountCents, it.reimbursementStatus, it.notes, it.sourceType, it.isConfirmed)
            },
            medications = db.medicationDao().all().map {
                MedicationDTO(it.id, it.memberId, it.encounterId, it.documentId, it.drugName, it.dosage, it.frequency, it.durationText, it.startDate?.let { d -> formatDate(d) }, it.isActive, it.notes, it.sourceSnippet, it.sourceType, it.isConfirmed)
            }
        )
        val payload = json.encodeToString(PortableBackup.serializer(), backup).toByteArray()
        BackupArchiveCodec.encode(payload, originals, password, "0.2.60", backup.createdAt)
    }

    data class ImportSummary(val importedDocs: Int, val warnings: List<String>)

    /**
     * 幂等备份恢复：所有外部 ID 经 BackupIdMapper 确定性映射，已存在的成员/就诊/单据/指标/费用/用药直接跳过，
     * 同一备份包重复导入不会翻倍；数据库写入包裹在单一 Room 事务中，失败不产生半截数据。
     */
    suspend fun importBackup(archive: ByteArray, password: String): ImportSummary = withContext(Dispatchers.IO) {
        ensureSeedIndicators()
        val opened = BackupArchiveCodec.decode(archive, password)
        val backup = json.decodeFromString<PortableBackup>(opened.payload.decodeToString())
        if (backup.format != "lma-portable-v1") {
            throw BackupArchiveCodec.BackupException("不支持的备份包格式版本：${backup.format}")
        }
        // P0：在读取原件或接触数据库前，先校验所有实体的规范化 ID 唯一性，拒绝重复 ID 覆盖原件映射
        val idPolicy = com.cdcloud.medarchive.core.backup.BackupImportPolicy
        idPolicy.requireUniqueNormalizedIds("成员", backup.members.map { it.id })
        idPolicy.requireUniqueNormalizedIds("看病记录", backup.encounters.map { it.id })
        idPolicy.requireUniqueNormalizedIds("单据", backup.documents.map { it.id })
        idPolicy.requireUniqueNormalizedIds("疾病标签", backup.conditions.map { it.id })
        idPolicy.requireUniqueNormalizedIds("指标定义", backup.indicators.map { it.id })
        idPolicy.requireUniqueNormalizedIds("指标记录", backup.observations.map { it.id })
        idPolicy.requireUniqueNormalizedIds("费用记录", backup.expenses.map { it.id })
        idPolicy.requireUniqueNormalizedIds("用药记录", backup.medications.map { it.id })

        // 1. 在接触数据库与正式目录前，逐件校验原件存在性、多路径一致性与 SHA-256，并汇总所有受影响单据
        val verifiedOriginals = HashMap<String, ByteArray>()
        val originalProblems = ArrayList<String>()
        for (d in backup.documents) {
            runCatching {
                OriginalPathResolver.verifyOriginalBytes(d.title, d.archiveFile, d.sha256, opened.files)
            }.onSuccess { verifiedOriginals[d.id] = it }
                .onFailure { originalProblems.add(it.message ?: d.title) }
        }
        if (originalProblems.isNotEmpty()) {
            val shown = originalProblems.take(5).joinToString("；")
            val more = if (originalProblems.size > 5) " 等 ${originalProblems.size} 处问题" else ""
            throw BackupArchiveCodec.BackupException("$shown$more。未导入任何档案。")
        }

        // 2. 先写入临时暂存目录，提交前验证落盘，失败时清理暂存与新增文件
        val stageDir = File(context.cacheDir, "lma_import_${UUID.randomUUID()}")
        stageDir.mkdirs()
        val movedFiles = ArrayList<File>()
        val versionWarnings = ArrayList<String>()
        var importedDocs = 0
        try {
            db.withTransaction {
                // R2/R7：两轮 1:1 成员配对——先预留全部稳定 UUID 精确命中，再按「同名 + 出生年不冲突 + 共享原件 SHA」配对
                val initialMembers = db.memberDao().all()
                val initialDocs = db.documentDao().all()
                val localHashesByMember = HashMap<String, MutableSet<String>>()
                for (doc in initialDocs) {
                    if (doc.sha256.isNotEmpty() && doc.memberId != null) {
                        localHashesByMember.getOrPut(doc.memberId!!) { HashSet() }.add(doc.sha256)
                    }
                }
                val backupHashesByStableMember = HashMap<String, MutableSet<String>>()
                for (doc in backup.documents) {
                    if (doc.sha256.isNotEmpty() && doc.memberId != null) {
                        val sid = BackupIdMapper.stableUuid(doc.memberId!!)
                        backupHashesByStableMember.getOrPut(sid) { HashSet() }.add(doc.sha256)
                    }
                }
                val memberMap = com.cdcloud.medarchive.core.backup.BackupImportPolicy.pairMembersOneToOne(
                    initialLocalMembers = initialMembers.map {
                        com.cdcloud.medarchive.core.backup.BackupImportPolicy.LocalMemberInfo(
                            it.id, it.displayName, it.birthYear, localHashesByMember[it.id] ?: emptySet()
                        )
                    },
                    backupMembers = backup.members.map {
                        val sid = BackupIdMapper.stableUuid(it.id)
                        com.cdcloud.medarchive.core.backup.BackupImportPolicy.BackupMemberInfo(
                            it.id, sid, it.displayName, it.birthYear, backupHashesByStableMember[sid] ?: emptySet()
                        )
                    }
                )
                for (m in backup.members) {
                    val localId = memberMap[m.id] ?: continue
                    val existing = initialMembers.firstOrNull { it.id == localId }
                    if (existing != null) {
                        if ((existing.birthYear == null && m.birthYear != null) ||
                            (existing.notes.isNullOrBlank() && !m.notes.isNullOrBlank())) {
                            db.memberDao().upsert(
                                existing.copy(
                                    birthYear = existing.birthYear ?: m.birthYear,
                                    notes = if (existing.notes.isNullOrBlank()) m.notes else existing.notes
                                )
                            )
                        }
                    } else {
                        db.memberDao().upsert(
                            MemberEntity(localId, m.displayName, m.birthYear, m.notes, isDemo = false, createdAt = parseAnyMillis(m.createdAt))
                        )
                    }
                }

                val encMap = HashMap<String, String>()
                val encMemberMap = HashMap<String, String>()
                val encOwnerById = HashMap<String, String>()
                for (e in backup.encounters) {
                    val mid = memberMap[e.memberId] ?: continue
                    val id = BackupIdMapper.stableUuid(e.id)
                    val existingEnc = db.encounterDao().byId(id)
                    if (existingEnc != null && existingEnc.memberId != mid) {
                        throw BackupArchiveCodec.BackupException("看病记录「${e.hospital ?: e.encounterDate ?: id}」与本机另一位家人的记录冲突，已停止导入")
                    }
                    encMap[e.id] = id
                    encMemberMap[e.id] = mid
                    encOwnerById[id] = mid
                    if (existingEnc == null) {
                        db.encounterDao().upsert(
                            EncounterEntity(id, mid, e.encounterDate?.let { parseCalendarMillis(it) }, e.hospital, e.department, e.encounterType, e.diagnosisText, e.summaryText, e.sourceType, parseAnyMillis(e.createdAt))
                        )
                    }
                }

                val docMap = HashMap<String, String>()
                val docMemberMap = HashMap<String, String>()
                val docOwnerById = HashMap<String, String>()
                suspend fun reuseExistingDoc(existing: DocumentEntity, d: DocumentDTO, mid: String?, eid: String?) {
                    val encOwner = eid?.let { encOwnerById[it] }
                    val action = com.cdcloud.medarchive.core.backup.BackupImportPolicy.resolveExistingDocument(
                        existing.memberId, existing.encounterId, mid, eid, encOwner, d.title
                    )
                    val newMid = if (existing.memberId == null) mid else existing.memberId
                    val newEid = if (action == com.cdcloud.medarchive.core.backup.BackupImportPolicy.ExistingDocAction.LINK_ENCOUNTER ||
                        action == com.cdcloud.medarchive.core.backup.BackupImportPolicy.ExistingDocAction.CLAIM_AND_LINK) eid else existing.encounterId
                    if (newMid != existing.memberId || newEid != existing.encounterId) {
                        db.documentDao().update(existing.copy(memberId = newMid, encounterId = newEid))
                        if (newEid != null && existing.encounterId == null) {
                            db.observationDao().forDocument(existing.id).forEach { o ->
                                if (o.encounterId == null) db.observationDao().upsert(o.copy(encounterId = newEid))
                            }
                            db.expenseDao().forDocument(existing.id).forEach { x ->
                                db.expenseDao().upsert(x.copy(encounterId = newEid, memberId = x.memberId ?: newMid))
                            }
                            db.medicationDao().forDocument(existing.id).forEach { m ->
                                if (m.encounterId == null) db.medicationDao().upsert(m.copy(encounterId = newEid))
                            }
                        } else if (newMid != null && existing.memberId == null) {
                            db.expenseDao().forDocument(existing.id).forEach { x ->
                                if (x.memberId == null) db.expenseDao().upsert(x.copy(memberId = newMid))
                            }
                        }
                    }
                    docMap[d.id] = existing.id
                    (existing.memberId ?: mid)?.let {
                        docMemberMap[d.id] = it
                        docOwnerById[existing.id] = it
                    }
                }
                for (d in backup.documents) {
                    val mid = d.memberId?.let { memberMap[it] }
                    val eid = d.encounterId?.let { encMap[it] }
                    val existing = if (d.sha256.isNotEmpty()) db.documentDao().bySha(d.sha256) else null
                    if (existing != null) {
                        reuseExistingDoc(existing, d, mid, eid)
                        continue
                    }
                    var id = BackupIdMapper.stableUuid(d.id)
                    val byIdDoc = db.documentDao().byId(id)
                    if (byIdDoc != null) {
                        if (com.cdcloud.medarchive.core.backup.BackupImportPolicy.resolveSameIdDocument(byIdDoc.sha256, d.sha256) ==
                            com.cdcloud.medarchive.core.backup.BackupImportPolicy.SameIdDocResolution.REUSE_EXISTING) {
                            reuseExistingDoc(byIdDoc, d, mid, eid)
                            continue
                        }
                        // R6：同 ID 但内容摘要不同（例如一端做了多页合并）：保留本机原件，把备份中的新版另存为新单据并提示
                        if (byIdDoc.memberId != null && mid != null && byIdDoc.memberId != mid) {
                            throw BackupArchiveCodec.BackupException("单据「${d.title}」归属冲突，已停止导入")
                        }
                        id = com.cdcloud.medarchive.core.backup.BackupImportPolicy.versionedDocumentUuid(d.id, d.sha256)
                        val existingVersion = db.documentDao().byId(id)
                        if (existingVersion != null) {
                            reuseExistingDoc(existingVersion, d, mid, eid)
                            continue
                        }
                        versionWarnings.add("「${d.title}」与本机已有版本内容不同，已保留本机原件并另存新版")
                    }
                    if (eid != null && mid != null && encOwnerById[eid] != null && encOwnerById[eid] != mid) {
                        throw BackupArchiveCodec.BackupException("单据「${d.title}」关联的看病记录属于另一位家人，已停止导入")
                    }
                    val bytes = verifiedOriginals[d.id]
                        ?: throw BackupArchiveCodec.BackupException("备份缺少原始单据：${d.title}")
                    val stored = "${UUID.randomUUID()}.${if (d.mimeType == "application/pdf") "pdf" else "jpg"}"
                    val staged = File(stageDir, stored)
                    staged.writeBytes(bytes)
                    val finalFile = File(docsDir, stored)
                    if (!staged.renameTo(finalFile)) {
                        try {
                            staged.copyTo(finalFile, overwrite = true)
                            staged.delete()
                        } catch (copyError: Exception) {
                            finalFile.delete()
                            throw copyError
                        }
                    }
                    movedFiles.add(finalFile)
                    if (!finalFile.exists() || BackupArchiveCodec.sha256Hex(finalFile.readBytes()) != BackupArchiveCodec.sha256Hex(bytes)) {
                        throw BackupArchiveCodec.BackupException("原件写入校验失败：${d.title}")
                    }
                    docMap[d.id] = id
                    mid?.let {
                        docMemberMap[d.id] = it
                        docOwnerById[id] = it
                    }
                    val filtered = d.candidates?.let {
                        CandidateListCodec.filterAndRemap(it, d.confirmedIndices, d.rejectedIndices)
                    }
                    db.documentDao().upsert(
                        DocumentEntity(
                            id = id, memberId = mid, encounterId = eid,
                            title = d.title, documentType = d.documentType, documentDate = d.documentDate?.let { parseCalendarMillis(it) },
                            hospital = d.hospital, storedFileName = stored, originalFilename = d.originalFilename, mimeType = d.mimeType,
                            sha256 = d.sha256, ocrText = d.ocrText, ocrEngine = d.ocrEngine, isReady = d.isReady,
                            candidatesJson = filtered?.let { encodeCandidates(it.candidates) },
                            confirmedIndices = filtered?.confirmedIndices ?: d.confirmedIndices,
                            rejectedIndices = filtered?.rejectedIndices ?: d.rejectedIndices, createdAt = parseAnyMillis(d.createdAt)
                        )
                    )
                    importedDocs++
                }

                val indMap = HashMap<String, String>()
                val existingInds = db.indicatorDao().all().toMutableList()
                for (ind in backup.indicators) {
                    val id = BackupIdMapper.stableUuid(ind.id)
                    val existing = existingInds.firstOrNull { it.id == id }
                        ?: existingInds.firstOrNull { it.canonicalName.equals(ind.canonicalName, ignoreCase = true) }
                    if (existing != null) {
                        indMap[ind.id] = existing.id
                    } else {
                        val entity = IndicatorEntity(id, ind.categoryName, ind.canonicalName, ind.aliases, ind.commonUnits, ind.loinc, ind.isActive)
                        db.indicatorDao().upsert(entity)
                        existingInds.add(entity)
                        indMap[ind.id] = id
                    }
                }

                // R3：优先按稳定 ID 判重；跨库内容一对一配对时纳入成员、就诊、单据、完整检测时间（精确到秒）与业务字段
                val obsMatcher = com.cdcloud.medarchive.core.backup.BackupImportPolicy.OneToOneMatcher(
                    db.observationDao().all().map {
                        com.cdcloud.medarchive.core.backup.BackupImportPolicy.observationFingerprint(
                            it.memberId, it.indicatorId, it.valueNumeric, it.valueText, it.unit,
                            it.observedAt / 1000, it.documentId, it.encounterId
                        )
                    }
                )
                val expMatcher = com.cdcloud.medarchive.core.backup.BackupImportPolicy.OneToOneMatcher(
                    db.expenseDao().all().map {
                        com.cdcloud.medarchive.core.backup.BackupImportPolicy.expenseFingerprint(
                            it.encounterId, it.documentId, it.totalAmountCents, it.selfPayAmountCents, it.insurancePaidAmountCents, it.expenseDate
                        )
                    }
                )
                val medMatcher = com.cdcloud.medarchive.core.backup.BackupImportPolicy.OneToOneMatcher(
                    db.medicationDao().all().map {
                        com.cdcloud.medarchive.core.backup.BackupImportPolicy.medicationFingerprint(
                            it.memberId, it.drugName, it.dosage, it.frequency, it.startDate, it.documentId, it.encounterId
                        )
                    }
                )

                for (o in backup.observations) {
                    val obsMillis = com.cdcloud.medarchive.core.backup.PortableTimeParser.parseToEpochMillis(o.observedAt)
                        ?: throw BackupArchiveCodec.BackupException("备份中的指标检测时间无效：${o.observedAt}")
                    val mid = memberMap[o.memberId] ?: continue
                    val iid = indMap[o.indicatorId] ?: continue
                    val encId = o.encounterId?.let { encMap[it] }
                    val docId = o.documentId?.let { docMap[it] }
                    com.cdcloud.medarchive.core.backup.BackupImportPolicy.requireConsistentOwnership(
                        "指标记录", mid, encId?.let { encOwnerById[it] }, docId?.let { docOwnerById[it] }
                    )
                    val id = BackupIdMapper.stableUuid(o.id)
                    if (db.observationDao().byId(id) != null) continue
                    val fp = com.cdcloud.medarchive.core.backup.BackupImportPolicy.observationFingerprint(
                        mid, iid, o.valueNumeric, o.valueText, o.unit, obsMillis / 1000, docId, encId
                    )
                    if (obsMatcher.consumeIfPaired(fp)) continue
                    db.observationDao().upsert(
                        ObservationEntity(id, mid, encId, iid, docId,
                            obsMillis, o.valueNumeric, o.valueText, o.unit, o.referenceLow, o.referenceHigh, o.referenceText,
                            o.hospitalOrLab, o.sourceSnippet, o.sourceType, o.isConfirmed)
                    )
                }

                for (e in backup.expenses) {
                    val expDateMillis = if (e.expenseDate.isNullOrBlank()) null else
                        com.cdcloud.medarchive.core.backup.PortableTimeParser.parseDateToEpochMillis(e.expenseDate)
                            ?: throw BackupArchiveCodec.BackupException("备份中的费用日期无效：${e.expenseDate}")
                    val id = BackupIdMapper.stableUuid(e.id)
                    if (db.expenseDao().byId(id) != null) continue
                    // 费用成员归属取关联就诊或单据的成员，绝不把 encounterId 错填进 memberId
                    val encId = e.encounterId?.let { encMap[it] }
                    val docId = e.documentId?.let { docMap[it] }
                    val encOwner = encId?.let { encOwnerById[it] }
                    val docOwner = docId?.let { docOwnerById[it] }
                    if (encOwner != null && docOwner != null && encOwner != docOwner) {
                        throw BackupArchiveCodec.BackupException("费用记录关联的看病与单据不属于同一位家人，已中止导入")
                    }
                    val mid = encOwner ?: docOwner ?: e.encounterId?.let { encMemberMap[it] } ?: e.documentId?.let { docMemberMap[it] }
                    val fp = com.cdcloud.medarchive.core.backup.BackupImportPolicy.expenseFingerprint(
                        encId, docId, e.totalAmountCents, e.selfPayAmountCents, e.insurancePaidAmountCents, expDateMillis
                    )
                    if (expMatcher.consumeIfPaired(fp)) continue
                    db.expenseDao().upsert(
                        ExpenseEntity(id, mid, encId, docId,
                            expDateMillis, e.totalAmountCents, e.selfPayAmountCents,
                            e.insurancePaidAmountCents, e.reimbursedAmountCents, e.reimbursementStatus, e.notes, e.sourceType, e.isConfirmed)
                    )
                }

                for (med in backup.medications) {
                    val startMillis = if (med.startDate.isNullOrBlank()) null else
                        com.cdcloud.medarchive.core.backup.PortableTimeParser.parseDateToEpochMillis(med.startDate)
                            ?: throw BackupArchiveCodec.BackupException("用药「${med.drugName}」的开始日期无效：${med.startDate}")
                    val mid = memberMap[med.memberId] ?: continue
                    val encId = med.encounterId?.let { encMap[it] }
                    val docId = med.documentId?.let { docMap[it] }
                    com.cdcloud.medarchive.core.backup.BackupImportPolicy.requireConsistentOwnership(
                        "用药「${med.drugName}」", mid, encId?.let { encOwnerById[it] }, docId?.let { docOwnerById[it] }
                    )
                    val id = BackupIdMapper.stableUuid(med.id)
                    if (db.medicationDao().byId(id) != null) continue
                    val fp = com.cdcloud.medarchive.core.backup.BackupImportPolicy.medicationFingerprint(
                        mid, med.drugName, med.dosage, med.frequency, startMillis, docId, encId
                    )
                    if (medMatcher.consumeIfPaired(fp)) continue
                    db.medicationDao().upsert(
                        MedicationEntity(id, mid, encId, docId,
                            med.drugName, med.dosage, med.frequency, med.durationText, startMillis, med.isActive,
                            med.notes, med.sourceSnippet, med.sourceType, med.isConfirmed)
                    )
                }

                for (c in backup.conditions) {
                    val all = db.conditionDao().all()
                    val existing = all.firstOrNull { it.name.equals(c.name, ignoreCase = true) } ?: ConditionEntity(name = c.name)
                    db.conditionDao().upsert(
                        existing.copy(
                            encounterIds = (existing.encounterIds + c.encounterIds.mapNotNull { encMap[it] }).distinct(),
                            documentIds = (existing.documentIds + c.documentIds.mapNotNull { docMap[it] }).distinct()
                        )
                    )
                }
            }
        } catch (e: Exception) {
            movedFiles.forEach { it.delete() }
            throw e
        } finally {
            stageDir.deleteRecursively()
        }
        ImportSummary(importedDocs, versionWarnings)
    }

    fun originalFile(doc: DocumentEntity): File = File(docsDir, doc.storedFileName)

    suspend fun replaceOriginalBytes(docId: String, bytes: ByteArray) = withContext(Dispatchers.IO) {
        val doc = db.documentDao().byId(docId) ?: return@withContext
        val stored = "${UUID.randomUUID()}.${if (doc.mimeType == "application/pdf") "pdf" else "jpg"}"
        val newFile = File(docsDir, stored)
        try {
            newFile.writeBytes(bytes)
            val old = originalFile(doc)
            db.documentDao().updateStoredFileAndSha(docId, stored, BackupArchiveCodec.sha256Hex(bytes))
            if (old.name != stored) old.delete()
        } catch (e: Exception) {
            newFile.delete()
            throw e
        }
    }

    companion object {
        fun todayIso(): String = LocalDate.now().toString()
        fun parseIsoMillis(iso: String): Long? =
            com.cdcloud.medarchive.core.backup.PortableTimeParser.parseDateToEpochMillis(iso)

        fun parseAnyMillis(raw: String): Long =
            com.cdcloud.medarchive.core.backup.PortableTimeParser.parseToEpochMillis(raw) ?: System.currentTimeMillis()

        /** 日历日期字段优先按 YYYY-MM-DD 字面量存为 UTC 零点，避免带时区后缀的日期字符串跨时区偏移一天 */
        fun parseCalendarMillis(raw: String): Long? =
            com.cdcloud.medarchive.core.backup.CalendarDates.parseIsoToUtcMillis(raw)
                ?: com.cdcloud.medarchive.core.backup.PortableTimeParser.parseToEpochMillis(raw)

        /** 日历日期字段（报告日/就诊日/费用日/用药开始日）：UTC 零点存储，按 UTC 还原，换时区不漂移 */
        fun formatDate(millis: Long): String =
            com.cdcloud.medarchive.core.backup.CalendarDates.formatUtcMillis(millis)

        /** 具体时刻字段（检测时间 observedAt、保存时间 createdAt）：按设备当前时区展示日期 */
        fun formatInstantDate(millis: Long): String =
            Instant.ofEpochMilli(millis).atZone(ZoneId.systemDefault()).toLocalDate().format(DateTimeFormatter.ISO_LOCAL_DATE)

        fun isoInstant(millis: Long): String = Instant.ofEpochMilli(millis).toString()
    }
}
