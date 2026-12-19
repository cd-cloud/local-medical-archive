package com.cdcloud.medarchive.data

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.ParsedCandidate
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import java.util.UUID

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ArchiveRepositoryIngestTest {

    private fun uniqueTag() = UUID.randomUUID().toString()

    @Test
    fun ingestDistinguishesAddedExistingAndCrossMemberConflict() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val mom = repo.createMember("妈妈")
        val dad = repo.createMember("爸爸")

        val pdfBytes = "fake-pdf-content-for-ingest-test".toByteArray()
        val added = repo.ingestBytesDetailed(pdfBytes, "化验单.pdf", "application/pdf", mom.id)
        assertTrue("首次入库应为 Added", added is ArchiveRepository.IngestOutcome.Added)
        val momDoc = (added as ArchiveRepository.IngestOutcome.Added).doc
        assertEquals(mom.id, momDoc.memberId)
        assertTrue("原件文件应已落盘", repo.originalFile(momDoc).exists())

        val again = repo.ingestBytesDetailed(pdfBytes, "化验单.pdf", "application/pdf", mom.id)
        assertTrue("同成员重复应返回 Existing", again is ArchiveRepository.IngestOutcome.Existing)
        assertEquals(momDoc.id, (again as ArchiveRepository.IngestOutcome.Existing).doc.id)

        val conflict = repo.ingestBytesDetailed(pdfBytes, "化验单.pdf", "application/pdf", dad.id)
        assertTrue("跨成员同内容应返回 CrossMemberConflict 而非抛异常", conflict is ArchiveRepository.IngestOutcome.CrossMemberConflict)
        conflict as ArchiveRepository.IngestOutcome.CrossMemberConflict
        assertEquals(momDoc.id, conflict.existingDocId)
        assertEquals(mom.id, conflict.ownerMemberId)
        assertEquals("妈妈", conflict.ownerName)

        val dadDoc = repo.ingestBytesDetailed("another-doc".toByteArray(), "发票.jpg", "image/jpeg", dad.id)
        assertTrue("不同内容应正常入库到爸爸", dadDoc is ArchiveRepository.IngestOutcome.Added)
        assertEquals(dad.id, (dadDoc as ArchiveRepository.IngestOutcome.Added).doc.memberId)
    }

    @Test
    fun ingestWithTargetEncounterWritesOwnershipAndFallsBackSafelyWhenTargetInvalid() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val dad = repo.createMember("爸爸")
        val mar1 = ArchiveRepository.parseIsoMillis("2026-03-01")
        val momEnc = repo.createManualEncounter(mom.id, mar1, "市一医院", "内分泌科", "outpatient", "", "")
        val dadEnc = repo.createManualEncounter(dad.id, mar1, "市二医院", "眼科", "outpatient", "", "")

        val a = repo.ingestBytesDetailed("target-ok-${uniqueTag()}".toByteArray(), "a.jpg", "image/jpeg", mom.id, momEnc.id)
        assertTrue(a is ArchiveRepository.IngestOutcome.Added)
        a as ArchiveRepository.IngestOutcome.Added
        assertEquals(mom.id, a.doc.memberId)
        assertEquals(momEnc.id, a.doc.encounterId)
        assertEquals(momEnc.id, a.attachedEncounterId)
        assertFalse(a.targetMissing)
        assertTrue(repo.originalFile(a.doc).exists())

        // 原成员有效但目标就诊已删除 → 存到该成员待整理并标记 targetMissing
        val b = repo.ingestBytesDetailed("target-gone-${uniqueTag()}".toByteArray(), "b.jpg", "image/jpeg", mom.id, "deleted-enc-id")
        assertTrue(b is ArchiveRepository.IngestOutcome.Added)
        b as ArchiveRepository.IngestOutcome.Added
        assertEquals(mom.id, b.doc.memberId)
        assertNull("目标就诊不存在时必须回退到待整理", b.doc.encounterId)
        assertNull(b.attachedEncounterId)
        assertTrue(b.targetMissing)
        assertTrue(repo.originalFile(b.doc).exists())

        // 目标就诊属于另一位家人 → 绝不写入他人就诊，回退本成员待整理
        val c = repo.ingestBytesDetailed("target-other-member-${uniqueTag()}".toByteArray(), "c.jpg", "image/jpeg", mom.id, dadEnc.id)
        assertTrue(c is ArchiveRepository.IngestOutcome.Added)
        c as ArchiveRepository.IngestOutcome.Added
        assertEquals(mom.id, c.doc.memberId)
        assertNull(c.doc.encounterId)
        assertTrue(c.targetMissing)

        // 目标成员已不存在 → 直接失败且不写任何文件
        val docsDir = File(context.filesDir, "documents")
        val beforeNames = docsDir.list()?.toSet().orEmpty()
        try {
            repo.ingestBytesDetailed("ghost-member-${uniqueTag()}".toByteArray(), "ghost.jpg", "image/jpeg", "ghost-member-id", null)
            fail("成员不存在时必须抛异常")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message.orEmpty().contains("成员"))
        }
        assertEquals(beforeNames, docsDir.list()?.toSet().orEmpty())
        assertTrue(db.documentDao().forMember(mom.id).map { it.id }.containsAll(listOf(a.doc.id, b.doc.id, c.doc.id)))
    }

    @Test
    fun concurrentDuplicateIngestNeverLeavesOrphanFilesOrDuplicateRows() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val docsDir = File(context.filesDir, "documents")
        val beforeNames = docsDir.list()?.toSet().orEmpty()
        val payload = "concurrent-race-payload-${uniqueTag()}".toByteArray()
        val gate = kotlinx.coroutines.CompletableDeferred<Unit>()

        val outcomes = coroutineScope {
            val jobs = (1..12).map {
                async(Dispatchers.IO) {
                    gate.await()
                    repo.ingestBytesDetailed(payload, "并发.jpg", "image/jpeg", mom.id)
                }
            }
            gate.complete(Unit)
            jobs.awaitAll()
        }

        val added = outcomes.filterIsInstance<ArchiveRepository.IngestOutcome.Added>()
        val existing = outcomes.filterIsInstance<ArchiveRepository.IngestOutcome.Existing>()
        assertEquals("12 个并发同内容写入只能有 1 个 Added", 1, added.size)
        assertEquals(11, existing.size)
        val winner = added.single().doc
        assertTrue(existing.all { it.doc.id == winner.id })
        val byShaRows = db.documentDao().all().filter { it.sha256 == winner.sha256 }
        assertEquals(1, byShaRows.size)
        val afterNames = docsDir.list()?.toSet().orEmpty()
        assertEquals("并发重复不得留下孤儿文件，目录只应净增 1 个原件", setOf(winner.storedFileName), afterNames - beforeNames)
        assertTrue(repo.originalFile(winner).exists())

        // 跨成员并发：一人新增，其余全部 CrossMemberConflict，不产生第二个文件
        val dad = repo.createMember("爸爸")
        val payload2 = "cross-race-payload-${uniqueTag()}".toByteArray()
        val gate2 = kotlinx.coroutines.CompletableDeferred<Unit>()
        val out2 = coroutineScope {
            val jobs = (1..8).map { i ->
                async(Dispatchers.IO) {
                    gate2.await()
                    val mid = if (i % 2 == 0) mom.id else dad.id
                    repo.ingestBytesDetailed(payload2, "跨成员.jpg", "image/jpeg", mid)
                }
            }
            gate2.complete(Unit)
            jobs.awaitAll()
        }
        assertEquals(1, out2.filterIsInstance<ArchiveRepository.IngestOutcome.Added>().size)
        val finalDoc = db.documentDao().all().single { it.sha256 == com.cdcloud.medarchive.core.backup.BackupArchiveCodec.sha256Hex(payload2) }
        assertTrue(out2.filterIsInstance<ArchiveRepository.IngestOutcome.Existing>().all { it.doc.id == finalDoc.id })
        assertTrue(out2.filterIsInstance<ArchiveRepository.IngestOutcome.CrossMemberConflict>().all { it.existingDocId == finalDoc.id })
        assertEquals(7, out2.count { it is ArchiveRepository.IngestOutcome.Existing || it is ArchiveRepository.IngestOutcome.CrossMemberConflict })
    }

    @Test
    fun recognitionAndConfirmNeverOverwriteAttachOrUndoOwnership() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val d1 = repo.createManualEncounter(mom.id, ArchiveRepository.parseIsoMillis("2026-03-01"), "市一医院", "内分泌科", "outpatient", "", "")
        val d2 = repo.createManualEncounter(mom.id, ArchiveRepository.parseIsoMillis("2026-03-02"), "市一医院", "眼科", "outpatient", "", "")
        val doc = (repo.ingestBytesDetailed("race-ocr-${uniqueTag()}".toByteArray(), "化验.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        assertNull(doc.encounterId)

        // 识别中途 attach：识别成功写入不得把刚 attach 的 encounterId 清空
        val attach1 = repo.attachDocuments(mom.id, d1.id, listOf(doc.id))
        assertTrue(attach1.isSuccess)
        repo.saveRecognition(doc.id, "检验报告\n2026-03-01\n市一医院\n白细胞计数 6.2 10^9/L 3.5-9.5", "test-ocr", null)
        var fresh = db.documentDao().byId(doc.id)!!
        assertEquals("后台 OCR 完成不能清空已关联就诊", d1.id, fresh.encounterId)
        assertTrue(fresh.isReady)

        // 失败、重试、草稿、忽略、手动补录也全部不触碰 encounterId
        repo.saveRecognition(doc.id, null, "failed", "识别失败")
        assertEquals(d1.id, db.documentDao().byId(doc.id)!!.encounterId)
        assertFalse(db.documentDao().byId(doc.id)!!.isReady)
        repo.markRecognitionPending(doc.id)
        assertEquals(d1.id, db.documentDao().byId(doc.id)!!.encounterId)

        val manualList = repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION)!!
        assertEquals(d1.id, db.documentDao().byId(doc.id)!!.encounterId)
        repo.saveDrafts(doc.id, manualList)
        assertEquals(d1.id, db.documentDao().byId(doc.id)!!.encounterId)
        repo.setCandidateIgnored(doc.id, 0, true, manualList)
        assertEquals(d1.id, db.documentDao().byId(doc.id)!!.encounterId)

        // 撤销后再完成识别，不能把已撤销关联恢复
        assertEquals(d1.id, db.documentDao().byId(doc.id)!!.encounterId)
        val undoMsg = repo.undoAttach(attach1.token!!)
        assertTrue(undoMsg.isNotBlank())
        assertNull(db.documentDao().byId(doc.id)!!.encounterId)
        repo.saveRecognition(doc.id, "检验报告\n2026-03-03\n白细胞计数 6.8 10^9/L 3.5-9.5", "test-ocr", null)
        assertNull("撤销后迟到的 OCR 完成不能复活关联", db.documentDao().byId(doc.id)!!.encounterId)

        // 重新添加到 d2 并确认指标：保持 d2 归属，不新建就诊，派生指标挂到 d2
        val attach2 = repo.attachDocuments(mom.id, d2.id, listOf(doc.id))
        assertTrue(attach2.isSuccess)
        val encCountBefore = db.encounterDao().forMember(mom.id).size
        val err = repo.confirmAll(
            doc.id,
            listOf(ParsedCandidate(kind = CandidateKind.OBSERVATION, provider = "manual_add", name = "空腹血糖", valueNumeric = 5.6, valueText = "5.6", unit = "mmol/L", referenceLow = 3.9, referenceHigh = 6.1))
        )
        assertNull(err)
        val confirmedDoc = db.documentDao().byId(doc.id)!!
        assertEquals(d2.id, confirmedDoc.encounterId)
        assertEquals(encCountBefore, db.encounterDao().forMember(mom.id).size)
        val obs = db.observationDao().forDocument(doc.id).first { it.indicatorId == repo.findOrCreateIndicator("空腹血糖").id }
        assertEquals("confirmAll 生成的指标必须使用事务内最新 encounterId", d2.id, obs.encounterId)
        assertEquals(mom.id, obs.memberId)
    }

    @Test
    fun coordinatorIngestWithTargetCountsMatchAndSurvivesAsyncOcrFailureAndMissingTarget() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val app = context.applicationContext as com.cdcloud.medarchive.MedArchiveApp
        val repo = app.repository
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val enc = repo.createManualEncounter(mom.id, ArchiveRepository.parseIsoMillis("2026-03-01"), "市一医院", "内分泌科", "outpatient", "", "")

        val bytes1 = "coord-new-${uniqueTag()}".toByteArray()
        val bytesDup = "coord-existing-${uniqueTag()}".toByteArray()
        val dupDoc = (repo.ingestBytesDetailed(bytesDup, "已有.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc

        val pfNew = com.cdcloud.medarchive.ocr.DocumentPipeline.PreparedFile(bytes1, "新1.jpg", "image/jpeg")
        val pfDup = com.cdcloud.medarchive.ocr.DocumentPipeline.PreparedFile(bytesDup, "重复.jpg", "image/jpeg")

        val batch1 = com.cdcloud.medarchive.data.IngestCoordinator.ingestPreparedFiles(
            app = app, prepared = listOf(pfNew, pfDup), memberId = mom.id, memberName = mom.displayName,
            preFailed = listOf("损坏件.jpg（无法读取）"), encounterId = enc.id
        )
        assertEquals(1, batch1.added.size)
        assertEquals(1, batch1.existing.size)
        assertEquals(1, batch1.failed.size)
        assertTrue(batch1.hasIssues)
        assertEquals(1, batch1.attachedCount)
        assertEquals(0, batch1.inboxSavedCount)
        val newDocId = batch1.added.first().first
        assertEquals(listOf(newDocId), batch1.attachedDocIds)
        assertEquals(enc.id, db.documentDao().byId(newDocId)!!.encounterId)
        assertNull("重复原件不在 Ingest 中自动移动或关联", db.documentDao().byId(dupDoc.id)!!.encounterId)

        // 等后台 OCR 对无效字节写入「识别失败」后，确认 encounterId 仍未被覆盖
        var deadline = System.currentTimeMillis() + 20_000
        while (System.currentTimeMillis() < deadline) {
            org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            val d = db.documentDao().byId(newDocId)!!
            if (d.recognitionError != null || d.isReady) break
            Thread.sleep(200)
        }
        org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
        val afterOcr = db.documentDao().byId(newDocId)!!
        assertTrue("后台识别应已写入结果或失败状态", afterOcr.isReady || afterOcr.recognitionError != null)
        assertEquals("后台识别异步写入不得覆盖新关联的 encounterId", enc.id, db.documentDao().byId(newDocId)!!.encounterId)

        // 目标就诊已删除 → 新文件回退成员待整理并计入 targetMissingCount，不混入 attachedDocIds
        val bytes2 = "coord-target-missing-${uniqueTag()}".toByteArray()
        val pf2 = com.cdcloud.medarchive.ocr.DocumentPipeline.PreparedFile(bytes2, "目标失效.jpg", "image/jpeg")
        val batch2 = com.cdcloud.medarchive.data.IngestCoordinator.ingestPreparedFiles(
            app = app, prepared = listOf(pf2), memberId = mom.id, memberName = mom.displayName,
            encounterId = "missing-encounter-id"
        )
        assertEquals(1, batch2.added.size)
        assertTrue(batch2.attachedDocIds.isEmpty())
        assertEquals(0, batch2.attachedCount)
        assertEquals(1, batch2.inboxSavedCount)
        assertEquals(1, batch2.targetMissingCount)
        assertNull(db.documentDao().byId(batch2.added.first().first)!!.encounterId)
        assertTrue(batch2.summaryText.contains("目标就诊已变动"))

        // 成员已删除 → 全部计入 failed，不产生任何落库或部分关联
        val docsBefore = db.documentDao().all().size
        val batch3 = com.cdcloud.medarchive.data.IngestCoordinator.ingestPreparedFiles(
            app = app, prepared = listOf(pf2), memberId = "ghost-member-xyz", memberName = "不存在",
            encounterId = enc.id
        )
        assertEquals(0, batch3.added.size)
        assertTrue(batch3.attachedDocIds.isEmpty())
        assertEquals(1, batch3.failed.size)
        assertEquals(docsBefore, db.documentDao().all().size)
    }


    @Test
    fun concurrentIgnoresManualAddsAndDraftsAreSerializedWithoutLoss() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val doc1 = (repo.ingestBytesDetailed(("ignore-tx-" + UUID.randomUUID()).toByteArray(), "a.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        repo.saveRecognition(doc1.id, "白细胞计数 5.5 参考 3.5-9.5", "test", null)

        val cands = (0 until 40).map {
            ParsedCandidate(kind = CandidateKind.OBSERVATION, provider = "test", name = "指标$it", valueText = "$it")
        }
        coroutineScope {
            (0 until 30).map { idx ->
                async(Dispatchers.IO) { repo.setCandidateIgnored(doc1.id, idx, true, cands) }
            }.awaitAll()
        }
        val afterIgnore = db.documentDao().byId(doc1.id)!!
        assertEquals("30 个并发忽略必须全部保留在 rejectedIndices 中", 30, afterIgnore.rejectedIndices.size)
        assertTrue((0 until 30).all { it in afterIgnore.rejectedIndices })

        val doc2 = (repo.ingestBytesDetailed(("manual-tx-" + UUID.randomUUID()).toByteArray(), "b.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        coroutineScope {
            (1..15).map {
                async(Dispatchers.IO) { repo.addManualCandidate(doc2.id, CandidateKind.OBSERVATION) }
            }.awaitAll()
        }
        val decoded2 = repo.decodeCandidates(db.documentDao().byId(doc2.id)!!)
        assertEquals("15 个并发手动补录一条都不能丢", 15, decoded2.size)
        assertEquals(15, decoded2.count { it.provider == "manual_add" })

        // saveDrafts 空草稿在识别未完成时不覆盖已有内容（同事务判断）
        val doc3 = (repo.ingestBytesDetailed(("draft-tx-" + UUID.randomUUID()).toByteArray(), "c.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        db.documentDao().updateCandidatesJson(doc3.id, """[{"id":"k1","kind":"observation","provider":"test","name":"保留"}]""")
        repo.saveDrafts(doc3.id, emptyList())
        assertTrue(db.documentDao().byId(doc3.id)!!.candidatesJson.orEmpty().contains("k1"))
    }

    @Test
    fun recognitionTitleAlwaysMatchesEffectiveDocumentTypeEvenAfterUserPickedOrRetry() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val doc = (repo.ingestBytesDetailed(("title-consistent-" + UUID.randomUUID()).toByteArray(), "ct.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc

        repo.updateDocumentKind(doc.id, com.cdcloud.medarchive.core.model.DocumentKind.LAB_REPORT)
        repo.saveRecognition(doc.id, "CT检查报告\n检查所见：肺部纹理清晰\n2026-09-07\n市一医院", "test", null)
        var fresh = db.documentDao().byId(doc.id)!!
        assertEquals("lab_report", fresh.documentType)
        assertTrue("标题应与保留的检验报告类型一致: ${fresh.title}", fresh.title.contains("检验报告"))
        assertFalse("标题不应再使用 OCR 猜出的检查类型: ${fresh.title}", fresh.title.contains("检查/影像报告"))

        // 用户点「重新识别文字」后同样保持已选类型与标题一致
        repo.markRecognitionPending(doc.id)
        repo.saveRecognition(doc.id, "CT检查报告\n2026-09-08\n市一医院", "test", null)
        fresh = db.documentDao().byId(doc.id)!!
        assertEquals("lab_report", fresh.documentType)
        assertTrue(fresh.title.contains("检验报告"))
        assertEquals("2026-09-07", ArchiveRepository.formatDate(fresh.documentDate!!))
        assertTrue(fresh.title.startsWith("2026-09-07"))
    }
    @Test
    fun repoEncounterPrefillSkipsRejectedCandidatesAndKeepsFieldsConsistent() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val doc = (repo.ingestBytesDetailed(("prefill-rej-" + java.util.UUID.randomUUID()).toByteArray(), "lab.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc

        val cands = listOf(
            ParsedCandidate(kind = CandidateKind.DATE, provider = "test", dateString = "2026-11-01"),
            ParsedCandidate(kind = CandidateKind.DATE, provider = "test", dateString = "2026-12-12"),
            ParsedCandidate(kind = CandidateKind.HOSPITAL, provider = "test", hospital = "市第一医院"),
            ParsedCandidate(kind = CandidateKind.DOCUMENT_TYPE, provider = "test", documentType = "lab_report")
        )
        repo.saveRecognition(doc.id, "x", "test", null)
        // saveRecognition 会解析 text，这里直接写入受控候选再标第 0 个日期为忽略
        val json = repo.encodeCandidates(cands)
        db.documentDao().updateCandidatesJson(doc.id, json)
        repo.setCandidateIgnored(doc.id, 0, true, cands)

        val fresh = db.documentDao().byId(doc.id)!!
        val pre = repo.encounterPrefillFor(listOf(fresh), java.time.LocalDate.of(2026, 12, 19))
        assertEquals(com.cdcloud.medarchive.core.backup.CalendarDates.parseIsoToUtcMillis("2026-12-12"), pre.dateUtcMillis)
        assertEquals("市第一医院", pre.hospital)
        assertEquals("exam", pre.kindRaw)
    }
}
