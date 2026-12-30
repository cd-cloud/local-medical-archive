package com.cdcloud.medarchive.core.flow

import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.ParsedCandidate
import java.util.UUID

sealed interface DraftSaveResult {
    data class Saved(val written: Boolean = true) : DraftSaveResult
    data class CandidatesChanged(
        val latestCandidates: List<ParsedCandidate>,
        val latestConfirmed: Set<Int>,
        val latestRejected: Set<Int> = emptySet()
    ) : DraftSaveResult

    data class DocumentMissing(val docId: String) : DraftSaveResult
    data class Invalid(val message: String) : DraftSaveResult
    data class WriteFailed(val message: String, val cause: Throwable? = null) : DraftSaveResult
}

enum class ReviewStepKind {
    CLOSE, SKIP, PURE_ADVANCE, OPEN_ENCOUNTER,
    CONFIRM, COLLAPSE, MANUAL_ADD, OPEN_META, RETRY_OCR,
    POST_ATTACH, RESTORE_IGNORED, EXTERNAL
}

enum class ReviewStage { SAVE_DRAFT, CONFIRM_ALL, ADD_MANUAL, RESTORE_IGNORED }

data class ReviewDraftState(
    val dirtyLocal: Boolean = false,
    val editVersion: Long = 0L,
    val inFlight: Boolean = false,
    val seq: Long = 0L,
    val kind: ReviewStepKind? = null,
    val stage: ReviewStage? = null,
    val docId: String? = null,
    val expectedVersion: Long = 0L,
    val extraId: String? = null,
    val manualKind: CandidateKind? = null,
    val manualCandidateId: String? = null,
    val externalAction: String? = null,
    val postAttachDocId: String? = null,
    val postAttachNext: String? = null,
    val error: String? = null,
    val conflictLatest: List<ParsedCandidate>? = null,
    val conflictConfirmed: Set<Int> = emptySet(),
    val conflictRejected: Set<Int> = emptySet(),
    val documentMissing: Boolean = false
)

sealed interface ReviewStepCommand {
    data class SaveDrafts(val seq: Long, val docId: String, val expectedVersion: Long, val snapshot: List<ParsedCandidate>) : ReviewStepCommand
    data class ConfirmAll(val seq: Long, val docId: String, val expectedVersion: Long, val snapshot: List<ParsedCandidate>) : ReviewStepCommand
    data class AddManual(val seq: Long, val docId: String, val kind: CandidateKind, val candidateId: String, val expectedVersion: Long) : ReviewStepCommand
    data class RestoreRejected(val seq: Long, val docId: String) : ReviewStepCommand
    data class RunExternal(val seq: Long, val action: String, val docId: String) : ReviewStepCommand

    object CloseSession : ReviewStepCommand
    data class SkipCurrent(val docId: String) : ReviewStepCommand
    data class AdvancePure(val docId: String) : ReviewStepCommand
    data class AdvanceQueueOnly(val docId: String) : ReviewStepCommand
    data class ConfirmSucceeded(val docId: String) : ReviewStepCommand
    data class OpenEncounterAndClose(val encounterId: String) : ReviewStepCommand
    object CollapseEditorUi : ReviewStepCommand
    data class ApplyManualSuccess(
        val updatedFromRepo: List<ParsedCandidate>,
        val newCandidateId: String,
        val keepLocalDirty: Boolean
    ) : ReviewStepCommand

    data class ReplaceRebasedCandidates(
        val rebased: List<ParsedCandidate>,
        val latestBaseline: List<ParsedCandidate>,
        val droppedEditedCount: Int
    ) : ReviewStepCommand

    object OpenMetaEditorUi : ReviewStepCommand
    data class RetryOcrUi(val docId: String) : ReviewStepCommand
}

class ReviewDraftCoordinator {
    var state: ReviewDraftState = ReviewDraftState()
        private set

    data class RebaseResult(val candidates: List<ParsedCandidate>, val droppedEditedCount: Int)

