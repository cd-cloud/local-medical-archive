package com.cdcloud.medarchive.ui.screens

import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.clickable
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import com.cdcloud.medarchive.core.flow.DraftSaveResult
import com.cdcloud.medarchive.core.flow.ReviewCompletionPolicy
import com.cdcloud.medarchive.core.flow.ReviewConflictPlan
import com.cdcloud.medarchive.core.flow.ReviewStepCommand
import com.cdcloud.medarchive.core.flow.ReviewStepKind
import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.DocumentKind
import com.cdcloud.medarchive.core.model.ParsedCandidate
import com.cdcloud.medarchive.core.parser.ObservationAbnormality
import com.cdcloud.medarchive.data.ArchiveRepository
import com.cdcloud.medarchive.data.DocumentEntity
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.FlowRow
import com.cdcloud.medarchive.ui.DialogImeFullscreenEffect

internal fun reviewCandidateGroup(kind: CandidateKind, isConfirmed: Boolean, isAbnormal: Boolean): Int = when {
    isConfirmed -> 3
    kind == CandidateKind.DOCUMENT_TYPE || kind == CandidateKind.DATE || kind == CandidateKind.HOSPITAL -> 0
    kind == CandidateKind.OBSERVATION && isAbnormal -> 1
    else -> 2
}

internal fun prioritizedCandidateIndices(
    candidates: List<ParsedCandidate>,
    rejectedIndices: Set<Int>,
    confirmedIndices: Set<Int>
): List<Int> {
    val visible = candidates.indices.filter { it !in rejectedIndices }
    return visible.sortedWith(compareBy({ idx ->
        val c = candidates[idx]
        val abn = c.kind == CandidateKind.OBSERVATION &&
            ObservationAbnormality.isAbnormal(c.valueNumeric, c.valueText, c.referenceLow, c.referenceHigh, c.flag)
        reviewCandidateGroup(c.kind, idx in confirmedIndices, abn)
    }, { it }))
}

