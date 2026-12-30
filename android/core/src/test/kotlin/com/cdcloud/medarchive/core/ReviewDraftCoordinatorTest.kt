package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.flow.*
import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.ParsedCandidate
import org.junit.Assert.*
import org.junit.Test

class ReviewDraftCoordinatorTest {
    private val c1 = ParsedCandidate(id = "a", kind = CandidateKind.OBSERVATION, name = "白细胞", valueText = "6.3", provider = "rule")
    private val c2 = ParsedCandidate(id = "b", kind = CandidateKind.OBSERVATION, name = "血糖", valueText = "5.6", provider = "rule")
    private val base = listOf(c1, c2)
    private val edited1 = base.mapIndexed { i, c -> if (i == 0) c.copy(valueText = "9.88", provider = "user_picked") else c }

    @Test
    fun substantiveChangesNeverAutoConfirmOrAdvance() {
        val local = listOf(edited1.first())
        val original = listOf(c1)
        for (latest in listOf(listOf(c2), listOf(c1, c2), listOf(c1.copy(id = "new")),
            listOf(c1.copy(valueText = "8.0")), emptyList())) {
            val c = dirtyCoordinator()
            val cmd = c.request(ReviewStepKind.CONFIRM, "d", true, local).single() as ReviewStepCommand.ConfirmAll
            c.onConfirmResult(cmd.seq, DraftSaveResult.CandidatesChanged(latest, emptySet()))
            assertTrue(c.requiresReview(local, original))
            assertTrue(c.rebaseConflictAndRetry(local, original).isEmpty())
            assertTrue(c.state.dirtyLocal)
            val plan = ReviewConflictPlan(original, local, latest, emptySet(), emptySet())
            val chosen = plan.resolve(setOf("a"))
            assertEquals("9.88", chosen.single { it.name == "白细胞" }.valueText)
            assertEquals(latest, plan.resolve(emptySet()))
            if (latest == listOf(c2)) assertEquals("manual_add", chosen.last().provider)
            val seq = c.beginResolution("d")!!
            assertNull(c.beginResolution("d"))
            assertFalse(c.finishResolution(seq, DraftSaveResult.WriteFailed("full")))
            assertEquals(latest, c.state.conflictLatest)
            assertTrue(c.finishResolution(c.beginResolution("d")!!, DraftSaveResult.Saved()))
            assertNull(c.state.kind)
            assertFalse(c.state.dirtyLocal)
            assertFalse(c.state.inFlight)
        }
    }

    @Test
    fun changedConfirmedOrIgnoredItemsAreNeverReplaced() {
        val plan = ReviewConflictPlan(base, edited1, base, setOf(0), setOf(1))
        assertTrue(plan.edits.single().locked)
        assertEquals(base, plan.resolve(setOf("a", "b")))
        val c = dirtyCoordinator()
        val cmd = c.request(ReviewStepKind.SKIP, "d", true, edited1).saves().single()
        c.onSaveResult(cmd.seq, "d", DraftSaveResult.CandidatesChanged(base, setOf(0), setOf(1)))
        assertTrue(c.rebaseConflictAndRetry(edited1, base).isEmpty())
        assertTrue(c.state.dirtyLocal)
    }

    @Test
    fun backgroundWritesAreSerializedAndNeverLeaveOrEraseNewerInput() {
        val c = dirtyCoordinator()
        val cmd = c.backgroundSave("d", edited1)!!
        assertNull(c.backgroundSave("d", edited1))
        assertTrue(c.request(ReviewStepKind.SKIP, "d", true, edited1).isEmpty())
        c.onLocalEdited()
        assertTrue(c.onSaveResult(cmd.seq, "d", DraftSaveResult.Saved()).leaveSignals().isEmpty())
        assertTrue(c.state.dirtyLocal)
        c.dismissBanner()
        val failed = c.backgroundSave("d", edited1)!!
        c.onSaveResult(failed.seq, "d", DraftSaveResult.WriteFailed("full"))
        assertNotNull(c.state.error)
        assertTrue(c.state.dirtyLocal)
        assertNull(c.backgroundSave("d", edited1))
        val retry = c.retry(edited1).saves().single()
        assertTrue(c.onSaveResult(retry.seq, "d", DraftSaveResult.Saved()).leaveSignals().isEmpty())
        assertFalse(c.state.dirtyLocal)
    }

