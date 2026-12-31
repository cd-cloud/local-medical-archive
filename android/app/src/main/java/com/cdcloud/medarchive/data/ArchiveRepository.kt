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
import com.cdcloud.medarchive.core.flow.BatchArchivePlanner
import com.cdcloud.medarchive.core.flow.DocumentMetaRules
import com.cdcloud.medarchive.core.backup.CalendarDates
import com.cdcloud.medarchive.core.flow.DraftSaveResult
import com.cdcloud.medarchive.core.flow.ReviewConflictPlan
import com.cdcloud.medarchive.core.flow.RecognitionMergeRules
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
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.time.*
import java.time.format.DateTimeFormatter
import java.util.UUID

class ArchiveRepository(
    private val context: Context,
    private val db: AppDatabase = AppDatabase.get(context)
) {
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
        encounterType: String, diagnosis: String, summary: String,
        encounterId: String = java.util.UUID.randomUUID().toString()
    ): EncounterEntity = db.withTransaction {
        // 同一份表单重试时返回已创建的记录，避免 REPLACE 覆盖后来补录的资料。
        db.encounterDao().byId(encounterId)?.let { existing ->
            require(existing.memberId == memberId) { "就诊归属已变化，请重新打开表单" }
            return@withTransaction existing
        }
        val enc = EncounterEntity(
            id = encounterId, memberId = memberId,
            encounterDate = dateMillis,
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

    suspend fun deleteMember(member: MemberEntity) {
        // 演示成员下若有用户导入的真实单据，禁止删成 memberId=null 的隐形无主记录；统一走退出演示迁入流程
        require(!member.isDemo) { "演示档案请使用「建我自己的档案（退出演示）」，其中导入的真实单据会保留迁入新档案" }
        deleteMemberInternal(member, keepDocs = false, targetMid = null)
    }

    private suspend fun deleteMemberInternal(member: MemberEntity, keepDocs: Boolean, targetMid: String?) = withContext(Dispatchers.IO) {
        require(!keepDocs || targetMid != null) { "迁入目标家人不能为空，拒绝把单据置成无主记录" }
        val filesToDelete = db.withTransaction {
            val docs = db.documentDao().forMember(member.id)
            val docIds = docs.map { it.id }.toSet()
            if (keepDocs) {
                for (doc in docs) {
                    db.documentDao().update(doc.copy(memberId = targetMid, encounterId = null))
                }
                for (docId in docIds) {
                    db.observationDao().reassignForDocument(docId, targetMid!!)
                    db.medicationDao().reassignForDocument(docId, targetMid!!)
                    db.expenseDao().reassignForDocument(docId, targetMid!!)
                }
            }
            db.observationDao().forMember(member.id).forEach { db.observationDao().delete(it) }
            db.medicationDao().all().filter { it.memberId == member.id }.forEach { db.medicationDao().delete(it) }
            db.expenseDao().all().filter { it.memberId == member.id }.forEach { db.expenseDao().delete(it) }
            val fileNames = ArrayList<String>()
            if (!keepDocs) {
                docs.forEach {
                    fileNames.add(it.storedFileName)
                    db.documentDao().delete(it)
                }
            }
            val encIDs = db.encounterDao().forMember(member.id).map { it.id }.toSet()
            db.encounterDao().forMember(member.id).forEach { db.encounterDao().delete(it) }
            db.conditionDao().all().forEach { c ->
                val remainingDocs = if (keepDocs) c.documentIds else c.documentIds - docIds
                val remainingEncs = c.encounterIds - encIDs
                if (remainingEncs.isEmpty() && remainingDocs.isEmpty()) {
                    db.conditionDao().upsert(c.copy(isActive = false))
                } else {
                    db.conditionDao().upsert(c.copy(encounterIds = remainingEncs, documentIds = remainingDocs))
                }
            }
            db.memberDao().delete(member)
            fileNames
        }
        // 数据库事务成功提交后再清理物理原件，避免中途失败留下「库里有行、磁盘无文件」的坏档
        for (name in filesToDelete) {
            val f = File(docsDir, name)
            if (f.exists() && !f.delete()) f.delete()
        }
    }

    private fun isDemoSeedEncounter(e: EncounterEntity): Boolean =
        e.sourceType == "demo_seed" || e.hospital == "虚构市协和第一医院" || e.hospital == "虚构市美年健康体检中心"

    suspend fun clearDemoAndCreateOwn(name: String, migrateDemoDocs: Boolean = true): Pair<MemberEntity, Int> = withContext(Dispatchers.IO) {
        val cleanName = name.trim()
        require(cleanName.isNotEmpty()) { "称呼不能为空" }
        db.withTransaction {
            val own = MemberEntity(displayName = cleanName, isDemo = false)
            db.memberDao().upsert(own)
            var migratedDocs = 0
            for (demo in db.memberDao().all().filter { it.isDemo }) {
                val encs = db.encounterDao().forMember(demo.id)
                val userEncs = encs.filterNot { isDemoSeedEncounter(it) }
                val seedEncIds = encs.filter { isDemoSeedEncounter(it) }.map { it.id }.toSet()
                val userEncIds = userEncs.map { it.id }.toSet()
                val docs = db.documentDao().forMember(demo.id)
                if (migrateDemoDocs) {
                    for (e in userEncs) db.encounterDao().upsert(e.copy(memberId = own.id))
                    for (doc in docs) {
                        db.documentDao().update(doc.copy(memberId = own.id, encounterId = null))
                        db.observationDao().reassignForDocument(doc.id, own.id)
                        db.medicationDao().reassignForDocument(doc.id, own.id)
                        db.expenseDao().reassignForDocument(doc.id, own.id)
                    }
                    migratedDocs += docs.size
                    for (o in db.observationDao().forMember(demo.id)) {
                        val isSeed = o.sourceType == "demo_seed" || o.encounterId in seedEncIds
                        if (isSeed) db.observationDao().delete(o)
                        else db.observationDao().upsert(o.copy(memberId = own.id, encounterId = o.encounterId?.takeIf { it in userEncIds }))
                    }
                    for (ex in db.expenseDao().all().filter { it.memberId == demo.id }) {
                        val isSeed = ex.sourceType == "demo_seed" || ex.encounterId in seedEncIds
                        if (isSeed) db.expenseDao().delete(ex)
                        else db.expenseDao().upsert(ex.copy(memberId = own.id, encounterId = ex.encounterId?.takeIf { it in userEncIds }))
                    }
                    for (m in db.medicationDao().all().filter { it.memberId == demo.id }) {
                        if (m.sourceType == "demo_seed") db.medicationDao().delete(m)
                        else db.medicationDao().upsert(m.copy(memberId = own.id, encounterId = m.encounterId?.takeIf { it in userEncIds }))
                    }
                } else {
                    for (o in db.observationDao().forMember(demo.id)) db.observationDao().delete(o)
                    for (m in db.medicationDao().all().filter { it.memberId == demo.id }) db.medicationDao().delete(m)
                    for (ex in db.expenseDao().all().filter { it.memberId == demo.id }) db.expenseDao().delete(ex)
                }
                val deletedEncIds = if (migrateDemoDocs) seedEncIds else encs.map { it.id }.toSet()
                for (e in encs.filter { it.id in deletedEncIds }) db.encounterDao().delete(e)
                db.conditionDao().all().forEach { c ->
                    val remEncs = c.encounterIds - deletedEncIds
                    if (remEncs.size != c.encounterIds.size) {
                        if (remEncs.isEmpty() && c.documentIds.isEmpty()) db.conditionDao().upsert(c.copy(isActive = false, encounterIds = emptyList()))
                        else db.conditionDao().upsert(c.copy(encounterIds = remEncs))
                    }
                }
                db.memberDao().delete(demo)
            }
            own to migratedDocs
        }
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
            val parsedKind = DocumentKind.fromRaw(cands.firstOrNull { it.kind == CandidateKind.DOCUMENT_TYPE }?.documentType)
            val parsedDateMillis = cands.firstOrNull { it.kind == CandidateKind.DATE }?.dateString?.let { parseIsoMillis(it) }
            val parsedHospital = cands.firstOrNull { it.kind == CandidateKind.HOSPITAL }?.hospital
            db.withTransaction {
                val doc = db.documentDao().byId(docId) ?: return@withTransaction
                val dec = CandidateListCodec.decode(doc.candidatesJson, doc.confirmedIndices, doc.rejectedIndices)
                val merged = RecognitionMergeRules.mergeCandidates(dec.candidates, dec.confirmedIndices, dec.rejectedIndices, cands)
                val finalTypeRaw = if (doc.userPickedType) doc.documentType else (doc.documentType ?: parsedKind?.raw)
                val finalKind = DocumentKind.fromRaw(finalTypeRaw)
                val userClearedDate = merged.candidates.any {
                    it.kind == CandidateKind.DATE && it.provider in setOf("user_picked", "user_cleared") && it.dateString.isNullOrBlank()
                }
                val userClearedHosp = merged.candidates.any {
                    it.kind == CandidateKind.HOSPITAL && it.provider in setOf("user_picked", "user_cleared") && it.hospital.isNullOrBlank()
                }
                val finalDateMillis = if (userClearedDate) null else (doc.documentDate ?: parsedDateMillis)
                val finalHospital = if (userClearedHosp) null else (doc.hospital ?: parsedHospital)
                val dateLabel = finalDateMillis?.let { formatDate(it) } ?: "日期待补"
                db.documentDao().updateRecognitionSuccess(
                    docId = docId, ocrText = text, engine = engine,
                    candidatesJson = encodeCandidates(merged.candidates),
                    confirmedIndices = merged.confirmedIndices, rejectedIndices = merged.rejectedIndices,
                    docType = finalTypeRaw,
                    dateMillis = finalDateMillis, hospital = finalHospital,
                    title = DocumentMetaRules.autoTitle(doc.title, dateLabel, finalKind?.label)
                )
            }
        } else {
            db.documentDao().updateRecognitionFailure(docId, "failed", error ?: "未识别到文字，可重试或手动补录")
        }
    }

    private val candidateWriteMutex = kotlinx.coroutines.sync.Mutex()
    private class ConfirmAbortException(message: String) : IllegalStateException(message)

    private fun mergeUnconfirmedDrafts(docCands: List<ParsedCandidate>, docConfirmed: List<Int>, incoming: List<ParsedCandidate>): List<ParsedCandidate>? {
        if (incoming.map { it.id } != docCands.map { it.id }) return null
        val confirmed = docConfirmed.toSet()
        return docCands.indices.map { i -> if (i in confirmed) docCands[i] else incoming[i] }
    }

    suspend fun setCandidateIgnored(docId: String, index: Int, ignored: Boolean, updatedCandidates: List<ParsedCandidate>) {
        candidateWriteMutex.withLock {
            withContext(Dispatchers.IO) {
                db.withTransaction {
                    val doc = db.documentDao().byId(docId) ?: return@withTransaction
                    val rejected = if (ignored) (doc.rejectedIndices + index).distinct().sorted() else doc.rejectedIndices - index
                    db.documentDao().updateCandidatesAndRejected(docId, encodeCandidates(updatedCandidates), rejected)
                }
            }
        }
    }

    private fun DocumentEntity.candidatesIndices(): IntRange = 0 until decodeCandidates(this).size

    suspend fun setCandidateIgnoredById(docId: String, candidateId: String, ignored: Boolean) {
        candidateWriteMutex.withLock {
            withContext(Dispatchers.IO) {
                db.withTransaction {
                    val doc = db.documentDao().byId(docId) ?: return@withTransaction
                    val idx = decodeCandidates(doc).indexOfFirst { it.id == candidateId }
                    if (idx < 0 || idx in doc.confirmedIndices) return@withTransaction
                    val rejected = if (ignored) (doc.rejectedIndices + idx).distinct().sorted() else doc.rejectedIndices - idx
                    db.documentDao().updateRejectedOnly(docId, rejected)
                }
            }
        }
    }

    suspend fun ignoreAllUnconfirmed(docId: String): List<Int> {
        return candidateWriteMutex.withLock {
            withContext(Dispatchers.IO) {
                db.withTransaction {
                    val doc = db.documentDao().byId(docId) ?: return@withTransaction emptyList()
                    val prev = doc.rejectedIndices
                    val confirmed = doc.confirmedIndices.toSet()
                    val ignored = (prev + doc.candidatesIndices().filter { it !in confirmed }).distinct().sorted()
                    db.documentDao().updateRejectedOnly(docId, ignored)
                    prev
                }
            }
        }
    }

    suspend fun restoreRejectedIndicesRaw(docId: String, prev: List<Int>) {
        candidateWriteMutex.withLock {
            withContext(Dispatchers.IO) {
                db.documentDao().updateRejectedOnly(docId, prev.distinct().sorted())
            }
        }
    }

    suspend fun saveDrafts(
        docId: String, updatedCandidates: List<ParsedCandidate>,
        baseline: List<ParsedCandidate>? = null,
        resolution: ReviewConflictPlan? = null
    ): DraftSaveResult {
        return candidateWriteMutex.withLock {
            withContext(Dispatchers.IO) {
                try {
                    db.withTransaction {
                        val doc = db.documentDao().byId(docId) ?: return@withTransaction DraftSaveResult.DocumentMissing(docId)
                        if (!doc.isReady && updatedCandidates.isEmpty()) {
                            return@withTransaction DraftSaveResult.Saved(written = false)
                        }
                        val stored = decodeCandidates(doc)
                        val confirmed = doc.confirmedIndices.toSet()
                        val rejected = doc.rejectedIndices.toSet()
                        fun changed() = DraftSaveResult.CandidatesChanged(stored, confirmed, rejected)
                        if (baseline != null && stored != baseline && stored != updatedCandidates) {
                            return@withTransaction changed()
                        }
                        val merged = if (resolution != null) {
                            // 选择期间若识别结果又变化了，重新展示冲突。手工项只允许追加，不移动下标。
                            if (stored != resolution.latest || confirmed != resolution.confirmed || rejected != resolution.rejected ||
                                updatedCandidates.take(stored.size).map { it.id } != stored.map { it.id } ||
                                updatedCandidates.drop(stored.size).any { it.provider != "manual_add" } ||
                                updatedCandidates.distinctBy { it.id }.size != updatedCandidates.size ||
                                (confirmed + rejected).any { stored.getOrNull(it) != updatedCandidates.getOrNull(it) }
                            ) return@withTransaction changed()
                            updatedCandidates
                        } else {
                            mergeUnconfirmedDrafts(stored, doc.confirmedIndices, updatedCandidates)
                                ?: return@withTransaction changed()
                        }
                        val rows = db.documentDao().updateCandidatesJson(docId, encodeCandidates(merged))
                        if (rows != 1) throw IllegalStateException("草稿写入行数异常：$rows")
                        DraftSaveResult.Saved(written = true)
                    }
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Exception) {
                    DraftSaveResult.WriteFailed(e.message ?: "草稿保存失败", e)
                }
            }
        }
    }

    suspend fun unfiledIdsAmong(ids: List<String>): List<String> = withContext(Dispatchers.IO) {
        if (ids.isEmpty()) emptyList() else ids.distinct().chunked(900).flatMap { db.documentDao().unfiledIdsAmong(it) }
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
    suspend fun confirmAll(docId: String, candidates: List<ParsedCandidate>): String? {
        return when (val r = executeConfirm(docId, candidates, strictIds = false)) {
            is DraftSaveResult.Saved -> null
            is DraftSaveResult.Invalid -> r.message
            is DraftSaveResult.WriteFailed -> r.message
            is DraftSaveResult.DocumentMissing -> "单据已被删除，无法确认"
            is DraftSaveResult.CandidatesChanged -> "识别候选刚有更新，请重新核对后确认"
        }
    }

    /** 核对页确认专用：在写入事务内要求候选 ID 集合与库内一致（允许纯重排），防止后台 OCR 增删后旧列表覆盖新候选 */
    suspend fun confirmReviewDrafts(
        docId: String, candidates: List<ParsedCandidate>, baseline: List<ParsedCandidate>? = null,
        expectedConfirmed: Set<String>? = null, expectedRejected: Set<String>? = null
    ): DraftSaveResult = executeConfirm(docId, candidates, true, baseline, expectedConfirmed, expectedRejected)

    private suspend fun executeConfirm(
        docId: String, candidates: List<ParsedCandidate>, strictIds: Boolean,
        baseline: List<ParsedCandidate>? = null, expectedConfirmed: Set<String>? = null, expectedRejected: Set<String>? = null
    ): DraftSaveResult {
        return candidateWriteMutex.withLock {
            withContext(Dispatchers.IO) {
                val order = listOf(CandidateKind.DOCUMENT_TYPE, CandidateKind.DATE, CandidateKind.HOSPITAL)
                try {
                    db.withTransaction {
                        val freshDoc = db.documentDao().byId(docId)
                        if (freshDoc == null) {
                            if (strictIds) return@withTransaction DraftSaveResult.DocumentMissing(docId)
                            throw ConfirmAbortException("单据已被删除，无法确认")
                        }
                        val storedTxCands = decodeCandidates(freshDoc)
                        // 按候选稳定 id 映射库内已确认/已忽略身份到传入列表位置：重排或局部合并绝不误确认已忽略项，也不丢已确认保护
                        val confirmedIds = freshDoc.confirmedIndices.mapNotNull { storedTxCands.getOrNull(it)?.id }.toSet()
                        val rejectedIds = freshDoc.rejectedIndices.mapNotNull { storedTxCands.getOrNull(it)?.id }.toSet()
                        if (strictIds && (storedTxCands.size != candidates.size ||
                                storedTxCands.map { it.id }.toSet() != candidates.map { it.id }.toSet() ||
                                (baseline != null && storedTxCands != baseline && storedTxCands != candidates) ||
                                (expectedConfirmed != null && expectedConfirmed != confirmedIds) ||
                                (expectedRejected != null && expectedRejected != rejectedIds))
                        ) {
                            return@withTransaction DraftSaveResult.CandidatesChanged(
                                storedTxCands, freshDoc.confirmedIndices.toSet(), freshDoc.rejectedIndices.toSet()
                            )
                        }
                        val freshMemberId = freshDoc.memberId
                        val freshEncId = freshDoc.encounterId
                        val confirmedTx = candidates.indices.filter { candidates[it].id in confirmedIds }.toMutableSet()
                        val rejectedTx = candidates.indices.filter { candidates[it].id in rejectedIds }.toSet()
                        val txPending = candidates.indices.filter {
                            it !in confirmedTx && it !in rejectedTx
                        }.sortedWith(compareBy({ order.indexOf(candidates[it].kind).let { i -> if (i < 0) 99 else i } }, { it }))

                        var dateMillis = freshDoc.documentDate
                        var hospital = freshDoc.hospital
                        var kind = DocumentKind.fromRaw(freshDoc.documentType)

                        for (idx in txPending) {
                            val cand = candidates[idx]
                            when (cand.kind) {
                                CandidateKind.DOCUMENT_TYPE -> Unit
                                CandidateKind.DATE -> {
                                    val ds = cand.dateString.orEmpty().trim()
                                    if (ds.isNotEmpty()) {
                                        val norm = DocumentMetaRules.normalizeIsoDateInput(ds)
                                            ?: throw ConfirmAbortException("日期格式不对（$ds），请按 2026-03-18 修改或清空，点这里定位 ›")
                                        dateMillis = parseIsoMillis(norm)
                                    } else if (cand.provider == "user_picked" || cand.provider == "user_cleared") {
                                        dateMillis = null
                                    }
                                }
                                CandidateKind.HOSPITAL -> Unit
                                CandidateKind.OBSERVATION -> {
                                    if (freshMemberId == null) throw ConfirmAbortException("请先选择家庭成员")
                                    if (dateMillis == null) throw ConfirmAbortException("请先补充报告/检测日期（在「日期」项里选择日期），避免指标误记成今天，点这里定位 ›")
                                    if (cand.valueNumeric == null && cand.valueText.isNullOrBlank()) throw ConfirmAbortException("「${cand.name ?: "指标"}」内容未填全，点这里定位 ›")
                                    val lo = cand.referenceLow
                                    val hi = cand.referenceHigh
                                    if (lo != null && hi != null && lo > hi) throw ConfirmAbortException("「${cand.name ?: "指标"}」参考范围反了，点这里定位 ›")
                                }
                                CandidateKind.EXPENSE -> if (MoneyParser.toCents(cand.amountYuan) == null) throw ConfirmAbortException("费用金额未填全，点这里定位 ›")
                                CandidateKind.MEDICATION -> {
                                    if (freshMemberId == null) throw ConfirmAbortException("请先选择家庭成员")
                                    if (cand.name.isNullOrBlank()) throw ConfirmAbortException("药品名称未填全，点这里定位 ›")
                                }
                                else -> Unit
                            }
                        }
                        val memberIdToWrite = freshMemberId ?: throw ConfirmAbortException("请先选择家庭成员")
                        val existingObs = db.observationDao().forDocument(docId).toMutableList()
                        val existingExp = db.expenseDao().forDocument(docId).toMutableList()
                        val existingMed = db.medicationDao().forDocument(docId).toMutableList()
                        val allConds = db.conditionDao().all().toMutableList()
                        val confirmedCondNames = LinkedHashSet<String>()

                        for (idx in txPending) {
                            val cand = candidates[idx]
                            when (cand.kind) {
                                CandidateKind.DOCUMENT_TYPE -> if (!freshDoc.userPickedType) DocumentKind.fromRaw(cand.documentType)?.let { kind = it }
                                CandidateKind.DATE -> Unit
                                CandidateKind.HOSPITAL -> hospital = cand.hospital?.trim()?.ifEmpty { null }
                                CandidateKind.OBSERVATION -> {
                                    val ind = findOrCreateIndicator(cand.name ?: "未命名指标")
                                    val dup = existingObs.firstOrNull {
                                        it.indicatorId == ind.id && it.valueNumeric == cand.valueNumeric &&
                                            it.valueText == cand.valueText && (it.unit ?: "") == (cand.unit ?: "")
                                    }
                                    val lo = cand.referenceLow
                                    val hi = cand.referenceHigh
                                    if (dup != null) {
                                        val updated = dup.copy(referenceLow = lo, referenceHigh = hi, referenceText = cand.referenceText)
                                        db.observationDao().upsert(updated)
                                        existingObs[existingObs.indexOf(dup)] = updated
                                    } else {
                                        val obsAt = dateMillis!!.let {
                                            com.cdcloud.medarchive.core.backup.CalendarDates.utcMillisToLocalDate(it)
                                                .atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli()
                                        }
                                        val obs = ObservationEntity(
                                            memberId = memberIdToWrite, encounterId = freshEncId, indicatorId = ind.id, documentId = freshDoc.id,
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
                                    val total = MoneyParser.toCents(cand.amountYuan)!!
                                    val exp = ExpenseEntity(
                                        memberId = memberIdToWrite, encounterId = freshEncId, documentId = freshDoc.id,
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
                                        confirmedCondNames.add(name)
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
                                    val name = cand.name!!.trim()
                                    if (existingMed.none { it.drugName == name && (it.dosage ?: "") == (cand.dosage ?: "") }) {
                                        val med = MedicationEntity(
                                            memberId = memberIdToWrite, encounterId = freshEncId, documentId = freshDoc.id,
                                            drugName = name, dosage = cand.dosage, frequency = cand.frequency,
                                            durationText = cand.durationText, startDate = dateMillis, sourceSnippet = cand.snippet
                                        )
                                        db.medicationDao().upsert(med)
                                        existingMed.add(med)
                                    }
                                }
                                CandidateKind.ACTION_ITEM, CandidateKind.UNKNOWN -> Unit
                            }
                            confirmedTx.add(idx)
                        }
                        if (confirmedCondNames.isNotEmpty() && freshEncId != null) {
                            val enc = db.encounterDao().byId(freshEncId)
                            if (enc != null) {
                                val existingDiag = enc.diagnosisText.orEmpty().split(";", "；").map { it.trim() }.filter { it.isNotEmpty() }.toMutableList()
                                var changed = false
                                for (n in confirmedCondNames) {
                                    if (existingDiag.none { it.equals(n, ignoreCase = true) }) { existingDiag.add(n); changed = true }
                                }
                                if (changed) db.encounterDao().upsert(enc.copy(diagnosisText = existingDiag.joinToString("；")))
                            }
                        }
                        val dateLabel = dateMillis?.let { formatDate(it) } ?: "日期待补"
                        val storedById = storedTxCands.associateBy { it.id }
                        val jsonCandidates = candidates.map { c -> if (c.id in confirmedIds) (storedById[c.id] ?: c) else c }
                        db.documentDao().updateConfirmFullState(
                            docId = docId,
                            candidatesJson = encodeCandidates(jsonCandidates),
                            confirmedIndices = confirmedTx.sorted(),
                            rejectedIndices = rejectedTx.sorted(),
                            documentType = kind?.raw,
                            documentDate = dateMillis,
                            hospital = hospital,
                            title = DocumentMetaRules.autoTitle(freshDoc.title, dateLabel, kind?.label)
                        )
                        DraftSaveResult.Saved(written = true)
                    }
                } catch (e: ConfirmAbortException) {
                    DraftSaveResult.Invalid(e.message ?: "本次未确认，已撤回修改")
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Exception) {
                    DraftSaveResult.WriteFailed(e.message ?: "保存未完成，已撤回修改", e)
                }
            }
        }
    }

    suspend fun addManualCandidate(docId: String, kind: CandidateKind, candidateId: String? = null): List<ParsedCandidate>? {
        return candidateWriteMutex.withLock {
            withContext(Dispatchers.IO) {
                db.withTransaction<List<ParsedCandidate>?> {
                    val doc = db.documentDao().byId(docId) ?: return@withTransaction null
                    val decoded = decodeCandidates(doc)
                    if (candidateId != null && decoded.any { it.id == candidateId }) return@withTransaction decoded
                    val fresh = when (kind) {
                        CandidateKind.OBSERVATION -> ParsedCandidate(kind = kind, provider = "manual_add", name = "", valueText = "")
                        CandidateKind.MEDICATION -> ParsedCandidate(kind = kind, provider = "manual_add", name = "")
                        CandidateKind.EXPENSE -> ParsedCandidate(kind = kind, provider = "manual_add", amountYuan = "")
                        CandidateKind.CONDITION_LINK -> ParsedCandidate(kind = kind, provider = "manual_add", name = "")
                        CandidateKind.DOCUMENT_TYPE -> ParsedCandidate(kind = kind, provider = "manual_add", documentType = doc.documentType ?: DocumentKind.OTHER.raw)
                        CandidateKind.DATE -> ParsedCandidate(kind = kind, provider = "manual_add", dateString = todayIso())
                        CandidateKind.HOSPITAL -> ParsedCandidate(kind = kind, provider = "manual_add", hospital = doc.hospital ?: "")
                        CandidateKind.ACTION_ITEM, CandidateKind.UNKNOWN -> ParsedCandidate(kind = kind, provider = "manual_add", name = "")
                    }.let { if (candidateId != null) it.copy(id = candidateId) else it }
                    val list = decoded + fresh
                    val rows = db.documentDao().updateManualCandidateJson(docId, encodeCandidates(list))
                    if (rows != 1) throw IllegalStateException("手录补录写入失败：$rows")
                    list
                }
            }
        }
    }

    suspend fun updateDocumentKind(docId: String, kind: DocumentKind?): Result<Unit> = candidateWriteMutex.withLock {
        withContext(Dispatchers.IO) {
            runCatching {
                db.withTransaction {
                    val doc = db.documentDao().byId(docId) ?: throw IllegalArgumentException("单据不存在或已删除")
                    val cands = decodeCandidates(doc).toMutableList()
                    val newConfirmed = doc.confirmedIndices.toMutableSet()
                    for (i in cands.indices) {
                        if (cands[i].kind == CandidateKind.DOCUMENT_TYPE) {
                            cands[i] = cands[i].copy(documentType = kind?.raw, provider = "user_picked")
                            newConfirmed.add(i)
                        }
                    }
                    val dateLabel = doc.documentDate?.let { formatDate(it) } ?: "日期待补"
                    db.documentDao().update(
                        doc.copy(
                            documentType = kind?.raw,
                            userPickedType = true,
                            title = DocumentMetaRules.autoTitle(doc.title, dateLabel, kind?.label),
                            candidatesJson = encodeCandidates(cands),
                            confirmedIndices = newConfirmed.sorted()
                        )
                    )
                }
            }
        }
    }

    /**
     * 轻量修改单据资料（名称/类型/报告日期/医院）：只写这 4 项主字段并同步对应元数据候选为已确认 user_picked；
     * 绝不确认或改写未核对指标/费用/用药候选，不动 originalFilename 与磁盘原件。
     */
    suspend fun updateDocumentMeta(
        docId: String,
        title: String,
        kind: DocumentKind?,
        dateMillis: Long?,
        hospital: String?
    ): Result<Unit> = candidateWriteMutex.withLock {
        withContext(Dispatchers.IO) {
            runCatching {
                val cleanTitle = title.trim()
                require(cleanTitle.isNotEmpty()) { "名称不能为空" }
                require(cleanTitle.length <= 60) { "名称不能超过 60 个字（当前 ${cleanTitle.length} 字）" }
                db.withTransaction {
                    val doc = db.documentDao().byId(docId) ?: throw IllegalArgumentException("单据不存在或已被删除")
                    val cands = decodeCandidates(doc).toMutableList()
                    val newConfirmed = doc.confirmedIndices.toMutableSet()
                    fun applyMeta(k: CandidateKind, transform: (ParsedCandidate) -> ParsedCandidate) {
                        for (i in cands.indices) {
                            if (cands[i].kind == k) {
                                cands[i] = transform(cands[i]).copy(provider = "user_picked")
                                newConfirmed.add(i)
                                break
                            }
                        }
                    }
                    applyMeta(CandidateKind.DOCUMENT_TYPE) { it.copy(documentType = kind?.raw) }
                    applyMeta(CandidateKind.DATE) { it.copy(dateString = dateMillis?.let { ms -> formatDate(ms) }) }
                    applyMeta(CandidateKind.HOSPITAL) { it.copy(hospital = hospital?.trim().orEmpty()) }
                    db.documentDao().update(
                        doc.copy(
                            title = cleanTitle,
                            documentType = kind?.raw,
                            userPickedType = true,
                            documentDate = dateMillis,
                            hospital = hospital?.trim()?.ifEmpty { null },
                            candidatesJson = encodeCandidates(cands),
                            confirmedIndices = newConfirmed.sorted()
                        )
                    )
                }
            }
        }
    }

    suspend fun renameDocument(docId: String, title: String): Result<Unit> = withContext(Dispatchers.IO) {
        runCatching {
            val cleanTitle = title.trim()
            require(cleanTitle.isNotEmpty()) { "名称不能为空" }
            require(cleanTitle.length <= 60) { "名称不能超过 60 个字（当前 ${cleanTitle.length} 字）" }
            val affected = db.documentDao().updateTitle(docId, cleanTitle)
            if (affected <= 0) throw IllegalArgumentException("单据不存在或已被删除")
        }
    }

    /** 把放错家人的单据连同原件与已确认指标一起转到目标家人待整理（移出原就诊，不改原文件名与物理内容） */
    suspend fun reassignDocumentMember(docId: String, targetMemberId: String): Result<String> = withContext(Dispatchers.IO) {
        runCatching {
            db.withTransaction {
                val target = db.memberDao().byId(targetMemberId) ?: throw IllegalArgumentException("目标家人不存在")
                require(!target.isDemo) { "不能转到演示档案中，请先建立正式家人档案" }
                val doc = db.documentDao().byId(docId) ?: throw IllegalArgumentException("单据不存在或已删除")
                require(doc.memberId != targetMemberId) { "这份单据已在「${target.displayName}」名下，无需转移" }
                val oldOwnerName = doc.memberId?.let { db.memberDao().byId(it)?.displayName } ?: "未分配"
                db.documentDao().update(doc.copy(memberId = targetMemberId, encounterId = null))
                db.observationDao().reassignForDocument(docId, targetMemberId)
                db.medicationDao().reassignForDocument(docId, targetMemberId)
                db.expenseDao().reassignForDocument(docId, targetMemberId)
                "已转到「${target.displayName}」待整理（从「$oldOwnerName」移出，原件与已确认指标一起转过去）"
            }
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
                    encounterDate = dateMillis,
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
    private suspend fun undoAttachTx(token: AttachToken): Int {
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
                if (cond.documentIds.isEmpty()) continue
                val stillSupported = cond.documentIds.any { it in remainingInEnc }
                if (!stillSupported) {
                    db.conditionDao().upsert(cond.copy(encounterIds = cond.encounterIds - token.encounterId))
                }
            }
        }
        return detachedIds.size
    }

    suspend fun undoAttach(token: AttachToken): String = withContext(Dispatchers.IO) {
        val detachedCount = db.withTransaction { undoAttachTx(token) }
        val suffix = if (token.createdEncounter) "；新建的就诊分组仍保留，可手动删除" else ""
        when {
            detachedCount > 0 -> "已撤销，${detachedCount} 份文件退回待整理（原件与指标保留）$suffix"
            token.createdEncounter -> "文件已不在该就诊；新建的就诊分组仍保留$suffix"
            else -> "这些文件当前不在该就诊，无需撤销"
        }
    }

    // ==================== A06：多组一次提交与精确整体撤销 ====================

    data class GroupArchiveRequest(
        val target: BatchArchivePlanner.TargetSpec,
        val docIds: List<String>
    )

    data class GroupUndoEntry(
        val encounterId: String,
        val addedDocIds: List<String>,
        val newConditionIds: List<String> = emptyList()
    )

    data class GroupAttachReceipt(
        val receiptId: String = UUID.randomUUID().toString(),
        val commitId: String,
        val batchId: String,
        val memberId: String,
        val groups: List<GroupUndoEntry>,
        val attachedCount: Int,
        val alreadyCount: Int,
        val leftInInboxCount: Int,
        val createdEncounterIds: List<String>
    )

    enum class GroupAttachStatus { COMMITTED, NO_CHANGE, EMPTY, FAILED, IN_FLIGHT }

    data class GroupAttachResult(
        val status: GroupAttachStatus,
        val memberId: String,
        val attachedCount: Int = 0,
        val leftInInboxCount: Int = 0,
        val createdEncounterCount: Int = 0,
        val alreadyCount: Int = 0,
        val receipt: GroupAttachReceipt? = null,
        val message: String
    )

    data class GroupUndoResult(
        val detachedCount: Int,
        val notDetachedCount: Int,
        val retainedNewEncounters: Boolean,
        val message: String
    )

    private class GroupArchiveAbortException(message: String) : Exception(message)
    private class RollbackEmptyGroupException : Exception()

    /** 仅测试故障注入使用；生产默认 null，不参与业务分支 */
    @Volatile internal var groupAttachFaultHookForTest: ((Int) -> Unit)? = null
    @Volatile internal var groupUndoFaultHookForTest: ((Int) -> Unit)? = null

    /**
     * 单次 Room 事务提交多组归档：重验成员、目标就诊、文件归属互斥，再按聚合目标建/选就诊并逐组关联。
     * 任一组失败（含并发改归属、目标失效、注入写失败）整笔回滚，连本批新建的空就诊也不残留。
     * 返回回执只记录本次实际新增的文件关联（已在目标就诊的不计入，撤销时不触碰）。
     */
    suspend fun attachGroupsAtomically(
        memberId: String,
        commitId: String,
        batchId: String,
        leftInInboxCount: Int,
        requests: List<GroupArchiveRequest>
    ): GroupAttachResult = withContext(Dispatchers.IO) {
        // 先按目标 key 聚合：同 NewGroup.key 或同 Existing 只对应一个目标就诊，保持首次出现顺序
        val mergedByKey = LinkedHashMap<String, Pair<BatchArchivePlanner.TargetSpec, MutableList<String>>>()
        for (req in requests) {
            if (req.target is BatchArchivePlanner.TargetSpec.Inbox) continue
            val key = BatchArchivePlanner.targetKey(req.target)
            val entry = mergedByKey.getOrPut(key) { Pair(req.target, ArrayList()) }
            for (id in req.docIds.distinct()) {
                if (id !in entry.second) entry.second.add(id)
            }
        }
        val allIds = mergedByKey.values.flatMap { it.second }
        if (allIds.isEmpty()) {
            return@withContext GroupAttachResult(
                GroupAttachStatus.EMPTY, memberId, leftInInboxCount = leftInInboxCount,
                message = "没有要归档到新就诊的文件"
            )
        }
        if (allIds.size != allIds.toSet().size) {
            return@withContext GroupAttachResult(
                GroupAttachStatus.FAILED, memberId, leftInInboxCount = leftInInboxCount,
                message = "同一文件被重复分配到多个目标，已取消本次归档"
            )
        }

        try {
            val outcome = db.withTransaction {
                if (db.memberDao().byId(memberId) == null) {
                    throw GroupArchiveAbortException("目标家庭成员已不存在，未写入任何更改")
                }
                val undoEntries = ArrayList<GroupUndoEntry>()
                val createdEncIds = ArrayList<String>()
                var alreadyCount = 0
                val groupsList = mergedByKey.entries.toList()

                for (idx in groupsList.indices) {
                    val (_, pair) = groupsList[idx]
                    val (target, ids) = pair
                    if (ids.isEmpty()) continue
                    groupAttachFaultHookForTest?.invoke(idx)

                    val targetEncId: String
                    val isNew: Boolean
                    when (target) {
                        is BatchArchivePlanner.TargetSpec.Existing -> {
                            val enc = db.encounterDao().byId(target.encounterId)
                                ?: throw GroupArchiveAbortException("目标就诊已不存在，整批未写入")
                            if (enc.memberId != memberId) {
                                throw GroupArchiveAbortException("目标就诊不属于该家庭成员，整批未写入")
                            }
                            targetEncId = enc.id
                            isNew = false
                        }
                        is BatchArchivePlanner.TargetSpec.NewGroup -> {
                            val enc = EncounterEntity(
                                memberId = memberId,
                                encounterDate = target.dateIso?.let { CalendarDates.parseIsoToUtcMillis(it) },
                                hospital = target.hospital?.trim()?.ifEmpty { null },
                                department = target.department?.trim()?.ifEmpty { null },
                                encounterType = target.encounterType.ifBlank { "outpatient" },
                                sourceType = "manual"
                            )
                            db.encounterDao().upsert(enc)
                            createdEncIds.add(enc.id)
                            targetEncId = enc.id
                            isNew = true
                        }
                        BatchArchivePlanner.TargetSpec.Inbox -> continue
                    }

                    val res = attachDocumentsTx(memberId, targetEncId, ids, createdEncounter = isNew)
                    alreadyCount += res.alreadyDocIds.size
                    val tok = res.token
                    if (res.status == AttachStatus.ADDED && tok != null && tok.addedDocIds.isNotEmpty()) {
                        undoEntries.add(GroupUndoEntry(tok.encounterId, tok.addedDocIds, tok.newConditionIds))
                    }
                }

                val attachedCount = undoEntries.sumOf { it.addedDocIds.size }
                if (attachedCount == 0) {
                    // 0 份新增关联时不允许留下空的新建就诊；回滚整笔并按状态返回
                    throw RollbackEmptyGroupException()
                }
                val receipt = GroupAttachReceipt(
                    commitId = commitId,
                    batchId = batchId,
                    memberId = memberId,
                    groups = undoEntries,
                    attachedCount = attachedCount,
                    alreadyCount = alreadyCount,
                    leftInInboxCount = leftInInboxCount,
                    createdEncounterIds = createdEncIds.distinct()
                )
                Pair(receipt, createdEncIds.distinct().size)
            }
            val (receipt, createdCount) = outcome
            GroupAttachResult(
                status = GroupAttachStatus.COMMITTED,
                memberId = memberId,
                attachedCount = receipt.attachedCount,
                leftInInboxCount = leftInInboxCount,
                createdEncounterCount = createdCount,
                alreadyCount = receipt.alreadyCount,
                receipt = receipt,
                message = if (leftInInboxCount > 0) "已添加 ${receipt.attachedCount} 份 · ${leftInInboxCount} 份待整理"
                          else "已添加 ${receipt.attachedCount} 份"
            )
        } catch (e: RollbackEmptyGroupException) {
            GroupAttachResult(
                GroupAttachStatus.NO_CHANGE, memberId, attachedCount = 0,
                leftInInboxCount = leftInInboxCount,
                message = "没有新添加的关联（所选文件可能已在目标就诊）"
            )
        } catch (e: GroupArchiveAbortException) {
            GroupAttachResult(
                GroupAttachStatus.FAILED, memberId, leftInInboxCount = leftInInboxCount,
                message = e.message ?: "归档未完成，已撤回全部更改"
            )
        } catch (e: AttachAbortException) {
            GroupAttachResult(
                GroupAttachStatus.FAILED, memberId, leftInInboxCount = leftInInboxCount,
                message = e.message ?: "归档未完成，已撤回全部更改"
            )
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            GroupAttachResult(
                GroupAttachStatus.FAILED, memberId, leftInInboxCount = leftInInboxCount,
                message = "归档未完成，已撤回本次全部更改：${e.message ?: "请稍后重试"}"
            )
        }
    }

    /**
     * 跨组一次事务整体撤销：只解除回执内本次新增且当前仍挂在对应目标就诊的关联。
     * 已手动转走/删除的文件跳过并计数提示；不删原件、不清指标确认状态、不删新建就诊；异常整笔回滚可重试。
     */
    suspend fun undoGroupAttach(receipt: GroupAttachReceipt): GroupUndoResult = withContext(Dispatchers.IO) {
        val detached = db.withTransaction {
            var count = 0
            val entries = receipt.groups.asReversed()
            for (idx in entries.indices) {
                groupUndoFaultHookForTest?.invoke(idx)
                val entry = entries[idx]
                count += undoAttachTx(
                    AttachToken(
                        memberId = receipt.memberId,
                        encounterId = entry.encounterId,
                        addedDocIds = entry.addedDocIds,
                        newConditionIds = entry.newConditionIds,
                        createdEncounter = entry.encounterId in receipt.createdEncounterIds
                    )
                )
            }
            count
        }
        val notDetached = (receipt.attachedCount - detached).coerceAtLeast(0)
        val retainedEnc = receipt.createdEncounterIds.isNotEmpty()
        val suffix = if (retainedEnc) "；新建的就诊分组仍保留，可手动删除" else ""
        val skippedNote = if (notDetached > 0) "，另 ${notDetached} 份已改放或未在目标就诊未动" else ""
        val msg = when {
            detached > 0 -> "已撤回 $detached 份文件到待整理（原件与已确认指标保留）$skippedNote$suffix"
            notDetached > 0 -> "文件均已改放或不在原目标就诊，未撤回任何文件$suffix"
            else -> "这批归档已撤销过，无需重复撤销$suffix"
        }
        GroupUndoResult(detached, notDetached, retainedEnc, msg)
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
        val storedName = db.withTransaction {
            val doc = db.documentDao().byId(docId) ?: return@withTransaction null
            db.observationDao().unlinkForDocument(docId)
            db.medicationDao().unlinkForDocument(docId)
            db.expenseDao().unlinkForDocument(docId)
            db.conditionDao().all().forEach { c ->
                if (docId in c.documentIds) {
                    val rem = c.documentIds - docId
                    db.conditionDao().upsert(c.copy(documentIds = rem, isActive = c.isActive && (rem.isNotEmpty() || c.encounterIds.isNotEmpty())))
                }
            }
            db.documentDao().delete(doc)
            doc.storedFileName
        }
        if (storedName != null) {
            val f = File(docsDir, storedName)
            if (f.exists() && !f.delete()) f.delete()
        }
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
        require(encounterType in ENCOUNTER_TYPES) { "无效的就诊类型" }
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
    suspend fun mergeDocument(sourceId: String, targetId: String): DocumentEntity? = candidateWriteMutex.withLock {
        withContext(Dispatchers.IO) {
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
                    val curSource = db.documentDao().byId(sourceId)
                        ?: throw IllegalStateException("源单据已变动或已被合并，本次合并未写入")
                    val curTarget = db.documentDao().byId(targetId)
                        ?: throw IllegalStateException("目标单据已变动，本次合并未写入")
                    if (curSource.storedFileName != source.storedFileName ||
                        curTarget.storedFileName != target.storedFileName ||
                        curSource.encounterId != target.encounterId ||
                        curTarget.encounterId != target.encounterId ||
                        curTarget.memberId != target.memberId
                    ) {
                        throw IllegalStateException("合并期间单据归属或原件已变动，本次合并未写入，请重试")
                    }
                    for (obs in db.observationDao().forDocument(sourceId)) db.observationDao().upsert(obs.copy(documentId = targetId))
                    for (exp in db.expenseDao().forDocument(sourceId)) db.expenseDao().upsert(exp.copy(documentId = targetId))
                    for (med in db.medicationDao().forDocument(sourceId)) db.medicationDao().upsert(med.copy(documentId = targetId))
                    db.documentDao().delete(curSource)
                    db.documentDao().update(
                        curTarget.copy(
                            storedFileName = newStored, sha256 = newSha, mimeType = "application/pdf",
                            originalFilename = "合并单据.pdf", ocrText = mergedText,
                            isReady = curTarget.isReady || curSource.isReady,
                            candidatesJson = encodeCandidates(cm.candidates),
                            confirmedIndices = cm.confirmedIndices, rejectedIndices = cm.rejectedIndices
                        )
                    )
                    val finalFile = File(docsDir, newStored)
                    if (!staged.renameTo(finalFile)) {
                        staged.copyTo(finalFile, overwrite = true)
                        staged.delete()
                    }
                    if (!finalFile.exists() || BackupArchiveCodec.sha256Hex(finalFile) != newSha) {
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
            if (sourceFile.name != targetFile.name &&
                db.documentDao().countByStoredFileName(source.storedFileName) == 0 && sourceFile.exists()
            ) {
                sourceFile.delete()
            }
            if (targetFile.name != newStored &&
                db.documentDao().countByStoredFileName(target.storedFileName) == 0 && targetFile.exists()
            ) {
                targetFile.delete()
            }
            db.documentDao().byId(targetId)
        }
    }

    /**
     * 只读导出指定顺序的原件为一份临时 PDF 副本（供预览/分享/另存）：
     * 复用原生合并与页数/内容流校验，绝不修改数据库记录、重挂指标或删除源原件。
     * 先写 .tmp 再原子改名，任何失败清理本次半成品。
     */
    suspend fun exportPdfCopy(docIdsInOrder: List<String>): File = withContext(Dispatchers.IO) {
        require(docIdsInOrder.isNotEmpty()) { "没有选择要导出的文件" }
        val ids = docIdsInOrder.distinct()
        val files = ids.map { id ->
            val doc = db.documentDao().byId(id) ?: throw IllegalArgumentException("部分单据已被删除，无法生成副本")
            originalFile(doc)
        }
        val bytes = combineToPdfPreservingNative(files)
        val outDir = File(context.cacheDir, "share_exports/pdf_copies").apply { mkdirs() }
        outDir.listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 24 * 3600_000 }?.forEach { it.delete() }
        val target = File(outDir, "copy_${System.currentTimeMillis()}_${UUID.randomUUID().toString().take(8)}.pdf")
        val tmp = File(outDir, ".${target.name}.tmp")
        try {
            tmp.writeBytes(bytes)
            if (!tmp.renameTo(target)) {
                tmp.copyTo(target, overwrite = true)
                tmp.delete()
            }
            if (!target.exists() || target.length() != bytes.size.toLong()) error("PDF 副本写入不完整")
            target
        } catch (e: Exception) {
            tmp.delete()
            target.delete()
            throw e
        } finally {
            tmp.delete()
        }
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

    private data class CollectedExport(val payload: ByteArray, val originalFiles: List<Pair<String, File>>, val createdAt: String)

    private suspend fun collectExportPayload(): CollectedExport {
        ensureSeedIndicators()
        val originalFiles = ArrayList<Pair<String, File>>()
        val problems = ArrayList<String>()
        val allDocs = db.documentDao().all()
        val docDtos = allDocs.mapNotNull { d ->
            val path = OriginalPathResolver.canonicalExportPath(d.storedFileName)
            val file = File(docsDir, d.storedFileName)
            if (!file.isFile || !file.canRead()) {
                problems.add("${d.title}（原件缺失）")
                return@mapNotNull null
            }
            val shaOk = runCatching { BackupArchiveCodec.sha256Hex(file) }.getOrNull()
            if (shaOk == null) {
                problems.add("${d.title}（原件无法读取）")
                return@mapNotNull null
            }
            if (d.sha256.isNotEmpty() && shaOk != d.sha256.lowercase()) {
                problems.add("${d.title}（原件内容已变更）")
                return@mapNotNull null
            }
            originalFiles.add(path to file)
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
        return CollectedExport(payload, originalFiles, backup.createdAt)
    }

    suspend fun exportBackup(password: String): ByteArray = withContext(Dispatchers.IO) {
        val collected = collectExportPayload()
        val originals = LinkedHashMap<String, ByteArray>()
        for ((path, f) in collected.originalFiles) originals[path] = f.readBytes()
        BackupArchiveCodec.encode(collected.payload, originals, password, "0.2.60", collected.createdAt)
    }

    /** 流式导出到 cache 临时文件：原件与编解码均流式处理，内存 O(64KB)，带大小与磁盘空间预检 */
    suspend fun exportBackupToFile(password: String, outDir: File): File = withContext(Dispatchers.IO) {
        outDir.mkdirs()
        val collected = collectExportPayload()
        val dest = File(outDir, "staged_${UUID.randomUUID()}.lma-backup")
        try {
            BackupArchiveCodec.encodeToFile(
                collected.payload, collected.originalFiles, password, "0.2.60", collected.createdAt,
                dest, outDir
            )
            dest
        } catch (e: Throwable) {
            dest.delete()
            throw e
        }
    }

    private val MAX_BACKUP_METADATA_JSON_BYTES = 64L * 1024 * 1024

    data class ImportSummary(val importedDocs: Int, val warnings: List<String>)

    /**
     * 幂等备份恢复：所有外部 ID 经 BackupIdMapper 确定性映射，已存在的成员/就诊/单据/指标/费用/用药直接跳过，
     * 同一备份包重复导入不会翻倍；数据库写入包裹在单一 Room 事务中，失败不产生半截数据。
     */
    suspend fun importBackup(archive: ByteArray, password: String): ImportSummary = withContext(Dispatchers.IO) {
        val opened = BackupArchiveCodec.decode(archive, password)
        val verifiedOriginals = HashMap<String, ByteArray>()
        val shaOfBytes = HashMap<String, String>()
        importBackupCommon(
            payload = opened.payload,
            prepareOriginals = { docs ->
                val originalProblems = ArrayList<String>()
                for (d in docs) {
                    runCatching {
                        OriginalPathResolver.verifyOriginalBytes(d.title, d.archiveFile, d.sha256, opened.files)
                    }.onSuccess {
                        verifiedOriginals[d.id] = it
                        shaOfBytes[d.id] = BackupArchiveCodec.sha256Hex(it)
                    }.onFailure { originalProblems.add(it.message ?: d.title) }
                }
                if (originalProblems.isNotEmpty()) {
                    val shown = originalProblems.take(5).joinToString("；")
                    val more = if (originalProblems.size > 5) " 等 ${originalProblems.size} 处问题" else ""
                    throw BackupArchiveCodec.BackupException("$shown$more。未导入任何档案。")
                }
            },
            writeOriginalToStage = { d, staged ->
                val bytes = verifiedOriginals[d.id]
                    ?: throw BackupArchiveCodec.BackupException("备份缺少原始单据：${d.title}")
                staged.writeBytes(bytes)
            },
            expectedShaAfterWrite = { d -> shaOfBytes[d.id] }
        )
    }

    /** 流式备份恢复：从磁盘备份文件解码解压到独立临时目录并校验 tag/checksum/哈希与空间后走同一原子事务；完成后清理全部临时明文与目录 */
    suspend fun importBackupFromFile(archiveFile: File, password: String): ImportSummary = withContext(Dispatchers.IO) {
        val workDir = File(context.cacheDir, "lma_backup_open_${UUID.randomUUID()}")
        try {
            val opened = BackupArchiveCodec.decodeToDirectory(archiveFile, password, workDir)
            val filesDir = opened.filesDir
            if (opened.dataJsonFile.length() > MAX_BACKUP_METADATA_JSON_BYTES) {
                throw BackupArchiveCodec.BackupException("备份元数据文件过大，未导入任何档案")
            }
            val verifiedFileByDocId = HashMap<String, File>()
            val shaByDocId = HashMap<String, String>()
            importBackupCommon(
                payload = opened.dataJsonFile.readBytes(),
                prepareOriginals = { docs ->
                    val originalProblems = ArrayList<String>()
                    for (d in docs) {
                        val found = OriginalPathResolver.candidatePaths(d.archiveFile)
                            .map { rel -> File(filesDir, rel) }
                            .filter { f -> f.isFile }
                            .distinctBy { f -> f.absolutePath }
                        if (found.isEmpty()) {
                            originalProblems.add("备份缺少原始单据：${d.title}")
                            continue
                        }
                        if (found.size > 1) {
                            val firstLen = found.first().length()
                            val firstSha = runCatching { BackupArchiveCodec.sha256Hex(found.first()) }.getOrNull()
                            val inconsistent = found.drop(1).any { f -> f.length() != firstLen || BackupArchiveCodec.sha256Hex(f) != firstSha }
                            if (inconsistent) {
                                originalProblems.add("备份包中同一原件存在多份不一致的路径条目")
                                continue
                            }
                        }
                        val src = found.first()
                        val sha = try { BackupArchiveCodec.sha256Hex(src) } catch (_: Exception) { null }
                        if (sha == null) {
                            originalProblems.add("${d.title}（原件无法读取）")
                            continue
                        }
                        if (d.sha256.isNotEmpty() && sha != d.sha256.lowercase()) {
                            originalProblems.add("原始单据与档案哈希不一致：${d.title}")
                            continue
                        }
                        verifiedFileByDocId[d.id] = src
                        shaByDocId[d.id] = sha
                    }
                    if (originalProblems.isNotEmpty()) {
                        val shown = originalProblems.take(5).joinToString("；")
                        val more = if (originalProblems.size > 5) " 等 ${originalProblems.size} 处问题" else ""
                        throw BackupArchiveCodec.BackupException("$shown$more。未导入任何档案。")
                    }
                    // 磁盘空间预检：暂存 + 落盘 + 事务余量估算（按引用逐条累加为保守上界）
                    val needBytes = docs.mapNotNull { verifiedFileByDocId[it.id] }.sumOf { it.length() }
                    val usable = context.cacheDir.usableSpace
                    if (usable < needBytes + 32L * 1024 * 1024) {
                        throw BackupArchiveCodec.BackupException(
                            "存储空间不足，无法完整恢复备份（约需 ${(needBytes / (1024 * 1024)) + 32} MB 可用空间），未导入任何档案"
                        )
                    }
                },
                writeOriginalToStage = { d, staged ->
                    val src = verifiedFileByDocId[d.id]
                        ?: throw BackupArchiveCodec.BackupException("备份缺少原始单据：${d.title}")
                    src.inputStream().use { input -> staged.outputStream().use { output -> input.copyTo(output, 64 * 1024) } }
                },
                expectedShaAfterWrite = { d -> shaByDocId[d.id] }
            )
        } finally {
            workDir.deleteRecursively()
        }
    }

    private suspend fun importBackupCommon(
        payload: ByteArray,
        prepareOriginals: suspend (List<DocumentDTO>) -> Unit,
        writeOriginalToStage: (DocumentDTO, File) -> Unit,
        expectedShaAfterWrite: (DocumentDTO) -> String?
    ): ImportSummary = withContext(Dispatchers.IO) {
        ensureSeedIndicators()
        val backup = json.decodeFromString<PortableBackup>(payload.decodeToString())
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

        prepareOriginals(backup.documents)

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
                            EncounterEntity(id, mid, e.encounterDate?.let { parseCalendarMillis(it) }, e.hospital, e.department, normalizeEncounterType(e.encounterType), e.diagnosisText, e.summaryText, e.sourceType, parseAnyMillis(e.createdAt))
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
                    val stored = "${UUID.randomUUID()}.${if (d.mimeType == "application/pdf") "pdf" else "jpg"}"
                    val staged = File(stageDir, stored)
                    writeOriginalToStage(d, staged)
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
                    val expectedSha = expectedShaAfterWrite(d)
                    if (!finalFile.exists() || expectedSha == null || BackupArchiveCodec.sha256Hex(finalFile) != expectedSha.lowercase()) {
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
        val ENCOUNTER_TYPES = setOf("outpatient", "emergency", "inpatient", "exam", "checkup", "other")
        fun normalizeEncounterType(raw: String): String = if (raw in ENCOUNTER_TYPES) raw else "other"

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
