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
import com.cdcloud.medarchive.core.merge.CandidateMerger
import com.cdcloud.medarchive.core.model.*
import com.cdcloud.medarchive.core.parser.MedicalTextParser
import com.cdcloud.medarchive.core.parser.MoneyParser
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
        doc.candidatesJson?.let { runCatching { json.decodeFromString<List<ParsedCandidate>>(it) }.getOrDefault(emptyList()) }
            ?: emptyList()

    fun encodeCandidates(list: List<ParsedCandidate>): String = json.encodeToString(list)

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

    suspend fun deleteMember(member: MemberEntity) = withContext(Dispatchers.IO) {
        db.observationDao().forMember(member.id).forEach { db.observationDao().delete(it) }
        db.medicationDao().all().filter { it.memberId == member.id }.forEach { db.medicationDao().delete(it) }
        db.expenseDao().all().filter { it.memberId == member.id }.forEach { db.expenseDao().delete(it) }
        val docs = db.documentDao().forMember(member.id)
        docs.forEach {
            File(docsDir, it.storedFileName).delete()
            db.documentDao().delete(it)
        }
        val encIDs = db.encounterDao().forMember(member.id).map { it.id }.toSet()
        db.encounterDao().forMember(member.id).forEach { db.encounterDao().delete(it) }
        db.conditionDao().all().forEach { c ->
            db.conditionDao().upsert(c.copy(encounterIds = c.encounterIds - encIDs, documentIds = c.documentIds - docs.map { d -> d.id }.toSet()))
        }
        db.memberDao().delete(member)
    }

    suspend fun clearDemoAndCreateOwn(name: String): MemberEntity {
        membersSnapshot().filter { it.isDemo }.forEach { deleteMember(it) }
        return createMember(name)
    }

    private suspend fun membersSnapshot() = db.memberDao().all()

    suspend fun ingestBytes(data: ByteArray, fileName: String, mime: String, memberId: String): DocumentEntity? =
        withContext(Dispatchers.IO) {
            val sha = BackupArchiveCodec.sha256Hex(data)
            db.documentDao().bySha(sha)?.let { return@withContext null }
            val stored = "${UUID.randomUUID()}.${if (mime == "application/pdf") "pdf" else "jpg"}"
            File(docsDir, stored).writeBytes(data)
            val dateStr = todayIso()
            val doc = DocumentEntity(
                memberId = memberId, title = dateStr, documentDate = parseIsoMillis(dateStr),
                storedFileName = stored, originalFilename = fileName, mimeType = mime, sha256 = sha
            )
            db.documentDao().insert(doc)
            doc
        }

    suspend fun saveRecognition(docId: String, text: String?, engine: String, error: String?) = withContext(Dispatchers.IO) {
        val doc = db.documentDao().byId(docId) ?: return@withContext
        if (text != null && text.isNotBlank()) {
            val cands = parser.parse(text)
            val typeCand = cands.firstOrNull { it.kind == CandidateKind.DOCUMENT_TYPE }
            val dateCand = cands.firstOrNull { it.kind == CandidateKind.DATE }
            val hospCand = cands.firstOrNull { it.kind == CandidateKind.HOSPITAL }
            val kind = DocumentKind.fromRaw(typeCand?.documentType)
            val dateMillis = dateCand?.dateString?.let { parseIsoMillis(it) } ?: doc.documentDate
            val hospital = hospCand?.hospital ?: doc.hospital
            val dateLabel = dateCand?.dateString ?: (doc.documentDate?.let { formatDate(it) } ?: todayIso())
            db.documentDao().update(
                doc.copy(
                    ocrText = text, ocrEngine = engine, isReady = true, recognitionError = null,
                    candidatesJson = encodeCandidates(cands),
                    documentType = doc.documentType ?: kind?.raw,
                    documentDate = dateMillis,
                    hospital = hospital,
                    title = listOfNotNull(dateLabel, kind?.label).joinToString(" · ")
                )
            )
        } else {
            db.documentDao().update(
                doc.copy(isReady = false, ocrEngine = "failed", recognitionError = error ?: "未识别到文字，可重试或手动补录")
            )
        }
    }

    suspend fun setCandidateIgnored(docId: String, index: Int, ignored: Boolean, updatedCandidates: List<ParsedCandidate>) =
        withContext(Dispatchers.IO) {
            val doc = db.documentDao().byId(docId) ?: return@withContext
            val rejected = if (ignored) (doc.rejectedIndices + index).distinct().sorted()
            else doc.rejectedIndices - index
            db.documentDao().update(doc.copy(candidatesJson = encodeCandidates(updatedCandidates), rejectedIndices = rejected))
        }

    suspend fun saveDrafts(docId: String, updatedCandidates: List<ParsedCandidate>) = withContext(Dispatchers.IO) {
        val doc = db.documentDao().byId(docId) ?: return@withContext
        db.documentDao().update(doc.copy(candidatesJson = encodeCandidates(updatedCandidates)))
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

        // 2. 事务写入
        try {
            db.withTransaction {
                val existingObs = db.observationDao().forDocument(docId).toMutableList()
                val existingExp = db.expenseDao().forDocument(docId).toMutableList()
                val existingMed = db.medicationDao().forDocument(docId).toMutableList()
                val allConds = db.conditionDao().all().toMutableList()
                var dateMillis = doc.documentDate
                var hospital = doc.hospital
                var kind = DocumentKind.fromRaw(doc.documentType)

                for (idx in pending) {
                    val cand = candidates[idx]
                    when (cand.kind) {
                        CandidateKind.DOCUMENT_TYPE -> DocumentKind.fromRaw(cand.documentType)?.let { kind = it }
                        CandidateKind.DATE -> cand.dateString?.let { parseIsoMillis(it) }?.let { dateMillis = it }
                        CandidateKind.HOSPITAL -> hospital = cand.hospital?.trim()?.ifEmpty { null }
                        CandidateKind.OBSERVATION -> {
                            val memberId = doc.memberId!!
                            val lo = cand.referenceLow
                            val hi = cand.referenceHigh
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
                                val obs = ObservationEntity(
                                    memberId = memberId, encounterId = doc.encounterId, indicatorId = ind.id, documentId = doc.id,
                                    observedAt = dateMillis ?: System.currentTimeMillis(),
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
                                memberId = doc.memberId, encounterId = doc.encounterId, documentId = doc.id,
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
                                    documentIds = (existing.documentIds + doc.id).distinct(),
                                    encounterIds = if (doc.encounterId != null) (existing.encounterIds + doc.encounterId).distinct() else existing.encounterIds
                                )
                                db.conditionDao().upsert(updated)
                                if (pos >= 0) allConds[pos] = updated else allConds.add(updated)
                            }
                        }
                        CandidateKind.MEDICATION -> {
                            val name = cand.name!!.trim()
                            if (existingMed.none { it.drugName == name && (it.dosage ?: "") == (cand.dosage ?: "") }) {
                                val med = MedicationEntity(
                                    memberId = doc.memberId!!, encounterId = doc.encounterId, documentId = doc.id,
                                    drugName = name, dosage = cand.dosage, frequency = cand.frequency,
                                    durationText = cand.durationText, startDate = dateMillis, sourceSnippet = cand.snippet
                                )
                                db.medicationDao().upsert(med)
                                existingMed.add(med)
                            }
                        }
                    }
                    confirmed.add(idx)
                }
                val dateLabel = dateMillis?.let { formatDate(it) } ?: "未定日期"
                db.documentDao().update(
                    doc.copy(
                        documentType = kind?.raw ?: doc.documentType,
                        documentDate = dateMillis, hospital = hospital,
                        title = listOfNotNull(dateLabel, kind?.label).joinToString(" · "),
                        candidatesJson = encodeCandidates(candidates),
                        confirmedIndices = confirmed.sorted()
                    )
                )
            }
            null
        } catch (e: Exception) {
            e.message ?: "保存未完成，已撤回修改"
        }
    }

    suspend fun addManualCandidate(docId: String, kind: CandidateKind): List<ParsedCandidate>? = withContext(Dispatchers.IO) {
        val doc = db.documentDao().byId(docId) ?: return@withContext null
        val fresh = when (kind) {
            CandidateKind.OBSERVATION -> ParsedCandidate(kind = kind, provider = "manual_add", name = "", valueText = "")
            CandidateKind.MEDICATION -> ParsedCandidate(kind = kind, provider = "manual_add", name = "")
            CandidateKind.EXPENSE -> ParsedCandidate(kind = kind, provider = "manual_add", amountYuan = "")
            CandidateKind.CONDITION_LINK -> ParsedCandidate(kind = kind, provider = "manual_add", name = "")
            CandidateKind.DOCUMENT_TYPE -> ParsedCandidate(kind = kind, provider = "manual_add", documentType = doc.documentType ?: DocumentKind.OTHER.raw)
            CandidateKind.DATE -> ParsedCandidate(kind = kind, provider = "manual_add", dateString = todayIso())
            CandidateKind.HOSPITAL -> ParsedCandidate(kind = kind, provider = "manual_add", hospital = doc.hospital ?: "")
        }
        val list = decodeCandidates(doc) + fresh
        db.documentDao().update(doc.copy(isReady = true, recognitionError = null, candidatesJson = encodeCandidates(list)))
        list
    }

    suspend fun updateDocumentKind(docId: String, kind: DocumentKind) = withContext(Dispatchers.IO) {
        val doc = db.documentDao().byId(docId) ?: return@withContext
        val dateLabel = doc.documentDate?.let { formatDate(it) } ?: "未定日期"
        db.documentDao().update(
            doc.copy(documentType = kind.raw, userPickedType = true, title = "$dateLabel · ${kind.label}")
        )
    }

    suspend fun organizeDocuments(
        docIds: List<String>, memberId: String, dateMillis: Long?, hospital: String?, diagnosis: String?,
        existingEncounterId: String? = null, encounterType: String = "outpatient"
    ): EncounterEntity? = withContext(Dispatchers.IO) {
        val enc = if (existingEncounterId != null) {
            db.encounterDao().byId(existingEncounterId) ?: return@withContext null
        } else {
            EncounterEntity(
                memberId = memberId, encounterDate = dateMillis ?: System.currentTimeMillis(),
                hospital = hospital?.ifBlank { null }, diagnosisText = diagnosis?.ifBlank { null },
                encounterType = encounterType, sourceType = "scan"
            ).also { db.encounterDao().upsert(it) }
        }
        val conds = db.conditionDao().all()
        for (id in docIds) {
            val doc = db.documentDao().byId(id) ?: continue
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

    /** 与上一张合并：原件合为一份多页 PDF，OCR 文本拼接，候选按语义去重并继承确认/忽略状态 */
    suspend fun mergeDocument(sourceId: String, targetId: String): DocumentEntity? = withContext(Dispatchers.IO) {
        if (sourceId == targetId) return@withContext null
        val source = db.documentDao().byId(sourceId) ?: return@withContext null
        val target = db.documentDao().byId(targetId) ?: return@withContext null
        val mergedBytes = combineToPdf(listOf(originalFile(target), originalFile(source))) ?: return@withContext null
        val newStored = "${UUID.randomUUID()}.pdf"
        File(docsDir, newStored).writeBytes(mergedBytes)
        val newSha = BackupArchiveCodec.sha256Hex(mergedBytes)
        val oldTargetFile = originalFile(target)
        val oldSourceFile = originalFile(source)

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
        }
        oldSourceFile.delete()
        if (oldTargetFile.name != newStored) oldTargetFile.delete()
        db.documentDao().byId(targetId)
    }

    private fun combineToPdf(files: List<File>): ByteArray? = runCatching {
        val pdf = PdfDocument()
        var pageNo = 1
        for (file in files) {
            if (!file.exists()) continue
            if (file.extension.lowercase() == "pdf") {
                ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { pfd ->
                    PdfRenderer(pfd).use { renderer ->
                        for (i in 0 until renderer.pageCount) {
                            renderer.openPage(i).use { page ->
                                val w = (page.width * 2).coerceAtLeast(1)
                                val h = (page.height * 2).coerceAtLeast(1)
                                val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                                bmp.eraseColor(Color.WHITE)
                                page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                                val info = PdfDocument.PageInfo.Builder(w, h, pageNo++).create()
                                val outPage = pdf.startPage(info)
                                outPage.canvas.drawBitmap(bmp, 0f, 0f, null)
                                pdf.finishPage(outPage)
                                bmp.recycle()
                            }
                        }
                    }
                }
            } else {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(file.absolutePath, bounds)
                var sample = 1
                while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= 2400) sample *= 2
                val bmp = BitmapFactory.decodeFile(file.absolutePath, BitmapFactory.Options().apply { inSampleSize = sample }) ?: continue
                val info = PdfDocument.PageInfo.Builder(bmp.width, bmp.height, pageNo++).create()
                val outPage = pdf.startPage(info)
                outPage.canvas.drawColor(Color.WHITE)
                outPage.canvas.drawBitmap(bmp, 0f, 0f, null)
                pdf.finishPage(outPage)
                bmp.recycle()
            }
        }
        if (pageNo == 1) return@runCatching null
        val bos = ByteArrayOutputStream()
        pdf.writeTo(bos)
        pdf.close()
        bos.toByteArray()
    }.getOrNull()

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
                    memberId = m.id, encounterId = enc.id, indicatorId = ind.id, observedAt = parseIsoMillis(date)!!,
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
        val docDtos = db.documentDao().all().map { d ->
            val path = "documents/${d.storedFileName}"
            val file = File(docsDir, d.storedFileName)
            if (file.exists()) originals[path] = file.readBytes()
            DocumentDTO(
                id = d.id, memberId = d.memberId, encounterId = d.encounterId, title = d.title,
                documentType = d.documentType, documentDate = d.documentDate?.let { formatDate(it) }, hospital = d.hospital,
                archiveFile = path, originalFilename = d.originalFilename, mimeType = d.mimeType, sha256 = d.sha256,
                ocrText = d.ocrText, ocrEngine = d.ocrEngine, isReady = d.isReady,
                candidates = decodeCandidates(d), confirmedIndices = d.confirmedIndices, rejectedIndices = d.rejectedIndices,
                createdAt = isoInstant(d.createdAt)
            )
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

    /**
     * 幂等备份恢复：所有外部 ID 经 BackupIdMapper 确定性映射，已存在的成员/就诊/单据/指标/费用/用药直接跳过，
     * 同一备份包重复导入不会翻倍；数据库写入包裹在单一 Room 事务中，失败不产生半截数据。
     */
    suspend fun importBackup(archive: ByteArray, password: String): Int = withContext(Dispatchers.IO) {
        ensureSeedIndicators()
        val opened = BackupArchiveCodec.decode(archive, password)
        val backup = json.decodeFromString<PortableBackup>(opened.payload.decodeToString())
        val writtenFiles = ArrayList<File>()
        var importedDocs = 0
        try {
            db.withTransaction {
                val memberMap = HashMap<String, String>()
                val existingMembers = db.memberDao().all().toMutableList()
                for (m in backup.members) {
                    val id = BackupIdMapper.stableUuid(m.id)
                    val existing = existingMembers.firstOrNull { it.id == id }
                        ?: existingMembers.firstOrNull { it.displayName == m.displayName && it.birthYear == m.birthYear }
                    if (existing != null) {
                        memberMap[m.id] = existing.id
                    } else {
                        val entity = MemberEntity(id, m.displayName, m.birthYear, m.notes, isDemo = false, createdAt = parseAnyMillis(m.createdAt))
                        db.memberDao().upsert(entity)
                        existingMembers.add(entity)
                        memberMap[m.id] = id
                    }
                }

                val encMap = HashMap<String, String>()
                val encMemberMap = HashMap<String, String>()
                for (e in backup.encounters) {
                    val mid = memberMap[e.memberId] ?: continue
                    val id = BackupIdMapper.stableUuid(e.id)
                    encMap[e.id] = id
                    encMemberMap[e.id] = mid
                    if (db.encounterDao().byId(id) == null) {
                        db.encounterDao().upsert(
                            EncounterEntity(id, mid, e.encounterDate?.let { parseAnyMillis(it) }, e.hospital, e.department, e.encounterType, e.diagnosisText, e.summaryText, e.sourceType, parseAnyMillis(e.createdAt))
                        )
                    }
                }

                val docMap = HashMap<String, String>()
                val docMemberMap = HashMap<String, String>()
                for (d in backup.documents) {
                    val existing = db.documentDao().bySha(d.sha256)
                    val mid = d.memberId?.let { memberMap[it] }
                    if (existing != null) {
                        docMap[d.id] = existing.id
                        existing.memberId?.let { docMemberMap[d.id] = it }
                        continue
                    }
                    val bytes = opened.files[d.archiveFile] ?: continue
                    val id = BackupIdMapper.stableUuid(d.id)
                    if (db.documentDao().byId(id) != null) {
                        docMap[d.id] = id
                        continue
                    }
                    val stored = "${UUID.randomUUID()}.${if (d.mimeType == "application/pdf") "pdf" else "jpg"}"
                    val outFile = File(docsDir, stored)
                    outFile.writeBytes(bytes)
                    writtenFiles.add(outFile)
                    docMap[d.id] = id
                    mid?.let { docMemberMap[d.id] = it }
                    db.documentDao().upsert(
                        DocumentEntity(
                            id = id, memberId = mid, encounterId = d.encounterId?.let { encMap[it] },
                            title = d.title, documentType = d.documentType, documentDate = d.documentDate?.let { parseAnyMillis(it) },
                            hospital = d.hospital, storedFileName = stored, originalFilename = d.originalFilename, mimeType = d.mimeType,
                            sha256 = d.sha256, ocrText = d.ocrText, ocrEngine = d.ocrEngine, isReady = d.isReady,
                            candidatesJson = d.candidates?.let { encodeCandidates(it) },
                            confirmedIndices = d.confirmedIndices, rejectedIndices = d.rejectedIndices, createdAt = parseAnyMillis(d.createdAt)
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

                for (o in backup.observations) {
                    val mid = memberMap[o.memberId] ?: continue
                    val iid = indMap[o.indicatorId] ?: continue
                    val id = BackupIdMapper.stableUuid(o.id)
                    if (db.observationDao().byId(id) != null) continue
                    db.observationDao().upsert(
                        ObservationEntity(id, mid, o.encounterId?.let { encMap[it] }, iid, o.documentId?.let { docMap[it] },
                            parseAnyMillis(o.observedAt), o.valueNumeric, o.valueText, o.unit, o.referenceLow, o.referenceHigh, o.referenceText,
                            o.hospitalOrLab, o.sourceSnippet, o.sourceType, o.isConfirmed)
                    )
                }

                for (e in backup.expenses) {
                    val id = BackupIdMapper.stableUuid(e.id)
                    if (db.expenseDao().byId(id) != null) continue
                    // 费用成员归属取关联就诊或单据的成员，绝不把 encounterId 错填进 memberId
                    val mid = e.encounterId?.let { encMemberMap[it] } ?: e.documentId?.let { docMemberMap[it] }
                    db.expenseDao().upsert(
                        ExpenseEntity(id, mid, e.encounterId?.let { encMap[it] }, e.documentId?.let { docMap[it] },
                            e.expenseDate?.let { parseAnyMillis(it) }, e.totalAmountCents, e.selfPayAmountCents,
                            e.insurancePaidAmountCents, e.reimbursedAmountCents, e.reimbursementStatus, e.notes, e.sourceType, e.isConfirmed)
                    )
                }

                for (med in backup.medications) {
                    val mid = memberMap[med.memberId] ?: continue
                    val id = BackupIdMapper.stableUuid(med.id)
                    if (db.medicationDao().byId(id) != null) continue
                    db.medicationDao().upsert(
                        MedicationEntity(id, mid, med.encounterId?.let { encMap[it] }, med.documentId?.let { docMap[it] },
                            med.drugName, med.dosage, med.frequency, med.durationText, med.startDate?.let { parseAnyMillis(it) }, med.isActive,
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
            writtenFiles.forEach { it.delete() }
            throw e
        }
        importedDocs
    }

    fun originalFile(doc: DocumentEntity): File = File(docsDir, doc.storedFileName)

    suspend fun replaceOriginalBytes(docId: String, bytes: ByteArray) = withContext(Dispatchers.IO) {
        val doc = db.documentDao().byId(docId) ?: return@withContext
        val stored = "${UUID.randomUUID()}.${if (doc.mimeType == "application/pdf") "pdf" else "jpg"}"
        File(docsDir, stored).writeBytes(bytes)
        val old = originalFile(doc)
        db.documentDao().update(doc.copy(storedFileName = stored, sha256 = BackupArchiveCodec.sha256Hex(bytes)))
        if (old.name != stored) old.delete()
    }

    companion object {
        fun todayIso(): String = LocalDate.now().toString()
        fun parseIsoMillis(iso: String): Long? = runCatching {
            LocalDate.parse(iso.take(10)).atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli()
        }.getOrNull()

        fun parseAnyMillis(raw: String): Long = runCatching { Instant.parse(raw).toEpochMilli() }.getOrNull()
            ?: runCatching { OffsetDateTime.parse(raw).toInstant().toEpochMilli() }.getOrNull()
            ?: parseIsoMillis(raw) ?: System.currentTimeMillis()

        fun formatDate(millis: Long): String =
            Instant.ofEpochMilli(millis).atZone(ZoneId.systemDefault()).toLocalDate().format(DateTimeFormatter.ISO_LOCAL_DATE)

        fun isoInstant(millis: Long): String = Instant.ofEpochMilli(millis).toString()
    }
}