    private fun dirtyCoordinator(): ReviewDraftCoordinator {
        val c = ReviewDraftCoordinator()
        c.onLocalEdited()
        return c
    }

    private fun List<ReviewStepCommand>.saves() = filterIsInstance<ReviewStepCommand.SaveDrafts>()
    private fun List<ReviewStepCommand>.leaveSignals() = filter {
        it is ReviewStepCommand.CloseSession || it is ReviewStepCommand.SkipCurrent ||
            it is ReviewStepCommand.AdvancePure || it is ReviewStepCommand.AdvanceQueueOnly ||
            it is ReviewStepCommand.ConfirmSucceeded || it is ReviewStepCommand.OpenEncounterAndClose
    }

    @Test
    fun dirtySkipWaitsForSaveThenEmitsExactlyOneSkipAndClearsDirty() {
        val c = dirtyCoordinator()
        val cmds = c.request(ReviewStepKind.SKIP, "d1", true, edited1)
        assertEquals(1, cmds.size)
        assertTrue(cmds[0] is ReviewStepCommand.SaveDrafts)
        assertTrue(c.state.inFlight)
        assertTrue(c.state.dirtyLocal)

        val after = c.onSaveResult(cmds.saves()[0].seq, "d1", DraftSaveResult.Saved())
        assertEquals(listOf(ReviewStepCommand.SkipCurrent("d1")), after)
        assertFalse(c.state.dirtyLocal)
        assertFalse(c.state.inFlight)

        // Duplicate late callback with same seq must be ignored
        assertTrue(c.onSaveResult(cmds.saves()[0].seq, "d1", DraftSaveResult.Saved()).isEmpty())
        assertEquals(listOf(ReviewStepCommand.SkipCurrent("d1")), after)
    }

    @Test
    fun skipWriteFailureKeepsInputAndPositionAndRetryAdvancesExactlyOnce() {
        val c = dirtyCoordinator()
        val s1 = c.request(ReviewStepKind.SKIP, "d1", true, edited1).saves().single()
        val failCmds = c.onSaveResult(s1.seq, "d1", DraftSaveResult.WriteFailed("disk full", RuntimeException("io")))
        assertTrue(failCmds.isEmpty())
        assertTrue(c.state.dirtyLocal)
        assertFalse(c.state.inFlight)
        assertNotNull(c.state.error)

        val retrySave = c.retry(edited1).saves().single()
        assertNotEquals(s1.seq, retrySave.seq)
        val okCmds = c.onSaveResult(retrySave.seq, "d1", DraftSaveResult.Saved())
        assertEquals(listOf(ReviewStepCommand.SkipCurrent("d1")), okCmds)
        assertFalse(c.state.dirtyLocal)
    }

    @Test
    fun rapidClicksAcrossDifferentButtonsWhileSavingOnlyRunOnceAndAdvanceOnce() {
        val c = dirtyCoordinator()
        val first = c.request(ReviewStepKind.SKIP, "d1", true, edited1)
        assertEquals(1, first.saves().size)
        val seq = c.state.seq

        assertTrue(c.request(ReviewStepKind.SKIP, "d1", true, edited1).isEmpty())
        assertTrue(c.request(ReviewStepKind.CLOSE, "d1", true, edited1).isEmpty())
        assertTrue(c.request(ReviewStepKind.PURE_ADVANCE, "d1", true, edited1).isEmpty())
        assertTrue(c.request(ReviewStepKind.MANUAL_ADD, "d1", true, edited1, manualKind = CandidateKind.OBSERVATION).isEmpty())
        assertTrue(c.retry(edited1).isEmpty())
        assertEquals(seq, c.state.seq)
        assertTrue(c.state.inFlight)

        val done = c.onSaveResult(seq, "d1", DraftSaveResult.Saved())
        assertEquals(1, done.leaveSignals().size)
        assertTrue(done.first() is ReviewStepCommand.SkipCurrent)
    }