    fun onLocalEdited() {
        state = state.copy(
            dirtyLocal = true,
            editVersion = state.editVersion + 1,
            error = null,
            conflictLatest = null,
            conflictConfirmed = emptySet(),
            conflictRejected = emptySet(),
            documentMissing = false
        )
    }

    fun shouldReloadFromDb(): Boolean = !state.dirtyLocal && !state.inFlight

    fun resetForDocumentSwitch() {
        state = state.copy(
            dirtyLocal = false,
            inFlight = false,
            kind = null,
            stage = null,
            docId = null,
            error = null,
            conflictLatest = null,
            conflictConfirmed = emptySet(),
            conflictRejected = emptySet(),
            documentMissing = false,
            postAttachDocId = null,
            postAttachNext = null,
            externalAction = null
        )
    }

    fun dismissBanner() {
        if (state.inFlight) return
        state = state.copy(error = null, conflictLatest = null, conflictConfirmed = emptySet(), conflictRejected = emptySet(), documentMissing = false)
    }

    private fun withInFlight(
        kind: ReviewStepKind,
        stage: ReviewStage?,
        docId: String,
        extraId: String? = null,
        manualKind: CandidateKind? = null,
        manualCandidateId: String? = null,
        externalAction: String? = null
    ): Long {
        val nextSeq = state.seq + 1
        state = state.copy(
            inFlight = true,
            seq = nextSeq,
            kind = kind,
            stage = stage,
            docId = docId,
            expectedVersion = state.editVersion,
            extraId = extraId,
            manualKind = manualKind,
            manualCandidateId = manualCandidateId,
            externalAction = externalAction,
            error = null,
            conflictLatest = null,
            conflictConfirmed = emptySet(),
            conflictRejected = emptySet(),
            documentMissing = false
        )
        return nextSeq
    }

