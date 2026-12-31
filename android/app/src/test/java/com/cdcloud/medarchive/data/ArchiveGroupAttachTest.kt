package com.cdcloud.medarchive.data

import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.MedArchiveApp
import com.cdcloud.medarchive.core.backup.BackupArchiveCodec
import com.cdcloud.medarchive.core.flow.BatchArchivePlanner
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.flow.first
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.ByteArrayOutputStream
import java.util.zip.ZipInputStream

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class ArchiveGroupAttachTest {
    private lateinit var context: MedArchiveApp
    private lateinit var db: AppDatabase
    private lateinit var repo: ArchiveRepository

    data class ExpectedRow(
        val fileName: String,
        val tag: String,
        val dateIso: String?,
        val hospital: String?,
        val department: String?,
        val memberLabel: String,
        val expectedBytes: Long,
        val expectedSha: String
    )

    private lateinit var expectedRows: List<ExpectedRow>
    private lateinit var pdfBytesByName: Map<String, ByteArray>

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        repo = ArchiveRepository(context, db)

        val zipBytes = javaClass.getResourceAsStream("/fixtures/M20.zip")!!.use {
            val bos = ByteArrayOutputStream()
            it.copyTo(bos)
            bos.toByteArray()
        }
        val entries = HashMap<String, ByteArray>()
        ZipInputStream(zipBytes.inputStream()).use { zis ->
            while (true) {
                val e = zis.nextEntry ?: break
                if (!e.isDirectory) {
                    val bos = ByteArrayOutputStream()
                    zis.copyTo(bos)
                    entries[e.name] = bos.toByteArray()
                }
                zis.closeEntry()
            }
        }
        val csvEntry = entries.entries.first { it.key.endsWith("expected.csv") }.value
        val lines = String(csvEntry, Charsets.UTF_8).removePrefix("\uFEFF")
            .lineSequence().filter { it.isNotBlank() }.toList()
        expectedRows = lines.drop(1).map { line ->
            val c = line.split(",")
            ExpectedRow(
                fileName = c[0], tag = c[1],
                dateIso = c[2].takeIf { BatchArchivePlanner.normalizeIsoDate(it) != null },
                hospital = BatchArchivePlanner.cleanHospitalDisplay(c[3]),
                department = c[4], memberLabel = c[5],
                expectedBytes = c[9].toLong(), expectedSha = c[10].trim().lowercase()
            )
        }
        pdfBytesByName = expectedRows.associate { row ->
            val hit = entries.entries.first { it.key.endsWith("/${row.fileName}") || it.key == row.fileName }.value
            row.fileName to hit
        }
        assertEquals(20, expectedRows.size)
    }

    @After
    fun tearDown() {
        db.close()
    }

    @Test
    fun m20FixtureBytesAndSha256MatchExpectedCsvExactly() {
        for (row in expectedRows) {
            val bytes = pdfBytesByName[row.fileName]!!
            assertEquals("byte size for ${row.fileName}", row.expectedBytes, bytes.size.toLong())
            assertEquals("sha256 for ${row.fileName}", row.expectedSha, BackupArchiveCodec.sha256Hex(bytes))
        }
    }

    private data class FixtureSetup(
        val member: MemberEntity,
        val eyeEnc: EncounterEntity,
        val docs: List<DocumentEntity>, // ordered M20-01..20
        val clues: List<BatchArchivePlanner.FileClue>,
        val options: List<BatchArchivePlanner.EncounterOption>
    )

    private suspend fun setupM20Fixture(): FixtureSetup {
        val member = repo.createMember("甲")
        val eyeEnc = repo.createManualEncounter(
            member.id, ArchiveRepository.parseIsoMillis("2026-03-18"), "示例医院", "眼科", "outpatient", "", ""
        )
        val docs = ArrayList<DocumentEntity>()
        for (row in expectedRows) {
            val d = repo.ingestBytes(rowBytes(row), row.fileName, "application/pdf", member.id, null)
            assertNotNull("ingest failed for ${row.fileName}", d)
            docs.add(d!!)
        }
        val clues = expectedRows.mapIndexed { idx, row ->
            BatchArchivePlanner.FileClue(
                id = docs[idx].id, memberId = member.id, encounterId = null,
                dateIso = row.dateIso, hospital = row.hospital, department = row.department
            )
        }
        val options = listOf(
            BatchArchivePlanner.EncounterOption(eyeEnc.id, member.id, "2026-03-18", "示例医院", "眼科")
        )
        return FixtureSetup(member, eyeEnc, docs, clues, options)
    }

    private fun rowBytes(row: ExpectedRow) = pdfBytesByName[row.fileName]!!

    private fun requestsFromPlan(plan: BatchArchivePlanner.Plan): List<ArchiveRepository.GroupArchiveRequest> =
        plan.groups.filter { it.target != BatchArchivePlanner.TargetSpec.Inbox }
            .map { ArchiveRepository.GroupArchiveRequest(it.target, it.docIds) }

    @Test
    fun m20EightSevenFiveCommitsFifteenCreatesOneEncounterKeepsFiveInboxAndConfirmsNothing() = runBlocking {
        val f = setupM20Fixture()
        val d1 = f.docs[0]
        db.documentDao().update(d1.copy(confirmedIndices = listOf(0)))

        val plan = BatchArchivePlanner.buildDefaultPlan(
            f.docs.map { it.id }, f.member.id, f.clues, f.options
        )
        assertEquals(15, plan.archiveCount)
        assertEquals(5, plan.inboxCount)
        assertEquals(8, plan.groups[0].docIds.size)
        assertEquals(7, plan.groups[1].docIds.size)

        // 只预览未提交：数据库零写入
        assertEquals(1, db.encounterDao().all().size)
        assertTrue(f.docs.all { db.documentDao().byId(it.id)!!.encounterId == null })

        val res = repo.attachGroupsAtomically(
            f.member.id, "commit-1", "m20", plan.inboxCount, requestsFromPlan(plan)
        )
        assertEquals(ArchiveRepository.GroupAttachStatus.COMMITTED, res.status)
        assertEquals(15, res.attachedCount)
        assertEquals(5, res.leftInInboxCount)
        assertEquals(1, res.createdEncounterCount)
        assertEquals("已添加 15 份 · 5 份待整理", res.message)

        for (i in 0..7) assertEquals(f.eyeEnc.id, db.documentDao().byId(f.docs[i].id)!!.encounterId)
        val newEncIds = f.docs.subList(8, 15).map { db.documentDao().byId(it.id)!!.encounterId }.toSet()
        assertEquals(1, newEncIds.size)
        val newEnc = db.encounterDao().byId(newEncIds.first()!!)!!
        assertEquals(ArchiveRepository.parseIsoMillis("2026-04-22"), newEnc.encounterDate)
        assertEquals("云杉示例医院", newEnc.hospital)
        for (i in 15..19) assertNull(db.documentDao().byId(f.docs[i].id)!!.encounterId)
        assertEquals(2, db.encounterDao().all().size)
        assertEquals(listOf(0), db.documentDao().byId(d1.id)!!.confirmedIndices)

        val receipt = res.receipt!!
        assertEquals(15, receipt.groups.sumOf { it.addedDocIds.size })

        // 正常整体撤销：15 份退回原位置待整理，新建就诊保留，原件哈希与确认状态不变
        val undo = repo.undoGroupAttach(receipt)
        assertEquals(15, undo.detachedCount)
        assertEquals(0, undo.notDetachedCount)
        assertEquals(2, db.encounterDao().all().size)
        for (d in f.docs) {
            assertNull(db.documentDao().byId(d.id)!!.encounterId)
            val file = repo.originalFile(db.documentDao().byId(d.id)!!)
            assertTrue(file.exists())
            assertEquals(d.sha256, BackupArchiveCodec.sha256Hex(file.readBytes()))
        }
        assertEquals(listOf(0), db.documentDao().byId(d1.id)!!.confirmedIndices)

        // 重复撤销幂等
        val undo2 = repo.undoGroupAttach(receipt)
        assertEquals(0, undo2.detachedCount)
    }

    @Test
    fun t10SecondGroupWriteFailureRollsBackEverythingIncludingCreatedEncountersAndRetriesClean() = runBlocking {
        val f = setupM20Fixture()
        val plan = BatchArchivePlanner.buildDefaultPlan(f.docs.map { it.id }, f.member.id, f.clues, f.options)
        val reqs = requestsFromPlan(plan)

        repo.groupAttachFaultHookForTest = { idx -> if (idx == 1) throw RuntimeException("injected failure in group 2") }
        val failed = repo.attachGroupsAtomically(f.member.id, "c-fail", "m20", 5, reqs)
        assertEquals(ArchiveRepository.GroupAttachStatus.FAILED, failed.status)
        assertNull(failed.receipt)
        assertEquals("only original eye encounter remains", 1, db.encounterDao().all().size)
        for (d in f.docs) {
            val now = db.documentDao().byId(d.id)!!
            assertNull("first group link must roll back too", now.encounterId)
            assertTrue(repo.originalFile(now).exists())
        }

        repo.groupAttachFaultHookForTest = null
        val retry = repo.attachGroupsAtomically(f.member.id, "c-fail", "m20", 5, reqs)
        assertEquals(ArchiveRepository.GroupAttachStatus.COMMITTED, retry.status)
        assertEquals(15, retry.attachedCount)
        assertEquals(2, db.encounterDao().all().size)
    }

    @Test
    fun t10MovedFileMissingTargetCrossMemberAndDuplicateAcrossGroupsAllAbortAtomically() = runBlocking {
        val f = setupM20Fixture()
        val other = repo.createManualEncounter(f.member.id, ArchiveRepository.parseIsoMillis("2026-03-01"), "别的医院", "", "outpatient", "", "")
        val yi = repo.createMember("乙")

        // 1) 提交前移走一份（M20-05 已被并发移到 other）
        val movedId = f.docs[4].id
        db.documentDao().update(db.documentDao().byId(movedId)!!.copy(encounterId = other.id))
        val plan = BatchArchivePlanner.buildDefaultPlan(f.docs.map { it.id }, f.member.id, f.clues, f.options)
        val movedRes = repo.attachGroupsAtomically(f.member.id, "m1", "m20", 5, requestsFromPlan(plan))
        assertEquals(ArchiveRepository.GroupAttachStatus.FAILED, movedRes.status)
        assertEquals("moved file target untouched, no new encounters", 2, db.encounterDao().all().size)
        assertEquals(other.id, db.documentDao().byId(movedId)!!.encounterId)
        assertNull(db.documentDao().byId(f.docs[0].id)!!.encounterId)

        // 2) 跨组重复同一文件 ID
        val dupRes = repo.attachGroupsAtomically(
            f.member.id, "m2", "m20", 0,
            listOf(
                ArchiveRepository.GroupArchiveRequest(BatchArchivePlanner.TargetSpec.Existing(f.eyeEnc.id), listOf(f.docs[0].id)),
                ArchiveRepository.GroupArchiveRequest(BatchArchivePlanner.TargetSpec.NewGroup("2026-05-01|x", "2026-05-01", "X医院", null), listOf(f.docs[0].id))
            )
        )
        assertEquals(ArchiveRepository.GroupAttachStatus.FAILED, dupRes.status)
        assertEquals(2, db.encounterDao().all().size)
        assertNull(db.documentDao().byId(f.docs[0].id)!!.encounterId)

        // 3) 目标失效（ghost encounter）整批拒绝，不偷写别处
        val ghostRes = repo.attachGroupsAtomically(
            f.member.id, "m3", "m20", 0,
            listOf(ArchiveRepository.GroupArchiveRequest(BatchArchivePlanner.TargetSpec.Existing("ghost-enc"), listOf(f.docs[1].id)))
        )
        assertEquals(ArchiveRepository.GroupAttachStatus.FAILED, ghostRes.status)
        assertNull(db.documentDao().byId(f.docs[1].id)!!.encounterId)

        // 4) 跨成员文件混入整批回滚
        val crossDoc = f.docs[2]
        db.documentDao().update(crossDoc.copy(memberId = yi.id))
        val crossRes = repo.attachGroupsAtomically(
            f.member.id, "m4", "m20", 0,
            listOf(ArchiveRepository.GroupArchiveRequest(BatchArchivePlanner.TargetSpec.Existing(f.eyeEnc.id), listOf(f.docs[3].id, crossDoc.id)))
        )
        assertEquals(ArchiveRepository.GroupAttachStatus.FAILED, crossRes.status)
        assertNull(db.documentDao().byId(f.docs[3].id)!!.encounterId)
    }

    @Test
    fun t11UndoSkipsManuallyMovedFileRollsBackOnMidFailureAndPreservesPreExistingLinks() = runBlocking {
        val f = setupM20Fixture()
        // 预先已关联的旧背景文件（不应被本次撤销解绑）
        val bgDoc = repo.ingestBytes("pre-existing-bg".toByteArray(), "bg.pdf", "application/pdf", f.member.id, f.eyeEnc.id)!!

        val plan = BatchArchivePlanner.buildDefaultPlan(f.docs.map { it.id }, f.member.id, f.clues, f.options)
        val res = repo.attachGroupsAtomically(f.member.id, "u1", "m20", 5, requestsFromPlan(plan))
        assertEquals(ArchiveRepository.GroupAttachStatus.COMMITTED, res.status)
        val receipt = res.receipt!!

        val otherEnc = repo.createManualEncounter(f.member.id, null, "乙医院", "", "outpatient", "", "")
        // 撤销前用户手动把 M20-03 转走
        val movedDocId = f.docs[2].id
        db.documentDao().update(db.documentDao().byId(movedDocId)!!.copy(encounterId = otherEnc.id))

        // 撤销中途写失败注入 -> 整笔撤销事务回滚（已执行的第一项解绑也回滚）
        val beforeLinks = db.documentDao().all().associate { it.id to it.encounterId }
        repo.groupUndoFaultHookForTest = { idx -> if (idx == 1) throw RuntimeException("injected undo failure") }
        var threw = false
        try {
            repo.undoGroupAttach(receipt)
        } catch (_: RuntimeException) {
            threw = true
        }
        assertTrue("undo exception must propagate after rollback", threw)
        repo.groupUndoFaultHookForTest = null
        val afterFailedUndo = db.documentDao().all().associate { it.id to it.encounterId }
        assertEquals("mid-undo failure must roll back all partial detaches", beforeLinks, afterFailedUndo)

        // 重试撤销成功：撤 14 份，转走的 1 份不动，预先关联的 bgDoc 不动，新建就诊保留
        val undo = repo.undoGroupAttach(receipt)
        assertEquals(14, undo.detachedCount)
        assertEquals(1, undo.notDetachedCount)
        assertTrue(undo.message.contains("14"))
        assertEquals(otherEnc.id, db.documentDao().byId(movedDocId)!!.encounterId)
        assertEquals(f.eyeEnc.id, db.documentDao().byId(bgDoc.id)!!.encounterId)
        assertEquals(3, db.encounterDao().all().size) // eye + other + retained new
        for (i in f.docs.indices) {
            val d = db.documentDao().byId(f.docs[i].id)!!
            if (i == 2) assertEquals(otherEnc.id, d.encounterId)
            else assertNull(d.encounterId)
            assertTrue(repo.originalFile(d).exists())
        }
    }

    @Test
    fun vmCommitDeduplicatesDoubleClickAndConcurrentSubmitAndKeepsPlanOnFailure() = runBlocking {
        val app = context
        val appRepo = app.repository
        val member = appRepo.createMember("甲")
        appRepo.createManualEncounter(
            member.id, ArchiveRepository.parseIsoMillis("2026-03-18"), "示例医院", "眼科", "outpatient", "", ""
        )
        val docIds = ArrayList<String>()
        expectedRows.forEach { row ->
            val d = appRepo.ingestBytes(rowBytes(row), row.fileName, "application/pdf", member.id, null)!!
            // 注入确定的日期与医院（对应 expected.csv），模拟已落库的可靠线索，不依赖测试环境 OCR
            if (row.dateIso != null || row.hospital != null) {
                val ms = row.dateIso?.let { ArchiveRepository.parseIsoMillis(it) }
                appRepo.updateDocumentMeta(d.id, d.title, null, ms, row.hospital)
            }
            docIds.add(d.id)
        }
        val vm = MainViewModel(app)
        // 清理测试结束可能残留对共享仓库的影响：Robolectric 每用例独立 Application，但仍保存钩子清理在 finally
        try {
            vm.openGroupPlanPreview(member.id, docIds)
            val s0 = vm.groupPlanSession.value!!
            assertEquals(15, s0.plan.archiveCount)
            assertEquals(5, s0.plan.inboxCount)

            // 手调：把 16–18 三份从暂留改到新建 4月22日组（手调立即生效、写 explicitChoices）
            val newGroupKey = BatchArchivePlanner.newClusterKey("2026-04-22", "云杉示例医院")
            for (id in s0.plan.inboxDocIds.take(3)) {
                vm.setGroupPlanDocTarget(
                    id, BatchArchivePlanner.TargetSpec.NewGroup(newGroupKey, "2026-04-22", "云杉示例医院", null)
                )
            }
            val sManual = vm.groupPlanSession.value!!
            assertEquals(18, sManual.plan.archiveCount)
            assertEquals(2, sManual.plan.inboxCount)
            assertTrue(sManual.explicitChoices.isNotEmpty())

            // 注入一次提交失败 -> 会话与手调保留、submitting 复位、可重试
            appRepo.groupAttachFaultHookForTest = { idx -> if (idx == 0) throw RuntimeException("vm injected fail") }
            val failRes = vm.commitGroupPlanSession()
            assertEquals(ArchiveRepository.GroupAttachStatus.FAILED, failRes.status)
            val afterFail = vm.groupPlanSession.value
            assertNotNull("session must survive failure", afterFail)
            assertFalse(afterFail!!.submitting)
            assertEquals(18, afterFail.plan.archiveCount)
            assertNotNull(afterFail.errorMessage)
            appRepo.groupAttachFaultHookForTest = null

            // 并发双击提交：只执行一次，只创建一个新就诊
            val (r1, r2) = coroutineScope {
                val a = async { vm.commitGroupPlanSession() }
                val b = async { vm.commitGroupPlanSession() }
                Pair(a.await(), b.await())
            }
            val statuses = listOf(r1.status, r2.status)
            assertTrue("one committed or second in-flight/empty, got $statuses", statuses.contains(ArchiveRepository.GroupAttachStatus.COMMITTED))
            assertFalse(statuses.count { it == ArchiveRepository.GroupAttachStatus.COMMITTED } > 1)
            assertNull("session closed after success", vm.groupPlanSession.value)
            assertEquals("only 1 new encounter created total (eye + 1 new = 2)", 2, appRepo.encounters.first().size)

            // 归档 18 份，余下 2 份留在待整理
            val allDocs = appRepo.documents.first()
            assertEquals(18, allDocs.count { it.encounterId != null })
            assertEquals(2, allDocs.count { it.encounterId == null })
        } finally {
            appRepo.groupAttachFaultHookForTest = null
            appRepo.groupUndoFaultHookForTest = null
        }
    }

}
