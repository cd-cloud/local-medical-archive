package com.cdcloud.medarchive.data

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.core.backup.CalendarDates
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ArchiveRepositoryMaintenanceTest {

    @Test
    fun editAndDeleteMaintainRecordsWithoutLosingOriginalFiles() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈", birthYear = 1960)

        // 1. 新建就诊后支持改日期、医院与类型（体检），用于体检对比筛选
        val mar18 = CalendarDates.parseIsoToUtcMillis("2026-03-18")!!
        val enc = repo.createManualEncounter(mom.id, mar18, "市一医院", "内科", "outpatient", "体检", "例行检查")
        repo.updateEncounter(enc.id, mar18, "市二医院", "体检科", "checkup", "", "")
        val updatedEnc = db.encounterDao().byId(enc.id)!!
        assertEquals("checkup", updatedEnc.encounterType)
        assertEquals("市二医院", updatedEnc.hospital)
        assertEquals("2026-03-18", ArchiveRepository.formatDate(updatedEnc.encounterDate!!))

        // 2. 单据关联指标、用药、费用后：删除就诊分组只退回待整理，绝不删原件文件与指标数据
        val doc = (repo.ingestBytesDetailed("report-bytes".toByteArray(), "体检.pdf", "application/pdf", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        repo.organizeDocuments(listOf(doc.id), mom.id, mar18, "市二医院", null, existingEncounterId = enc.id)
        val ind = repo.findOrCreateIndicator("空腹血糖")
        db.observationDao().upsert(ObservationEntity(memberId = mom.id, encounterId = enc.id, indicatorId = ind.id, documentId = doc.id, observedAt = mar18, valueNumeric = 6.0, unit = "mmol/L"))

        repo.deleteEncounterKeepingData(enc.id)
        assertNull(db.encounterDao().byId(enc.id))
        val docAfter = db.documentDao().byId(doc.id)!!
        assertNull("删除分组后单据应退回待整理", docAfter.encounterId)
        assertTrue("原件照片绝不能被删除", repo.originalFile(docAfter).exists())
        val obsAll = db.observationDao().all().filter { it.documentId == doc.id }
        assertEquals("指标记录应保留而不是连带删除", 1, obsAll.size)
        assertNull(obsAll.first().encounterId)

        // 3. 已入库指标可修改与删除
        val obs = obsAll.first()
        repo.updateObservation(obs.id, "7.2", "mmol/L", "3.9", "6.1", mar18, null)
        val updatedObs = db.observationDao().byId(obs.id)!!
        assertEquals(7.2, updatedObs.valueNumeric!!, 0.0001)
        assertEquals(6.1, updatedObs.referenceHigh!!, 0.0001)
        repo.deleteObservation(obs.id)
        assertNull(db.observationDao().byId(obs.id))

        // 4. 独立手动记指标不生成空就诊，且可以指定有效就诊
        val encCountBefore = db.encounterDao().all().size
        val dayLocal = CalendarDates.utcMillisToLocalDate(mar18).atStartOfDay(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli()
        repo.addManualObservation(mom.id, "肌酐", "70", "umol/L", "41", "81", dayLocal, null)
        assertEquals("独立记指标就诊数不能增加", encCountBefore, db.encounterDao().all().size)

        // 5. 费用与报销可编辑、可删除（原发票保留）
        val expId = db.expenseDao().all().let { existing ->
            if (existing.isNotEmpty()) existing.first().id else "new-exp"
        }
        if (expId == "new-exp") {
            db.expenseDao().upsert(ExpenseEntity(id = expId, memberId = mom.id, expenseDate = mar18, totalAmountCents = 10000))
        }
        repo.updateExpense(expId, 10000, 3000, 7000, 4000, "partial", mar18)
        val exp = db.expenseDao().byId(expId)!!
        assertEquals(4000L, exp.reimbursedAmountCents)
        assertEquals("partial", exp.reimbursementStatus)
        repo.deleteExpense(expId)
        assertNull(db.expenseDao().byId(expId))
        assertTrue("删费用后原单据照片仍在", repo.originalFile(docAfter).exists())

        // 6. 用药编辑与删除、成员信息编辑
        db.medicationDao().upsert(MedicationEntity(id = "med-x", memberId = mom.id, drugName = "二甲双胍", dosage = "0.5g"))
        repo.updateMedication("med-x", "二甲双胍缓释片", "0.5g", "每日2次", "长期", null)
        assertEquals("二甲双胍缓释片", db.medicationDao().byId("med-x")!!.drugName)
        repo.deleteMedication("med-x")
        assertNull(db.medicationDao().byId("med-x"))

        repo.updateMember(mom.id, "老妈", 1959, "青霉素过敏")
        val mAfter = db.memberDao().byId(mom.id)!!
        assertEquals("老妈", mAfter.displayName)
        assertEquals(1959, mAfter.birthYear)
        assertNotNull(mAfter.notes)
    }
}