    fun request(
        kind: ReviewStepKind,
        docId: String?,
        docReady: Boolean,
        snapshot: List<ParsedCandidate>,
        extraId: String? = null,
        manualKind: CandidateKind? = null
    ): List<ReviewStepCommand> {
        if (state.inFlight) return emptyList()
        val leaveLikeKinds = setOf(ReviewStepKind.CLOSE, ReviewStepKind.SKIP, ReviewStepKind.PURE_ADVANCE, ReviewStepKind.OPEN_ENCOUNTER)
        val pendingAttachDoc = state.postAttachDocId
        if (pendingAttachDoc != null && kind in leaveLikeKinds) {
            if (docId != pendingAttachDoc) {
                state = state.copy(error = "请先完成上一张已归档单据的草稿保存（可点下方重试保存草稿）")
                return emptyList()
            }
            val next = when (kind) {
                ReviewStepKind.CLOSE -> "close"
                ReviewStepKind.OPEN_ENCOUNTER -> "openEncounter"
                ReviewStepKind.SKIP, ReviewStepKind.PURE_ADVANCE -> "advance"
                else -> state.postAttachNext ?: "advance"
            }
            val nextExtra = if (kind == ReviewStepKind.OPEN_ENCOUNTER) extraId else state.extraId
            val seq = withInFlight(ReviewStepKind.POST_ATTACH, ReviewStage.SAVE_DRAFT, pendingAttachDoc, extraId = nextExtra)
            state = state.copy(postAttachNext = next)
            return listOf(ReviewStepCommand.SaveDrafts(seq, pendingAttachDoc, state.expectedVersion, snapshot))
        }

        return when (kind) {
            ReviewStepKind.CLOSE -> when {
                docId == null && (state.dirtyLocal || state.documentMissing || state.error != null) -> emptyList()
                docId == null || !state.dirtyLocal -> listOf(ReviewStepCommand.CloseSession)
                else -> {
                    val seq = withInFlight(ReviewStepKind.CLOSE, ReviewStage.SAVE_DRAFT, docId)
                    listOf(ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot))
                }
            }
            ReviewStepKind.SKIP -> when {
                docId == null -> emptyList()
                !state.dirtyLocal -> listOf(ReviewStepCommand.SkipCurrent(docId))
                else -> {
                    val seq = withInFlight(ReviewStepKind.SKIP, ReviewStage.SAVE_DRAFT, docId)
                    listOf(ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot))
                }
            }
            ReviewStepKind.PURE_ADVANCE -> when {
                docId == null -> emptyList()
                !state.dirtyLocal -> listOf(ReviewStepCommand.AdvancePure(docId))
                else -> {
                    val seq = withInFlight(ReviewStepKind.PURE_ADVANCE, ReviewStage.SAVE_DRAFT, docId)
                    listOf(ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot))
                }
            }
            ReviewStepKind.OPEN_ENCOUNTER -> when {
                docId == null || extraId == null -> emptyList()
                !state.dirtyLocal -> listOf(ReviewStepCommand.OpenEncounterAndClose(extraId))
                else -> {
                    val seq = withInFlight(ReviewStepKind.OPEN_ENCOUNTER, ReviewStage.SAVE_DRAFT, docId, extraId = extraId)
                    listOf(ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot))
                }
            }
            ReviewStepKind.CONFIRM -> {
                if (docId == null || !docReady) return emptyList()
                val seq = withInFlight(ReviewStepKind.CONFIRM, ReviewStage.CONFIRM_ALL, docId)
                listOf(ReviewStepCommand.ConfirmAll(seq, docId, state.expectedVersion, snapshot))
            }
            ReviewStepKind.COLLAPSE -> when {
                docId == null -> emptyList()
                !state.dirtyLocal -> listOf(ReviewStepCommand.CollapseEditorUi)
                else -> {
                    val seq = withInFlight(ReviewStepKind.COLLAPSE, ReviewStage.SAVE_DRAFT, docId)
                    listOf(ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot))
                }
            }
            ReviewStepKind.MANUAL_ADD -> {
                if (docId == null || manualKind == null) return emptyList()
                val cid = UUID.randomUUID().toString()
                if (state.dirtyLocal) {
                    val seq = withInFlight(ReviewStepKind.MANUAL_ADD, ReviewStage.SAVE_DRAFT, docId, manualKind = manualKind, manualCandidateId = cid)
                    listOf(ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot))
                } else {
                    val seq = withInFlight(ReviewStepKind.MANUAL_ADD, ReviewStage.ADD_MANUAL, docId, manualKind = manualKind, manualCandidateId = cid)
                    listOf(ReviewStepCommand.AddManual(seq, docId, manualKind, cid, state.expectedVersion))
                }
            }
            ReviewStepKind.OPEN_META -> when {
                docId == null -> emptyList()
                state.dirtyLocal -> {
                    val seq = withInFlight(ReviewStepKind.OPEN_META, ReviewStage.SAVE_DRAFT, docId)
                    listOf(ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot))
                }
                else -> listOf(ReviewStepCommand.OpenMetaEditorUi)
            }
            ReviewStepKind.RETRY_OCR -> when {
                docId == null -> emptyList()
                state.dirtyLocal -> {
                    val seq = withInFlight(ReviewStepKind.RETRY_OCR, ReviewStage.SAVE_DRAFT, docId)
                    listOf(ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot))
                }
                else -> listOf(ReviewStepCommand.RetryOcrUi(docId))
            }
            ReviewStepKind.RESTORE_IGNORED -> {
                if (docId == null) return emptyList()
                val seq = withInFlight(ReviewStepKind.RESTORE_IGNORED, ReviewStage.RESTORE_IGNORED, docId)
                listOf(ReviewStepCommand.RestoreRejected(seq, docId))
            }
            ReviewStepKind.POST_ATTACH, ReviewStepKind.EXTERNAL -> emptyList()
        }
    }

    fun requestPostAttach(docId: String, snapshot: List<ParsedCandidate>, advanceAfter: Boolean, nextAction: String? = null, extraId: String? = null): List<ReviewStepCommand> {
        val next = nextAction ?: if (advanceAfter) "advance" else "stay"
        val seq = withInFlight(ReviewStepKind.POST_ATTACH, ReviewStage.SAVE_DRAFT, docId, extraId = extraId)
        state = state.copy(postAttachDocId = docId, postAttachNext = next, extraId = extraId)
        return listOf(ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot))
    }

    fun retry(snapshot: List<ParsedCandidate>): List<ReviewStepCommand> {
        if (state.inFlight || state.documentMissing) return emptyList()
        val docId = state.docId ?: return emptyList()
        val pendingAttach = state.postAttachDocId
        if (pendingAttach != null) {
            val seq = withInFlight(ReviewStepKind.POST_ATTACH, ReviewStage.SAVE_DRAFT, pendingAttach, extraId = state.extraId)
            return listOf(ReviewStepCommand.SaveDrafts(seq, pendingAttach, state.expectedVersion, snapshot))
        }
        if (state.kind == ReviewStepKind.EXTERNAL) {
            val action = state.externalAction ?: return emptyList()
            val seq = withInFlight(ReviewStepKind.EXTERNAL, null, docId, externalAction = action)
            return listOf(ReviewStepCommand.RunExternal(seq, action, docId))
        }
        val stage = state.stage ?: defaultStage(state.kind) ?: return emptyList()
        return when (stage) {
            ReviewStage.ADD_MANUAL -> {
                val mk = state.manualKind ?: return emptyList()
                val cid = state.manualCandidateId ?: return emptyList()
                if (state.dirtyLocal) {
                    val seq = withInFlight(ReviewStepKind.MANUAL_ADD, ReviewStage.SAVE_DRAFT, docId, manualKind = mk, manualCandidateId = cid)
                    listOf(ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot))
                } else {
                    val seq = withInFlight(ReviewStepKind.MANUAL_ADD, ReviewStage.ADD_MANUAL, docId, manualKind = mk, manualCandidateId = cid)
                    listOf(ReviewStepCommand.AddManual(seq, docId, mk, cid, state.expectedVersion))
                }
            }
            ReviewStage.CONFIRM_ALL -> {
                val seq = withInFlight(ReviewStepKind.CONFIRM, ReviewStage.CONFIRM_ALL, docId)
                listOf(ReviewStepCommand.ConfirmAll(seq, docId, state.expectedVersion, snapshot))
            }
            ReviewStage.RESTORE_IGNORED -> {
                val seq = withInFlight(ReviewStepKind.RESTORE_IGNORED, ReviewStage.RESTORE_IGNORED, docId)
                listOf(ReviewStepCommand.RestoreRejected(seq, docId))
            }
            ReviewStage.SAVE_DRAFT -> {
                val seq = withInFlight(state.kind ?: return emptyList(), ReviewStage.SAVE_DRAFT, docId, extraId = state.extraId, manualKind = state.manualKind, manualCandidateId = state.manualCandidateId)
                listOf(ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot))
            }
        }
    }

    private fun candidatesChangedState(result: DraftSaveResult.CandidatesChanged) {
        state = state.copy(
            inFlight = false,
            dirtyLocal = true,
            error = "识别候选项刚有更新（如后台识别回写），本次未写入也未离开，你的输入已保留",
            conflictLatest = result.latestCandidates,
            conflictConfirmed = result.latestConfirmed,
            conflictRejected = result.latestRejected,
            documentMissing = false
        )
    }

    private fun documentMissingState(docId: String) {
        state = state.copy(
            inFlight = false,
            dirtyLocal = true,
            error = "这张单据已被删除或移走，本次未离开；本地输入仍保留，可放弃草稿后继续",
            conflictLatest = null,
            conflictConfirmed = emptySet(),
            conflictRejected = emptySet(),
            documentMissing = true
        )
    }

    fun onSaveResult(seq: Long, docId: String, result: DraftSaveResult): List<ReviewStepCommand> {
        if (!state.inFlight || state.seq != seq || state.stage != ReviewStage.SAVE_DRAFT || state.docId != docId) return emptyList()
        val kind = state.kind ?: ReviewStepKind.CLOSE
        val expectedVersion = state.expectedVersion
        val versionMatch = state.editVersion == expectedVersion

        return when (result) {
            is DraftSaveResult.Saved -> {
                when (kind) {
                    ReviewStepKind.COLLAPSE -> {
                        state = state.copy(
                            inFlight = false,
                            stage = null,
                            dirtyLocal = if (versionMatch) false else state.dirtyLocal,
                            error = if (versionMatch) null else "草稿已保存一版；保存期间又有新修改，已保留当前输入"
                        )
                        listOf(ReviewStepCommand.CollapseEditorUi)
                    }
                    ReviewStepKind.MANUAL_ADD -> {
                        if (versionMatch) {
                            val mk = state.manualKind ?: CandidateKind.OBSERVATION
                            val cid = state.manualCandidateId ?: return emptyList()
                            state = state.copy(inFlight = true, stage = ReviewStage.ADD_MANUAL, dirtyLocal = false, error = null)
                            listOf(ReviewStepCommand.AddManual(seq, docId, mk, cid, expectedVersion))
                        } else {
                            state = state.copy(
                                inFlight = false,
                                stage = ReviewStage.SAVE_DRAFT,
                                dirtyLocal = true,
                                error = "草稿已保存一版，但期间又有新修改；已保留输入，请重试补录"
                            )
                            emptyList()
                        }
                    }
                    ReviewStepKind.POST_ATTACH -> {
                        if (versionMatch) {
                            val next = state.postAttachNext ?: "advance"
                            val extra = state.extraId
                            state = state.copy(
                                inFlight = false,
                                stage = null,
                                kind = null,
                                dirtyLocal = false,
                                error = null,
                                postAttachDocId = null,
                                postAttachNext = null,
                                extraId = null
                            )
                            when (next) {
                                "close" -> listOf(ReviewStepCommand.CloseSession)
                                "openEncounter" -> if (extra != null) listOf(ReviewStepCommand.OpenEncounterAndClose(extra)) else listOf(ReviewStepCommand.CloseSession)
                                "stay" -> emptyList()
                                else -> listOf(ReviewStepCommand.AdvanceQueueOnly(docId))
                            }
                        } else {
                            state = state.copy(
                                inFlight = false,
                                stage = ReviewStage.SAVE_DRAFT,
                                dirtyLocal = true,
                                error = "已添加到就诊；保存草稿期间又有新修改，已为你保留，再次点击继续即可（不会重复添加）"
                            )
                            emptyList()
                        }
                    }
                    else -> {
                        if (versionMatch) {
                            val extra = state.extraId
                            state = state.copy(inFlight = false, stage = null, kind = null, dirtyLocal = false, error = null, extraId = null)
                            leaveCommandFor(kind, docId, extra)
                        } else {
                            state = state.copy(inFlight = false, error = "保存期间又有新的修改，已为你保留；请再次确认后继续")
                            emptyList()
                        }
                    }
                }
            }
            is DraftSaveResult.CandidatesChanged -> {
                candidatesChangedState(result)
                emptyList()
            }
            is DraftSaveResult.DocumentMissing -> {
                documentMissingState(docId)
                emptyList()
            }
            is DraftSaveResult.Invalid, is DraftSaveResult.WriteFailed -> {
                val rawMsg = when (result) {
                    is DraftSaveResult.Invalid -> result.message
                    is DraftSaveResult.WriteFailed -> result.message
                    else -> "保存失败"
                }
                val msg = if (kind == ReviewStepKind.POST_ATTACH || state.postAttachDocId != null) {
                    "已添加到就诊，但核对草稿尚未保存（不会重复添加）：$rawMsg"
                } else {
                    "草稿保存失败：$rawMsg（你的输入已保留，可重试）"
                }
                state = state.copy(inFlight = false, dirtyLocal = true, error = msg)
                emptyList()
            }
        }
    }

    private fun leaveCommandFor(kind: ReviewStepKind, docId: String, extraId: String?): List<ReviewStepCommand> = when (kind) {
        ReviewStepKind.CLOSE -> listOf(ReviewStepCommand.CloseSession)
        ReviewStepKind.SKIP -> listOf(ReviewStepCommand.SkipCurrent(docId))
        ReviewStepKind.PURE_ADVANCE -> listOf(ReviewStepCommand.AdvancePure(docId))
        ReviewStepKind.OPEN_ENCOUNTER -> extraId?.let { listOf(ReviewStepCommand.OpenEncounterAndClose(it)) } ?: emptyList()
        ReviewStepKind.OPEN_META -> listOf(ReviewStepCommand.OpenMetaEditorUi)
        ReviewStepKind.RETRY_OCR -> listOf(ReviewStepCommand.RetryOcrUi(docId))
        else -> emptyList()
    }

    private fun defaultStage(kind: ReviewStepKind?): ReviewStage? = when (kind) {
        ReviewStepKind.CONFIRM -> ReviewStage.CONFIRM_ALL
        ReviewStepKind.RESTORE_IGNORED -> ReviewStage.RESTORE_IGNORED
        ReviewStepKind.CLOSE, ReviewStepKind.SKIP, ReviewStepKind.PURE_ADVANCE, ReviewStepKind.OPEN_ENCOUNTER,
        ReviewStepKind.COLLAPSE, ReviewStepKind.MANUAL_ADD, ReviewStepKind.OPEN_META, ReviewStepKind.RETRY_OCR,
        ReviewStepKind.POST_ATTACH -> ReviewStage.SAVE_DRAFT
        else -> null
    }

    fun onConfirmResult(seq: Long, result: DraftSaveResult): List<ReviewStepCommand> {
        if (!state.inFlight || state.seq != seq || state.stage != ReviewStage.CONFIRM_ALL) return emptyList()
        val docId = state.docId ?: return emptyList()
        val versionMatch = state.editVersion == state.expectedVersion
        return when (result) {
            is DraftSaveResult.Saved -> {
                if (versionMatch) {
                    state = state.copy(inFlight = false, stage = null, kind = null, dirtyLocal = false, error = null)
                    listOf(ReviewStepCommand.ConfirmSucceeded(docId))
                } else {
                    state = state.copy(inFlight = false, dirtyLocal = true, error = "已确认上一版；如有后续新输入请重新核对确认")
                    emptyList()
                }
            }
            is DraftSaveResult.CandidatesChanged -> {
                candidatesChangedState(result)
                emptyList()
            }
            is DraftSaveResult.DocumentMissing -> {
                documentMissingState(docId)
                emptyList()
            }
            is DraftSaveResult.Invalid -> {
                state = state.copy(inFlight = false, dirtyLocal = true, error = result.message)
                emptyList()
            }
            is DraftSaveResult.WriteFailed -> {
                state = state.copy(inFlight = false, dirtyLocal = true, error = "保存失败：${result.message}")
                emptyList()
            }
        }
    }

    fun onManualResult(seq: Long, updated: List<ParsedCandidate>?, errorMessage: String?): List<ReviewStepCommand> {
        if (!state.inFlight || state.seq != seq || state.stage != ReviewStage.ADD_MANUAL) return emptyList()
        val cid = state.manualCandidateId ?: return emptyList()
        return if (errorMessage == null && updated != null) {
            val keepDirty = state.editVersion != state.expectedVersion
            state = state.copy(inFlight = false, stage = null, kind = null, manualCandidateId = null, dirtyLocal = keepDirty, error = null)
            listOf(ReviewStepCommand.ApplyManualSuccess(updated, cid, keepDirty))
        } else {
            state = state.copy(
                inFlight = false,
                stage = ReviewStage.ADD_MANUAL,
                error = "手动补录未保存成功：${errorMessage ?: "单据不存在"}（点重试会继续本条，不会生成重复项）"
            )
            emptyList()
        }
    }

    fun onRestoreResult(seq: Long, ok: Boolean, errorMessage: String?): List<ReviewStepCommand> {
        if (!state.inFlight || state.seq != seq || state.stage != ReviewStage.RESTORE_IGNORED) return emptyList()
        state = if (ok) {
            state.copy(inFlight = false, stage = null, kind = null, error = null)
        } else {
            state.copy(inFlight = false, error = errorMessage ?: "恢复忽略项失败，请重试")
        }
        return emptyList()
    }

    fun startExternal(action: String, docId: String): List<ReviewStepCommand> {
        if (!beginExternalWork(docId, action)) return emptyList()
        return listOf(ReviewStepCommand.RunExternal(state.seq, action, docId))
    }

    fun beginExternalWork(docId: String?, action: String): Boolean {
        if (state.inFlight) return false
        state = state.copy(
            inFlight = true,
            seq = state.seq + 1,
            kind = ReviewStepKind.EXTERNAL,
            stage = null,
            docId = docId,
            externalAction = action,
            error = null,
            conflictLatest = null,
            conflictConfirmed = emptySet(),
            conflictRejected = emptySet(),
            documentMissing = false
        )
        return true
    }

    fun endExternalWork(error: String? = null) {
        if (state.kind != ReviewStepKind.EXTERNAL) return
        state = if (error == null) {
            state.copy(inFlight = false, kind = null, stage = null, externalAction = null, error = null)
        } else {
            state.copy(inFlight = false, error = error)
        }
    }

    fun onExternalResult(seq: Long, errorMessage: String?): List<ReviewStepCommand> {
        if (!state.inFlight || state.seq != seq || state.kind != ReviewStepKind.EXTERNAL) return emptyList()
        endExternalWork(errorMessage)
        return emptyList()
    }

    /** 后台保存与前台共用序号和编辑版本，永远不触发离开或确认。 */
    fun backgroundSave(docId: String, snapshot: List<ParsedCandidate>): ReviewStepCommand.SaveDrafts? {
        if (!state.dirtyLocal || state.inFlight || state.error != null || state.postAttachDocId != null ||
            snapshot.isEmpty() || state.docId?.let { it != docId } == true) return null
        val seq = withInFlight(ReviewStepKind.COLLAPSE, ReviewStage.SAVE_DRAFT, docId)
        return ReviewStepCommand.SaveDrafts(seq, docId, state.expectedVersion, snapshot)
    }

    /** 查看变化后仅保存用户选定的草稿，不重放先前的确认、归档或离开动作。 */
    fun beginResolution(docId: String): Long? {
        if (state.inFlight || state.conflictLatest == null || state.docId != docId) return null
        val next = state.seq + 1
        state = state.copy(seq = next, inFlight = true, expectedVersion = state.editVersion)
        return next
    }

    fun finishResolution(seq: Long, result: DraftSaveResult): Boolean {
        if (state.seq != seq || !state.inFlight || state.conflictLatest == null) return false
        when (result) {
            is DraftSaveResult.Saved -> {
                if (state.expectedVersion == state.editVersion) {
                    state = ReviewDraftState(seq = seq, editVersion = state.editVersion + 1,
                        postAttachDocId = state.postAttachDocId, postAttachNext = state.postAttachNext, extraId = state.extraId)
                    return true
                }
                state = state.copy(inFlight = false, error = "还有新修改，请重新核对")
            }
            is DraftSaveResult.CandidatesChanged -> candidatesChangedState(result)
            is DraftSaveResult.DocumentMissing -> documentMissingState(result.docId)
            is DraftSaveResult.WriteFailed -> state = state.copy(inFlight = false, error = "草稿保存失败，请重试")
            is DraftSaveResult.Invalid -> state = state.copy(inFlight = false, error = result.message)
        }
        return false
    }

    fun requiresReview(local: List<ParsedCandidate>, baseline: List<ParsedCandidate>): Boolean {
        val latest = state.conflictLatest ?: return false
        return state.conflictConfirmed.isNotEmpty() || state.conflictRejected.isNotEmpty() ||
            baseline == latest || baseline.size != latest.size || local.size != baseline.size ||
            baseline.distinctBy { it.id }.size != baseline.size ||
            baseline.associateBy { it.id } != latest.associateBy { it.id } ||
            local.map { it.id }.toSet() != baseline.map { it.id }.toSet()
    }

    fun rebaseConflictAndRetry(localSnapshot: List<ParsedCandidate>, baseline: List<ParsedCandidate>): List<ReviewStepCommand> {
        if (state.inFlight) return emptyList()
        val latest = state.conflictLatest ?: return emptyList()
        val docId = state.docId ?: return emptyList()
        val kind = state.kind ?: return emptyList()
        // 只有原候选内容未变的纯重排允许直接重试。其余情况保留原输入，先展示差异。
        if (requiresReview(localSnapshot, baseline)) return emptyList()
        val rb = rebaseOntoLatest(localSnapshot, baseline, latest, state.conflictConfirmed)
        val newVersion = state.editVersion + 1
        state = state.copy(editVersion = newVersion)
        val stage = if (kind == ReviewStepKind.CONFIRM) ReviewStage.CONFIRM_ALL else ReviewStage.SAVE_DRAFT
        val seq = withInFlight(kind, stage, docId, extraId = state.extraId, manualKind = state.manualKind, manualCandidateId = state.manualCandidateId)
        state = state.copy(editVersion = newVersion, dirtyLocal = true)
        return listOf(
            ReviewStepCommand.ReplaceRebasedCandidates(rb.candidates, latest, rb.droppedEditedCount),
            if (stage == ReviewStage.CONFIRM_ALL) ReviewStepCommand.ConfirmAll(seq, docId, newVersion, rb.candidates)
            else ReviewStepCommand.SaveDrafts(seq, docId, newVersion, rb.candidates)
        )
    }

    fun discardLocalAndProceed(): List<ReviewStepCommand> {
        if (state.inFlight) return emptyList()
        val wasPostAttachDoc = state.postAttachDocId
        val postNext = state.postAttachNext
        val extra = state.extraId
        val kind = state.kind
        val docId = state.docId
        val wasMissing = state.documentMissing

        state = state.copy(
            editVersion = state.editVersion + 1,
            dirtyLocal = false,
            inFlight = false,
            kind = null,
            stage = null,
            error = null,
            conflictLatest = null,
            conflictConfirmed = emptySet(),
            conflictRejected = emptySet(),
            documentMissing = false,
            postAttachDocId = null,
            postAttachNext = null,
            externalAction = null
        )
        if (wasPostAttachDoc != null) {
            return when (postNext) {
                "close" -> listOf(ReviewStepCommand.CloseSession)
                "openEncounter" -> if (extra != null) listOf(ReviewStepCommand.OpenEncounterAndClose(extra)) else listOf(ReviewStepCommand.CloseSession)
                "stay" -> emptyList()
                else -> listOf(ReviewStepCommand.AdvanceQueueOnly(wasPostAttachDoc))
            }
        }
        return when (kind) {
            ReviewStepKind.CLOSE -> listOf(ReviewStepCommand.CloseSession)
            ReviewStepKind.SKIP -> docId?.let { listOf(if (wasMissing) ReviewStepCommand.AdvanceQueueOnly(it) else ReviewStepCommand.SkipCurrent(it)) } ?: listOf(ReviewStepCommand.CloseSession)
            ReviewStepKind.PURE_ADVANCE -> docId?.let { listOf(ReviewStepCommand.AdvancePure(it)) } ?: listOf(ReviewStepCommand.CloseSession)
            ReviewStepKind.OPEN_ENCOUNTER -> if (extra != null) listOf(ReviewStepCommand.OpenEncounterAndClose(extra)) else listOf(ReviewStepCommand.CloseSession)
            else -> emptyList()
        }
    }

    companion object {
        fun rebaseOntoLatest(
            local: List<ParsedCandidate>,
            baseline: List<ParsedCandidate>,
            latest: List<ParsedCandidate>,
            latestConfirmed: Set<Int>
        ): RebaseResult {
            val baseById = baseline.associateBy { it.id }
            val localById = local.associateBy { it.id }
            val latestIds = latest.mapTo(HashSet()) { it.id }
            val droppedEdited = local.count { item ->
                val b = baseById[item.id]
                (b == null || b != item) && item.id !in latestIds
            }
            val out = latest.mapIndexed { idx, l ->
                val li = localById[l.id]
                val bi = baseById[l.id]
                when {
                    idx in latestConfirmed -> l
                    li != null && (bi == null || bi != li) -> li
                    else -> l
                }
            }
            return RebaseResult(out, droppedEdited)
        }
    }
}
