package com.cdcloud.medarchive.data

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.core.backup.CalendarDates
import com.cdcloud.medarchive.core.model.CandidateKind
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
import java.util.UUID

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ArchiveRepositorySafetyFixesTest {
    private fun tag() = UUID.randomUUID().toString().take(8)

    @Test
    fun reassignDocumentMemberDoesNotWipeOtherMembersConditionLinks() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("转档妈妈-${tag()}")
        val dad = repo.createMember("转档爸爸-${tag()}")
        val encMom = repo.createManualEncounter(mom.id, CalendarDates.parseIsoToUtcMillis("2026-03-01"), "仁和医院", "内科", "outpatient", "胃炎", "")
        val doc = (repo.ingestBytesDetailed("bytes-${tag()}".toByteArray(), "move.jpg", "image/jpeg", mom.id, encMom.id) as ArchiveRepository.IngestOutcome.Added).doc
        val cond = ConditionEntity(name = "疾病标签-${tag()}", encounterIds = listOf(encMom.id), documentIds = listOf(doc.id))
        db.conditionDao().upsert(cond)

        val r = repo.reassignDocumentMember(doc.id, dad.id)
        assertTrue(r.isSuccess)

        val cAfter = db.conditionDao().all().first { it.id == cond.id }
        assertTrue("转移单据不得把原成员其他就诊从疾病关联中清掉", encMom.id in cAfter.encounterIds)
        val movedDoc = db.documentDao().byId(doc.id)!!
        assertEquals(dad.id, movedDoc.memberId)
        assertNull(movedDoc.encounterId)
    }

    @Test
    fun confirmAllNeverPartiallyCommitsAndMapsRejectedByIdentityOnReorder() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("原子妈妈-${tag()}")
        val doc = (repo.ingestBytesDetailed("bytes-${tag()}".toByteArray(), "lab.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        val dateMs = CalendarDates.parseIsoToUtcMillis("2026-04-18")!!
        db.documentDao().update(db.documentDao().byId(doc.id)!!.copy(documentDate = dateMs))

        val goodObs = ParsedCandidate(kind = CandidateKind.OBSERVATION, provider = "rules", name = "空腹血糖", valueNumeric = 5.6, valueText = "5.6", unit = "mmol/L")
        val badExp = ParsedCandidate(kind = CandidateKind.EXPENSE, provider = "rules", amountYuan = "abc")
        val err = repo.confirmAll(doc.id, listOf(goodObs, badExp))
        assertNotNull("无效费用候选必须返回错误", err)
        assertEquals("整笔失败不得留下已写入的一半指标", 0, db.observationDao().forDocument(doc.id).size)
        assertTrue(db.documentDao().byId(doc.id)!!.confirmedIndices.isEmpty())

        // 构造两个已入库候选并忽略其中一个（idx=0 的 obsA），随后乱序传入列表确认：被忽略候选身份不得被确认
        val obsA = ParsedCandidate(kind = CandidateKind.OBSERVATION, provider = "rules", name = "指标A${tag()}", valueNumeric = 7.7, valueText = "7.7", unit = "mmol/L")
        val obsB = ParsedCandidate(kind = CandidateKind.OBSERVATION, provider = "rules", name = "指标B${tag()}", valueNumeric = 6.6, valueText = "6.6", unit = "mmol/L")
        db.documentDao().update(
            db.documentDao().byId(doc.id)!!.copy(
                candidatesJson = com.cdcloud.medarchive.core.model.CandidateListCodec.encode(listOf(obsA, obsB)),
                confirmedIndices = emptyList(),
                rejectedIndices = listOf(0)
            )
        )
        assertNull(repo.confirmAll(doc.id, listOf(obsB, obsA)))
        val writtenObs = db.observationDao().forDocument(doc.id)
        assertEquals("只应确认未忽略的 obsB", 1, writtenObs.size)
        assertEquals("指标A身份虽换了位置也不能被确认", obsB.valueNumeric, writtenObs[0].valueNumeric)
    }

    @Test
    fun saveDraftsCannotOverwriteConfirmedValuesOrMisalignedList() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("草稿妈妈-${tag()}")
        val doc = (repo.ingestBytesDetailed("bytes-${tag()}".toByteArray(), "d.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        val dateMs = CalendarDates.parseIsoToUtcMillis("2026-04-18")!!
        val cand = ParsedCandidate(kind = CandidateKind.OBSERVATION, provider = "rules", name = "血红蛋白", valueNumeric = 132.0, valueText = "132", unit = "g/L")
        db.documentDao().update(
            db.documentDao().byId(doc.id)!!.copy(
                documentDate = dateMs,
                candidatesJson = com.cdcloud.medarchive.core.model.CandidateListCodec.encode(listOf(cand))
            )
        )
        assertNull(repo.confirmAll(doc.id, listOf(cand)))
        val staleEdited = cand.copy(valueNumeric = 1.1, valueText = "1.1")
        repo.saveDrafts(doc.id, listOf(staleEdited))
        val after = repo.decodeCandidates(db.documentDao().byId(doc.id)!!)
        assertEquals("晚到的旧草稿不得覆盖已确认候选值", 132.0, after[0].valueNumeric)

        repo.saveDrafts(doc.id, listOf(cand.copy(name = "外部替换")))
        val afterMis = repo.decodeCandidates(db.documentDao().byId(doc.id)!!)
        assertEquals("不同 id 序列的旧草稿不得覆盖库内候选", cand.id, afterMis[0].id)
    }

    @Test
    fun clearDemoMigratesUserManualDataAndDropsOnlyFictionalSeed() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val demo = repo.loadDemoIfNeeded()
        val t = tag()
        val userHosp = "用户手录仁和医院-$t"
        val userEnc = repo.createManualEncounter(demo.id, CalendarDates.parseIsoToUtcMillis("2026-06-06"), userHosp, "全科", "outpatient", "咽炎", "两周后带报告复诊")
        val manualObsDate = System.currentTimeMillis() - 86400_000L
        val manualInd = repo.addManualObservation(demo.id, "手录血糖-$t", "5.8", "mmol/L", "3.9", "6.1", manualObsDate, null)
        val manualIndId = manualInd.id
        val userDocBytes = "real-user-bytes-$t".toByteArray()
        val userDoc = (repo.ingestBytesDetailed(userDocBytes, "user_real.jpg", "image/jpeg", demo.id) as ArchiveRepository.IngestOutcome.Added).doc

        val (own, migratedDocs) = repo.clearDemoAndCreateOwn("正式档案-$t", migrateDemoDocs = true)
        assertTrue(migratedDocs >= 1)
        assertTrue(db.memberDao().all().none { it.isDemo })

        val migratedEncs = db.encounterDao().forMember(own.id)
        assertTrue("用户在演示里手录的就诊必须保留", migratedEncs.any { it.id == userEnc.id && it.hospital == userHosp && it.summaryText == "两周后带报告复诊" })
        assertTrue("虚构种子就诊不得迁入正式档案", migratedEncs.none { it.hospital?.startsWith("虚构市") == true })
        assertTrue("全库不得残留虚构种子就诊", db.encounterDao().all().none { it.hospital == "虚构市协和第一医院" || it.hospital == "虚构市美年健康体检中心" })

        val ownObs = db.observationDao().forMember(own.id)
        assertTrue("用户手录的无单据指标必须保留", ownObs.any { it.indicatorId == manualIndId && it.valueNumeric == 5.8 })
        assertTrue("原虚构种子指标不得混入正式档案", ownObs.none { it.sourceType == "demo_seed" })
        assertEquals(own.id, db.documentDao().byId(userDoc.id)!!.memberId)
        assertTrue("虚构种子指标不得遗留在其他成员名下", db.observationDao().all().none { o -> o.encounterId != null && db.encounterDao().byId(o.encounterId)?.hospital == "虚构市协和第一医院" })
    }
}
