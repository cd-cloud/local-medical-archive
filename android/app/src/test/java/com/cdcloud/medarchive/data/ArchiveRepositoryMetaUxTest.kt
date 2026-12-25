package com.cdcloud.medarchive.data

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.core.backup.CalendarDates
import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.DocumentKind
import com.cdcloud.medarchive.core.model.ParsedCandidate
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import java.util.UUID

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ArchiveRepositoryMetaUxTest {
    private fun uniqueBytes() = "ux-bytes-${UUID.randomUUID()}".toByteArray()

    @Test
    fun metaUpdateChangesOnlyMetaPreservesUnconfirmedIndicatorsAndCustomTitle() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("元数据妈妈")
        val doc = (repo.ingestBytesDetailed(uniqueBytes(), "orig_name.png", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        repo.saveRecognition(doc.id, "门诊病历\n2026-03-01\n仁和医院\n白细胞计数 6.3 10^9/L 3.5-9.5", "test", null)
        val before = db.documentDao().byId(doc.id)!!
        assertTrue(before.title.startsWith("2026-03-01"))

        val r = repo.updateDocumentMeta(doc.id, "3月复查·血常规", DocumentKind.LAB_REPORT, CalendarDates.parseIsoToUtcMillis("2026-03-05"), "新医院")
        assertTrue(r.isSuccess)
        val fresh = db.documentDao().byId(doc.id)!!
        assertEquals("3月复查·血常规", fresh.title)
        assertEquals("lab_report", fresh.documentType)
        assertEquals(CalendarDates.parseIsoToUtcMillis("2026-03-05"), fresh.documentDate)
        assertEquals("新医院", fresh.hospital)
        assertEquals("orig_name.png", fresh.originalFilename)
        val candsBefore = repo.decodeCandidates(fresh)
        val obsIdxBefore = candsBefore.indices.filter { candsBefore[it].kind == CandidateKind.OBSERVATION }
        assertTrue(obsIdxBefore.isNotEmpty())
        assertTrue("未确认指标索引不得被元数据修改连带确认", obsIdxBefore.all { it !in fresh.confirmedIndices })
        assertEquals(0, db.observationDao().forDocument(doc.id).size)

        // 确认时用户自定义标题不被覆盖
        assertNull(repo.confirmAll(doc.id, candsBefore))
        assertEquals("3月复查·血常规", db.documentDao().byId(doc.id)!!.title)

        // 改名长度与空值校验
        assertTrue(repo.renameDocument(doc.id, "").isFailure)
        assertTrue(repo.renameDocument(doc.id, "长".repeat(61)).isFailure)
        assertTrue(repo.renameDocument(doc.id, "新名字").isSuccess)
        assertEquals("新名字", db.documentDao().byId(doc.id)!!.title)
    }

    @Test
    fun userPickedKindSurvivesConfirmAndSupportsResetToUnclassified() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("类型妈妈")
        val doc = (repo.ingestBytesDetailed(uniqueBytes(), "t.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        // 人为放入一个未确认的 OCR 类型候选（如门诊病历）
        repo.saveRecognition(doc.id, "门诊病历\n2026-03-01\n白细胞计数 6.3 10^9/L", "test", null)
        val staleCands = repo.decodeCandidates(db.documentDao().byId(doc.id)!!)

        assertTrue(repo.updateDocumentKind(doc.id, DocumentKind.LAB_REPORT).isSuccess)
        var fresh = db.documentDao().byId(doc.id)!!
        assertTrue(fresh.userPickedType)
        assertEquals("lab_report", fresh.documentType)

        // 用旧未确认候选（不含新同步确认状态的对齐列表时以传入为准，但 userPickedType 保护类型主字段）
        val confirmList = listOf(ParsedCandidate(kind = CandidateKind.DOCUMENT_TYPE, provider = "rules", documentType = "outpatient_record"))
        assertNull(repo.confirmAll(doc.id, confirmList))
        fresh = db.documentDao().byId(doc.id)!!
        assertEquals("userPickedType 后旧类型候选不得改回", "lab_report", fresh.documentType)

        assertTrue(repo.updateDocumentKind(doc.id, null).isSuccess)
        fresh = db.documentDao().byId(doc.id)!!
        assertNull(fresh.documentType)
        assertTrue(fresh.userPickedType)
    }

    @Test
    fun confirmAllRejectsUnknownDateForObservationsInsteadOfUsingToday() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("日期妈妈")
        val doc = (repo.ingestBytesDetailed(uniqueBytes(), "d.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        val obs = ParsedCandidate(kind = CandidateKind.OBSERVATION, provider = "rules", name = "空腹血糖", valueNumeric = 7.2, valueText = "7.2", unit = "mmol/L")
        val err = repo.confirmAll(doc.id, listOf(obs))
        assertNotNull("无报告日期确认指标必须返回错误而非记成今天", err)
        assertTrue(err!!.contains("日期"))
        assertEquals(0, db.observationDao().forDocument(doc.id).size)
        assertTrue(db.documentDao().byId(doc.id)!!.confirmedIndices.isEmpty())

        val badDate = ParsedCandidate(kind = CandidateKind.DATE, provider = "user_picked", dateString = "2026-02-30")
        val err2 = repo.confirmAll(doc.id, listOf(badDate))
        assertNotNull(err2)
        assertEquals(0, db.observationDao().forDocument(doc.id).size)
    }

    @Test
    fun reassignMemberMovesDocAndDerivedRecordsAndKeepsOriginalFile() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("原妈妈")
        val dad = repo.createMember("目标爸爸")
        val mar1 = CalendarDates.parseIsoToUtcMillis("2026-03-01")!!
        val enc = repo.createManualEncounter(mom.id, mar1, "市一医院", "内科", "outpatient", "胃炎", "")
        val doc = (repo.ingestBytesDetailed(uniqueBytes(), "mis.jpg", "image/jpeg", mom.id, enc.id) as ArchiveRepository.IngestOutcome.Added).doc
        val datedDoc = CalendarDates.parseIsoToUtcMillis("2026-03-01")
        assertNull(repo.confirmAll(doc.id, listOf(
            ParsedCandidate(kind = CandidateKind.OBSERVATION, provider = "rules", name = "白细胞计数", valueNumeric = 6.3, valueText = "6.3")
        ).let { list ->
            db.documentDao().update(db.documentDao().byId(doc.id)!!.copy(documentDate = datedDoc))
            list
        }))
        assertEquals(1, db.observationDao().forDocument(doc.id).size)

        val r = repo.reassignDocumentMember(doc.id, dad.id)
        assertTrue(r.isSuccess)
        val moved = db.documentDao().byId(doc.id)!!
        assertEquals(dad.id, moved.memberId)
        assertNull(moved.encounterId)
        assertEquals(dad.id, db.observationDao().forDocument(doc.id).first().memberId)
        assertNull(db.observationDao().forDocument(doc.id).first().encounterId)
        assertTrue(repo.originalFile(moved).exists())

        // 删除原件后：派生指标保留但 documentId 解链（不留死链），物理文件清除
        val storedName = moved.storedFileName
        repo.deleteDocument(doc.id)
        assertNull(db.documentDao().byId(doc.id))
        assertTrue(db.observationDao().forDocument(doc.id).isEmpty())
        assertEquals(1, db.observationDao().forMember(dad.id).size)
        assertFalse(File(repo.originalFile(moved).parentFile, storedName).exists())
    }

    @Test
    fun exitDemoAlwaysPreservesRealImportedDocsAndDemoDeleteBlocked() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val demo = repo.loadDemoIfNeeded()
        assertTrue(demo.isDemo)
        val realDoc = (repo.ingestBytesDetailed(uniqueBytes(), "real.jpg", "image/jpeg", demo.id) as ArchiveRepository.IngestOutcome.Added).doc
        val fileBefore = repo.originalFile(realDoc)

        assertTrue(runCatching { repo.deleteMember(demo) }.isFailure)
        assertTrue(repo.originalFile(realDoc).exists())

        val (own, migrated) = repo.clearDemoAndCreateOwn("我的正式档案", migrateDemoDocs = true)
        assertEquals(1, migrated)
        assertTrue(repo.originalFile(realDoc).exists())
        val moved = dbDoc(context, realDoc.id)
        assertEquals(own.id, moved.memberId)
        assertNull(moved.encounterId)
        assertNotNull(fileBefore)
    }

    private fun dbDoc(context: Context, id: String): DocumentEntity = runBlocking {
        AppDatabase.get(context).documentDao().byId(id)!!
    }
}