    @Test
    fun candidatesConflictNeverLeavesAndRebaseRetrySavesMergedLatestOrderOnce() {
        val c = dirtyCoordinator()
        val s1 = c.request(ReviewStepKind.CLOSE, "d1", true, edited1).saves().single()
        val latest = listOf(c2, c1) // pure reorder
        val fail = c.onSaveResult(s1.seq, "d1", DraftSaveResult.CandidatesChanged(latest, emptySet()))
        assertTrue(fail.isEmpty())
        assertTrue(c.state.dirtyLocal)
        assertNotNull(c.state.conflictLatest)

        // Blind retry with old snapshot order still conflicts (caller sees CandidatesChanged again)
        val blindRetry = c.retry(edited1).saves().single()
        assertTrue(c.onSaveResult(blindRetry.seq, "d1", DraftSaveResult.CandidatesChanged(latest, emptySet())).isEmpty())
        assertTrue(c.state.dirtyLocal)

        val rbCmds = c.rebaseConflictAndRetry(edited1, base)
        val replace = rbCmds.filterIsInstance<ReviewStepCommand.ReplaceRebasedCandidates>().single()
        val reSave = rbCmds.saves().single()
        assertEquals(listOf("b", "a"), replace.rebased.map { it.id })
        assertEquals("5.6", replace.rebased[0].valueText)
        assertEquals("9.88", replace.rebased[1].valueText)
        assertEquals(0, replace.droppedEditedCount)

        val done = c.onSaveResult(reSave.seq, "d1", DraftSaveResult.Saved())
        assertEquals(listOf(ReviewStepCommand.CloseSession), done)
        assertFalse(c.state.dirtyLocal)
    }

    @Test
    fun rebaseProtectsNewlyConfirmedItemsAndCountsDroppedEditedItems() {
        val local = listOf(c1.copy(valueText = "9.88"), c2.copy(valueText = "7.7"))
        val baseline = base
        val latest = listOf(c2) // c1 removed by new OCR, c2 also confirmed in DB
        val rb = ReviewDraftCoordinator.rebaseOntoLatest(local, baseline, latest, setOf(0))
        assertEquals(1, rb.droppedEditedCount)
        assertEquals("5.6", rb.candidates[0].valueText) // confirmed item uses DB value, not local edit
    }

    @Test
    fun conflictDiscardExplicitlyLeavesWithoutSavingAndKeepsNoDirtyFlag() {
        val c = dirtyCoordinator()
        val s1 = c.request(ReviewStepKind.CLOSE, "d1", true, edited1).saves().single()
        c.onSaveResult(s1.seq, "d1", DraftSaveResult.CandidatesChanged(listOf(c2, c1), emptySet()))
        val cmds = c.discardLocalAndProceed()
        assertEquals(listOf(ReviewStepCommand.CloseSession), cmds)
        assertFalse(c.state.dirtyLocal)
    }

    @Test
    fun documentMissingBlocksAutoLeaveAndBlocksRetryButAllowsExplicitDiscard() {
        val c = dirtyCoordinator()
        val s1 = c.request(ReviewStepKind.SKIP, "d1", true, edited1).saves().single()
        val cmds = c.onSaveResult(s1.seq, "d1", DraftSaveResult.DocumentMissing("d1"))
        assertTrue(cmds.isEmpty())
        assertTrue(c.state.documentMissing)
        assertTrue(c.state.dirtyLocal)
        assertTrue(c.retry(edited1).isEmpty())

        val discard = c.discardLocalAndProceed()
        assertEquals(1, discard.size)
        assertTrue(discard[0] is ReviewStepCommand.AdvanceQueueOnly) // missing doc not counted as skipped
        assertFalse(c.state.dirtyLocal)
    }

    @Test
    fun slowSaveThenUserKeepsTypingDoesNotClearNewDirtyOrAutoLeave() {
        val c = dirtyCoordinator()
        val v1 = c.state.editVersion
        val s1 = c.request(ReviewStepKind.SKIP, "d1", true, edited1).saves().single()
        assertEquals(v1, s1.expectedVersion)

        // user edits second item while save in flight
        c.onLocalEdited()
        assertTrue(c.shouldReloadFromDb().not())
        val afterOldSave = c.onSaveResult(s1.seq, "d1", DraftSaveResult.Saved())
        assertTrue(afterOldSave.isEmpty())
        assertTrue(c.state.dirtyLocal)
        assertFalse(c.state.inFlight)
        assertFalse(c.shouldReloadFromDb())

        val edited2 = listOf(c1.copy(valueText = "9.88"), c2.copy(valueText = "7.7"))
        val s2 = c.retry(edited2).saves().single()
        assertEquals(edited2, s2.snapshot)
        val afterSecond = c.onSaveResult(s2.seq, "d1", DraftSaveResult.Saved())
        assertEquals(listOf(ReviewStepCommand.SkipCurrent("d1")), afterSecond)
        assertFalse(c.state.dirtyLocal)
        assertTrue(c.shouldReloadFromDb())
    }