@Composable
private fun ReviewInlineMenuRow(
    label: String,
    enabled: Boolean = true,
    danger: Boolean = false,
    onClick: () -> Unit
) {
    Row(
        Modifier.fillMaxWidth().clickable(enabled = enabled, onClick = onClick).padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            label,
            style = MaterialTheme.typography.bodyMedium,
            color = when {
                !enabled -> MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f)
                danger -> Brand.abnormal
                else -> MaterialTheme.colorScheme.onSurface
            }
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun ReviewDialog(
    vm: MainViewModel, docIds: List<String>, onClose: () -> Unit,
    onOpenEncounter: (String) -> Unit = {},
    onBatchAttachToEncounter: ((memberId: String, docIds: List<String>) -> Unit)? = null
) {
    val documents by vm.documents.collectAsStateWithLifecycle()
    val documentsLoaded by vm.documentsLoaded.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val allMembers by vm.members.collectAsStateWithLifecycle()
    val queue by vm.reviewQueue.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val listState = rememberLazyListState()
    val reviewSnackbar = com.cdcloud.medarchive.ui.rememberDialogSnackbarState()
    val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
    val density = androidx.compose.ui.platform.LocalDensity.current
    val imeBottom = WindowInsets.ime.getBottom(density)
    val imeVisible = imeBottom > 0

    LaunchedEffect(docIds) {
        if (vm.reviewQueue.value == null && docIds.isNotEmpty()) vm.enqueueReview(docIds)
    }

    val currentId = queue?.remainingIds?.firstOrNull()
    val doc = currentId?.let { id -> documents.firstOrNull { it.id == id } }
    val ownerMemberName = allMembers.firstOrNull { it.id == doc?.memberId }?.displayName ?: member?.displayName ?: "当前家人"
    val remainingCount = queue?.remainingIds?.size ?: 0
    val initialIds = queue?.initialIds ?: docIds
    val totalCount = initialCountSafe(initialIds.size)
    val roundFinished = queue != null && queue?.remainingIds?.isEmpty() == true && queue?.initialIds?.isNotEmpty() == true

    val controller = vm.reviewDraftCoordinator
    val draftState by vm.reviewDraftState.collectAsStateWithLifecycle()

    val retained = vm.reviewInput(queue?.sessionId, doc?.id)
    var candidates by remember(queue?.sessionId, doc?.id) {
        mutableStateOf(retained?.candidates ?: doc?.let { vm.repo.decodeCandidates(it) }.orEmpty())
    }
    var baselineCandidates by remember(queue?.sessionId, doc?.id) {
        mutableStateOf(retained?.baseline ?: candidates)
    }
    val stepBusy = draftState.inFlight

    var editingId by rememberSaveable(doc?.id) { mutableStateOf<String?>(null) }
    var confirmError by remember(doc?.id) { mutableStateOf<String?>(null) }
    var errorCandidateId by remember(doc?.id) { mutableStateOf<String?>(null) }
    var showManualMenu by remember(doc?.id) { mutableStateOf(false) }
    var activeSubView by rememberSaveable(doc?.id) { mutableStateOf("none") }
    var showInlineOriginal by remember(doc?.id) { mutableStateOf(false) }
    var showMoreMenu by remember(doc?.id) { mutableStateOf(false) }
    var showDeleteConfirm by remember(doc?.id) { mutableStateOf(false) }
    var showRetryConfirm by remember(doc?.id) { mutableStateOf(false) }
    var metaReturnTo by rememberSaveable(doc?.id) { mutableStateOf("none") }
    var pdfPassword by remember(doc?.id) { mutableStateOf("") }
    var pdfShowPassword by remember(doc?.id) { mutableStateOf(false) }
    var pdfUnlocking by remember(doc?.id) { mutableStateOf(false) }
    var pdfError by remember(doc?.id) { mutableStateOf<String?>(null) }
    var scrollTick by remember { mutableIntStateOf(0) }
    var revealPair by remember(doc?.id) { mutableStateOf<Pair<String, Int>?>(null) }

    LaunchedEffect(doc?.id, doc?.isReady, doc?.candidatesJson, draftState.dirtyLocal, draftState.inFlight) {
        val d = doc
        if (d != null && controller.shouldReloadFromDb()) {
            val decoded = vm.repo.decodeCandidates(d)
            candidates = decoded
            baselineCandidates = decoded
        }
    }

    LaunchedEffect(currentId, queue?.sessionId) {
        vm.onReviewSessionOrDocShown(queue?.sessionId, currentId)
    }

    LaunchedEffect(documents, documentsLoaded, queue?.remainingIds, queue?.originEncounterId, draftState.dirtyLocal, draftState.postAttachDocId, draftState.inFlight, draftState.documentMissing) {
        if (!documentsLoaded || draftState.inFlight) return@LaunchedEffect
        val q = queue ?: return@LaunchedEffect
        val byId = documents.associateBy { it.id }
        val protectId = when {
            draftState.postAttachDocId != null -> draftState.postAttachDocId
            draftState.dirtyLocal -> q.remainingIds.firstOrNull()
            else -> null
        }
        val valid = q.remainingIds.filter { id ->
            val d = byId[id]
            if (d == null) {
                draftState.documentMissing && id == currentId && id == protectId
            } else {
                id == protectId || q.originEncounterId == null || d.encounterId == q.originEncounterId
            }
        }
        if (valid != q.remainingIds) vm.pruneReviewRemaining(valid)
    }

    val lockEnabled by vm.lockManager.lockEnabled.collectAsStateWithLifecycle()

    fun closeSession() {
        vm.dismissReview()
        onClose()
    }

    fun handleStepCompleted(targetDocId: String, confirmed: Boolean) {
        vm.dequeueReviewCurrent(targetDocId, confirmed = confirmed)
        val after = vm.reviewQueue.value ?: run { closeSession(); return }
        val batchCount = after.attachCandidateIds.ifEmpty { after.initialIds }.size
        if (after.remainingIds.isEmpty() && ReviewCompletionPolicy.shouldCloseOnFinish(after.initialIds.size, batchCount, confirmed)) {
            closeSession()
        }
    }

    fun pureAdvanceQueueLocal(targetDocId: String) {
        vm.advanceReviewQueue(targetDocId)
        val after = vm.reviewQueue.value ?: return
        val batchCount = after.attachCandidateIds.ifEmpty { after.initialIds }.size
        if (after.remainingIds.isEmpty() && after.initialIds.size <= 1 && batchCount <= 1) closeSession()
    }

    val prevDocForCopy: DocumentEntity? = run {
        val q = queue ?: return@run null
        val curId = currentId ?: return@run null
        val pos = q.initialIds.indexOf(curId)
        if (pos <= 0) return@run null
        val pid = q.initialIds.take(pos).lastOrNull { id -> documents.any { it.id == id && it.memberId == doc?.memberId } }
        documents.firstOrNull { it.id == pid }
    }

    val dbDecoded = remember(doc?.id, doc?.candidatesJson, doc?.confirmedIndices, doc?.rejectedIndices) {
        doc?.let { com.cdcloud.medarchive.core.model.CandidateListCodec.decode(it.candidatesJson, it.confirmedIndices, it.rejectedIndices) }
    }
    val confirmedIdsDb = remember(dbDecoded) {
        dbDecoded?.let { d -> d.confirmedIndices.mapNotNull { i -> d.candidates.getOrNull(i)?.id }.toSet() } ?: emptySet()
    }
    val rejectedIdsDb = remember(dbDecoded) {
        dbDecoded?.let { d -> d.rejectedIndices.mapNotNull { i -> d.candidates.getOrNull(i)?.id }.toSet() } ?: emptySet()
    }
    val confirmedSet = remember(candidates, confirmedIdsDb) {
        candidates.indices.filter { candidates[it].id in confirmedIdsDb }.toSet()
    }
    val rejectedSet = remember(candidates, rejectedIdsDb) {
        candidates.indices.filter { candidates[it].id in rejectedIdsDb }.toSet()
    }
    val visibleIdx = candidates.indices.filter { it !in rejectedSet }
    val prioritized = prioritizedCandidateIndices(candidates, rejectedSet, confirmedSet)
    val pendingConfirmCount = candidates.indices.count { it !in confirmedSet && it !in rejectedSet }
    val detailCandidateKinds = setOf(CandidateKind.OBSERVATION, CandidateKind.MEDICATION, CandidateKind.EXPENSE, CandidateKind.CONDITION_LINK)
    val pendingDetailCount = candidates.indices.count { it !in confirmedSet && it !in rejectedSet && candidates[it].kind in detailCandidateKinds }
    val hasDetailCandidate = visibleIdx.any { candidates[it].kind in detailCandidateKinds }

    val showInlinePanel = showInlineOriginal && !imeVisible && doc != null
    val showPartialNotice = doc?.ocrEngine == "mlkit_chinese_pdf_partial"
    val showNotReadyCard = doc != null && !doc.isReady
    val headerItemCount = (if (showInlinePanel) 1 else 0) +
        (if (showPartialNotice) 1 else 0) + (if (showNotReadyCard) 1 else 0)

    fun revealCandidate(candId: String) {
        editingId = candId
        scrollTick += 1
        revealPair = candId to scrollTick
    }

    LaunchedEffect(revealPair) {
        val pair = revealPair ?: return@LaunchedEffect
        val posInList = prioritized.indexOfFirst { candidates[it].id == pair.first }
        if (posInList >= 0) {
            val lazyIndex = (headerItemCount + posInList).coerceAtLeast(0)
            runCatching { listState.scrollToItem(lazyIndex) }
        }
    }

    fun findErrorCandidateIndex(): Int? {
        val pend = candidates.indices.filter { it !in confirmedSet && it !in rejectedSet }
        for (idx in pend) {
            val c = candidates[idx]
            if (c.kind == CandidateKind.DATE) {
                val ds = c.dateString.orEmpty().trim()
                if (ds.isNotEmpty() && com.cdcloud.medarchive.core.flow.DocumentMetaRules.normalizeIsoDateInput(ds) == null) return idx
            }
        }
        if (pend.any { candidates[it].kind == CandidateKind.OBSERVATION } && doc?.documentDate == null) {
            val dateIdx = pend.firstOrNull { candidates[it].kind == CandidateKind.DATE }
            if (dateIdx != null && candidates[dateIdx].dateString.isNullOrBlank()) return dateIdx
        }
        for (idx in pend) {
            val c = candidates[idx]
            val rlo = c.referenceLow
            val rhi = c.referenceHigh
            val badObs = c.kind == CandidateKind.OBSERVATION && (
                (c.valueNumeric == null && c.valueText.isNullOrBlank()) ||
                    (rlo != null && rhi != null && rlo > rhi)
                )
            val badExp = c.kind == CandidateKind.EXPENSE && com.cdcloud.medarchive.core.parser.MoneyParser.toCents(c.amountYuan) == null
            val badMed = c.kind == CandidateKind.MEDICATION && c.name.isNullOrBlank()
            if (badObs || badExp || badMed) return idx
        }
        return null
    }

    fun runStepCommands(cmds: List<ReviewStepCommand>) {
        vm.syncReviewDraftState()
        for (cmd in cmds) {
            when (cmd) {
                is ReviewStepCommand.SaveDrafts -> {
                    vm.viewModelScope.launch {
                        val res = try {
                            vm.repo.saveDrafts(cmd.docId, cmd.snapshot, baselineCandidates)
                        } catch (ce: kotlinx.coroutines.CancellationException) {
                            throw ce
                        } catch (e: Exception) {
                            DraftSaveResult.WriteFailed(e.message ?: "保存失败", e)
                        }
                        runStepCommands(controller.onSaveResult(cmd.seq, cmd.docId, res))
                    }
                }
                is ReviewStepCommand.ConfirmAll -> {
                    vm.viewModelScope.launch {
                        val res = try {
                            vm.repo.confirmReviewDrafts(cmd.docId, cmd.snapshot, baselineCandidates, confirmedIdsDb, rejectedIdsDb)
                        } catch (ce: kotlinx.coroutines.CancellationException) {
                            throw ce
                        } catch (e: Exception) {
                            DraftSaveResult.WriteFailed(e.message ?: "保存失败", e)
                        }
                        if (res is DraftSaveResult.Invalid) {
                            errorCandidateId = findErrorCandidateIndex()?.let { candidates.getOrNull(it)?.id }
                            errorCandidateId?.let { revealCandidate(it) }
                        }
                        runStepCommands(controller.onConfirmResult(cmd.seq, res))
                    }
                }
                is ReviewStepCommand.AddManual -> {
                    vm.viewModelScope.launch {
                        val r = com.cdcloud.medarchive.ui.runCancellableCatching {
                            vm.repo.addManualCandidate(cmd.docId, cmd.kind, candidateId = cmd.candidateId)
                        }
                        r.onSuccess { list ->
                            runStepCommands(controller.onManualResult(cmd.seq, list, null))
                        }.onFailure { e ->
                            runStepCommands(controller.onManualResult(cmd.seq, null, e.message ?: "写入失败"))
                        }
                    }
                }
                is ReviewStepCommand.RestoreRejected -> {
                    vm.viewModelScope.launch {
                        val r = com.cdcloud.medarchive.ui.runCancellableCatching {
                            vm.repo.restoreRejectedIndicesRaw(cmd.docId, emptyList())
                        }
                        runStepCommands(controller.onRestoreResult(cmd.seq, r.isSuccess, r.exceptionOrNull()?.message))
                    }
                }
                is ReviewStepCommand.RunExternal -> {
                    vm.viewModelScope.launch {
                        if (cmd.action == "delete") {
                            val r = com.cdcloud.medarchive.ui.runCancellableCatching { vm.repo.deleteDocument(cmd.docId) }
                            r.onSuccess {
                                vm.markReviewDeleted(cmd.docId)
                                runStepCommands(controller.onExternalResult(cmd.seq, null))
                                val qAfter = vm.reviewQueue.value
                                val originId = qAfter?.originEncounterId
                                val deletedSet = qAfter?.deletedIds.orEmpty().toSet()
                                val batchIds = qAfter?.attachCandidateIds?.takeIf { it.isNotEmpty() } ?: qAfter?.initialIds.orEmpty()
                                val currentDocs = vm.documents.value
                                val survivingUnfiled = if (originId == null) {
                                    try {
                                        vm.repo.unfiledIdsAmong(batchIds).filter { it !in deletedSet }
                                    } catch (ce: kotlinx.coroutines.CancellationException) {
                                        throw ce
                                    } catch (e: Exception) {
                                        val batchSet = batchIds.toSet()
                                        currentDocs.filter { it.id in batchSet && it.encounterId == null && it.id !in deletedSet }.map { it.id }
                                    }
                                } else emptyList()
                                val hasLate = if (qAfter != null) {
                                    ReviewCompletionPolicy.computeLateReviewable(
                                        scopeIds = if (originId != null) currentDocs.filter { it.encounterId == originId }.map { it.id } else survivingUnfiled,
                                        initialIds = qAfter.initialIds,
                                        isReady = { id -> id !in deletedSet && currentDocs.any { docItem -> docItem.id == id && docItem.isReady } },
                                        isReviewComplete = { id -> currentDocs.firstOrNull { it.id == id }?.let { vm.repo.isReviewComplete(it) } ?: true }
                                    ).lateIds.isNotEmpty()
                                } else false
                                val action = ReviewCompletionPolicy.decideAfterDelete(
                                    remainingQueueIds = qAfter?.remainingIds.orEmpty(),
                                    survivingUnfiledIds = survivingUnfiled,
                                    originEncounterId = originId,
                                    hasLateReviewable = hasLate
                                )
                                if (action == ReviewCompletionPolicy.AfterDeleteAction.CLOSE_SESSION) {
                                    closeSession()
                                }
                            }.onFailure { e ->
                                runStepCommands(controller.onExternalResult(cmd.seq, "删除原件失败：${e.message ?: "请稍后重试"}（原件与数据未删，可重试删除原件）"))
                            }
                        } else {
                            val r = com.cdcloud.medarchive.ui.runCancellableCatching { vm.repo.ignoreAllUnconfirmed(cmd.docId) }
                            r.onSuccess {
                                runStepCommands(controller.onExternalResult(cmd.seq, null))
                                vm.ignoreReviewCurrent(cmd.docId)
                            }.onFailure { e ->
                                runStepCommands(controller.onExternalResult(cmd.seq, "忽略操作未完成：${e.message ?: "请稍后重试"}（可重试忽略）"))
                            }
                        }
                    }
                }
                ReviewStepCommand.CloseSession -> closeSession()
                is ReviewStepCommand.SkipCurrent -> handleStepCompleted(cmd.docId, confirmed = false)
                is ReviewStepCommand.AdvancePure -> pureAdvanceQueueLocal(cmd.docId)
                is ReviewStepCommand.AdvanceQueueOnly -> vm.advanceReviewQueue(cmd.docId)
                is ReviewStepCommand.ConfirmSucceeded -> handleStepCompleted(cmd.docId, confirmed = true)
                is ReviewStepCommand.OpenEncounterAndClose -> {
                    closeSession()
                    onOpenEncounter(cmd.encounterId)
                }
                ReviewStepCommand.CollapseEditorUi -> editingId = null
                is ReviewStepCommand.ApplyManualSuccess -> {
                    val localById = candidates.associateBy { it.id }
                    val baseById = baselineCandidates.associateBy { it.id }
                    val merged = cmd.updatedFromRepo.map { repoItem ->
                        if (cmd.keepLocalDirty) {
                            val li = localById[repoItem.id]
                            val bi = baseById[repoItem.id]
                            if (li != null && (bi == null || bi != li)) li else repoItem
                        } else repoItem
                    }
                    candidates = merged
                    baselineCandidates = cmd.updatedFromRepo
                    vm.retainReviewInput(queue?.sessionId, doc?.id, candidates, baselineCandidates)
                    revealCandidate(cmd.newCandidateId)
                }
                is ReviewStepCommand.ReplaceRebasedCandidates -> {
                    candidates = cmd.rebased
                    baselineCandidates = cmd.latestBaseline
                    vm.retainReviewInput(queue?.sessionId, doc?.id, candidates, baselineCandidates)
                }
                ReviewStepCommand.OpenMetaEditorUi -> {
                    focusManager.clearFocus()
                    activeSubView = "meta"
                }
                is ReviewStepCommand.RetryOcrUi -> vm.retryRecognition(cmd.docId)
            }
        }
    }

    fun requestSafeClose() {
        if (roundFinished) { closeSession(); return }
        if (stepBusy) return
        runStepCommands(controller.request(ReviewStepKind.CLOSE, doc?.id, doc?.isReady == true, candidates.toList()))
    }

    fun hasUserWork(): Boolean =
        confirmedSet.isNotEmpty() || rejectedSet.isNotEmpty() || candidates.any { it.provider in setOf("manual_add", "user_picked", "user_cleared") }

    fun doUnlockPdf() {
        val target = doc ?: return
        if (pdfPassword.isEmpty() || pdfUnlocking) return
        pdfUnlocking = true
        pdfError = null
        scope.launch {
            val r = vm.unlockPdfAwait(target.id, pdfPassword)
            pdfUnlocking = false
            r.onFailure { pdfError = "密码不正确或无法解锁该 PDF，请核对后再输入" }
            r.onSuccess { pdfPassword = "" }
        }
    }

    fun closeSubView() {
        activeSubView = when (activeSubView) {
            "meta" -> metaReturnTo
            "share" -> "viewer"
            else -> "none"
        }
    }

    Dialog(
        onDismissRequest = {
            when {
                activeSubView != "none" -> closeSubView()
                showMoreMenu -> showMoreMenu = false
                showManualMenu -> showManualMenu = false
                showDeleteConfirm || showRetryConfirm -> { showDeleteConfirm = false; showRetryConfirm = false }
                else -> requestSafeClose()
            }
        },
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            decorFitsSystemWindows = false,
            dismissOnBackPress = false,
            dismissOnClickOutside = false,
            securePolicy = if (lockEnabled) androidx.compose.ui.window.SecureFlagPolicy.SecureOn else androidx.compose.ui.window.SecureFlagPolicy.Inherit
        )
    ) {
        DialogImeFullscreenEffect()
        BackHandler(enabled = true) {
            when {
                activeSubView == "picker" -> Unit // EncounterPickerPane 自带 BackHandler；submitting 中忽略返回防中断
                activeSubView != "none" -> closeSubView()
                showMoreMenu -> showMoreMenu = false
                showManualMenu -> showManualMenu = false
                showDeleteConfirm || showRetryConfirm -> { showDeleteConfirm = false; showRetryConfirm = false }
                else -> requestSafeClose()
            }
        }
        Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
            when (activeSubView) {
                "conflict" -> {
                    val latest = draftState.conflictLatest
                    if (doc == null || latest == null) {
                        LaunchedEffect(Unit) { closeSubView() }
                    } else {
                        val plan = remember(latest, candidates, baselineCandidates, draftState.conflictConfirmed, draftState.conflictRejected) {
                            ReviewConflictPlan(baselineCandidates, candidates, latest, draftState.conflictConfirmed, draftState.conflictRejected)
                        }
                        ConflictReviewPane(plan, stepBusy, draftState.error, onBack = { closeSubView() }) { selected ->
                            val seq = controller.beginResolution(doc.id) ?: return@ConflictReviewPane
                            val resolved = plan.resolve(selected)
                            vm.syncReviewDraftState()
                            vm.viewModelScope.launch {
                                val result = vm.repo.saveDrafts(doc.id, resolved, resolution = plan)
                                if (controller.finishResolution(seq, result)) {
                                    candidates = resolved
                                    baselineCandidates = resolved
                                    editingId = null
                                    closeSubView()
                                    vm.toast("已保存草稿，请核对后再确认")
                                }
                                vm.syncReviewDraftState()
                            }
                        }
                    }
                }
                "meta" -> {
                    val targetDoc = doc
                    if (targetDoc != null) {
                        val freshDoc = documents.firstOrNull { it.id == targetDoc.id } ?: targetDoc
                        key(targetDoc.id) {
                            DocumentMetaEditPane(vm = vm, doc = freshDoc, onClose = { activeSubView = metaReturnTo })
                        }
                    } else {
                        LaunchedEffect(Unit) { activeSubView = "none" }
                    }
                }
                "viewer" -> {
                    val targetDoc = doc
                    if (targetDoc != null) {
                        key(targetDoc.id) {
                            DocumentViewerPane(
                                vm = vm, docId = targetDoc.id,
                                onClose = { activeSubView = "none" },
                                showActions = false,
                                onEditMeta = { focusManager.clearFocus(); metaReturnTo = "viewer"; activeSubView = "meta" },
                                onShare = { focusManager.clearFocus(); activeSubView = "share" },
                                modifier = Modifier.fillMaxSize()
                            )
                        }
                    } else {
                        LaunchedEffect(Unit) { activeSubView = "none" }
                    }
                }
                "share" -> {
                    val targetDoc = doc
                    if (targetDoc != null) {
                        key(targetDoc.id) {
                            SharePreviewPane(
                                vm = vm, memberName = ownerMemberName, docs = listOf(targetDoc),
                                onClose = { activeSubView = "viewer" },
                                modifier = Modifier.fillMaxSize()
                            )
                        }
                    } else {
                        LaunchedEffect(Unit) { activeSubView = "viewer" }
                    }
                }
                "pdfCopy" -> {
                    val targetDoc = doc
                    val prev = prevDocForCopy
                    if (targetDoc != null && prev != null) {
                        key(prev.id, targetDoc.id) {
                            PdfCopyPreviewPane(
                                vm = vm, prevDoc = prev, curDoc = targetDoc,
                                onClose = { activeSubView = "none" },
                                modifier = Modifier.fillMaxSize()
                            )
                        }
                    } else {
                        LaunchedEffect(Unit) { activeSubView = "none" }
                    }
                }
                "picker" -> {
                    val targetDoc = doc
                    if (targetDoc?.memberId != null) {
                        key(targetDoc.id) {
                            val wasUnfiledInQueue = targetDoc.id in (queue?.remainingIds ?: emptyList())
                            EncounterPickerPane(
                                vm = vm, memberId = targetDoc.memberId, docIds = listOf(targetDoc.id),
                                onClose = { activeSubView = "none" },
                                onAttached = { res ->
                                    activeSubView = "none"
                                    if (res.status != com.cdcloud.medarchive.data.ArchiveRepository.AttachStatus.FAILED && res.encounterId.isNotEmpty()) {
                                        if (wasUnfiledInQueue) {
                                            runStepCommands(controller.requestPostAttach(targetDoc.id, candidates.toList(), advanceAfter = true, nextAction = "advance"))
                                        } else {
                                            vm.toast("已添加到就诊")
                                        }
                                    }
                                },
                                modifier = Modifier.fillMaxSize()
                            )
                        }
                    } else {
                        LaunchedEffect(Unit) { activeSubView = "none" }
                    }
                }
                else -> {
        Scaffold(
            modifier = Modifier.fillMaxSize().imePadding(),
            topBar = {
                TopAppBar(
                    title = { Text(if (roundFinished) "核对完成" else "核对单据") },
                    navigationIcon = {
                        IconButton(onClick = {
                            when {
                                showMoreMenu -> showMoreMenu = false
                                showManualMenu -> showManualMenu = false
                                showDeleteConfirm || showRetryConfirm -> { showDeleteConfirm = false; showRetryConfirm = false }
                                roundFinished -> closeSession()
                                else -> requestSafeClose()
                            }
                        }, enabled = !stepBusy || roundFinished) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "退出核对")
                        }
                    },
                    actions = {
                        if (!roundFinished && doc != null) {
                            TextButton(onClick = {
                                if (imeVisible && !showInlinePanel) {
                                    focusManager.clearFocus()
                                    activeSubView = "viewer"
                                } else {
                                    showInlineOriginal = !showInlinePanel
                                }
                            }) {
                                Text(if (showInlinePanel) "收起原图" else "展开原图", maxLines = 1)
                            }
                            IconButton(onClick = { showMoreMenu = !showMoreMenu; showManualMenu = false }) {
                                Icon(Icons.Default.MoreVert, contentDescription = "核对更多操作")
                            }
                        }
                    }
                )
            },
            bottomBar = {
                if (!roundFinished) {
                    Surface(tonalElevation = 4.dp) {
                        Column(
                            Modifier.fillMaxWidth().then(if (!imeVisible) Modifier.navigationBarsPadding() else Modifier).padding(horizontal = 14.dp, vertical = if (imeVisible) 6.dp else 10.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            val currentDoc = doc
                            if (currentDoc != null && showDeleteConfirm) {
                                InlineDangerConfirmBar(
                                    title = "删除这份原件？",
                                    message = "将从「$ownerMemberName」的档案中永久删除 ${currentDoc.originalFilename}（${currentDoc.title}），原件删除后无法恢复。已确认保存的指标、费用与用药记录会保留并从本张解绑。如只需去掉识别文字，可用「更多 → 忽略本张识别内容」保留原件。",
                                    confirmLabel = "删除原件",
                                    confirmEnabled = !stepBusy,
                                    onConfirm = {
                                        showDeleteConfirm = false
                                        runStepCommands(controller.startExternal("delete", currentDoc.id))
                                    },
                                    onCancel = { if (!stepBusy) showDeleteConfirm = false }
                                )
                                return@Column
                            }
                            if (currentDoc != null && showRetryConfirm) {
                                InlineDangerConfirmBar(
                                    title = "重新识别这张单据？",
                                    message = "将重新在本机运行文字识别：你手动改过、手补、已确认或已忽略的项目会保留，未修改过的机器识别项会按新结果更新。",
                                    confirmLabel = "重新识别",
                                    danger = false,
                                    confirmEnabled = !stepBusy,
                                    onConfirm = {
                                        showRetryConfirm = false
                                        runStepCommands(controller.request(ReviewStepKind.RETRY_OCR, currentDoc.id, currentDoc.isReady, candidates.toList()))
                                    },
                                    onCancel = { showRetryConfirm = false }
                                )
                                return@Column
                            }
                            if (!imeVisible && currentDoc != null) {
                                val linkedEnc = encounters.firstOrNull { it.id == currentDoc.encounterId && it.memberId == currentDoc.memberId }
                                Box(Modifier.fillMaxWidth().heightIn(min = 28.dp), contentAlignment = Alignment.CenterStart) {
                                    Text(
                                        if (linkedEnc != null) "档案：$ownerMemberName · ${encounterDisplayTitle(linkedEnc)}" else "档案：$ownerMemberName",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        maxLines = 1,
                                        overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                                    )
                                }
                            }
                            val bannerError = draftState.error ?: confirmError
                            bannerError?.let { err ->
                                Text(
                                    err, color = Brand.abnormal, style = MaterialTheme.typography.bodySmall,
                                    modifier = Modifier.fillMaxWidth().clickable(enabled = errorCandidateId != null) {
                                        val targetId = errorCandidateId
                                        if (targetId != null) revealCandidate(targetId)
                                    }
                                )
                            }
                            if (draftState.error != null && !stepBusy) {
                                val leaveKinds = setOf(ReviewStepKind.CLOSE, ReviewStepKind.SKIP, ReviewStepKind.PURE_ADVANCE, ReviewStepKind.OPEN_ENCOUNTER)
                                FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp), verticalArrangement = Arrangement.spacedBy(0.dp)) {
                                    when {
                                        draftState.conflictLatest != null -> {
                                            val reviewChanges = controller.requiresReview(candidates, baselineCandidates)
                                            TextButton(onClick = {
                                                if (reviewChanges) {
                                                    focusManager.clearFocus()
                                                    activeSubView = "conflict"
                                                } else {
                                                    runStepCommands(controller.rebaseConflictAndRetry(candidates.toList(), baselineCandidates))
                                                }
                                            }) {
                                                Text(if (reviewChanges) "查看变化" else "按新顺序继续")
                                            }
                                            TextButton(onClick = {
                                                runStepCommands(controller.discardLocalAndProceed())
                                            }) {
                                                Text(if (draftState.kind in leaveKinds || draftState.postAttachDocId != null)
                                                    "放弃本地草稿并继续" else "放弃本地修改，载入最新候选",
                                                    style = MaterialTheme.typography.bodySmall, color = Brand.abnormal)
                                            }
                                        }
                                        draftState.documentMissing -> {
                                            TextButton(onClick = {
                                                runStepCommands(controller.discardLocalAndProceed())
                                            }, contentPadding = PaddingValues(horizontal = 4.dp, vertical = 2.dp)) {
                                                Text(
                                                    if (draftState.kind == ReviewStepKind.CLOSE || draftState.kind == ReviewStepKind.OPEN_ENCOUNTER) "放弃本地草稿并离开" else "放弃这张并继续处理",
                                                    style = MaterialTheme.typography.bodySmall, color = Brand.abnormal
                                                )
                                            }
                                        }
                                        else -> {
                                            TextButton(onClick = {
                                                runStepCommands(controller.retry(candidates.toList()))
                                            }, contentPadding = PaddingValues(horizontal = 4.dp, vertical = 2.dp)) {
                                                val retryLabel = when {
                                                    draftState.kind == ReviewStepKind.EXTERNAL && draftState.externalAction == "delete" -> "重试删除原件"
                                                    draftState.kind == ReviewStepKind.EXTERNAL && draftState.externalAction == "ignore_all" -> "重试忽略本张"
                                                    draftState.postAttachDocId != null -> "重试保存草稿并继续"
                                                    else -> "重试"
                                                }
                                                Text(retryLabel, style = MaterialTheme.typography.bodySmall, fontWeight = FontWeight.SemiBold)
                                            }
                                            if (draftState.postAttachDocId != null || draftState.kind in leaveKinds) {
                                                TextButton(onClick = {
                                                    runStepCommands(controller.discardLocalAndProceed())
                                                }, contentPadding = PaddingValues(horizontal = 4.dp, vertical = 2.dp)) {
                                                    Text("放弃本地草稿并继续", style = MaterialTheme.typography.bodySmall, color = Brand.abnormal)
                                                }
                                            }
                                        }
                                    }
                                    if (!draftState.documentMissing) {
                                        TextButton(
                                            onClick = {
                                                controller.dismissBanner()
                                                confirmError = null
                                                vm.syncReviewDraftState()
                                            },
                                            contentPadding = PaddingValues(horizontal = 4.dp, vertical = 2.dp)
                                        ) { Text("继续核对，暂不离开", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                                    }
                                }
                            }
                            if (currentDoc != null) {
                                Button(
                                    onClick = {
                                        if (stepBusy || !currentDoc.isReady) return@Button
                                        when {
                                            pendingConfirmCount == 0 && confirmedSet.isEmpty() && rejectedSet.isNotEmpty() ->
                                                runStepCommands(controller.request(ReviewStepKind.RESTORE_IGNORED, currentDoc.id, currentDoc.isReady, candidates.toList()))
                                            pendingConfirmCount == 0 ->
                                                runStepCommands(controller.request(ReviewStepKind.PURE_ADVANCE, currentDoc.id, currentDoc.isReady, candidates.toList()))
                                            else ->
                                                runStepCommands(controller.request(ReviewStepKind.CONFIRM, currentDoc.id, currentDoc.isReady, candidates.toList()))
                                        }
                                    },
                                    enabled = !stepBusy && currentDoc.isReady && draftState.conflictLatest == null,
                                    modifier = Modifier.fillMaxWidth().heightIn(min = if (imeVisible) 44.dp else 48.dp),
                                    shape = MaterialTheme.shapes.large
                                ) {
                                    Text(
                                        when {
                                            stepBusy -> if (draftState.kind == ReviewStepKind.CONFIRM) "正在确认…" else "正在处理…"
                                            !currentDoc.isReady && currentDoc.recognitionError == "PDF_ENCRYPTED" -> "解锁 PDF 后可确认指标"
                                            !currentDoc.isReady -> "识别完成后可确认指标（可先跳过）"
                                            pendingConfirmCount == 0 && confirmedSet.isEmpty() && rejectedSet.isNotEmpty() -> "恢复识别内容并核对（${rejectedSet.size} 项已忽略）"
                                            pendingConfirmCount == 0 && currentDoc.isReady && candidates.isEmpty() -> if (remainingCount > 1) "无待核对指标，下一张（${remainingCount - 1}）" else "完成本张"
                                            pendingConfirmCount == 0 -> if (remainingCount > 1) "本张已核对过，下一张（${remainingCount - 1}）" else "完成本张核对"
                                            pendingDetailCount == 0 -> if (remainingCount > 1) "确认基础信息并下一张（${remainingCount - 1}）" else "确认基础信息（无指标明细）"
                                            remainingCount > 1 -> "确认并核对下一张（${remainingCount - 1}）"
                                            else -> "确认指标"
                                        },
                                        maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                                    )
                                }
                                if (!imeVisible) {
                                    Row(
                                        Modifier.fillMaxWidth().heightIn(min = 40.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.End
                                    ) {
                                        TextButton(
                                            onClick = {
                                                runStepCommands(controller.request(ReviewStepKind.SKIP, currentDoc.id, currentDoc.isReady, candidates.toList()))
                                            },
                                            enabled = !stepBusy,
                                            modifier = Modifier.heightIn(min = 40.dp)
                                        ) { Text("暂时跳过") }
                                    }
                                }
                            } else if (!imeVisible) {
                                Box(Modifier.fillMaxWidth().height(40.dp))
                            }
                        }
                    }
                }
            }
        ) { padding ->
            if (roundFinished && queue != null) {
                val q = queue!!
                val originEncId = q.originEncounterId
                val attachCandidates = q.attachCandidateIds.ifEmpty { q.initialIds }
                val aliveInitialIds = remember(documents, attachCandidates, q.deletedIds) {
                    ReviewCompletionPolicy.survivingBatchUnfiledIds(
                        attachCandidateIds = attachCandidates,
                        initialIds = q.initialIds,
                        aliveUnfiledIds = documents.filter { it.encounterId == null }.map { it.id },
                        deletedIds = q.deletedIds
                    )
                }
                val scopeIds = remember(originEncId, aliveInitialIds, documents, q.deletedIds) {
                    if (originEncId != null) documents.filter { it.encounterId == originEncId && it.id !in q.deletedIds }.map { it.id }
                    else aliveInitialIds
                }
                val lateReview = remember(documents, scopeIds, q.initialIds) {
                    val byId = documents.associateBy { it.id }
                    ReviewCompletionPolicy.computeLateReviewable(
                        scopeIds = scopeIds,
                        initialIds = q.initialIds,
                        isReady = { id -> byId[id]?.isReady == true },
                        isReviewComplete = { id -> byId[id]?.let { vm.repo.isReviewComplete(it) } ?: true }
                    )
                }
                val lateReadyIds = lateReview.lateIds
                val ownerMemberId = remember(documents, aliveInitialIds, attachCandidates, member?.id) {
                    aliveInitialIds.firstOrNull()?.let { aid -> documents.firstOrNull { it.id == aid }?.memberId }
                        ?: attachCandidates.firstOrNull()?.let { aid -> documents.firstOrNull { it.id == aid }?.memberId }
                        ?: member?.id
                }

                Column(Modifier.fillMaxSize().padding(padding)) {
                    Column(
                        Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp, vertical = 16.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)
                    ) {
                        Icon(Icons.Default.CheckCircle, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(48.dp))
                        if (q.confirmedIds.isNotEmpty() || q.skippedIds.isNotEmpty()) {
                            Text("本轮确认 ${q.confirmedIds.size} 份，跳过 ${q.skippedIds.size} 份", style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
                        } else if (q.deletedIds.isEmpty()) {
                            Text("本批所选文件均已处理过，无需重复确认", style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
                        }
                        if (q.deletedIds.isNotEmpty()) {
                            Text("已删除 ${q.deletedIds.size} 份（未计入确认）", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (q.ignoredIds.isNotEmpty()) {
                            Text("另忽略识别内容 ${q.ignoredIds.size} 份（原件已保留，未计入确认）", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Text("未确认或跳过的文件指标保持不变，单据归属不变。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (lateReadyIds.isNotEmpty()) {
                        Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = Brand.primarySoft)) {
                            Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                Text("还有 ${lateReadyIds.size} 份可继续核对", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
                                if (lateReview.skippedCount > 0) {
                                    Text("暂时跳过 ${lateReview.skippedCount} 份（尚未确认指标）", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                if (lateReview.newlyReadyCount > 0) {
                                    Text("刚识别完成 ${lateReview.newlyReadyCount} 份", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                OutlinedButton(onClick = { vm.startReviewRound(lateReadyIds) }, modifier = Modifier.fillMaxWidth()) {
                                    Text("继续核对这 ${lateReadyIds.size} 份")
                                }
                            }
                        }
                    }
                    }
                    Surface(tonalElevation = 2.dp) {
                        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (originEncId != null) {
                        Button(onClick = { closeSession() }, modifier = Modifier.fillMaxWidth().height(50.dp), shape = RoundedCornerShape(14.dp)) {
                            Text("完成，返回本次就诊")
                        }
                    } else {
                        val canAttach = aliveInitialIds.isNotEmpty() && onBatchAttachToEncounter != null && ownerMemberId != null
                        if (canAttach) {
                            Button(
                                onClick = {
                                    vm.dismissReview()
                                    onBatchAttachToEncounter(ownerMemberId, aliveInitialIds)
                                },
                                modifier = Modifier.fillMaxWidth().height(50.dp), shape = RoundedCornerShape(14.dp)
                            ) {
                                Text("添加这 ${aliveInitialIds.size} 份到就诊", maxLines = 1)
                            }
                            OutlinedButton(onClick = { closeSession() }, modifier = Modifier.fillMaxWidth().height(48.dp), shape = RoundedCornerShape(14.dp)) {
                                Text("暂不添加，留在待整理")
                            }
                        } else {
                            Button(onClick = { closeSession() }, modifier = Modifier.fillMaxWidth().height(50.dp), shape = RoundedCornerShape(14.dp)) {
                                Text("完成", maxLines = 1)
                            }
                        }
                    }
                        }
                    }
                }
                return@Scaffold
            }

            Column(Modifier.fillMaxSize().padding(padding)) {
                if (totalCount > 1) {
                    Box(Modifier.fillMaxWidth().heightIn(min = 30.dp).padding(horizontal = 16.dp), contentAlignment = Alignment.CenterStart) {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            val pos = (totalCount - remainingCount + 1).coerceIn(1, totalCount)
                            Text("第 $pos / $totalCount 张", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
                            Spacer(Modifier.width(12.dp))
                            LinearProgressIndicator(progress = { pos.toFloat() / totalCount }, modifier = Modifier.weight(1f))
                        }
                    }
                }
                if (showMoreMenu && !roundFinished && doc != null) {
                    BackHandler(enabled = true) { showMoreMenu = false }
                    Surface(
                        shape = RoundedCornerShape(12.dp),
                        tonalElevation = 2.dp,
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)
                    ) {
                        Column(Modifier.fillMaxWidth().heightIn(max = 260.dp).verticalScroll(rememberScrollState())) {
                            val linkedEncForMenu = encounters.firstOrNull { it.id == doc.encounterId && it.memberId == doc.memberId }
                            if (linkedEncForMenu != null) {
                                ReviewInlineMenuRow(label = "查看所属就诊", enabled = !stepBusy) {
                                    showMoreMenu = false
                                    runStepCommands(controller.request(ReviewStepKind.OPEN_ENCOUNTER, doc.id, doc.isReady, candidates.toList(), extraId = linkedEncForMenu.id))
                                }
                            }
                            ReviewInlineMenuRow(label = "修改名称/日期/医院…", enabled = !stepBusy) {
                                showMoreMenu = false
                                metaReturnTo = "none"
                                focusManager.clearFocus()
                                runStepCommands(controller.request(ReviewStepKind.OPEN_META, doc.id, doc.isReady, candidates.toList()))
                            }
                            ReviewInlineMenuRow(label = "全屏查看原件") {
                                showMoreMenu = false
                                focusManager.clearFocus()
                                activeSubView = "viewer"
                            }
                            if (doc.encounterId == null && doc.memberId != null) {
                                ReviewInlineMenuRow(label = "只把本张添加到就诊…", enabled = !stepBusy && draftState.postAttachDocId == null) {
                                    showMoreMenu = false
                                    focusManager.clearFocus()
                                    activeSubView = "picker"
                                }
                            }
                            if (prevDocForCopy != null) {
                                ReviewInlineMenuRow(label = "把两页合成 PDF 副本") {
                                    showMoreMenu = false
                                    activeSubView = "pdfCopy"
                                }
                            }
                            ReviewInlineMenuRow(label = "重新识别文字…", enabled = !stepBusy) {
                                showMoreMenu = false
                                focusManager.clearFocus()
                                if (hasUserWork()) showRetryConfirm = true
                                else runStepCommands(controller.request(ReviewStepKind.RETRY_OCR, doc.id, doc.isReady, candidates.toList()))
                            }
                            ReviewInlineMenuRow(label = "忽略本张识别内容（保留原件）", enabled = !stepBusy) {
                                showMoreMenu = false
                                focusManager.clearFocus()
                                runStepCommands(controller.startExternal("ignore_all", doc.id))
                            }
                            ReviewInlineMenuRow(label = "删除原件…", danger = true) {
                                showMoreMenu = false
                                focusManager.clearFocus()
                                showDeleteConfirm = true
                            }
                        }
                    }
                }
                if (doc == null) {
                    if (draftState.documentMissing) {
                        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                            Text("这张单据已被移除，请在下方选择放弃草稿并离开或继续处理", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    } else {
                        LazyColumn(
                            state = listState,
                            modifier = Modifier.fillMaxSize(),
                            contentPadding = PaddingValues(start = 16.dp, top = 8.dp, end = 16.dp, bottom = 88.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            items(count = 4, key = { "review_candidate_skeleton_$it" }) {
                                ListRowSkeleton(showThumbnail = false, trailingSlot = true, itemHeight = 68.dp, contentPadding = PaddingValues(12.dp))
                            }
                        }
                    }
                    return@Column
                }
                LazyColumn(
                    state = listState,
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                    contentPadding = PaddingValues(start = 16.dp, top = 8.dp, end = 16.dp, bottom = 24.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (showInlinePanel) {
                        item(key = "inline_original_panel") {
                            Surface(shape = MaterialTheme.shapes.medium, tonalElevation = 1.dp, modifier = Modifier.fillMaxWidth()) {
                                DocumentViewerBody(
                                    vm = vm, doc = doc, docsLoaded = documentsLoaded,
                                    onBack = { showInlineOriginal = false },
                                    modifier = Modifier.fillMaxWidth().height(210.dp),
                                    inlinePreview = true,
                                    onExpandFull = { activeSubView = "viewer" }
                                )
                            }
                        }
                    }
                    if (showPartialNotice) {
                        item(key = "partial_pdf_notice") {
                            Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.tertiaryContainer)) {
                                Text(
                                    "这份扫描 PDF 页数超过 100 页，目前只识别了前 100 页；后面的页面可对照原图手动补录。",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onTertiaryContainer,
                                    modifier = Modifier.padding(12.dp)
                                )
                            }
                        }
                    }
                    if (showNotReadyCard) {
                        item {
                            Card(Modifier.fillMaxWidth()) {
                                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        if (doc.recognitionError == null) CircularProgressIndicator(modifier = Modifier.size(20.dp))
                                        if (doc.recognitionError == null) Spacer(Modifier.width(12.dp))
                                        Text(
                                            when (doc.recognitionError) {
                                                "PDF_ENCRYPTED" -> "这是一份加密 PDF，在本机解锁并识别"
                                                null -> "正在本机识别剩余单据（识别完成后即可核对）"
                                                else -> "未识别出文字（原件已安全保存在本机）"
                                            },
                                            style = MaterialTheme.typography.bodyMedium
                                        )
                                    }
                                    if (doc.recognitionError == "PDF_ENCRYPTED") {
                                        OutlinedTextField(
                                            value = pdfPassword, onValueChange = { pdfPassword = it; pdfError = null },
                                            label = { Text("PDF 打开密码") },
                                            enabled = !pdfUnlocking,
                                            visualTransformation = if (pdfShowPassword) androidx.compose.ui.text.input.VisualTransformation.None else PasswordVisualTransformation(),
                                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = androidx.compose.ui.text.input.ImeAction.Done),
                                            keyboardActions = androidx.compose.foundation.text.KeyboardActions(onDone = { doUnlockPdf() }),
                                            trailingIcon = {
                                                IconButton(onClick = { pdfShowPassword = !pdfShowPassword }) {
                                                    Text(if (pdfShowPassword) "隐藏" else "显示", style = MaterialTheme.typography.labelSmall)
                                                }
                                            },
                                            singleLine = true, modifier = Modifier.fillMaxWidth()
                                        )
                                        pdfError?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal) }
                                        Button(
                                            onClick = { doUnlockPdf() },
                                            enabled = pdfPassword.isNotEmpty() && !pdfUnlocking, modifier = Modifier.fillMaxWidth()
                                        ) { Text(if (pdfUnlocking) "正在解锁并识别…" else "解锁并识别 PDF") }
                                    }
                                    if (doc.recognitionError != null && doc.recognitionError != "PDF_ENCRYPTED") {
                                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                            OutlinedButton(
                                                onClick = {
                                                    if (hasUserWork()) showRetryConfirm = true
                                                    else runStepCommands(controller.request(ReviewStepKind.RETRY_OCR, doc.id, doc.isReady, candidates.toList()))
                                                },
                                                enabled = !stepBusy
                                            ) { Text("重新识别") }
                                            TextButton(
                                                onClick = {
                                                    runStepCommands(controller.request(ReviewStepKind.MANUAL_ADD, doc.id, doc.isReady, candidates.toList(), manualKind = CandidateKind.OBSERVATION))
                                                },
                                                enabled = !stepBusy
                                            ) { Text("手动补录") }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (doc.isReady && prioritized.isEmpty()) {
                        item(key = "empty_candidates_note") {
                            Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.4f))) {
                                Text(
                                    "没有待核对的指标候选，不会误标为已确认指标。",
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.padding(14.dp)
                                )
                            }
                        }
                    } else if (doc.isReady && !hasDetailCandidate) {
                        item(key = "meta_only_candidates_note") {
                            Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.4f))) {
                                Text(
                                    "这张单据暂未识别出检验/用药等明细（仅有日期、医院等基础信息）。",
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.padding(14.dp)
                                )
                            }
                        }
                    }
                    items(prioritized, key = { candidates[it].id }) { idx ->
                        val cand = candidates[idx]
                        val isConfirmedCand = idx in confirmedSet
                        CandidateCard(
                            candidate = cand,
                            isConfirmed = isConfirmedCand,
                            isEditing = !isConfirmedCand && editingId == cand.id,
                            enabled = !stepBusy,
                            onToggle = {
                                if (!stepBusy) {
                                    when {
                                        isConfirmedCand -> vm.toast(
                                            if (cand.kind in listOf(CandidateKind.DOCUMENT_TYPE, CandidateKind.DATE, CandidateKind.HOSPITAL))
                                                "已确认项可在右上角「⋮ → 修改名称/日期/医院」调整"
                                            else "已确认指标请到就诊详情「检验指标」点对应行调整"
                                        )
                                        editingId == cand.id ->
                                            runStepCommands(controller.request(ReviewStepKind.COLLAPSE, doc.id, doc.isReady, candidates.toList()))
                                        else -> revealCandidate(cand.id)
                                    }
                                }
                            },
                            onChange = { updated ->
                                if (!stepBusy && idx in candidates.indices && updated != candidates[idx]) {
                                    candidates = candidates.toMutableList().also { it[idx] = updated.copy(provider = "user_picked") }
                                    controller.onLocalEdited()
                                    vm.retainReviewInput(queue?.sessionId, doc.id, candidates, baselineCandidates)
                                    vm.syncReviewDraftState()
                                    confirmError = null
                                    errorCandidateId = null
                                }
                            },
                            onIgnore = {
                                if (!stepBusy) {
                                    val dId = doc.id
                                    val candId = cand.id
                                    editingId = null
                                    vm.viewModelScope.launch {
                                        val ignoreRes = com.cdcloud.medarchive.ui.runCancellableCatching {
                                            vm.repo.setCandidateIgnoredById(dId, candId, true)
                                        }
                                        if (ignoreRes.isFailure) {
                                            confirmError = "忽略失败：${ignoreRes.exceptionOrNull()?.message ?: "请重试"}"
                                            return@launch
                                        }
                                        reviewSnackbar.currentSnackbarData?.dismiss()
                                        val r = reviewSnackbar.showSnackbar(
                                            message = "已忽略该项", actionLabel = "撤销",
                                            duration = SnackbarDuration.Long
                                        )
                                        if (r == SnackbarResult.ActionPerformed) {
                                            val undoRes = com.cdcloud.medarchive.ui.runCancellableCatching {
                                                vm.repo.setCandidateIgnoredById(dId, candId, false)
                                            }
                                            if (undoRes.isFailure) confirmError = "撤销忽略失败，请重试"
                                        }
                                    }
                                }
                            }
                        )
                    }
                    item(key = "manual_add_entry") {
                        Column(Modifier.fillMaxWidth()) {
                            OutlinedButton(
                                onClick = { showManualMenu = !showManualMenu; showMoreMenu = false },
                                enabled = !stepBusy,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text("+ 手动补一条")
                            }
                            if (showManualMenu) {
                                BackHandler(enabled = true) { showManualMenu = false }
                                Surface(
                                    shape = RoundedCornerShape(10.dp),
                                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                                    modifier = Modifier.fillMaxWidth().padding(top = 4.dp)
                                ) {
                                    Column(Modifier.fillMaxWidth()) {
                                        listOf(
                                            CandidateKind.OBSERVATION to "补一条检验指标",
                                            CandidateKind.MEDICATION to "补一条用药",
                                            CandidateKind.EXPENSE to "补一条费用",
                                            CandidateKind.CONDITION_LINK to "补一条诊断"
                                        ).forEach { (kind, label) ->
                                            ReviewInlineMenuRow(label = label, enabled = !stepBusy) {
                                                showManualMenu = false
                                                focusManager.clearFocus()
                                                runStepCommands(controller.request(ReviewStepKind.MANUAL_ADD, doc.id, doc.isReady, candidates.toList(), manualKind = kind))
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if (rejectedSet.isNotEmpty()) {
                        item {
                            Text("已忽略 ${rejectedSet.size} 项", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 8.dp))
                        }
                        items(rejectedSet.sorted(), key = { "rej_$it" }) { idx ->
                            if (idx in candidates.indices) {
                                val rc = candidates[idx]
                                val rejLabel = when (rc.kind) {
                                    CandidateKind.DOCUMENT_TYPE -> "类型 · ${DocumentKind.fromRaw(rc.documentType)?.label ?: "未分类"}"
                                    CandidateKind.DATE -> "日期 · ${rc.dateString ?: "日期待补"}"
                                    CandidateKind.HOSPITAL -> "医院 · ${rc.hospital ?: "医院待补"}"
                                    else -> rc.name?.takeIf { it.isNotBlank() } ?: rc.snippet.orEmpty().ifBlank { "已忽略项" }
                                }
                                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                    Text(rejLabel, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
                                    TextButton(enabled = !stepBusy, onClick = {
                                        val dId = doc.id
                                        val candId = candidates[idx].id
                                        vm.viewModelScope.launch {
                                            val r = com.cdcloud.medarchive.ui.runCancellableCatching {
                                                vm.repo.setCandidateIgnoredById(dId, candId, false)
                                            }
                                            if (r.isFailure) confirmError = "恢复失败：${r.exceptionOrNull()?.message ?: "请重试"}"
                                        }
                                    }) { Text("恢复") }
                                }
                            }
                        }
                    }
                }
            }
        }
                }
            }
            SnackbarHost(reviewSnackbar, modifier = Modifier.align(Alignment.BottomCenter))
        }
    }

}

private fun initialCountSafe(size: Int): Int = size.coerceAtLeast(1)

/** P0：合成 PDF 只读副本预览确认页（在宿主容器内联展示，不新开窗口）——先预览两份缩略图/日期/顺序与差异提醒，再生成只读副本供预览/分享/另存，绝不删除源记录 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PdfCopyPreviewPane(
    vm: MainViewModel,
    prevDoc: DocumentEntity,
    curDoc: DocumentEntity,
    onClose: () -> Unit,
    modifier: Modifier = Modifier
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var exporting by remember { mutableStateOf(false) }
    var generatedPath by rememberSaveable(prevDoc.id, curDoc.id) { mutableStateOf<String?>(null) }
    var errorText by remember { mutableStateOf<String?>(null) }
    var pendingSaveFile by remember { mutableStateOf<File?>(null) }

    val saveLauncher = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/pdf")) { uri ->
        val f = pendingSaveFile
        if (uri != null && f != null && f.exists()) {
            scope.launch(Dispatchers.IO) {
                com.cdcloud.medarchive.ui.runCancellableCatching {
                    val out = context.contentResolver.openOutputStream(uri, "wt") ?: error("无法写入目标位置")
                    out.use { stream -> f.inputStream().use { input -> input.copyTo(stream) } }
                }.onSuccess { vm.toast("PDF 副本已另存（原单据未改动）") }
                    .onFailure { vm.toast("另存失败：${it.message ?: "请重试"}") }
            }
        }
    }

    val dateMismatch = prevDoc.documentDate != null && curDoc.documentDate != null && prevDoc.documentDate != curDoc.documentDate
    val hospMismatch = !prevDoc.hospital.isNullOrBlank() && !curDoc.hospital.isNullOrBlank() && prevDoc.hospital != curDoc.hospital
    val mismatch = dateMismatch || hospMismatch
    val generatedFile = generatedPath?.let { File(it) }?.takeIf { it.exists() }

    fun shareGenerated(file: File) {
        runCatching {
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = "application/pdf"
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = android.content.ClipData.newRawUri("PDF副本", uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(Intent.createChooser(intent, "分享 PDF 副本"))
        }.onFailure { vm.toast("暂时无法打开分享面板：${it.message ?: "请重试"}") }
    }

    Scaffold(
        modifier = modifier.fillMaxSize(),
        topBar = {
            TopAppBar(
                title = { Text("合成一份 PDF 副本", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold) },
                navigationIcon = {
                    IconButton(onClick = { if (!exporting) onClose() }, enabled = !exporting) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                }
            )
        },
        bottomBar = {
            Surface(tonalElevation = 2.dp) {
                Column(
                    Modifier.fillMaxWidth().navigationBarsPadding().padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (generatedFile != null) {
                        Button(
                            onClick = {
                                runCatching {
                                    val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", generatedFile)
                                    val view = Intent(Intent.ACTION_VIEW).apply {
                                        setDataAndType(uri, "application/pdf")
                                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                    }
                                    context.startActivity(Intent.createChooser(view, "预览 PDF 副本"))
                                }.onFailure { vm.toast("未找到可预览 PDF 的应用，可另存或分享") }
                            },
                            modifier = Modifier.fillMaxWidth().height(48.dp), shape = RoundedCornerShape(12.dp)
                        ) { Text("预览 PDF 副本") }
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedButton(onClick = { shareGenerated(generatedFile) }, modifier = Modifier.weight(1f).heightIn(min = 46.dp), shape = RoundedCornerShape(12.dp)) {
                                Text("分享 PDF 副本", maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                            }
                            OutlinedButton(
                                onClick = {
                                    pendingSaveFile = generatedFile
                                    saveLauncher.launch("合并副本-${ArchiveRepository.formatDate(curDoc.documentDate ?: curDoc.createdAt)}.pdf")
                                },
                                modifier = Modifier.weight(1f).heightIn(min = 46.dp), shape = RoundedCornerShape(12.dp)
                            ) { Text("另存 PDF 副本到…", maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis) }
                        }
                        TextButton(onClick = onClose, modifier = Modifier.fillMaxWidth()) { Text("完成并返回核对") }
                    } else {
                        Button(
                            onClick = {
                                if (exporting) return@Button
                                exporting = true
                                errorText = null
                                scope.launch {
                                    com.cdcloud.medarchive.ui.runCancellableCatching {
                                        vm.repo.exportPdfCopy(listOf(prevDoc.id, curDoc.id))
                                    }.onSuccess {
                                        generatedPath = it.absolutePath
                                        exporting = false
                                    }.onFailure {
                                        errorText = "生成失败：${it.message ?: "空间不足或文件不可读"}，可重试"
                                        exporting = false
                                    }
                                }
                            },
                            enabled = !exporting,
                            modifier = Modifier.fillMaxWidth().height(48.dp), shape = RoundedCornerShape(12.dp)
                        ) { Text(if (exporting) "正在生成副本…" else "生成副本，保留原件", maxLines = 1) }
                        TextButton(onClick = { if (!exporting) onClose() }, enabled = !exporting, modifier = Modifier.fillMaxWidth()) {
                            Text("取消并返回核对")
                        }
                    }
                }
            }
        }
    ) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            if (generatedFile != null) {
                Text("已生成 PDF 副本，原单据未改动", fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
                Text("不新增单据、不改指标与核对队列。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            } else {
                Text("第 1 页在前，第 2 页在后", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    listOf(1 to prevDoc, 2 to curDoc).forEach { (no, d) ->
                        Surface(
                            shape = RoundedCornerShape(12.dp), tonalElevation = 1.dp,
                            modifier = Modifier.weight(1f)
                        ) {
                            Column(
                                Modifier.padding(10.dp), horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                    DocThumbnail(vm.repo, d, size = 86.dp)
                                }
                                Text("第 $no 页", fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.bodySmall)
                                Text(if (no == 1) "（前一张）" else "（当前张）", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                Text(d.documentDate?.let { ArchiveRepository.formatDate(it) } ?: "日期未识别", style = MaterialTheme.typography.labelSmall, textAlign = TextAlign.Center)
                                Text(d.hospital?.takeIf { it.isNotBlank() } ?: "医院未识别", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center, maxLines = 2)
                            }
                        }
                    }
                }
                if (mismatch) {
                    Text("两份日期或医院不同，请核实页序与是否属于同一份报告", style = MaterialTheme.typography.bodySmall, color = Brand.abnormal, fontWeight = FontWeight.SemiBold)
                }
                errorText?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal)
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun CandidateCard(
    candidate: ParsedCandidate,
    isConfirmed: Boolean,
    isEditing: Boolean,
    onToggle: () -> Unit,
    onChange: (ParsedCandidate) -> Unit,
    onIgnore: () -> Unit,
    enabled: Boolean = true
) {
    val isAbnormal = candidate.kind == CandidateKind.OBSERVATION &&
        ObservationAbnormality.isAbnormal(candidate.valueNumeric, candidate.valueText, candidate.referenceLow, candidate.referenceHigh, candidate.flag)
    val label = when (candidate.kind) {
        CandidateKind.DOCUMENT_TYPE -> "类型"
        CandidateKind.DATE -> "日期"
        CandidateKind.HOSPITAL -> "医院"
        CandidateKind.OBSERVATION -> "指标"
        CandidateKind.EXPENSE -> "费用"
        CandidateKind.CONDITION_LINK -> "诊断"
        CandidateKind.MEDICATION -> "用药"
        CandidateKind.ACTION_ITEM -> "待办"
        CandidateKind.UNKNOWN -> "其他"
    }
    val summary = when (candidate.kind) {
        CandidateKind.DOCUMENT_TYPE -> DocumentKind.fromRaw(candidate.documentType)?.label ?: "未分类"
        CandidateKind.DATE -> candidate.dateString?.takeIf { it.isNotBlank() } ?: "日期待补"
        CandidateKind.HOSPITAL -> candidate.hospital?.takeIf { it.isNotBlank() } ?: "医院待补"
        CandidateKind.OBSERVATION -> "${candidate.name?.takeIf { it.isNotBlank() } ?: "待填写"}  ${candidate.valueText ?: candidate.valueNumeric?.toString().orEmpty()} ${candidate.unit.orEmpty()}${candidate.flag?.let { " $it" } ?: ""}"
        CandidateKind.EXPENSE -> "总费用 ¥${candidate.amountYuan ?: "?"}"
        CandidateKind.CONDITION_LINK -> candidate.name.orEmpty()
        CandidateKind.MEDICATION -> listOfNotNull(candidate.name, candidate.dosage, candidate.frequency).filter { it.isNotBlank() }.joinToString(" · ").ifEmpty { "待填写" }
        CandidateKind.ACTION_ITEM, CandidateKind.UNKNOWN -> (candidate.snippet ?: candidate.name).orEmpty()
    }

    Card(modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = onToggle, enabled = enabled, contentPadding = PaddingValues(0.dp), modifier = Modifier.weight(1f)) {
                    Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.width(8.dp))
                    Text(
                        summary.ifEmpty { "待填写" },
                        fontWeight = FontWeight.SemiBold,
                        color = if (isAbnormal) Brand.abnormal else MaterialTheme.colorScheme.onSurface,
                        maxLines = 2, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                }
                if (isConfirmed) {
                    Spacer(Modifier.width(8.dp))
                    Icon(Icons.Default.CheckCircle, contentDescription = "已确认", tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(24.dp))
                } else if (!isEditing) {
                    Spacer(Modifier.width(8.dp))
                    IconButton(onClick = onIgnore, enabled = enabled) {
                        Icon(Icons.Default.Close, contentDescription = "忽略此项", tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            if (isEditing) {
                HorizontalDivider(Modifier.padding(vertical = 8.dp))
                when (candidate.kind) {
                    CandidateKind.DOCUMENT_TYPE -> {
                        var showTypePicker by rememberSaveable(candidate.id) { mutableStateOf(false) }
                        OutlinedButton(onClick = { showTypePicker = !showTypePicker }, enabled = enabled, modifier = Modifier.fillMaxWidth()) {
                            Text("类型：${DocumentKind.fromRaw(candidate.documentType)?.label ?: "未分类"}")
                        }
                        if (showTypePicker) {
                            DocumentKindInlineOptions(
                                current = DocumentKind.fromRaw(candidate.documentType),
                                onSelect = { onChange(candidate.copy(documentType = it?.raw)); showTypePicker = false },
                                onCancel = { showTypePicker = false }
                            )
                        }
                    }
                    CandidateKind.DATE -> {
                        var showDatePicker by rememberSaveable(candidate.id) { mutableStateOf(false) }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            Box(Modifier.weight(1f)) {
                                EditField("单据日期（如 2026-03-18）", candidate.dateString.orEmpty(), enabled = enabled) { onChange(candidate.copy(dateString = it)) }
                            }
                            TextButton(onClick = { showDatePicker = !showDatePicker }, enabled = enabled) { Text("选日期", maxLines = 1) }
                        }
                        if (candidate.dateString?.isNotBlank() == true) {
                            TextButton(onClick = { onChange(candidate.copy(dateString = "")) }, enabled = enabled, contentPadding = PaddingValues(0.dp)) {
                                Text("清空日期（标为日期待补）", style = MaterialTheme.typography.bodySmall)
                            }
                        }
                        if (showDatePicker) {
                            InlineDatePickerPanel(
                                initialSelectedDateMillis = candidate.dateString?.let { com.cdcloud.medarchive.core.backup.CalendarDates.parseIsoToUtcMillis(it) } ?: ArchiveRepository.parseIsoMillis("2026-01-01") ?: System.currentTimeMillis(),
                                allowClear = false,
                                onSelect = { ms ->
                                    ms?.let { onChange(candidate.copy(dateString = ArchiveRepository.formatDate(it))) }
                                },
                                onCancel = { showDatePicker = false }
                            )
                        }
                    }
                    CandidateKind.HOSPITAL -> EditField("医院", candidate.hospital.orEmpty(), enabled = enabled) { onChange(candidate.copy(hospital = it)) }
                    CandidateKind.OBSERVATION -> {
                        EditField("指标名称", candidate.name.orEmpty(), enabled = enabled) { onChange(candidate.copy(name = it)) }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f)) {
                                ResultTextField("检测结果", candidate.valueText, candidate.valueNumeric, enabled = enabled) { raw ->
                                    val parsed = com.cdcloud.medarchive.core.parser.ObservationValueParser.parse(raw)
                                    onChange(candidate.copy(valueNumeric = parsed.numeric, valueText = parsed.text))
                                }
                            }
                            Box(Modifier.weight(1f)) { EditField("单位", candidate.unit.orEmpty(), enabled = enabled) { onChange(candidate.copy(unit = it)) } }
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f)) { ReferenceNumberField("参考下限", candidate.referenceLow, enabled = enabled) { onChange(candidate.copy(referenceLow = it)) } }
                            Box(Modifier.weight(1f)) { ReferenceNumberField("参考上限", candidate.referenceHigh, doneIme = true, enabled = enabled) { onChange(candidate.copy(referenceHigh = it)) } }
                        }
                    }
                    CandidateKind.EXPENSE -> {
                        EditField("总费用（元）", candidate.amountYuan.orEmpty(), true, enabled = enabled) { onChange(candidate.copy(amountYuan = it)) }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f)) { EditField("自付（可选）", candidate.selfPayYuan.orEmpty(), true, enabled = enabled) { onChange(candidate.copy(selfPayYuan = it)) } }
                            Box(Modifier.weight(1f)) { EditField("医保（可选）", candidate.insurancePaidYuan.orEmpty(), true, doneIme = true, enabled = enabled) { onChange(candidate.copy(insurancePaidYuan = it)) } }
                        }
                    }
                    CandidateKind.CONDITION_LINK -> EditField("诊断名称", candidate.name.orEmpty(), doneIme = true, enabled = enabled) { onChange(candidate.copy(name = it)) }
                    CandidateKind.MEDICATION -> {
                        EditField("药品名称", candidate.name.orEmpty(), enabled = enabled) { onChange(candidate.copy(name = it)) }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f)) { EditField("每次剂量", candidate.dosage.orEmpty(), enabled = enabled) { onChange(candidate.copy(dosage = it)) } }
                            Box(Modifier.weight(1f)) { EditField("频次与用法", candidate.frequency.orEmpty(), doneIme = true, enabled = enabled) { onChange(candidate.copy(frequency = it)) } }
                        }
                    }
                    CandidateKind.ACTION_ITEM, CandidateKind.UNKNOWN ->
                        EditField("内容", (candidate.snippet ?: candidate.name).orEmpty(), doneIme = true, enabled = enabled) { onChange(candidate.copy(snippet = it)) }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    TextButton(onClick = onIgnore, enabled = enabled) { Text("忽略此项") }
                    TextButton(onClick = onToggle, enabled = enabled) { Text("收起并保存草稿") }
                }
            }
        }
    }
}

private fun formatDecimalDraft(v: Double): String =
    if (v % 1.0 == 0.0 && kotlin.math.abs(v) < 1e15) v.toLong().toString()
    else java.math.BigDecimal.valueOf(v).stripTrailingZeros().toPlainString()

@Composable
private fun ResultTextField(
    label: String,
    valueText: String?,
    valueNumeric: Double?,
    enabled: Boolean = true,
    onRaw: (String) -> Unit
) {
    val externalStr = valueText ?: valueNumeric?.let(::formatDecimalDraft).orEmpty()
    var text by remember { mutableStateOf(externalStr) }
    LaunchedEffect(externalStr) {
        val localParsed = com.cdcloud.medarchive.core.parser.ObservationValueParser.parse(text)
        val extParsed = com.cdcloud.medarchive.core.parser.ObservationValueParser.parse(externalStr)
        val same = if (text.trim().isEmpty() && externalStr.isEmpty()) true
            else if (localParsed.numeric != null && extParsed.numeric != null) localParsed.numeric == extParsed.numeric
            else text == externalStr
        if (!same) text = externalStr
    }
    EditField(label, text, enabled = enabled) { raw ->
        text = raw
        onRaw(raw)
    }
}

@Composable
private fun ReferenceNumberField(label: String, number: Double?, doneIme: Boolean = false, enabled: Boolean = true, onNumber: (Double?) -> Unit) {
    var text by remember { mutableStateOf(number?.let(::formatDecimalDraft).orEmpty()) }
    LaunchedEffect(number) {
        if (text.trim().toDoubleOrNull() != number) {
            text = number?.let(::formatDecimalDraft).orEmpty()
        }
    }
    EditField(label, text, true, doneIme, enabled = enabled) { raw ->
        val cleaned = raw.trim()
        if (cleaned.isEmpty() || cleaned.matches(Regex("-?\\d*\\.?\\d*"))) {
            text = raw
            onNumber(cleaned.toDoubleOrNull())
        }
    }
}

@Composable
private fun EditField(label: String, value: String, decimal: Boolean = false, doneIme: Boolean = false, enabled: Boolean = true, onValue: (String) -> Unit) {
    val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
    val imeAction = if (doneIme) androidx.compose.ui.text.input.ImeAction.Done else androidx.compose.ui.text.input.ImeAction.Next
    OutlinedTextField(
        value = value,
        enabled = enabled,
        onValueChange = onValue,
        label = { Text(label, style = MaterialTheme.typography.bodySmall, maxLines = 1) },
        singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = if (decimal) KeyboardType.Decimal else KeyboardType.Text, imeAction = imeAction),
        keyboardActions = androidx.compose.foundation.text.KeyboardActions(
            onNext = { focusManager.moveFocus(androidx.compose.ui.focus.FocusDirection.Down) },
            onDone = { focusManager.clearFocus() }
        ),
        modifier = Modifier.fillMaxWidth().padding(vertical = 2.dp)
    )
}

private fun ParsedCandidate.comparisonText(): String = when (kind) {
    CandidateKind.HOSPITAL -> hospital ?: "医院已清空"
    CandidateKind.DATE -> dateString ?: "日期已清空"
    CandidateKind.DOCUMENT_TYPE -> DocumentKind.fromRaw(documentType)?.label ?: "单据类型待定"
    CandidateKind.EXPENSE -> "费用 ${amountYuan ?: "—"} 元，自付 ${selfPayYuan ?: "—"}，医保 ${insurancePaidYuan ?: "—"}"
    CandidateKind.MEDICATION -> listOfNotNull(name, dosage, frequency, durationText).joinToString(" ")
    else -> listOfNotNull(name, valueText, valueNumeric?.toString(), unit, referenceText,
        referenceLow?.let { "下限 $it" }, referenceHigh?.let { "上限 $it" }).distinct().joinToString(" ")
}

@Composable
private fun ConflictReviewPane(
    plan: ReviewConflictPlan, busy: Boolean, error: String?, onBack: () -> Unit, onResolve: (Set<String>) -> Unit
) {
    var selected by rememberSaveable(plan) {
        mutableStateOf(plan.edits.filter { edit ->
            !edit.locked && edit.target?.let { plan.latest[it].id } == edit.local.id
        }.map { it.local.id })
    }
    Column(Modifier.fillMaxSize().safeDrawingPadding().padding(16.dp)) {
        Text("核对识别变化", style = MaterialTheme.typography.titleLarge)
        Text("勾选要保留的手动修改。未勾选的项目使用最新识别值。保存后仍需确认。")
        if (error != null) Text(error, color = Brand.abnormal, style = MaterialTheme.typography.bodySmall)
        LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (plan.changed.isEmpty() && plan.removed.isEmpty()) {
                item { Text("项目状态有变化，请返回核对页确认最新内容。") }
            }
            items(plan.edits) { edit ->
                val id = edit.local.id
                val latest = edit.target?.let { plan.latest[it] }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(checked = id in selected, enabled = !busy && !edit.locked,
                        onCheckedChange = { keep -> selected = if (keep) selected + id else selected - id })
                    Column {
                        Text("手改 · ${edit.local.comparisonText()}", fontWeight = FontWeight.SemiBold)
                        Text(if (latest == null) "未找到对应项，勾选后作为手工项补回" else "最新 · ${latest.comparisonText()}")
                        if (edit.locked) Text("已确认或忽略，保留档案中的内容")
                    }
                }
            }
            items(plan.changed) { Text("最新 · ${it.comparisonText()}") }
            items(plan.removed) { Text("旧识别已移除 · ${it.comparisonText()}") }
        }
        Button(enabled = !busy, onClick = { onResolve(selected.toSet()) }, modifier = Modifier.fillMaxWidth()) {
            val skipped = plan.edits.count { it.local.id !in selected }
            Text(when {
                busy -> "正在保存…"
                skipped > 0 -> "放弃 $skipped 项手改，保存其余选择"
                else -> "保存选择，返回核对"
            })
        }
        TextButton(enabled = !busy, onClick = onBack, modifier = Modifier.fillMaxWidth()) { Text("返回，保留原输入") }
    }
}
