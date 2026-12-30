package com.cdcloud.medarchive.ui

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.cdcloud.medarchive.core.flow.DraftSaveResult
import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.ParsedCandidate
import com.cdcloud.medarchive.data.ArchiveRepository
import com.cdcloud.medarchive.ui.screens.planShareExportNames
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
class ReviewQueueAndShareTest {
    @Test
    fun failedBackgroundDraftSurvivesRemountOnlyForItsOwnSessionAndDocument() {
        val vm = MainViewModel(ApplicationProvider.getApplicationContext<Application>())
        vm.enqueueReview(listOf("a", "b"))
        val sid = vm.reviewQueue.value!!.sessionId
        vm.onReviewSessionOrDocShown(sid, "a")
        val original = ParsedCandidate(kind = CandidateKind.HOSPITAL, hospital = "原医院")
        val edited = original.copy(hospital = "手改医院")
        val coordinator = vm.reviewDraftCoordinator
        coordinator.onLocalEdited()
        vm.retainReviewInput(sid, "a", listOf(edited), listOf(original))
        val save = coordinator.backgroundSave("a", listOf(edited))!!
        coordinator.onSaveResult(save.seq, "a", DraftSaveResult.WriteFailed("存储空间不足"))
        vm.syncReviewDraftState()
        vm.onReviewSessionOrDocShown(sid, "a")
        assertNotNull(vm.reviewDraftState.value.error)
        assertEquals(listOf(edited), vm.reviewInput(sid, "a")?.candidates)
        assertEquals(listOf(original), vm.reviewInput(sid, "a")?.baseline)
        assertNull(vm.reviewInput(sid, "b"))
        assertNull(vm.reviewInput("other", "a"))
        vm.dismissReview()
        assertNull(vm.reviewInput(sid, "a"))
    }

    @Test
    fun reviewQueueKeepsDenominatorAndOriginalAttachCandidatesAcrossSteps() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val vm = MainViewModel(app)
        vm.enqueueReview(listOf("r1", "r2", "r3", "r4", "r5"), originEncounterId = "enc-1")
        val q1 = vm.reviewQueue.value!!
        assertEquals(5, q1.initialIds.size)
        assertEquals(5, q1.remainingIds.size)

        // 完成 3 份、跳过 0 份；队列分母 initialIds 不变，剩余逐步减少
        vm.dequeueReviewCurrent("r1")
        vm.dequeueReviewCurrent("r2")
        vm.dequeueReviewCurrent("r3")
        val q2 = vm.reviewQueue.value!!
        assertEquals(5, q2.initialIds.size)
        assertEquals(listOf("r4", "r5"), q2.remainingIds)