    @Test
    fun collapseEditorSlowSaveAfterNewerEditKeepsDirtyAndDoesNotOverwriteCandidates() {
        val c = dirtyCoordinator()
        val s1 = c.request(ReviewStepKind.COLLAPSE, "d1", true, edited1).saves().single()
        c.onLocalEdited()
        val cmds = c.onSaveResult(s1.seq, "d1", DraftSaveResult.Saved())
        assertEquals(listOf(ReviewStepCommand.CollapseEditorUi), cmds)
        assertTrue(c.state.dirtyLocal)

        // Old seq callback arriving after another operation started must not clear new inFlight
        val start2 = c.request(ReviewStepKind.MANUAL_ADD, "d1", true, edited1, manualKind = CandidateKind.OBSERVATION)
        assertTrue(start2.saves().isNotEmpty())
        val seq2 = c.state.seq
        assertTrue(c.onSaveResult(s1.seq, "d1", DraftSaveResult.Saved()).isEmpty())
        assertTrue(c.state.inFlight)
        assertEquals(seq2, c.state.seq)
    }

    @Test
    fun collapseCleanEditorNeedsNoWriteAndCollapsesImmediately() {
        val c = ReviewDraftCoordinator()
        assertEquals(listOf(ReviewStepCommand.CollapseEditorUi), c.request(ReviewStepKind.COLLAPSE, "d1", true, base))
        assertFalse(c.state.inFlight)
    }

    @Test
    fun goToEncounterWaitsForDraftSaveAndFailureDoesNotCloseOrNavigate() {
        val c = dirtyCoordinator()
        val s1 = c.request(ReviewStepKind.OPEN_ENCOUNTER, "d1", true, edited1, extraId = "enc-9").saves().single()
        assertTrue(c.onSaveResult(s1.seq, "d1", DraftSaveResult.WriteFailed("io")).isEmpty())
        assertFalse(c.state.dirtyLocal.not())
        val s2 = c.retry(edited1).saves().single()
        val ok = c.onSaveResult(s2.seq, "d1", DraftSaveResult.Saved())
        assertEquals(listOf(ReviewStepCommand.OpenEncounterAndClose("enc-9")), ok)

        val clean = ReviewDraftCoordinator()
        assertEquals(listOf(ReviewStepCommand.OpenEncounterAndClose("enc-9")),
            clean.request(ReviewStepKind.OPEN_ENCOUNTER, "d1", true, base, extraId = "enc-9"))
    }

    @Test
    fun pureAdvanceWithDirtySavesFirstInsteadOfAdvancingImmediately() {
        val c = dirtyCoordinator()
        val cmds = c.request(ReviewStepKind.PURE_ADVANCE, "d1", true, edited1)
        assertEquals(1, cmds.saves().size)
        assertTrue(cmds.leaveSignals().isEmpty())
        val done = c.onSaveResult(cmds.saves()[0].seq, "d1", DraftSaveResult.Saved())
        assertEquals(listOf(ReviewStepCommand.AdvancePure("d1")), done)
    }

    @Test
    fun postAttachDraftFailureRetriesOnlyDraftAndAdvancesOnceWithoutReAttach() {
        val c = dirtyCoordinator()
        val cmds = c.requestPostAttach("d1", edited1, advanceAfter = true)
        assertEquals(1, cmds.saves().size)
        assertTrue(cmds.leaveSignals().isEmpty())

        val s1 = cmds.saves().single()
        val fail = c.onSaveResult(s1.seq, "d1", DraftSaveResult.WriteFailed("disk full"))
        assertTrue(fail.isEmpty())
        assertEquals("d1", c.state.postAttachDocId)
        assertTrue(c.state.dirtyLocal)
        assertTrue(c.state.error!!.contains("不会重复添加"))

        // Clicking 暂时跳过 while post-attach pending also routes to draft save only (never skip/advance before save)
        val clickSkip = c.request(ReviewStepKind.SKIP, "d1", true, edited1)
        assertEquals(1, clickSkip.saves().size)
        assertTrue(clickSkip.leaveSignals().isEmpty())

        // Rapid extra clicks during retry do nothing
        assertTrue(c.request(ReviewStepKind.CLOSE, "d1", true, edited1).isEmpty())
        assertTrue(c.retry(edited1).isEmpty())

        val rSave = clickSkip.saves().single()
        val ok = c.onSaveResult(rSave.seq, "d1", DraftSaveResult.Saved())
        assertEquals(listOf(ReviewStepCommand.AdvanceQueueOnly("d1")), ok)
        assertNull(c.state.postAttachDocId)
        assertFalse(c.state.dirtyLocal)
        // Late duplicate retry / callback cannot advance a second time
        assertTrue(c.retry(edited1).isEmpty())
        assertTrue(c.onSaveResult(rSave.seq, "d1", DraftSaveResult.Saved()).isEmpty())
    }

