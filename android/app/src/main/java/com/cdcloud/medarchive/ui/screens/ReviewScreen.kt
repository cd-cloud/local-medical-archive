package com.cdcloud.medarchive.ui.screens

import android.content.Intent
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
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.*
import com.cdcloud.medarchive.ui.AppAlertDialog as AlertDialog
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
import com.cdcloud.medarchive.core.flow.ReviewCompletionPolicy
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

@OptIn(ExperimentalMaterial3Api::class)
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

    LaunchedEffect(documents, documentsLoaded, queue?.remainingIds, queue?.originEncounterId) {
        if (!documentsLoaded) return@LaunchedEffect
        val q = queue ?: return@LaunchedEffect
        val byId = documents.associateBy { it.id }
        val valid = q.remainingIds.filter { id ->
            val d = byId[id]
            d != null && (q.originEncounterId == null || d.encounterId == q.originEncounterId)
        }
        if (valid != q.remainingIds) vm.pruneReviewRemaining(valid)
    }

    val currentId = queue?.remainingIds?.firstOrNull()
    val doc = currentId?.let { id -> documents.firstOrNull { it.id == id } }
    val ownerMemberName = allMembers.firstOrNull { it.id == doc?.memberId }?.displayName ?: member?.displayName ?: "当前家人"
    val remainingCount = queue?.remainingIds?.size ?: 0
    val initialIds = queue?.initialIds ?: docIds
    val totalCount = initialCountSafe(initialIds.size)
    val roundFinished = queue != null && queue?.remainingIds?.isEmpty() == true && queue?.initialIds?.isNotEmpty() == true

    val candidatesSaver: androidx.compose.runtime.saveable.Saver<List<ParsedCandidate>, String> = remember {
        object : androidx.compose.runtime.saveable.Saver<List<ParsedCandidate>, String> {
            override fun androidx.compose.runtime.saveable.SaverScope.save(value: List<ParsedCandidate>): String =
                com.cdcloud.medarchive.core.model.CandidateListCodec.encode(value)

            override fun restore(value: String): List<ParsedCandidate>? =
                runCatching { com.cdcloud.medarchive.core.model.CandidateListCodec.decode(value, emptyList(), emptyList()).candidates }.getOrNull()
        }
    }
    val candidatesHolder: androidx.compose.runtime.MutableState<List<ParsedCandidate>> = androidx.compose.runtime.saveable.rememberSaveable(
        doc?.id, doc?.isReady, stateSaver = candidatesSaver
    ) {
        mutableStateOf(doc?.let { vm.repo.decodeCandidates(it) } ?: emptyList())
    }
    var candidates by candidatesHolder
    var dirtyLocal by rememberSaveable(doc?.id) { mutableStateOf(false) }
    LaunchedEffect(doc?.candidatesJson) {
        val d = doc
        if (d != null && !dirtyLocal) {
            candidates = vm.repo.decodeCandidates(d)
        }
    }
    var editingId by rememberSaveable(doc?.id) { mutableStateOf<String?>(null) }
    var confirmError by remember(doc?.id) { mutableStateOf<String?>(null) }
    var errorCandidateId by remember(doc?.id) { mutableStateOf<String?>(null) }
    var showManualMenu by remember { mutableStateOf(false) }
    var showDocEncounterPicker by rememberSaveable(doc?.id) { mutableStateOf(false) }
    var showViewer by remember(doc?.id) { mutableStateOf(false) }
    var showInlineOriginal by remember(doc?.id) { mutableStateOf(false) }
    var showMoreMenu by remember { mutableStateOf(false) }
    var showDeleteConfirm by remember { mutableStateOf(false) }
    var showPdfCopyPreview by remember { mutableStateOf(false) }
    var showMetaEdit by remember(doc?.id) { mutableStateOf(false) }
    var showRetryConfirm by remember(doc?.id) { mutableStateOf(false) }
    var closingDraft by remember { mutableStateOf(false) }
    var pdfPassword by remember(doc?.id) { mutableStateOf("") }
    var pdfShowPassword by remember(doc?.id) { mutableStateOf(false) }
    var pdfUnlocking by remember(doc?.id) { mutableStateOf(false) }
    var pdfError by remember(doc?.id) { mutableStateOf<String?>(null) }
    var confirmingStep by remember { mutableStateOf(false) }
    var scrollTick by remember { mutableIntStateOf(0) }
    var revealPair by remember(doc?.id) { mutableStateOf<Pair<String, Int>?>(null) }

    LaunchedEffect(currentId, roundFinished, queue?.sessionId) {
        confirmingStep = false
    }

    val lockEnabled by vm.lockManager.lockEnabled.collectAsStateWithLifecycle()
    val lifecycleOwner = androidx.lifecycle.compose.LocalLifecycleOwner.current
    val appContext = androidx.compose.ui.platform.LocalContext.current.applicationContext

    DisposableEffect(lifecycleOwner, doc?.id, candidates) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_STOP) {
                val d = doc
                if (d != null && d.isReady && candidates.isNotEmpty()) {
                    (appContext as com.cdcloud.medarchive.MedArchiveApp).appScope.launch(Dispatchers.IO) {
                        runCatching { vm.repo.saveDrafts(d.id, candidates) }
                    }
                }
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    fun closeSession() {
        vm.dismissReview()
        onClose()
    }

    fun saveDraftsSnapshotAsync() {
        val d = doc
        val snapshot = candidates
        if (d != null && d.isReady && snapshot.isNotEmpty()) {
            (appContext as com.cdcloud.medarchive.MedArchiveApp).appScope.launch(Dispatchers.IO) {
                runCatching { vm.repo.saveDrafts(d.id, snapshot) }
            }
        }
    }

    fun requestSafeClose() {
        if (closingDraft || confirmingStep) return
        val d = doc
        if (d == null || !d.isReady || candidates.isEmpty()) { closeSession(); return }
        closingDraft = true
        val snapshot = candidates
        scope.launch {
            val ok = runCatching { vm.repo.saveDrafts(d.id, snapshot) }.isSuccess
            closingDraft = false
            if (ok) { dirtyLocal = false; closeSession() } else confirmError = "草稿保存失败，请检查存储后重试（也可直接继续核对）"
        }
    }

    val lastStepAtMs = remember { longArrayOf(0L) }

    fun handleStepCompleted(targetDocId: String, confirmed: Boolean) {
        vm.dequeueReviewCurrent(targetDocId, confirmed = confirmed)
        val after = vm.reviewQueue.value ?: run { closeSession(); return }
        val batchCount = after.attachCandidateIds.ifEmpty { after.initialIds }.size
        if (after.remainingIds.isEmpty() && ReviewCompletionPolicy.shouldCloseOnFinish(after.initialIds.size, batchCount, confirmed)) {
            closeSession()
        }
    }

    fun handlePureAdvance(targetDocId: String) {
        saveDraftsSnapshotAsync()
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

    val confirmedSet = doc?.confirmedIndices?.toSet() ?: emptySet()
    val rejectedSet = doc?.rejectedIndices?.toSet() ?: emptySet()
    val visibleIdx = candidates.indices.filter { it !in rejectedSet }
    val keyOrder = listOf(CandidateKind.DOCUMENT_TYPE, CandidateKind.DATE, CandidateKind.HOSPITAL, CandidateKind.EXPENSE)
    val prioritized = visibleIdx.sortedWith(compareBy({ idx ->
        val c = candidates[idx]
        val k = keyOrder.indexOf(c.kind)
        when {
            k >= 0 -> k
            c.kind == CandidateKind.OBSERVATION && ObservationAbnormality.isAbnormal(c.valueNumeric, c.valueText, c.referenceLow, c.referenceHigh, c.flag) -> 4
            c.provider == "manual_add" -> 5
            else -> 6
        }
    }, { it }))
    val pendingConfirmCount = candidates.indices.count { it !in confirmedSet && it !in rejectedSet }
    val detailCandidateKinds = setOf(CandidateKind.OBSERVATION, CandidateKind.MEDICATION, CandidateKind.EXPENSE, CandidateKind.CONDITION_LINK)
    val pendingDetailCount = candidates.indices.count { it !in confirmedSet && it !in rejectedSet && candidates[it].kind in detailCandidateKinds }
    val hasDetailCandidate = visibleIdx.any { candidates[it].kind in detailCandidateKinds }

    val batchContexts = remember(documents, initialIds) {
        val byId = documents.associateBy { it.id }
        initialIds.map { id ->
            val d = byId[id]
            (d?.documentDate?.let { ArchiveRepository.formatDate(it) }) to d?.hospital
        }
    }
    val spansMultipleContexts = remember(batchContexts) {
        com.cdcloud.medarchive.core.flow.ProductFlowHelpers.distinctContextGroups(batchContexts) > 1
    }
    val showInlinePanel = showInlineOriginal && !imeVisible && doc != null
    val showMultiHint = spansMultipleContexts && totalCount > 1
    val showPartialNotice = doc?.ocrEngine == "mlkit_chinese_pdf_partial"
    val showNotReadyCard = doc != null && !doc.isReady
    val headerItemCount = (if (showInlinePanel) 1 else 0) + 1 +
        (if (showMultiHint) 1 else 0) + (if (showPartialNotice) 1 else 0) + (if (showNotReadyCard) 1 else 0)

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
            r.onFailure { pdfError = "密码不正确或无法解锁该 PDF，请核对后再输入（可用右侧小眼睛查看）" }
            r.onSuccess { pdfPassword = "" }
        }
    }

    Dialog(onDismissRequest = { requestSafeClose() }, properties = DialogProperties(
        usePlatformDefaultWidth = false,
        decorFitsSystemWindows = false,
        securePolicy = if (lockEnabled) androidx.compose.ui.window.SecureFlagPolicy.SecureOn else androidx.compose.ui.window.SecureFlagPolicy.Inherit
    )) {
        com.cdcloud.medarchive.ui.DialogImeFullscreenEffect()
        Scaffold(
            modifier = Modifier.imePadding(),
            snackbarHost = { SnackbarHost(reviewSnackbar) },
            topBar = {
                TopAppBar(
                    title = { Text(if (roundFinished) "核对完成" else "核对单据") },
                    navigationIcon = {
                        IconButton(onClick = { if (roundFinished) closeSession() else requestSafeClose() }, enabled = !closingDraft && !confirmingStep) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "退出核对")
                        }
                    },
                    actions = {
                        if (!roundFinished && doc != null) {
                            TextButton(onClick = {
                                if (imeVisible && !showInlinePanel) showViewer = true
                                else showInlineOriginal = !showInlinePanel
                            }) {
                                Text(if (showInlinePanel) "收起原图" else "展开原图", maxLines = 1)
                            }
                            Box {
                                IconButton(onClick = { showMoreMenu = true }) {
                                    Icon(Icons.Default.MoreVert, contentDescription = "更多")
                                }
                                DropdownMenu(expanded = showMoreMenu, onDismissRequest = { showMoreMenu = false }) {
                                    DropdownMenuItem(text = { Text("修改名称/日期/医院…") }, onClick = {
                                        showMoreMenu = false
                                        val dId = doc.id
                                        val snapshot = candidates
                                        scope.launch {
                                            if (doc.isReady) vm.repo.saveDrafts(dId, snapshot)
                                            dirtyLocal = false
                                            showMetaEdit = true
                                        }
                                    })
                                    DropdownMenuItem(text = { Text("全屏查看原件") }, onClick = {
                                        showMoreMenu = false
                                        showViewer = true
                                    })
                                    if (doc.encounterId == null && doc.memberId != null) {
                                        DropdownMenuItem(text = { Text("只把本张添加到就诊…") }, onClick = {
                                            showMoreMenu = false
                                            showDocEncounterPicker = true
                                        })
                                    }
                                    if (prevDocForCopy != null) {
                                        DropdownMenuItem(text = { Text("把两页合成 PDF 副本") }, onClick = {
                                            showMoreMenu = false
                                            showPdfCopyPreview = true
                                        })
                                    }
                                    DropdownMenuItem(text = { Text("重新识别文字…") }, onClick = {
                                        showMoreMenu = false
                                        if (hasUserWork()) showRetryConfirm = true
                                        else {
                                            val dId = doc.id
                                            val snapshot = candidates
                                            scope.launch {
                                                if (doc.isReady) vm.repo.saveDrafts(dId, snapshot)
                                                dirtyLocal = false
                                                vm.retryRecognition(dId)
                                            }
                                        }
                                    })
                                    DropdownMenuItem(
                                        text = { Text("忽略本张识别内容（保留原件）") },
                                        enabled = !confirmingStep,
                                        onClick = {
                                            if (confirmingStep) return@DropdownMenuItem
                                            confirmingStep = true
                                            showMoreMenu = false
                                            val d = doc
                                            scope.launch {
                                                try {
                                                    vm.repo.ignoreAllUnconfirmed(d.id)
                                                    dirtyLocal = false
                                                    vm.ignoreReviewCurrent(d.id)
                                                    confirmingStep = false
                                                } catch (e: kotlinx.coroutines.CancellationException) {
                                                    confirmingStep = false
                                                    throw e
                                                } catch (e: Exception) {
                                                    confirmingStep = false
                                                    confirmError = "忽略操作未完成：${e.message ?: "请重试"}"
                                                }
                                            }
                                        }
                                    )
                                    DropdownMenuItem(
                                        text = { Text("删除原件…", color = Brand.abnormal) },
                                        onClick = { showMoreMenu = false; showDeleteConfirm = true }
                                    )
                                }
                            }
                        }
                    }
                )
            },
            bottomBar = {
                if (!roundFinished && doc != null) {
                    val linkedEnc = encounters.firstOrNull { it.id == doc.encounterId && it.memberId == doc.memberId }
                    Surface(tonalElevation = 4.dp) {
                        Column(
                            Modifier.fillMaxWidth().then(if (!imeVisible) Modifier.navigationBarsPadding() else Modifier).padding(horizontal = 14.dp, vertical = if (imeVisible) 6.dp else 10.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            if (!imeVisible) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        if (linkedEnc != null) "档案：$ownerMemberName · ${encounterDisplayTitle(linkedEnc)}" else "档案：$ownerMemberName · 尚未添加到就诊",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        maxLines = 1,
                                        overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                                        modifier = Modifier.weight(1f)
                                    )
                                    if (linkedEnc != null) {
                                        TextButton(
                                            onClick = {
                                                val eid = linkedEnc.id
                                                scope.launch {
                                                    runCatching { if (candidates.isNotEmpty()) vm.repo.saveDrafts(doc.id, candidates) }
                                                    closeSession()
                                                    onOpenEncounter(eid)
                                                }
                                            },
                                            contentPadding = PaddingValues(horizontal = 4.dp)
                                        ) { Text("去就诊 ›", style = MaterialTheme.typography.bodySmall) }
                                    }
                                }
                            }
                            confirmError?.let { err ->
                                Text(
                                    err, color = Brand.abnormal, style = MaterialTheme.typography.bodySmall,
                                    modifier = Modifier.fillMaxWidth().clickable {
                                        val targetId = errorCandidateId
                                        if (targetId != null) revealCandidate(targetId)
                                    }
                                )
                            }
                            val primaryEnabled = when {
                                confirmingStep -> false
                                !doc.isReady -> false
                                pendingConfirmCount == 0 -> true
                                else -> true
                            }
                            Button(
                                onClick = {
                                    if (confirmingStep || !doc.isReady) return@Button
                                    val nowMs = System.currentTimeMillis()
                                    if (nowMs - lastStepAtMs[0] < 700) return@Button
                                    lastStepAtMs[0] = nowMs
                                    if (pendingConfirmCount == 0 && confirmedSet.isEmpty() && rejectedSet.isNotEmpty()) {
                                        confirmingStep = true
                                        scope.launch {
                                            runCatching { vm.repo.restoreRejectedIndicesRaw(doc.id, emptyList()) }
                                            dirtyLocal = false
                                            confirmError = null
                                            confirmingStep = false
                                        }
                                        return@Button
                                    }
                                    if (pendingConfirmCount == 0) {
                                        dirtyLocal = false
                                        handlePureAdvance(doc.id)
                                        return@Button
                                    }
                                    confirmingStep = true
                                    val targetId = doc.id
                                    scope.launch {
                                        confirmError = null
                                        com.cdcloud.medarchive.ui.runCancellableCatching {
                                            vm.repo.confirmAll(targetId, candidates)
                                        }.onSuccess { err ->
                                            if (err != null) {
                                                confirmError = err
                                                confirmingStep = false
                                                if (err.contains("识别候选刚有更新")) {
                                                    dirtyLocal = false
                                                } else {
                                                    errorCandidateId = findErrorCandidateIndex()?.let { candidates[it].id }
                                                    errorCandidateId?.let { revealCandidate(it) }
                                                }
                                            } else {
                                                dirtyLocal = false
                                                handleStepCompleted(targetId, confirmed = true)
                                            }
                                        }.onFailure {
                                            confirmingStep = false
                                            confirmError = "保存失败：${it.message ?: "请稍后重试"}"
                                        }
                                    }
                                },
                                enabled = primaryEnabled,
                                modifier = Modifier.fillMaxWidth().height(if (imeVisible) 44.dp else 48.dp),
                                shape = MaterialTheme.shapes.large
                            ) {
                                Text(
                                    when {
                                        confirmingStep -> "正在确认…"
                                        !doc.isReady && doc.recognitionError == "PDF_ENCRYPTED" -> "解锁 PDF 后可确认指标"
                                        !doc.isReady -> "识别完成后可确认指标（可先跳过）"
                                        pendingConfirmCount == 0 && confirmedSet.isEmpty() && rejectedSet.isNotEmpty() -> "恢复识别内容并核对（${rejectedSet.size} 项已忽略）"
                                        pendingConfirmCount == 0 && doc.isReady && candidates.isEmpty() -> if (remainingCount > 1) "无待核对指标，下一张（${remainingCount - 1}）" else "完成本张"
                                        pendingConfirmCount == 0 -> if (remainingCount > 1) "本张已核对过，下一张（${remainingCount - 1}）" else "完成本张核对"
                                        pendingDetailCount == 0 -> if (remainingCount > 1) "确认基础信息并下一张（${remainingCount - 1}）" else "确认基础信息（无指标明细）"
                                        remainingCount > 1 -> "确认并核对下一张（${remainingCount - 1}）"
                                        else -> "确认指标"
                                    },
                                    maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                                )
                            }
                            if (!imeVisible) {
                                TextButton(
                                    onClick = {
                                        if (confirmingStep) return@TextButton
                                        val nowMs = System.currentTimeMillis()
                                        if (nowMs - lastStepAtMs[0] < 700) return@TextButton
                                        lastStepAtMs[0] = nowMs
                                        confirmingStep = true
                                        saveDraftsSnapshotAsync()
                                        handleStepCompleted(doc.id, confirmed = false)
                                    },
                                    enabled = !confirmingStep,
                                    modifier = Modifier.fillMaxWidth().height(42.dp)
                                ) { Text("暂时跳过") }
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
                val scopeIds = remember(documents, originEncId, attachCandidates) {
                    if (originEncId != null) documents.filter { it.encounterId == originEncId }.map { it.id }
                    else attachCandidates.filter { id -> documents.any { it.id == id && it.encounterId == null } }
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
                val aliveInitialIds = remember(documents, attachCandidates) {
                    attachCandidates.filter { id -> documents.any { it.id == id && it.encounterId == null } }
                }
                val ownerMemberId = remember(documents, attachCandidates, member?.id) {
                    documents.firstOrNull { it.id == attachCandidates.firstOrNull() }?.memberId ?: member?.id
                }

                Column(
                    Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(24.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(14.dp, Alignment.CenterVertically)
                ) {
                    Icon(Icons.Default.CheckCircle, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(52.dp))
                    Text("本轮核对已完成", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
                    if (q.confirmedIds.isNotEmpty() || q.skippedIds.isNotEmpty()) {
                        Text("本轮确认 ${q.confirmedIds.size} 份，跳过 ${q.skippedIds.size} 份", style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
                    } else {
                        Text("本批所选文件均已处理过，无需重复确认", style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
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
                                    Text("再核对剩余 ${lateReadyIds.size} 份")
                                }
                            }
                        }
                    }
                    if (originEncId != null) {
                        Button(onClick = { closeSession() }, modifier = Modifier.fillMaxWidth().height(50.dp), shape = RoundedCornerShape(14.dp)) {
                            Text("完成，返回本次就诊")
                        }
                    } else {
                        val canAttach = aliveInitialIds.isNotEmpty() && onBatchAttachToEncounter != null && ownerMemberId != null
                        if (canAttach) {
                            Button(
                                onClick = {
                                    saveDraftsSnapshotAsync()
                                    if (ownerMemberId != null && aliveInitialIds.isNotEmpty()) {
                                        vm.dismissReview()
                                        onBatchAttachToEncounter?.invoke(ownerMemberId, aliveInitialIds)
                                    }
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
                return@Scaffold
            }

            if (doc == null) {
                Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                return@Scaffold
            }
            Column(Modifier.fillMaxSize().padding(padding)) {
                if (totalCount > 1) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        val pos = (totalCount - remainingCount + 1).coerceIn(1, totalCount)
                        Text("第 $pos / $totalCount 张", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
                        Spacer(Modifier.width(12.dp))
                        LinearProgressIndicator(progress = { pos.toFloat() / totalCount }, modifier = Modifier.weight(1f))
                    }
                }
                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(start = 16.dp, top = 8.dp, end = 16.dp, bottom = 88.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (showInlinePanel) {
                        item(key = "inline_original_panel") {
                            Surface(shape = MaterialTheme.shapes.medium, tonalElevation = 1.dp, modifier = Modifier.fillMaxWidth()) {
                                DocumentViewerBody(
                                    vm = vm, doc = doc, docsLoaded = true,
                                    onBack = { showInlineOriginal = false },
                                    modifier = Modifier.fillMaxWidth().height(210.dp),
                                    inlinePreview = true,
                                    onExpandFull = { showViewer = true }
                                )
                            }
                        }
                    }
                    item(key = "saved_reassurance") {
                        Text(
                            "核对只确认指标，不改变单据归属；未确认内容不写入指标，可点左上角返回随时退出。",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    if (showMultiHint) {
                        item(key = "multi_context_hint") {
                            Card(colors = CardDefaults.cardColors(containerColor = Brand.primarySoft)) {
                                Text(
                                    "这批单据日期或医院不同，可逐张核对；不会自动创建或合并就诊。",
                                    style = MaterialTheme.typography.bodySmall,
                                    modifier = Modifier.padding(12.dp)
                                )
                            }
                        }
                    }
                    if (showPartialNotice) {
                        item(key = "partial_pdf_notice") {
                            Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.tertiaryContainer)) {
                                Text(
                                    "这份扫描 PDF 页数超过 100 页，目前只识别了前 100 页；后面的页面可点「展开原图」翻页对照并手动补录。",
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
                                                "PDF_ENCRYPTED" -> "这是一份加密 PDF，输入打开密码即可在本机解锁识别"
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
                                        Text("原件已安全保存，可点右上角「展开原图」随时查看。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                            OutlinedButton(onClick = { if (hasUserWork()) showRetryConfirm = true else vm.retryRecognition(doc.id) }) { Text("重新识别") }
                                            TextButton(onClick = {
                                                scope.launch {
                                                    val updated = vm.repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION)
                                                    if (updated != null) {
                                                        candidates = updated
                                                        updated.lastOrNull()?.id?.let { revealCandidate(it) }
                                                    }
                                                }
                                            }) { Text("手动补录") }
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
                                    "这张单据没有待核对的指标候选。可点下方「+ 手动补一条」补录，或直接点底部按钮进入下一张（不会误标为已确认指标）。",
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.padding(14.dp)
                                )
                            }
                        }
                    } else if (doc.isReady && !hasDetailCandidate) {
                        item(key = "meta_only_candidates_note") {
                            Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.4f))) {
                                Text(
                                    "这张单据暂未识别出检验/用药等明细（上方为日期、医院等基础信息）。可点下方「+ 手动补一条」补录，或仅确认基础信息。",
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
                            onToggle = {
                                val dId = doc.id
                                when {
                                    isConfirmedCand -> vm.toast(
                                        if (cand.kind in listOf(CandidateKind.DOCUMENT_TYPE, CandidateKind.DATE, CandidateKind.HOSPITAL))
                                            "已确认项可在右上角「⋮ → 修改名称/日期/医院」调整"
                                        else "已确认指标请到就诊详情「检验指标」行点「修改」调整"
                                    )
                                    editingId == cand.id -> {
                                        val snapshot = candidates
                                        scope.launch { vm.repo.saveDrafts(dId, snapshot); dirtyLocal = false }
                                        editingId = null
                                    }
                                    else -> revealCandidate(cand.id)
                                }
                            },
                            onChange = { updated ->
                                if (idx in candidates.indices && updated != candidates[idx]) {
                                    dirtyLocal = true
                                    confirmError = null
                                    errorCandidateId = null
                                    candidates = candidates.toMutableList().also { it[idx] = updated.copy(provider = "user_picked") }
                                }
                            },
                            onIgnore = {
                                val dId = doc.id
                                val candId = cand.id
                                editingId = null
                                scope.launch {
                                    vm.repo.setCandidateIgnoredById(dId, candId, true)
                                    reviewSnackbar.currentSnackbarData?.dismiss()
                                    val r = reviewSnackbar.showSnackbar(
                                        message = "已忽略该项", actionLabel = "撤销",
                                        duration = SnackbarDuration.Long
                                    )
                                    if (r == SnackbarResult.ActionPerformed) {
                                        runCatching { vm.repo.setCandidateIgnoredById(dId, candId, false) }
                                    }
                                }
                            }
                        )
                    }
                    item {
                        Box {
                            OutlinedButton(onClick = { showManualMenu = true }, modifier = Modifier.fillMaxWidth()) {
                                Text("+ 手动补一条")
                            }
                            DropdownMenu(expanded = showManualMenu, onDismissRequest = { showManualMenu = false }) {
                                listOf(
                                    CandidateKind.OBSERVATION to "补一条检验指标",
                                    CandidateKind.MEDICATION to "补一条用药",
                                    CandidateKind.EXPENSE to "补一条费用",
                                    CandidateKind.CONDITION_LINK to "补一条诊断"
                                ).forEach { (kind, label) ->
                                    DropdownMenuItem(text = { Text(label) }, onClick = {
                                        showManualMenu = false
                                        val dId = doc.id
                                        val snapshot = candidates
                                        scope.launch {
                                            if (doc.isReady) vm.repo.saveDrafts(dId, snapshot)
                                            dirtyLocal = false
                                            val updated = vm.repo.addManualCandidate(dId, kind)
                                            if (updated != null) {
                                                candidates = updated
                                                updated.lastOrNull()?.id?.let { revealCandidate(it) }
                                            }
                                        }
                                    })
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
                                    TextButton(onClick = {
                                        val dId = doc.id
                                        val candId = candidates[idx].id
                                        scope.launch { vm.repo.setCandidateIgnoredById(dId, candId, false) }
                                    }) { Text("恢复") }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if (showViewer && doc != null) {
        DocumentViewerDialog(vm = vm, docId = doc.id, onClose = { showViewer = false }, showActions = false)
    }

    if (showPdfCopyPreview && doc != null && prevDocForCopy != null) {
        PdfCopyPreviewDialog(
            vm = vm, prevDoc = prevDocForCopy, curDoc = doc,
            onDismiss = { showPdfCopyPreview = false }
        )
    }

    if (showMetaEdit && doc != null) {
        val freshDoc = documents.firstOrNull { it.id == doc.id } ?: doc
        DocumentMetaEditDialog(vm = vm, doc = freshDoc, onDismiss = { showMetaEdit = false; dirtyLocal = false })
    }

    if (showRetryConfirm && doc != null) {
        AlertDialog(
            onDismissRequest = { showRetryConfirm = false },
            title = { Text("重新识别这张单据？") },
            text = { Text("将重新在本机运行文字识别：你手动改过、手补、已确认或已忽略的项目会保留，未修改过的机器识别项会按新结果更新。") },
            confirmButton = {
                TextButton(onClick = {
                    showRetryConfirm = false
                    val dId = doc.id
                    val snapshot = candidates
                    scope.launch {
                        if (doc.isReady) vm.repo.saveDrafts(dId, snapshot)
                        dirtyLocal = false
                        vm.retryRecognition(dId)
                    }
                }) { Text("重新识别") }
            },
            dismissButton = { TextButton(onClick = { showRetryConfirm = false }) { Text("取消") } }
        )
    }

    if (showDocEncounterPicker && doc?.memberId != null) {
        val targetDoc = doc
        val wasUnfiledInQueue = targetDoc.id in (queue?.remainingIds ?: emptyList())
        EncounterPickerSheet(
            vm = vm, memberId = targetDoc.memberId, docIds = listOf(targetDoc.id),
            onDismiss = { showDocEncounterPicker = false },
            onAttached = { res ->
                showDocEncounterPicker = false
                if (res.status != com.cdcloud.medarchive.data.ArchiveRepository.AttachStatus.FAILED && res.encounterId.isNotEmpty()) {
                    if (wasUnfiledInQueue) {
                        saveDraftsSnapshotAsync()
                        vm.advanceReviewQueue(targetDoc.id)
                        vm.toast("本张已添加到就诊，继续处理剩余项")
                    } else {
                        vm.toast("已添加到就诊")
                    }
                }
            }
        )
    }

    if (showDeleteConfirm && doc != null) {
        val d = doc
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            title = { Text("删除这份原件？") },
            text = {
                Text("将从「$ownerMemberName」的档案中永久删除 ${d.originalFilename}（${d.title}），删除后无法恢复。\n\n如果只是不需要识别出的文字，可选择「更多 → 忽略本张识别内容」，原件会继续保留。")
            },
            confirmButton = {
                TextButton(onClick = {
                    showDeleteConfirm = false
                    scope.launch {
                        com.cdcloud.medarchive.ui.runCancellableCatching { vm.repo.deleteDocument(d.id) }
                            .onSuccess {
                                val q = vm.reviewQueue.value
                                if (q != null) {
                                    val rest = q.remainingIds.filterNot { it == d.id }
                                    vm.pruneReviewRemaining(rest)
                                    if (rest.isEmpty()) closeSession()
                                } else closeSession()
                            }
                            .onFailure {
                                confirmError = "删除原件失败：${it.message ?: "请稍后重试"}"
                            }
                    }
                }) { Text("删除原件", color = Brand.abnormal) }
            },
            dismissButton = { TextButton(onClick = { showDeleteConfirm = false }) { Text("取消") } }
        )
    }

}

private fun initialCountSafe(size: Int): Int = size.coerceAtLeast(1)

/** P0：合成 PDF 只读副本预览确认弹窗 —— 先预览两份缩略图/日期/顺序与差异提醒，再生成只读副本供预览/分享/另存，绝不删除源记录 */
@Composable
private fun PdfCopyPreviewDialog(
    vm: MainViewModel,
    prevDoc: DocumentEntity,
    curDoc: DocumentEntity,
    onDismiss: () -> Unit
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

    AlertDialog(
        onDismissRequest = { if (!exporting) onDismiss() },
        title = { Text("合成一份 PDF 副本", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold) },
        text = {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (generatedFile != null) {
                    Text("已生成 PDF 副本，原单据未改动", fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
                    Text("只供预览、分享或另存；不新增单据、不改指标与核对队列。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
                        modifier = Modifier.fillMaxWidth().height(46.dp), shape = RoundedCornerShape(12.dp)
                    ) { Text("预览 PDF 副本") }
                    OutlinedButton(onClick = { shareGenerated(generatedFile) }, modifier = Modifier.fillMaxWidth().height(46.dp), shape = RoundedCornerShape(12.dp)) {
                        Text("分享 PDF 副本")
                    }
                    OutlinedButton(
                        onClick = {
                            pendingSaveFile = generatedFile
                            saveLauncher.launch("合并副本-${ArchiveRepository.formatDate(curDoc.documentDate ?: curDoc.createdAt)}.pdf")
                        },
                        modifier = Modifier.fillMaxWidth().height(46.dp), shape = RoundedCornerShape(12.dp)
                    ) { Text("另存 PDF 副本到…") }
                    TextButton(onClick = onDismiss, modifier = Modifier.fillMaxWidth()) { Text("完成并返回核对") }
                } else {
                    Text("请核对页序（第 1 页在前）：", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
                    Spacer(Modifier.height(4.dp))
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
                    TextButton(onClick = { if (!exporting) onDismiss() }, enabled = !exporting, modifier = Modifier.fillMaxWidth()) {
                        Text("取消并返回核对")
                    }
                }
            }
        },
        confirmButton = {}
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun CandidateCard(
    candidate: ParsedCandidate,
    isConfirmed: Boolean,
    isEditing: Boolean,
    onToggle: () -> Unit,
    onChange: (ParsedCandidate) -> Unit,
    onIgnore: () -> Unit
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
        CandidateKind.OBSERVATION -> "${candidate.name ?: "点击填写"}  ${candidate.valueText ?: candidate.valueNumeric?.toString().orEmpty()} ${candidate.unit.orEmpty()}${candidate.flag?.let { " $it" } ?: ""}"
        CandidateKind.EXPENSE -> "总费用 ¥${candidate.amountYuan ?: "?"}"
        CandidateKind.CONDITION_LINK -> candidate.name.orEmpty()
        CandidateKind.MEDICATION -> listOfNotNull(candidate.name, candidate.dosage, candidate.frequency).filter { it.isNotBlank() }.joinToString(" · ").ifEmpty { "点击填写" }
        CandidateKind.ACTION_ITEM, CandidateKind.UNKNOWN -> (candidate.snippet ?: candidate.name).orEmpty()
    }

    Card(modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = onToggle, contentPadding = PaddingValues(0.dp), modifier = Modifier.weight(1f)) {
                    Surface(shape = MaterialTheme.shapes.small, color = Brand.primarySoft) {
                        Text(label, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(horizontal = 6.dp, vertical = 3.dp))
                    }
                    Spacer(Modifier.width(8.dp))
                    Text(
                        summary.ifEmpty { "点击填写" },
                        fontWeight = FontWeight.SemiBold,
                        color = if (isAbnormal) Brand.abnormal else MaterialTheme.colorScheme.onSurface,
                        maxLines = 2, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                }
                if (isConfirmed) {
                    Spacer(Modifier.width(8.dp))
                    Icon(Icons.Default.CheckCircle, contentDescription = "已确认", tint = androidx.compose.ui.graphics.Color(0xFF43A047), modifier = Modifier.size(24.dp))
                } else {
                    Spacer(Modifier.width(8.dp))
                    IconButton(onClick = onIgnore) {
                        Icon(Icons.Default.Cancel, contentDescription = "忽略此项", tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            if (isEditing) {
                HorizontalDivider(Modifier.padding(vertical = 8.dp))
                when (candidate.kind) {
                    CandidateKind.DOCUMENT_TYPE -> {
                        var showTypePicker by remember { mutableStateOf(false) }
                        OutlinedButton(onClick = { showTypePicker = true }, modifier = Modifier.fillMaxWidth()) {
                            Text("类型：${DocumentKind.fromRaw(candidate.documentType)?.label ?: "未分类"}")
                        }
                        if (showTypePicker) {
                            DocumentKindPickerDialog(
                                current = DocumentKind.fromRaw(candidate.documentType),
                                onPick = { onChange(candidate.copy(documentType = it?.raw)) },
                                onDismiss = { showTypePicker = false }
                            )
                        }
                    }
                    CandidateKind.DATE -> {
                        var showDatePicker by remember { mutableStateOf(false) }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            Box(Modifier.weight(1f)) {
                                EditField("单据日期（如 2026-03-18）", candidate.dateString.orEmpty()) { onChange(candidate.copy(dateString = it)) }
                            }
                            TextButton(onClick = { showDatePicker = true }) { Text("选日期", maxLines = 1) }
                        }
                        if (candidate.dateString?.isNotBlank() == true) {
                            TextButton(onClick = { onChange(candidate.copy(dateString = "")) }, contentPadding = PaddingValues(0.dp)) {
                                Text("清空日期（标为日期待补）", style = MaterialTheme.typography.bodySmall)
                            }
                        }
                        if (showDatePicker) {
                            val dpState = rememberDatePickerState(
                                initialSelectedDateMillis = candidate.dateString?.let { com.cdcloud.medarchive.core.backup.CalendarDates.parseIsoToUtcMillis(it) } ?: ArchiveRepository.parseIsoMillis("2026-01-01") ?: System.currentTimeMillis()
                            )
                            DatePickerDialog(
                                onDismissRequest = { showDatePicker = false },
                                confirmButton = {
                                    TextButton(onClick = {
                                        dpState.selectedDateMillis?.let { ms ->
                                            onChange(candidate.copy(dateString = ArchiveRepository.formatDate(ms)))
                                        }
                                        showDatePicker = false
                                    }) { Text("确定") }
                                },
                                dismissButton = { TextButton(onClick = { showDatePicker = false }) { Text("取消") } }
                            ) { DatePicker(dpState) }
                        }
                    }
                    CandidateKind.HOSPITAL -> EditField("医院", candidate.hospital.orEmpty()) { onChange(candidate.copy(hospital = it)) }
                    CandidateKind.OBSERVATION -> {
                        EditField("指标名称", candidate.name.orEmpty()) { onChange(candidate.copy(name = it)) }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f)) {
                                EditField("检测结果", candidate.valueText ?: candidate.valueNumeric?.toString().orEmpty()) { raw ->
                                    val parsed = com.cdcloud.medarchive.core.parser.ObservationValueParser.parse(raw)
                                    onChange(candidate.copy(valueNumeric = parsed.numeric, valueText = parsed.text))
                                }
                            }
                            Box(Modifier.weight(1f)) { EditField("单位", candidate.unit.orEmpty()) { onChange(candidate.copy(unit = it)) } }
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f)) { ReferenceNumberField("参考下限", candidate.referenceLow) { onChange(candidate.copy(referenceLow = it)) } }
                            Box(Modifier.weight(1f)) { ReferenceNumberField("参考上限", candidate.referenceHigh, doneIme = true) { onChange(candidate.copy(referenceHigh = it)) } }
                        }
                    }
                    CandidateKind.EXPENSE -> {
                        EditField("总费用（元）", candidate.amountYuan.orEmpty(), true) { onChange(candidate.copy(amountYuan = it)) }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f)) { EditField("自付（可选）", candidate.selfPayYuan.orEmpty(), true) { onChange(candidate.copy(selfPayYuan = it)) } }
                            Box(Modifier.weight(1f)) { EditField("医保（可选）", candidate.insurancePaidYuan.orEmpty(), true, doneIme = true) { onChange(candidate.copy(insurancePaidYuan = it)) } }
                        }
                    }
                    CandidateKind.CONDITION_LINK -> EditField("诊断名称", candidate.name.orEmpty(), doneIme = true) { onChange(candidate.copy(name = it)) }
                    CandidateKind.MEDICATION -> {
                        EditField("药品名称", candidate.name.orEmpty()) { onChange(candidate.copy(name = it)) }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f)) { EditField("每次剂量", candidate.dosage.orEmpty()) { onChange(candidate.copy(dosage = it)) } }
                            Box(Modifier.weight(1f)) { EditField("频次与用法", candidate.frequency.orEmpty(), doneIme = true) { onChange(candidate.copy(frequency = it)) } }
                        }
                    }
                    CandidateKind.ACTION_ITEM, CandidateKind.UNKNOWN ->
                        EditField("内容", (candidate.snippet ?: candidate.name).orEmpty(), doneIme = true) { onChange(candidate.copy(snippet = it)) }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    TextButton(onClick = onIgnore) { Text("忽略此项") }
                    TextButton(onClick = onToggle) { Text("收起并保存草稿") }
                }
            }
        }
    }
}

private fun formatDecimalDraft(v: Double): String =
    if (v % 1.0 == 0.0 && kotlin.math.abs(v) < 1e15) v.toLong().toString()
    else java.math.BigDecimal.valueOf(v).stripTrailingZeros().toPlainString()

@Composable
private fun ReferenceNumberField(label: String, number: Double?, doneIme: Boolean = false, onNumber: (Double?) -> Unit) {
    var text by remember { mutableStateOf(number?.let(::formatDecimalDraft).orEmpty()) }
    LaunchedEffect(number) {
        if (text.trim().toDoubleOrNull() != number) {
            text = number?.let(::formatDecimalDraft).orEmpty()
        }
    }
    EditField(label, text, true, doneIme) { raw ->
        val cleaned = raw.trim()
        if (cleaned.isEmpty() || cleaned.matches(Regex("-?\\d*\\.?\\d*"))) {
            text = raw
            onNumber(cleaned.toDoubleOrNull())
        }
    }
}

@Composable
private fun EditField(label: String, value: String, decimal: Boolean = false, doneIme: Boolean = false, onValue: (String) -> Unit) {
    val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
    val imeAction = if (doneIme) androidx.compose.ui.text.input.ImeAction.Done else androidx.compose.ui.text.input.ImeAction.Next
    OutlinedTextField(
        value = value,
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
