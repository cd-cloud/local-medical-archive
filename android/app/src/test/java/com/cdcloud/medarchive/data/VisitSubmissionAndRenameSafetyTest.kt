package com.cdcloud.medarchive.data

import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.MedArchiveApp
import com.cdcloud.medarchive.core.backup.CalendarDates
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
class VisitSubmissionAndRenameSafetyTest {
    private fun tag() = UUID.randomUUID().toString().take(8)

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

    private fun pumpMainUntil(timeoutMs: Long = 10_000, condition: suspend () -> Boolean) = runBlocking {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (!condition() && System.currentTimeMillis() < deadline) {
            Thread.sleep(40)
        }
        assertTrue("condition not met within ${timeoutMs}ms", condition())
        Unit
    }

    @Test
    fun submitManualVisitRapidDoubleCallAndPostSaveRetryCreateOnlyOneEncounter() = runBlocking {
        val app = ApplicationProvider.getApplicationContext<MedArchiveApp>()
        val repo = app.repository
        val member = repo.createMember("连点测试家人-${tag()}")
        val db = AppDatabase.get(app)
        val beforeCount = db.encounterDao().forMember(member.id).size
        val vm = MainViewModel(app)
        val formId = UUID.randomUUID().toString()
        val dateMs = CalendarDates.parseIsoToUtcMillis("2026-04-18")

        vm.submitManualVisit(formId, member.id, dateMs, "仁和医院", "内分泌科", "糖尿病复诊", "", "outpatient")
        vm.submitManualVisit(formId, member.id, dateMs, "仁和医院", "内分泌科", "糖尿病复诊", "", "outpatient")
        pumpMainUntil { vm.visitSubmission.value.savedId != null }
        assertNull(vm.visitSubmission.value.error)

        // 模拟网络慢/转场期间改日期重试或重复点击：savedId 未清空前一律拦截
        vm.submitManualVisit(formId, member.id, dateMs?.plus(86_400_000L), "另一家医院", "骨科", "其他诊断", "", "outpatient")
        Thread.sleep(200)

        val list = AppDatabase.get(app).encounterDao().forMember(member.id)
        assertEquals(beforeCount + 1, list.size)
        val saved = list.first { it.id == vm.visitSubmission.value.savedId }
        assertEquals("仁和医院", saved.hospital)
        assertEquals("内分泌科", saved.department)
        assertEquals(dateMs, saved.encounterDate)
        Unit
    }

    @Test
    fun submitManualVisitWithDeletedMemberFailsCleanlyWithoutOrphanEncounter() = runBlocking {
        val app = ApplicationProvider.getApplicationContext<MedArchiveApp>()
        val member = app.repository.createMember("将删家人-${tag()}")
        AppDatabase.get(app).memberDao().delete(member)
        val vm = MainViewModel(app)
        val beforeAll = AppDatabase.get(app).encounterDao().forMember(member.id).size
        vm.submitManualVisit(UUID.randomUUID().toString(), member.id, null, "测试医院", "", "", "", "outpatient")
        pumpMainUntil { vm.visitSubmission.value.error != null }
        assertNull(vm.visitSubmission.value.savedId)
        assertEquals(beforeAll, AppDatabase.get(app).encounterDao().forMember(member.id).size)
        Unit
    }

    @Test
    fun renameDocumentTrimsValidatesLengthAndPreservesOriginalAndOwnership() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val member = repo.createMember("改名家人-${tag()}")
        val enc = repo.createManualEncounter(member.id, null, "市一医院", "眼科", "outpatient", "", "")
        val bytes = "rename-source-${UUID.randomUUID()}".toByteArray()
        val added = repo.ingestBytesDetailed(bytes, "原始化验单.pdf", "application/pdf", member.id, enc.id) as ArchiveRepository.IngestOutcome.Added
        val docId = added.doc.id

        assertTrue(repo.renameDocument(docId, "   ").isFailure)
        assertTrue(repo.renameDocument(docId, "长".repeat(61)).isFailure)

        val newName = "  2026-04-18 · 血常规复查  "
        assertTrue(repo.renameDocument(docId, newName).isSuccess)
        val after = db.documentDao().byId(docId)!!
        assertEquals("2026-04-18 · 血常规复查", after.title)
        assertEquals("原始化验单.pdf", after.originalFilename)
        assertEquals(added.doc.storedFileName, after.storedFileName)
        assertEquals(enc.id, after.encounterId)
        assertEquals(member.id, after.memberId)
        assertTrue(repo.originalFile(after).exists())
        assertTrue(after.bytesEqual(bytes, repo))

        val exact60 = "指".repeat(60)
        assertTrue(repo.renameDocument(docId, exact60).isSuccess)
        assertEquals(exact60, db.documentDao().byId(docId)!!.title)
        assertTrue(repo.renameDocument("missing-doc-id", "x").isFailure)
        Unit
    }

    private fun DocumentEntity.bytesEqual(expected: ByteArray, repo: ArchiveRepository): Boolean =
        repo.originalFile(this).readBytes().contentEquals(expected)

    @Test
    fun ingestToDeletedMemberThrowsWithoutWritingOrDeletingCallerSourceFile() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val member = repo.createMember("被删目标家人-${tag()}")
        val enc = repo.createManualEncounter(member.id, null, "市一医院", "内科", "outpatient", "", "")
        db.memberDao().delete(member)

        val sourceDir = File(context.cacheDir, "caller_source_${tag()}").apply { mkdirs() }
        val sourceFile = File(sourceDir, "wechat_staged.pdf")
        val sourceBytes = "staged-saf-copy-${UUID.randomUUID()}".toByteArray()
        sourceFile.writeBytes(sourceBytes)
        val docsDir = File(context.filesDir, "documents")
        val beforeNames = docsDir.list()?.toSet().orEmpty()

        try {
            repo.ingestBytesDetailed(sourceBytes, "wechat_staged.pdf", "application/pdf", member.id, enc.id)
            fail("成员已删除时导入必须抛错")
        } catch (e: IllegalArgumentException) {
            assertNotNull(e.message)
        }
        assertTrue("调用方暂存源文件必须原样保留供重选归属", sourceFile.exists())
        assertTrue(sourceFile.readBytes().contentEquals(sourceBytes))
        assertEquals(beforeNames, docsDir.list()?.toSet().orEmpty())
        assertEquals(0, db.documentDao().forMember(member.id).size)
        assertFalse(File(docsDir, "wechat_staged.pdf").exists())
        sourceFile.delete()
        sourceDir.delete()
        Unit
    }
}