    @Test
    fun postAttachConflictCanRebaseRetryOrExplicitDiscardWithoutReAttach() {
        val c = dirtyCoordinator()
        val s1 = c.requestPostAttach("d1", edited1, advanceAfter = true).saves().single()
        val latest = listOf(c2, c1)
        assertTrue(c.onSaveResult(s1.seq, "d1", DraftSaveResult.CandidatesChanged(latest, emptySet())).isEmpty())
        assertEquals("d1", c.state.postAttachDocId)

        val rb = c.rebaseConflictAndRetry(edited1, base)
        assertEquals(1, rb.saves().size)
        val ok = c.onSaveResult(rb.saves().single().seq, "d1", DraftSaveResult.Saved())
        assertEquals(listOf(ReviewStepCommand.AdvanceQueueOnly("d1")), ok)

        // Second scenario: explicit discard after post-attach failure still advances without attach
        val c2c = dirtyCoordinator()
        val s2 = c2c.requestPostAttach("d1", edited1, advanceAfter = true).saves().single()
        c2c.onSaveResult(s2.seq, "d1", DraftSaveResult.WriteFailed("io"))
        val d = c2c.discardLocalAndProceed()
        assertEquals(listOf(ReviewStepCommand.AdvanceQueueOnly("d1")), d)
        assertNull(c2c.state.postAttachDocId)
    }

    @Test
    fun manualAddSavesDirtyFirstThenAddsIdempotentlyAndRetryReusesCandidateId() {
        val c = dirtyCoordinator()
        val start = c.request(ReviewStepKind.MANUAL_ADD, "d1", true, edited1, manualKind = CandidateKind.OBSERVATION)
        assertEquals(1, start.saves().size)
        assertTrue(start.filterIsInstance<ReviewStepCommand.AddManual>().isEmpty())
        // double click while saving produces nothing extra
        assertTrue(c.request(ReviewStepKind.MANUAL_ADD, "d1", true, edited1, manualKind = CandidateKind.OBSERVATION).isEmpty())

        // draft save fails -> never calls addManual
        assertTrue(c.onSaveResult(start.saves()[0].seq, "d1", DraftSaveResult.WriteFailed("disk full")).isEmpty())
        assertTrue(c.state.dirtyLocal)
        assertTrue(c.state.stage == ReviewStage.SAVE_DRAFT)

        // retry saves then proceeds to AddManual
        val s2 = c.retry(edited1).saves().single()
        val addCmds = c.onSaveResult(s2.seq, "d1", DraftSaveResult.Saved())
        val add = addCmds.filterIsInstance<ReviewStepCommand.AddManual>().single()
        assertTrue(c.state.inFlight)

        // add write throws/fails -> stage stays ADD_MANUAL, input retained, retry reuses same candidateId
        assertTrue(c.onManualResult(add.seq, null, "simulated lost response").isEmpty())
        assertTrue(c.state.dirtyLocal.not()) // draft was already saved; local text clean until further edits
        val retryAdd = c.retry(edited1).filterIsInstance<ReviewStepCommand.AddManual>().single()
        assertEquals(add.candidateId, retryAdd.candidateId)
        assertEquals(add.kind, retryAdd.kind)

        val newList = edited1 + ParsedCandidate(id = add.candidateId, kind = CandidateKind.OBSERVATION, provider = "manual_add", name = "", valueText = "")
        val applied = c.onManualResult(retryAdd.seq, newList, null)
        val ok = applied.filterIsInstance<ReviewStepCommand.ApplyManualSuccess>().single()
        assertEquals(newList, ok.updatedFromRepo)
        assertEquals(add.candidateId, ok.newCandidateId)
        assertFalse(ok.keepLocalDirty)
        assertFalse(c.state.dirtyLocal)
        assertFalse(c.state.inFlight)
    }