        // 已删除项剔除时也不改分母
        vm.pruneReviewRemaining(listOf("r5"))
        assertEquals(5, vm.reviewQueue.value!!.initialIds.size)
        assertEquals(listOf("r5"), vm.reviewQueue.value!!.remainingIds)
        vm.dismissReview()
        assertTrue(vm.reviewQueue.value == null)
    }

    @Test
    fun reviewQueueSeparatesReviewableIdsFromOriginalBatchAttachIds() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val vm = MainViewModel(app)
        vm.enqueueReview(
            ids = listOf("ready1", "ready2"),
            originEncounterId = null,
            attachCandidateIds = listOf("ready1", "ready2", "recognizing1", "failed1")
        )
        val q = vm.reviewQueue.value!!
        assertEquals(listOf("ready1", "ready2"), q.initialIds)
        assertEquals(listOf("ready1", "ready2", "recognizing1", "failed1"), q.attachCandidateIds)
    }

    @Test
    fun planShareExportNamesProducesReadableDedupedNames() {
        val d1 = ArchiveRepositoryRunHelpers.doc("血常规报告", "2026-04-18")
        val d2 = ArchiveRepositoryRunHelpers.doc("血常规报告", "2026-04-18")
        val names = planShareExportNames(listOf(d1, d2))
        assertEquals(2, names.size)
        assertTrue(names[0].startsWith("2026-04-18 ") && names[0].endsWith(".jpg"))
        assertTrue(names[1].contains("(2)"))
    }

    @Test
    fun encounterTypeNormalizationMatchesCrossEndContract() {
        assertEquals("other", ArchiveRepository.normalizeEncounterType("future_unknown"))
        assertEquals("other", ArchiveRepository.normalizeEncounterType("other"))
        assertEquals("exam", ArchiveRepository.normalizeEncounterType("exam"))
        assertEquals(setOf("outpatient", "emergency", "inpatient", "exam", "checkup", "other"), ArchiveRepository.ENCOUNTER_TYPES)
    }

    @Test
    fun reviewQueueTracksConfirmedVsSkippedAndPreservesOriginalBatchAcrossRounds() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val vm = MainViewModel(app)
        val batch9 = listOf("r1", "r2", "r3", "r4", "r5", "n6", "n7", "n8", "n9")
        // 9 份勾选只有 r1 一份就绪进入核对队列，原始批次仍为 9 份
        vm.enqueueReview(listOf("r1"), originEncounterId = null, attachCandidateIds = batch9)
        assertEquals(listOf("r1"), vm.reviewQueue.value!!.initialIds)
        assertEquals(batch9, vm.reviewQueue.value!!.attachCandidateIds)
        vm.dequeueReviewCurrent("r1", confirmed = true)
        assertEquals(emptyList<String>(), vm.reviewQueue.value!!.remainingIds)
        assertEquals(listOf("r1"), vm.reviewQueue.value!!.confirmedIds)
        assertEquals(emptyList<String>(), vm.reviewQueue.value!!.skippedIds)

        // 多份核对中跳过与确认分开统计，追加新一轮保留原始批次并清零本轮计数
        vm.startReviewRound(listOf("r2", "n6"))
        assertEquals(listOf("r2", "n6"), vm.reviewQueue.value!!.initialIds)
        assertEquals(batch9, vm.reviewQueue.value!!.attachCandidateIds)
        assertEquals(emptyList<String>(), vm.reviewQueue.value!!.confirmedIds)

        vm.dequeueReviewCurrent("r2", confirmed = false)
        vm.dequeueReviewCurrent("n6", confirmed = true)
        val q = vm.reviewQueue.value!!
        assertEquals(listOf("n6"), q.confirmedIds)
        assertEquals(listOf("r2"), q.skippedIds)
        assertEquals(emptyList<String>(), q.remainingIds)

        // 同一 ID 状态互斥：最近动作生效，绝不同时出现在确认集与跳过集
        vm.startReviewRound(listOf("x1", "x2"))
        vm.dequeueReviewCurrent("x1", confirmed = true)
        vm.dequeueReviewCurrent("x1", confirmed = false)
        val qm = vm.reviewQueue.value!!
        assertTrue("x1" !in qm.confirmedIds)
        assertEquals(listOf("x1"), qm.skippedIds)
        assertTrue(qm.confirmedIds.toSet().intersect(qm.skippedIds.toSet()).isEmpty())
    }

    @Test
    fun removeReviewDeletedKeepsOriginalBatchAndDoesNotCountAsConfirmedOrCloseDialog() {
        val app = ApplicationProvider.getApplicationContext<Application>()
        val vm = MainViewModel(app)
        val batch9 = listOf("r1") + (2..9).map { "n$it" }
        vm.enqueueReview(listOf("r1"), originEncounterId = null, attachCandidateIds = batch9)

        vm.markReviewDeleted("r1")
        val q = vm.reviewQueue.value
        assertNotNull(q)
        q!!
        assertEquals(emptyList<String>(), q.remainingIds)
        assertEquals(listOf("r1"), q.deletedIds)
        assertEquals(emptyList<String>(), q.confirmedIds)
        assertEquals(emptyList<String>(), q.skippedIds)
        assertEquals(emptyList<String>(), q.ignoredIds)
        assertEquals(listOf("r1"), q.initialIds)
        assertEquals(batch9, q.attachCandidateIds)
        assertEquals(listOf("r1"), vm.reviewDocIds.value)

        // Idempotent double mark and mutual exclusion with earlier skip
        vm.dequeueReviewCurrent("n2", confirmed = false)
        vm.markReviewDeleted("n2")
        vm.markReviewDeleted("n2")
        val q2 = vm.reviewQueue.value!!
        assertEquals(2, q2.deletedIds.size)
        assertEquals(1, q2.deletedIds.count { it == "n2" })
        assertTrue("n2" !in q2.skippedIds)
        assertTrue(q2.confirmedIds.toSet().intersect(q2.deletedIds.toSet()).isEmpty())

        // Starting another round preserves original attach batch and resets per-round deletedIds
        vm.startReviewRound(listOf("n3", "n4"))
        val q3 = vm.reviewQueue.value!!
        assertEquals(batch9, q3.attachCandidateIds)
        assertEquals(emptyList<String>(), q3.deletedIds)
        assertEquals(emptyList<String>(), q3.confirmedIds)
        assertTrue(vm.reviewDocIds.value.isNotEmpty())

        vm.dismissReview()
        assertNull(vm.reviewQueue.value)
    }
}

object ArchiveRepositoryRunHelpers {
    fun doc(title: String, dateIso: String): com.cdcloud.medarchive.data.DocumentEntity =
        com.cdcloud.medarchive.data.DocumentEntity(
            title = title, storedFileName = "stored_x.jpg", originalFilename = "orig.jpg",
            mimeType = "image/jpeg", sha256 = "sha_$title",
            documentDate = ArchiveRepository.parseIsoMillis(dateIso)
        )
}
