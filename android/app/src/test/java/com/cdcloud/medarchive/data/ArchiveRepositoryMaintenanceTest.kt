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

    private fun newBytes(tag: String) = ("bytes-$tag-" + java.util.UUID.randomUUID().toString()).toByteArray()

    @Test
    fun attachDocumentsRollsBackWholeBatchOnCrossMemberMissingOrMovedDoc() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val dad = repo.createMember("爸爸")
        val mar1 = CalendarDates.parseIsoToUtcMillis("2026-03-01")!!
        val encA = repo.createManualEncounter(mom.id, mar1, "市一医院", "内分泌科", "outpatient", "", "")
        val encB = repo.createManualEncounter(mom.id, mar1, "市一医院", "眼科", "outpatient", "", "")
        val encDad = repo.createManualEncounter(dad.id, mar1, "市一医院", "内科", "outpatient", "", "")

        val d1 = (repo.ingestBytesDetailed(newBytes("d1"), "d1.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        val d2 = (repo.ingestBytesDetailed(newBytes("d2"), "d2.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        val dadDoc = (repo.ingestBytesDetailed(newBytes("dd"), "dd.jpg", "image/jpeg", dad.id) as ArchiveRepository.IngestOutcome.Added).doc

        // 混入跨成员单据 → 整批失败且无任何部分关联
        val cross = repo.attachDocuments(mom.id, encA.id, listOf(d1.id, dadDoc.id))
        assertEquals(ArchiveRepository.AttachStatus.FAILED, cross.status)
        assertNull(db.documentDao().byId(d1.id)!!.encounterId)
        assertEquals(dad.id, db.documentDao().byId(dadDoc.id)!!.memberId)
        assertNull(cross.token)

        // 混入不存在单据 → 整批回滚
        val missing = repo.attachDocuments(mom.id, encA.id, listOf(d1.id, "missing-doc-id"))
        assertEquals(ArchiveRepository.AttachStatus.FAILED, missing.status)
        assertNull(db.documentDao().byId(d1.id)!!.encounterId)

        // 已改放到其他就诊的单据 → 整批回滚，绝不自动移动
        assertTrue(repo.attachDocuments(mom.id, encB.id, listOf(d2.id)).isSuccess)
        val moved = repo.attachDocuments(mom.id, encA.id, listOf(d1.id, d2.id))
        assertEquals(ArchiveRepository.AttachStatus.FAILED, moved.status)
        assertNull(db.documentDao().byId(d1.id)!!.encounterId)
        assertEquals(encB.id, db.documentDao().byId(d2.id)!!.encounterId)

        // 目标就诊属于其他成员或不存在 → 失败
        assertEquals(ArchiveRepository.AttachStatus.FAILED, repo.attachDocuments(mom.id, encDad.id, listOf(d1.id)).status)
        assertEquals(ArchiveRepository.AttachStatus.FAILED, repo.attachDocuments(mom.id, "no-such-enc", listOf(d1.id)).status)
        assertEquals(ArchiveRepository.AttachStatus.FAILED, repo.attachDocuments(mom.id, encA.id, emptyList()).status)
        assertNull(db.documentDao().byId(d1.id)!!.encounterId)

        // 去重 + 全部已在本次时不产生新增或撤销 token
        val dup = repo.attachDocuments(mom.id, encA.id, listOf(d1.id, d1.id, d1.id))
        assertTrue(dup.isSuccess)
        assertEquals(listOf(d1.id), dup.addedDocIds)
        assertEquals("已添加 1 份文件", dup.message)
        val again = repo.attachDocuments(mom.id, encA.id, listOf(d1.id))
        assertEquals(ArchiveRepository.AttachStatus.ALREADY_IN_TARGET, again.status)
        assertTrue(again.addedDocIds.isEmpty())
        assertEquals(listOf(d1.id), again.alreadyDocIds)
        assertNull(again.token)
    }

    @Test
    fun attachSyncsDerivedAndConditionsAndUndoPreservesManualAndSharedData() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val mar1 = CalendarDates.parseIsoToUtcMillis("2026-03-01")!!
        val encA = repo.createManualEncounter(mom.id, mar1, "市一医院", "内分泌科", "outpatient", "", "")
        val encB = repo.createManualEncounter(mom.id, mar1, "市一医院", "眼科", "outpatient", "", "")
        val encC = repo.createManualEncounter(mom.id, mar1, "市二医院", "体检科", "checkup", "", "")

        val d1 = (repo.ingestBytesDetailed(newBytes("a1"), "a1.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        val d2 = (repo.ingestBytesDetailed(newBytes("a2"), "a2.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        val dAlready = (repo.ingestBytesDetailed(newBytes("a3"), "a3.jpg", "image/jpeg", mom.id, encA.id) as ArchiveRepository.IngestOutcome.Added).doc

        // 预置确认状态、报告日期与候选，验证 attach 与 undo 都不改动
        repo.saveRecognition(d1.id, "检验报告\n2026-03-01\n市一医院\n空腹血糖 7.2 mmol/L 3.9-6.1", "test", null)
        val cands1 = listOf(com.cdcloud.medarchive.core.model.ParsedCandidate(
            kind = com.cdcloud.medarchive.core.model.CandidateKind.OBSERVATION, provider = "test",
            name = "空腹血糖", valueNumeric = 7.2, valueText = "7.2", unit = "mmol/L", referenceLow = 3.9, referenceHigh = 6.1
        ))
        assertNull(repo.confirmAll(d1.id, cands1))
        val beforeConfirm = db.documentDao().byId(d1.id)!!
        assertNotNull(beforeConfirm.documentDate)
        assertEquals(listOf(0), beforeConfirm.confirmedIndices)

        // 派生记录：无归属、已有其他归属、无 documentId 的手录记录
        val ind = repo.findOrCreateIndicator("肌酐")
        db.observationDao().upsert(ObservationEntity(id = "obs-null", memberId = mom.id, documentId = d1.id, indicatorId = ind.id, observedAt = mar1, valueNumeric = 60.0))
        db.observationDao().upsert(ObservationEntity(id = "obs-encC", memberId = mom.id, encounterId = encC.id, documentId = d1.id, indicatorId = ind.id, observedAt = mar1, valueNumeric = 61.0))
        db.observationDao().upsert(ObservationEntity(id = "obs-manual-no-doc", memberId = mom.id, documentId = null, indicatorId = ind.id, observedAt = mar1, valueNumeric = 62.0))
        db.expenseDao().upsert(ExpenseEntity(id = "exp-d2", memberId = mom.id, documentId = d2.id, totalAmountCents = 12345L))
        db.medicationDao().upsert(MedicationEntity(id = "med-d2", memberId = mom.id, documentId = d2.id, drugName = "二甲双胍"))

        // 疾病标签：d1+d2 支撑 / d1+dAlready 共享支撑 / 纯手动标签
        db.conditionDao().upsert(ConditionEntity(id = "cond-new", name = "糖尿病A", encounterIds = listOf(encB.id), documentIds = listOf(d1.id, d2.id)))
        db.conditionDao().upsert(ConditionEntity(id = "cond-shared", name = "高血压A", documentIds = listOf(d1.id, dAlready.id)))
        db.conditionDao().upsert(ConditionEntity(id = "cond-manual", name = "手动标签", encounterIds = listOf(encA.id), documentIds = emptyList()))

        val res = repo.attachDocuments(mom.id, encA.id, listOf(d1.id, d2.id, dAlready.id, d1.id))
        assertTrue(res.isSuccess)
        assertEquals(setOf(d1.id, d2.id), res.addedDocIds.toSet())
        assertEquals(listOf(dAlready.id), res.alreadyDocIds)
        assertEquals(encA.id, db.documentDao().byId(d1.id)!!.encounterId)
        assertEquals(mar1, db.documentDao().byId(d1.id)!!.documentDate)
        assertEquals(beforeConfirm.confirmedIndices, db.documentDao().byId(d1.id)!!.confirmedIndices)
        assertEquals(encA.id, db.observationDao().byId("obs-null")!!.encounterId)
        assertEquals("已有其他归属的派生记录不能被覆盖", encC.id, db.observationDao().byId("obs-encC")!!.encounterId)
        assertNull(db.observationDao().byId("obs-manual-no-doc")!!.encounterId)
        assertEquals(encA.id, db.expenseDao().byId("exp-d2")!!.encounterId)
        assertEquals(encA.id, db.medicationDao().byId("med-d2")!!.encounterId)
        assertTrue(encA.id in db.conditionDao().all().first { it.id == "cond-new" }.encounterIds)
        assertTrue(encA.id in db.conditionDao().all().first { it.id == "cond-shared" }.encounterIds)

        // 把 d1 挪到 encB（模拟撤销前已被改放）→ 撤销不能强行改回，也不能清理 encB 上的归属
        db.documentDao().update(db.documentDao().byId(d1.id)!!.copy(encounterId = encB.id))
        val undoMsg = repo.undoAttach(res.token!!)
        assertTrue(undoMsg.isNotBlank())

        assertEquals("撤销不得覆盖后来改放的新状态", encB.id, db.documentDao().byId(d1.id)!!.encounterId)
        assertNull("本次撤销新增且未改放的 d2 应退回待整理", db.documentDao().byId(d2.id)!!.encounterId)
        assertEquals("原本已在本次的文件不在撤销范围", encA.id, db.documentDao().byId(dAlready.id)!!.encounterId)
        assertTrue(repo.originalFile(d1).exists() && repo.originalFile(d2).exists())

        assertEquals(encA.id, db.observationDao().byId("obs-null")!!.encounterId)
        assertNull(db.expenseDao().byId("exp-d2")!!.encounterId)
        assertNull(db.medicationDao().byId("med-d2")!!.encounterId)
        assertEquals(encC.id, db.observationDao().byId("obs-encC")!!.encounterId)
        assertNull(db.observationDao().byId("obs-manual-no-doc")!!.encounterId)
        assertEquals("原确认结果保留", beforeConfirm.confirmedIndices, db.documentDao().byId(d1.id)!!.confirmedIndices)

        // cond-new：已无 encA 内支撑单据（d2 已解绑、d1 不在 encA）→ 移除 encA，保留 encB
        val condNew = db.conditionDao().all().first { it.id == "cond-new" }
        assertTrue(encA.id !in condNew.encounterIds)
        assertTrue(encB.id in condNew.encounterIds)
        // cond-shared：encA 内还有 dAlready 支撑 → 保留 encA
        assertTrue(encA.id in db.conditionDao().all().first { it.id == "cond-shared" }.encounterIds)
        assertTrue(encA.id in db.conditionDao().all().first { it.id == "cond-manual" }.encounterIds)
    }

    @Test
    fun createAndAttachIsAtomicAndUndoKeepsCreatedEncounterAndOriginals() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val mar10 = CalendarDates.parseIsoToUtcMillis("2026-03-10")!!
        val otherEnc = repo.createManualEncounter(mom.id, mar10, "市二医院", "眼科", "outpatient", "", "")
        val d1 = (repo.ingestBytesDetailed(newBytes("c1"), "c1.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        val countBefore = db.encounterDao().forMember(mom.id).size

        // 关联目标不合法 → 新建分组一并回滚，不留空就诊
        assertEquals(ArchiveRepository.AttachStatus.FAILED, repo.createAndAttach(mom.id, listOf("not-exist"), mar10, "市一医院", "内分泌科", "outpatient", null).status)
        assertEquals(ArchiveRepository.AttachStatus.FAILED, repo.createAndAttach(mom.id, emptyList(), mar10, "市一医院", "内分泌科", "outpatient", null).status)
        assertEquals(countBefore, db.encounterDao().forMember(mom.id).size)

        // 正常新建并添加
        val res = repo.createAndAttach(mom.id, listOf(d1.id, d1.id), mar10, "市第一医院", "内分泌科", "outpatient", "糖尿病", null)
        assertTrue(res.isSuccess)
        assertEquals(1, res.addedDocIds.size)
        val newEncId = res.encounterId
        assertEquals(countBefore + 1, db.encounterDao().forMember(mom.id).size)
        assertEquals(newEncId, db.documentDao().byId(d1.id)!!.encounterId)

        // 新建后撤销：文件移出退回待整理、原件与分组保留
        val msg1 = repo.undoAttach(res.token!!)
        assertTrue(msg1.contains("就诊分组仍保留"))
        assertNull(db.documentDao().byId(d1.id)!!.encounterId)
        assertNotNull(db.encounterDao().byId(newEncId))
        assertTrue(repo.originalFile(d1).exists())

        // 再添加后先把文件改放到别的就诊再撤销：新归属不被覆盖
        assertTrue(repo.attachDocuments(mom.id, newEncId, listOf(d1.id)).let { it.isSuccess })
        db.documentDao().update(db.documentDao().byId(d1.id)!!.copy(encounterId = otherEnc.id))
        val token = ArchiveRepository.AttachToken(memberId = mom.id, encounterId = newEncId, addedDocIds = listOf(d1.id), createdEncounter = true)
        val msg2 = repo.undoAttach(token)
        assertTrue(msg2.contains("仍保留"))
        assertEquals(otherEnc.id, db.documentDao().byId(d1.id)!!.encounterId)

        // 文件行菜单「从本次就诊移出」：原件保留，派生归属解除，跨成员移出无效
        val dad = repo.createMember("爸爸")
        assertEquals(0, repo.moveOutFromEncounter(dad.id, newEncId, listOf(d1.id)))
        db.documentDao().update(db.documentDao().byId(d1.id)!!.copy(encounterId = null))
        assertTrue(repo.attachDocuments(mom.id, newEncId, listOf(d1.id)).isSuccess)
        val ind = repo.findOrCreateIndicator("尿酸")
        db.observationDao().upsert(ObservationEntity(id = "obs-mo", memberId = mom.id, encounterId = newEncId, documentId = d1.id, indicatorId = ind.id, observedAt = mar10, valueNumeric = 300.0))
        assertEquals(1, repo.moveOutFromEncounter(mom.id, newEncId, listOf(d1.id)))
        assertNull(db.documentDao().byId(d1.id)!!.encounterId)
        assertNull(db.observationDao().byId("obs-mo")!!.encounterId)
        assertNotNull(db.observationDao().byId("obs-mo"))
        assertTrue(repo.originalFile(d1).exists())
    }


    @Test
    fun attachHealsDanglingEncounterAndBackfillsNullExpenseMemberButNeverMovesRealOtherEncounter() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val dad = repo.createMember("爸爸")
        val mar1 = CalendarDates.parseIsoToUtcMillis("2026-03-01")!!
        val encA = repo.createManualEncounter(mom.id, mar1, "市一医院", "内分泌科", "outpatient", "", "")
        val encB = repo.createManualEncounter(mom.id, mar1, "市一医院", "眼科", "outpatient", "", "")

        val d1 = (repo.ingestBytesDetailed(newBytes("dang1"), "d1.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        // 模拟悬挂 encounterId（指向已不存在的就诊）与两条 memberId 不同状态的派生费用
        db.documentDao().update(d1.copy(encounterId = "ghost-enc-not-in-db"))
        db.expenseDao().upsert(ExpenseEntity(id = "exp-null-mid", memberId = null, documentId = d1.id, totalAmountCents = 5000L))
        db.expenseDao().upsert(ExpenseEntity(id = "exp-other-mid", memberId = dad.id, documentId = d1.id, totalAmountCents = 6000L))

        val res = repo.attachDocuments(mom.id, encA.id, listOf(d1.id))
        assertTrue("悬挂失效 encounterId 应按未归档安全重挂: ${res.message}", res.isSuccess)
        assertEquals(encA.id, db.documentDao().byId(d1.id)!!.encounterId)
        val expNull = db.expenseDao().byId("exp-null-mid")!!
        assertEquals(encA.id, expNull.encounterId)
        assertEquals("空 memberId 的费用补齐所属成员，避免在费用总览漏掉", mom.id, expNull.memberId)
        assertEquals(dad.id, db.expenseDao().byId("exp-other-mid")!!.memberId)

        // 真正属于另一次现存就诊的文件仍然拒绝自动移动
        val d2 = (repo.ingestBytesDetailed(newBytes("realother"), "d2.jpg", "image/jpeg", mom.id) as ArchiveRepository.IngestOutcome.Added).doc
        assertTrue(repo.attachDocuments(mom.id, encB.id, listOf(d2.id)).isSuccess)
        assertEquals(ArchiveRepository.AttachStatus.FAILED, repo.attachDocuments(mom.id, encA.id, listOf(d2.id)).status)
        assertEquals(encB.id, db.documentDao().byId(d2.id)!!.encounterId)
    }
    @Test
    fun examEncounterTypeSupportedInUpdateAndLabel() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val repo = ArchiveRepository(context)
        val db = AppDatabase.get(context)
        val mom = repo.createMember("妈妈")
        val mar1 = CalendarDates.parseIsoToUtcMillis("2026-03-01")!!
        val enc = repo.createManualEncounter(mom.id, mar1, "市一医院", "放射科", "exam", "", "")
        assertEquals("exam", enc.encounterType)
        repo.updateEncounter(enc.id, mar1, "市二医院", "超声科", "exam", "", "复查B超")
        val saved = db.encounterDao().byId(enc.id)!!
        assertEquals("exam", saved.encounterType)
        assertEquals("超声科", saved.department)
        assertEquals("检查检验", com.cdcloud.medarchive.ui.screens.encounterKindLabel("exam"))
        assertEquals("门诊", com.cdcloud.medarchive.ui.screens.encounterKindLabel("outpatient"))
        assertEquals("体检", com.cdcloud.medarchive.ui.screens.encounterKindLabel("checkup"))
    }
}