    @Test
    fun manualAddSlowReturnAfterNewEditKeepsNewLocalValues() {
        val c = ReviewDraftCoordinator() // clean draft -> goes straight to AddManual
        val add = c.request(ReviewStepKind.MANUAL_ADD, "d1", true, base, manualKind = CandidateKind.OBSERVATION)
            .filterIsInstance<ReviewStepCommand.AddManual>().single()
        c.onLocalEdited() // user edits while addManualCandidate is in flight
        val fromRepo = base + ParsedCandidate(id = add.candidateId, kind = CandidateKind.OBSERVATION, provider = "manual_add")
        val res = c.onManualResult(add.seq, fromRepo, null).filterIsInstance<ReviewStepCommand.ApplyManualSuccess>().single()
        assertTrue(res.keepLocalDirty)
        assertTrue(c.state.dirtyLocal)
    }

    @Test
    fun manualAddWhenCleanDraftHasNoPreSaveWrite() {
        val c = ReviewDraftCoordinator()
        val cmds = c.request(ReviewStepKind.MANUAL_ADD, "d1", false, emptyList(), manualKind = CandidateKind.OBSERVATION)
        assertTrue(cmds.saves().isEmpty())
        assertEquals(1, cmds.filterIsInstance<ReviewStepCommand.AddManual>().size)
    }

    @Test
    fun confirmFailureKeepsDirtyAndStaysSuccessAdvancesOnceAndRestoreDoesNotClearDirty() {
        val c = dirtyCoordinator()
        val confirmCmd = c.request(ReviewStepKind.CONFIRM, "d1", true, edited1).filterIsInstance<ReviewStepCommand.ConfirmAll>().single()
        assertEquals(edited1, confirmCmd.snapshot)
        assertTrue(c.onConfirmResult(confirmCmd.seq, DraftSaveResult.Invalid("参考下限不能大于上限")).isEmpty())
        assertTrue(c.state.dirtyLocal)
        assertFalse(c.state.inFlight)

        val retryConfirm = c.retry(edited1).filterIsInstance<ReviewStepCommand.ConfirmAll>().single()
        assertEquals(listOf(ReviewStepCommand.ConfirmSucceeded("d1")), c.onConfirmResult(retryConfirm.seq, DraftSaveResult.Saved()))
        assertFalse(c.state.dirtyLocal)

        c.onLocalEdited()
        val r = c.request(ReviewStepKind.RESTORE_IGNORED, "d1", true, edited1).filterIsInstance<ReviewStepCommand.RestoreRejected>().single()
        assertTrue(c.onRestoreResult(r.seq, false, "io error").isEmpty())
        assertTrue(c.state.dirtyLocal)
        val r2 = c.retry(edited1).filterIsInstance<ReviewStepCommand.RestoreRejected>().single()
        c.onRestoreResult(r2.seq, true, null)
        assertTrue(c.state.dirtyLocal)
    }

    @Test
    fun confirmConflictRebaseRunsAtomicConfirmAllWithRebasedListNotPreSave() {
        val c = dirtyCoordinator()
        val cmd = c.request(ReviewStepKind.CONFIRM, "d1", true, edited1).filterIsInstance<ReviewStepCommand.ConfirmAll>().single()
        val latest = listOf(c2, c1)
        assertTrue(c.onConfirmResult(cmd.seq, DraftSaveResult.CandidatesChanged(latest, emptySet())).isEmpty())
        assertTrue(c.state.conflictLatest != null)
        assertTrue(c.state.dirtyLocal)

        val rbCmds = c.rebaseConflictAndRetry(edited1, base)
        assertTrue(rbCmds.filterIsInstance<ReviewStepCommand.SaveDrafts>().isEmpty())
        val confirm2 = rbCmds.filterIsInstance<ReviewStepCommand.ConfirmAll>().single()
        assertEquals(listOf("b", "a"), confirm2.snapshot.map { it.id })
        assertEquals("9.88", confirm2.snapshot[1].valueText)
        val done = c.onConfirmResult(confirm2.seq, DraftSaveResult.Saved())
        assertEquals(listOf(ReviewStepCommand.ConfirmSucceeded("d1")), done)
        assertFalse(c.state.dirtyLocal)
    }

