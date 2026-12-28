package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.flow.ReviewCompletionPolicy
import org.junit.Assert.*
import org.junit.Test

class BatchSurvivalPolicyTest {
    private val batch9 = listOf("r1") + (2..9).map { "n$it" }

    @Test
    fun deleteSoleReviewableOfNineKeepsSessionAndGivesEightAttachAndOneDeleted() {
        val surviving = ReviewCompletionPolicy.survivingBatchUnfiledIds(
            attachCandidateIds = batch9,
            initialIds = listOf("r1"),
            aliveUnfiledIds = batch9, // Room Flow 尚未发射新列表，仍含刚删的 r1
            deletedIds = listOf("r1")
        )
        assertEquals(8, surviving.size)
        assertFalse("r1" in surviving)

        val action = ReviewCompletionPolicy.decideAfterDelete(
            remainingQueueIds = emptyList(),
            survivingUnfiledIds = surviving,
            originEncounterId = null
        )
        assertEquals(ReviewCompletionPolicy.AfterDeleteAction.SHOW_SUMMARY, action)
    }

    @Test
    fun deleteSoleReviewableWithTwoNewlyReadyOffersContinueReviewForExactlyThoseTwo() {
        val surviving = (2..9).map { "n$it" }
        val readySet = setOf("n2", "n3")
        val late = ReviewCompletionPolicy.computeLateReviewable(
            scopeIds = surviving,
            initialIds = listOf("r1"),
            isReady = { it in readySet },
            isReviewComplete = { false }
        )
        assertEquals(listOf("n2", "n3"), late.lateIds)
        assertEquals(2, late.newlyReadyCount)
        assertFalse("r1" in late.lateIds)

        val action = ReviewCompletionPolicy.decideAfterDelete(
            remainingQueueIds = emptyList(),
            survivingUnfiledIds = surviving,
            originEncounterId = null,
            hasLateReviewable = late.lateIds.isNotEmpty()
        )
        assertEquals(ReviewCompletionPolicy.AfterDeleteAction.SHOW_SUMMARY, action)
    }

    @Test
    fun deleteOnlyDocumentWithNothingElseSurvivingClosesNormally() {
        val surviving = ReviewCompletionPolicy.survivingBatchUnfiledIds(
            attachCandidateIds = listOf("only"), initialIds = listOf("only"),
            aliveUnfiledIds = listOf("only"), deletedIds = listOf("only")
        )
        assertTrue(surviving.isEmpty())
        assertEquals(
            ReviewCompletionPolicy.AfterDeleteAction.CLOSE_SESSION,
            ReviewCompletionPolicy.decideAfterDelete(emptyList(), surviving, null)
        )
    }

    @Test
    fun allRemainingBatchAlreadyAttachedElsewhereClosesRatherThanShowingEmptyArchive() {
        val surviving = ReviewCompletionPolicy.survivingBatchUnfiledIds(
            attachCandidateIds = batch9, initialIds = listOf("r1"),
            aliveUnfiledIds = listOf("r1"), deletedIds = listOf("r1")
        )
        assertTrue(surviving.isEmpty())
        assertEquals(
            ReviewCompletionPolicy.AfterDeleteAction.CLOSE_SESSION,
            ReviewCompletionPolicy.decideAfterDelete(emptyList(), surviving, null)
        )
    }

    @Test
    fun deleteCurrentWhileRemainingQueueNotEmptyContinuesNext() {
        assertEquals(
            ReviewCompletionPolicy.AfterDeleteAction.ADVANCE_NEXT,
            ReviewCompletionPolicy.decideAfterDelete(listOf("r3"), listOf("n2"), null)
        )
    }

    @Test
    fun originEncounterPreservesReturnOrOffersRemainingReview() {
        assertEquals(
            ReviewCompletionPolicy.AfterDeleteAction.CLOSE_SESSION,
            ReviewCompletionPolicy.decideAfterDelete(emptyList(), emptyList(), "enc-1", hasLateReviewable = false)
        )
        assertEquals(
            ReviewCompletionPolicy.AfterDeleteAction.SHOW_SUMMARY,
            ReviewCompletionPolicy.decideAfterDelete(emptyList(), emptyList(), "enc-1", hasLateReviewable = true)
        )
    }

    @Test
    fun survivingIdsKeepOriginalBatchOrderAndExcludeNonBatchOrAttachedOrDeleted() {
        val ids = ReviewCompletionPolicy.survivingBatchUnfiledIds(
            attachCandidateIds = listOf("b", "a", "b", "c"),
            initialIds = listOf("fallback"),
            aliveUnfiledIds = listOf("a", "c", "outside", "b"),
            deletedIds = listOf("c")
        )
        assertEquals(listOf("b", "a"), ids)
    }
}
