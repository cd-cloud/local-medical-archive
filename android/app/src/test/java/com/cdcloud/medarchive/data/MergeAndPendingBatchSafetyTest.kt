package com.cdcloud.medarchive.data

import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.MedArchiveApp
import com.cdcloud.medarchive.ui.MainViewModel
import com.tom_roush.pdfbox.pdmodel.PDDocument
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Before
import org.robolectric.annotation.Config
import java.io.File
import java.util.UUID

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class MergeAndPendingBatchSafetyTest {
    private fun tag() = UUID.randomUUID().toString().take(8)

    private fun pdfBytes(fileName: String): ByteArray {
        javaClass.getResourceAsStream("/fixtures/M20.zip")!!.use { zip ->
            java.util.zip.ZipInputStream(zip).use { z ->
                while (true) {
                    val e = z.nextEntry ?: break
                    if (e.name.endsWith("/$fileName")) return z.readBytes() + "\n% unique-${UUID.randomUUID()}\n".toByteArray()
                    z.closeEntry()
                }
            }
        }
        throw IllegalArgumentException("missing $fileName in M20 fixture")
    }

    private fun pageCount(bytes: ByteArray): Int =
        PDDocument.load(bytes).use { it.numberOfPages }

    @Before
    fun setUpMain() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        ApplicationProvider.getApplicationContext<MedArchiveApp>().suppressBackgroundOcrForTest = true
    }

    @After
    fun tearDownMain() {
        ApplicationProvider.getApplicationContext<MedArchiveApp>().suppressBackgroundOcrForTest = false
        Dispatchers.resetMain()
    }

    private fun pumpMainUntil(timeoutMs: Long = 15_000, cond: suspend () -> Boolean) = runBlocking {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (!cond() && System.currentTimeMillis() < deadline) {
            Thread.sleep(50)
        }
        assertTrue("condition not met within ${timeoutMs}ms", cond())
        Unit
    }

    @Test
    fun mergeRejectsCrossEncounterAndCrossMemberWithoutTouchingFilesOrRows() = runBlocking {
        val app = ApplicationProvider.getApplicationContext<MedArchiveApp>()
        val repo = app.repository
        val m1 = repo.createMember("合甲-${tag()}")
        val m2 = repo.createMember("合乙-${tag()}")
        val e1 = repo.createManualEncounter(m1.id, null, "甲院", "眼科", "outpatient", "", "")
        val e2 = repo.createManualEncounter(m1.id, null, "乙院", "内科", "outpatient", "", "")
        val a = repo.ingestBytesDetailed(pdfBytes("M20-01.pdf"), "a.pdf", "application/pdf", m1.id, e1.id) as ArchiveRepository.IngestOutcome.Added
        val b = repo.ingestBytesDetailed(pdfBytes("M20-02.pdf"), "b.pdf", "application/pdf", m1.id, e2.id) as ArchiveRepository.IngestOutcome.Added
        val c = repo.ingestBytesDetailed(pdfBytes("M20-03.pdf"), "c.pdf", "application/pdf", m2.id, null) as ArchiveRepository.IngestOutcome.Added

        try {
            repo.mergeDocument(a.doc.id, b.doc.id)
            fail("cross encounter merge must be rejected")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message.orEmpty().contains("同一次看病"))
        }
        try {
            repo.mergeDocument(a.doc.id, c.doc.id)
            fail("cross member merge must be rejected")
        } catch (e: IllegalArgumentException) {
            assertTrue(e.message.orEmpty().contains("同一位家人"))
        }
        val db = AppDatabase.get(app)
        for (doc in listOf(a.doc, b.doc, c.doc)) {
            assertNotNull(db.documentDao().byId(doc.id))
        }
        assertTrue(repo.originalFile(a.doc).exists())
        assertTrue(repo.originalFile(b.doc).exists())
        assertTrue(repo.originalFile(c.doc).exists())
        Unit
    }

    @Test
    fun mergeInboxSameMemberReparentsRecordsPreservesPagesAndIsIdempotentOnRetry() = runBlocking {
        val app = ApplicationProvider.getApplicationContext<MedArchiveApp>()
        val repo = app.repository
        val db = AppDatabase.get(app)
        val member = repo.createMember("合并本人-${tag()}")
        val srcBytes = pdfBytes("M20-01.pdf")
        val dstBytes = pdfBytes("M20-02.pdf")
        val src = repo.ingestBytesDetailed(srcBytes, "src.pdf", "application/pdf", member.id, null) as ArchiveRepository.IngestOutcome.Added
        val dst = repo.ingestBytesDetailed(dstBytes, "dst.pdf", "application/pdf", member.id, null) as ArchiveRepository.IngestOutcome.Added
        repo.ensureSeedIndicators()
        val indId = db.indicatorDao().all().first().id
        db.observationDao().upsert(
            ObservationEntity(
                memberId = member.id, indicatorId = indId, documentId = src.doc.id,
                observedAt = System.currentTimeMillis(), valueNumeric = 5.5, valueText = "5.5", isConfirmed = true, sourceType = "manual"
            )
        )
        val expectedPages = pageCount(srcBytes) + pageCount(dstBytes)
        val srcFile = repo.originalFile(src.doc)
        val dstFile = repo.originalFile(dst.doc)

        val merged = repo.mergeDocument(src.doc.id, dst.doc.id)
        assertNotNull("same-member both-inbox merge should succeed", merged)
        merged!!
        assertNull("source row must be removed after merge", db.documentDao().byId(src.doc.id))
        assertEquals(expectedPages, pageCount(repo.originalFile(merged).readBytes()))
        assertEquals(1, db.observationDao().forDocument(dst.doc.id).size)
        assertEquals(dst.doc.id, db.observationDao().forDocument(dst.doc.id)[0].documentId)
        assertTrue(!srcFile.exists())
        assertTrue(!dstFile.exists())

        val beforeFiles = repo.originalFile(merged).readBytes()
        val retry = repo.mergeDocument(src.doc.id, dst.doc.id)
        assertNull("retry after committed merge must be a no-op returning null", retry)
        assertTrue(repo.originalFile(db.documentDao().byId(dst.doc.id)!!).readBytes().contentEquals(beforeFiles))
        Unit
    }

    @Test
    fun mergeFailureBeforeCommitLeavesBothRowsAndOriginalsAndNoTempFiles() = runBlocking {
        val app = ApplicationProvider.getApplicationContext<MedArchiveApp>()
        val repo = app.repository
        val db = AppDatabase.get(app)
        val member = repo.createMember("合失败-${tag()}")
        val a = repo.ingestBytesDetailed(pdfBytes("M20-04.pdf"), "a.pdf", "application/pdf", member.id, null) as ArchiveRepository.IngestOutcome.Added
        val b = repo.ingestBytesDetailed(pdfBytes("M20-05.pdf"), "b.pdf", "application/pdf", member.id, null) as ArchiveRepository.IngestOutcome.Added
        val docsDir = File(app.filesDir, "documents")
        // corrupt source physical file so PDF merge cannot load it -> pre-commit failure path
        repo.originalFile(a.doc).writeBytes("not a pdf".toByteArray())
        val beforeFiles = docsDir.list()!!.toSet()
        try {
            repo.mergeDocument(a.doc.id, b.doc.id)
            fail("corrupt source merge must fail")
        } catch (_: Exception) {
            // expected
        }
        assertEquals("failed merge must leave no .tmp or half-written files", beforeFiles, docsDir.list()!!.toSet())
        assertNotNull(db.documentDao().byId(a.doc.id))
        assertNotNull(db.documentDao().byId(b.doc.id))
        assertEquals(a.doc.storedFileName, db.documentDao().byId(a.doc.id)!!.storedFileName)
        assertEquals(b.doc.storedFileName, db.documentDao().byId(b.doc.id)!!.storedFileName)
        assertTrue(repo.originalFile(b.doc).exists())
        Unit
    }

    @Test
    fun pendingShareBatchesPromptFifoCleanTmpSurviveRestartAndNeverAutoAssignDemo() = runBlocking {
        val app = ApplicationProvider.getApplicationContext<MedArchiveApp>()
        val repo = app.repository
        val db = AppDatabase.get(app)
        val jia = repo.createMember("批甲-${tag()}")
        val yi = repo.createMember("批乙-${tag()}")
        val demo = MemberEntity(displayName = "演示", isDemo = true)
        db.memberDao().upsert(demo)

        val root = File(app.filesDir, "pending_share")
        root.deleteRecursively()
        root.mkdirs()
        val pdfA = pdfBytes("M20-06.pdf")
        val pdfB = pdfBytes("M20-07.pdf")
        // create newer dir first on disk to prove order comes from timestamp sort, not listFiles() order
        val b2 = File(root, "20000_bbbbbbbb").apply { mkdirs() }
        File(b2, "1.pdf").writeBytes(pdfB)
        File(b2, "2.pdf.tmp").writeBytes("half staged".toByteArray()) // interrupted tmp file must be ignored/cleaned
        val b1 = File(root, "10000_aaaaaaaa").apply { mkdirs() }
        File(b1, "1.pdf").writeBytes(pdfA)
        File(root, "5000_cccccccc").apply { mkdirs() }.let { emptyDir ->
            File(emptyDir, "only.tmp").writeBytes("x".toByteArray()) // pure tmp dir cleaned up
        }

        val vm = MainViewModel(app)
        pumpMainUntil { vm.members.value.count { !it.isDemo } >= 2 }
        vm.refreshPendingShares(promptNewest = true)
        val batches = vm.pendingShareBatches.value
        assertEquals(listOf(b1.name, b2.name), batches.map { it.id })
        assertEquals(listOf(1, 1), batches.map { it.fileCount })
        assertEquals(b1.name, vm.promptShareBatchId.value) // FIFO oldest, not newest
        assertTrue(!File(root, "5000_cccccccc").exists())

        // new batch arrival must not hijack an already-open prompt
        val b3 = File(root, "30000_dddddddd").apply { mkdirs() }
        File(b3, "1.pdf").writeBytes(pdfBytes("M20-08.pdf"))
        vm.refreshPendingShares(promptNewest = true)
        assertEquals(b1.name, vm.promptShareBatchId.value)

        // cold start (new ViewModel) reloads staged batches from disk in same FIFO order
        val vm2 = MainViewModel(app)
        pumpMainUntil { vm2.members.value.count { !it.isDemo } >= 2 }
        vm2.refreshPendingShares()
        assertEquals(listOf(b1.name, b2.name, b3.name), vm2.pendingShareBatches.value.map { it.id })

        // demo assignment rejected before clearing prompt or touching files
        vm.promptShareBatchId.value = b1.name
        vm.assignPendingBatchTo(b1.name, demo.id)
        assertEquals(b1.name, vm.promptShareBatchId.value)
        assertTrue(File(b1, "1.pdf").isFile)

        // assign batch1 to 甲 -> real import via suspend body -> prompt auto-advances to next oldest batch (b2), not b1
        vm.importPendingBatchNow(batches.first { it.id == b1.name }, jia, advanceFromBatchId = b1.name)
        assertEquals(1, db.documentDao().forMember(jia.id).size)
        assertEquals(b2.name, vm.promptShareBatchId.value)
        assertEquals(0, db.documentDao().forMember(demo.id).size)
        assertEquals(0, db.documentDao().forMember(yi.id).size)

        // assign b2 to 乙 -> advances to b3 -> import b3 to 甲 -> prompt clears
        vm.importPendingBatchNow(vm.pendingShareBatches.value.first { it.id == b2.name }, yi, advanceFromBatchId = b2.name)
        assertEquals(1, db.documentDao().forMember(yi.id).size)
        assertEquals(b3.name, vm.promptShareBatchId.value)
        vm.importPendingBatchNow(vm.pendingShareBatches.value.first { it.id == b3.name }, jia, advanceFromBatchId = b3.name)
        assertEquals(null, vm.promptShareBatchId.value)
        assertEquals(2, db.documentDao().forMember(jia.id).size)
        assertEquals(1, db.documentDao().forMember(yi.id).size)
        assertEquals(0, db.documentDao().forMember(demo.id).size)
        Unit
    }
}