    @Test
    fun openMetaAndRetryOcrDoNotProceedWhenDraftSaveFails() {
        val c = dirtyCoordinator()
        val m = c.request(ReviewStepKind.OPEN_META, "d1", true, edited1).saves().single()
        assertTrue(c.onSaveResult(m.seq, "d1", DraftSaveResult.WriteFailed("io")).isEmpty())
        val m2 = c.retry(edited1).saves().single()
        assertEquals(listOf(ReviewStepCommand.OpenMetaEditorUi), c.onSaveResult(m2.seq, "d1", DraftSaveResult.Saved()))

        val c2 = dirtyCoordinator()
        val r = c2.request(ReviewStepKind.RETRY_OCR, "d1", true, edited1).saves().single()
        assertTrue(c2.onSaveResult(r.seq, "d1", DraftSaveResult.WriteFailed("io")).isEmpty())
        val r2 = c2.retry(edited1).saves().single()
        assertEquals(listOf(ReviewStepCommand.RetryOcrUi("d1")), c2.onSaveResult(r2.seq, "d1", DraftSaveResult.Saved()))
    }

    @Test
    fun externalWorkBlocksConcurrentStepsAndFailureRetryRunsRealExternalCommand() {
        val c = dirtyCoordinator()
        val cmds = c.startExternal("delete", "d1")
        val runCmd = cmds.filterIsInstance<ReviewStepCommand.RunExternal>().single()
        assertEquals("delete", runCmd.action)
        assertEquals("d1", runCmd.docId)
        assertTrue(c.state.inFlight)
        assertTrue(c.request(ReviewStepKind.CLOSE, "d1", true, edited1).isEmpty())
        assertTrue(c.startExternal("ignore_all", "d1").isEmpty())

        assertTrue(c.onExternalResult(runCmd.seq, "删除原件失败：io").isEmpty())
        assertFalse(c.state.inFlight)
        assertTrue(c.state.dirtyLocal)
        assertNotNull(c.state.error)

        val retryCmd = c.retry(edited1).filterIsInstance<ReviewStepCommand.RunExternal>().single()
        assertEquals("delete", retryCmd.action)
        assertEquals("d1", retryCmd.docId)
        assertTrue(c.state.inFlight)
        c.onExternalResult(retryCmd.seq, null)
        assertFalse(c.state.inFlight)
        assertNull(c.state.error)
        assertTrue(c.state.dirtyLocal)
    }

    @Test
    fun manualAddFailureThenEditThenRetrySavesDirtyBeforeAddingWithSameId() {
        val c = ReviewDraftCoordinator()
        val add1 = c.request(ReviewStepKind.MANUAL_ADD, "d1", true, base, manualKind = CandidateKind.OBSERVATION)
            .filterIsInstance<ReviewStepCommand.AddManual>().single()
        c.onManualResult(add1.seq, null, "disk full")
        // User edits an existing field after add failed (dirtyLocal true while stage == ADD_MANUAL)
        c.onLocalEdited()
        assertTrue(c.state.dirtyLocal)

        val retryCmds = c.retry(edited1)
        assertTrue(retryCmds.filterIsInstance<ReviewStepCommand.AddManual>().isEmpty())
        val save = retryCmds.saves().single()
        assertEquals(edited1, save.snapshot)
        val afterSave = c.onSaveResult(save.seq, "d1", DraftSaveResult.Saved())
        val add2 = afterSave.filterIsInstance<ReviewStepCommand.AddManual>().single()
        assertEquals(add1.candidateId, add2.candidateId) // same idempotency key reused after pre-save
    }

    @Test
    fun postAttachExplicitPureAdvanceAfterFailedOpenEncounterRetriesToAdvanceNotOpenEncounter() {
        val c = dirtyCoordinator()
        val initSave = c.requestPostAttach("d1", edited1, advanceAfter = true).saves().single()
        c.onSaveResult(initSave.seq, "d1", DraftSaveResult.WriteFailed("io"))
        // User clicked 去就诊 (openEncounter) after initial post-attach save failed -> postAttachNext becomes openEncounter
        val openTry = c.request(ReviewStepKind.OPEN_ENCOUNTER, "d1", true, edited1, extraId = "enc-1").saves().single()
        c.onSaveResult(openTry.seq, "d1", DraftSaveResult.WriteFailed("io"))
        c.dismissBanner()

        // Now user clicks pure advance -> must map next to "advance", not stale openEncounter
        val pureTry = c.request(ReviewStepKind.PURE_ADVANCE, "d1", true, edited1).saves().single()
        val ok = c.onSaveResult(pureTry.seq, "d1", DraftSaveResult.Saved())
        assertEquals(listOf(ReviewStepCommand.AdvanceQueueOnly("d1")), ok)
    }
}
