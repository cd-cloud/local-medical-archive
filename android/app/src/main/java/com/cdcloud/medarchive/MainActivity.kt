package com.cdcloud.medarchive

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import com.cdcloud.medarchive.ui.AppAlertDialog as AlertDialog
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.cdcloud.medarchive.capture.ScanActivity
import com.cdcloud.medarchive.data.ArchiveRepository
import com.cdcloud.medarchive.ui.*
import com.cdcloud.medarchive.ui.screens.*
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

class MainActivity : FragmentActivity() {
    private val incomingReviewIds = mutableStateOf<List<String>>(emptyList())
    private val incomingBackupUri = mutableStateOf<Uri?>(null)
    private val incomingPendingShareTick = mutableIntStateOf(0)
    private val incomingShowResultTick = mutableIntStateOf(0)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            incomingReviewIds.value = intent?.getStringArrayListExtra(EXTRA_REVIEW_DOC_IDS)?.toList().orEmpty()
            if (intent?.action == Intent.ACTION_VIEW) incomingBackupUri.value = intent.data
            if (intent?.getBooleanExtra(EXTRA_IMPORT_PENDING_SHARE, false) == true) incomingPendingShareTick.intValue++
            if (intent?.getBooleanExtra(EXTRA_SHOW_INGEST_RESULT, false) == true) incomingShowResultTick.intValue++
        }
        enableEdgeToEdge()
        setContent {
            MedArchiveTheme {
                val ids by incomingReviewIds
                val backupUri by incomingBackupUri
                val shareTick by incomingPendingShareTick
                val resultTick by incomingShowResultTick
                RootHost(
                    onNewIntentIds = ids,
                    incomingBackupUri = backupUri,
                    onBackupUriHandled = { incomingBackupUri.value = null },
                    pendingShareTick = shareTick,
                    showResultTick = resultTick
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val ids = intent.getStringArrayListExtra(EXTRA_REVIEW_DOC_IDS)?.toList().orEmpty()
        if (ids.isNotEmpty()) incomingReviewIds.value = ids
        if (intent.action == Intent.ACTION_VIEW && intent.data != null) incomingBackupUri.value = intent.data
        if (intent.getBooleanExtra(EXTRA_IMPORT_PENDING_SHARE, false)) {
            intent.removeExtra(EXTRA_IMPORT_PENDING_SHARE)
            incomingPendingShareTick.intValue++
        }
        if (intent.getBooleanExtra(EXTRA_SHOW_INGEST_RESULT, false)) {
            intent.removeExtra(EXTRA_SHOW_INGEST_RESULT)
            incomingShowResultTick.intValue++
        }
    }

    companion object {
        const val EXTRA_REVIEW_DOC_IDS = "review_doc_ids"
        const val EXTRA_IMPORT_PENDING_SHARE = "import_pending_share"
        const val EXTRA_PENDING_BATCH_ID = "pending_batch_id"
        const val EXTRA_SHOW_INGEST_RESULT = "show_ingest_result"
    }
}

private enum class SubPage { INBOX, SEARCH, ALL_FILES, ENCOUNTER, INDICATOR_DETAIL, VIEWER, CHECKUP, EXPENSES, CONDITIONS, SETTINGS }
private data class NavEntry(val page: SubPage, val id: String? = null)

internal enum class RootDialogKind {
    REVIEW, GROUP_PLAN, REVIEW_SUBSET, ROOT_PICKER, RESTORE,
    INGEST_ISSUE, PROMPT_BATCH, BATCH_LIST, CAPTURE, WECHAT_GUIDE, MANUAL_VISIT, MANUAL_OBS
}

internal fun selectRootDialog(
    reviewActive: Boolean,
    groupPlanActive: Boolean,
    reviewSubsetActive: Boolean,
    rootPickerActive: Boolean,
    restoreActive: Boolean,
    issueReportActive: Boolean,
    promptBatchActive: Boolean,
    batchListActive: Boolean,
    wechatGuideActive: Boolean,
    captureActive: Boolean,
    manualVisitActive: Boolean,
    manualObsActive: Boolean
): RootDialogKind? = when {
    reviewActive -> RootDialogKind.REVIEW
    groupPlanActive -> RootDialogKind.GROUP_PLAN
    reviewSubsetActive -> RootDialogKind.REVIEW_SUBSET
    rootPickerActive -> RootDialogKind.ROOT_PICKER
    restoreActive -> RootDialogKind.RESTORE
    issueReportActive -> RootDialogKind.INGEST_ISSUE
    promptBatchActive -> RootDialogKind.PROMPT_BATCH
    batchListActive -> RootDialogKind.BATCH_LIST
    wechatGuideActive -> RootDialogKind.WECHAT_GUIDE
    captureActive -> RootDialogKind.CAPTURE
    manualVisitActive -> RootDialogKind.MANUAL_VISIT
    manualObsActive -> RootDialogKind.MANUAL_OBS
    else -> null
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun RootHost(
    onNewIntentIds: List<String>,
    incomingBackupUri: Uri? = null,
    onBackupUriHandled: () -> Unit = {},
    pendingShareTick: Int = 0,
    showResultTick: Int = 0
) {
    val vm: MainViewModel = viewModel()
    // 核对页可能因锁屏先行销毁，监听宿主生命周期。
    val lifecycleOwner = androidx.lifecycle.compose.LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner, vm) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_STOP) vm.saveReviewOnStop()
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }
    val context = LocalContext.current
    val activity = context as FragmentActivity
    val scope = rememberCoroutineScope()

    val members by vm.members.collectAsStateWithLifecycle()
    val currentMember by vm.currentMember.collectAsStateWithLifecycle()
    val seedReady by vm.seedReady.collectAsStateWithLifecycle()
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    val lockEnabled by vm.lockManager.lockEnabled.collectAsStateWithLifecycle()
    val isLocked by vm.lockManager.isLocked.collectAsStateWithLifecycle()
    val reviewIds by vm.reviewDocIds.collectAsStateWithLifecycle()
    val groupPlanSession by vm.groupPlanSession.collectAsStateWithLifecycle()
    val documents by vm.documents.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()

    var tab by rememberSaveable { mutableStateOf(0) } // 0 病历, 1 我的
    var recordsSub by rememberSaveable { mutableStateOf(0) } // 0 按次就诊, 1 指标趋势
    val navStackSaver = remember {
        Saver<List<NavEntry>, ArrayList<String>>(
            save = { list -> ArrayList(list.map { "${it.page.name}|${it.id.orEmpty()}" }) },
            restore = { strings: ArrayList<String> ->
                strings.map { s ->
                    val idx = s.indexOf('|')
                    NavEntry(SubPage.valueOf(s.substring(0, idx)), s.substring(idx + 1).ifEmpty { null })
                }
            }
        )
    }
    var backStack by rememberSaveable(stateSaver = navStackSaver) { mutableStateOf<List<NavEntry>>(emptyList()) }
    val currentEntry = backStack.lastOrNull()
    var showCapture by rememberSaveable { mutableStateOf(false) }
    var showWechatGuideInCapture by remember { mutableStateOf(false) }
    var showManualVisit by rememberSaveable { mutableStateOf(false) }
    var showManualObs by rememberSaveable { mutableStateOf(false) }
    var showBatchList by remember { mutableStateOf(false) }
    val pendingBatches by vm.pendingShareBatches.collectAsStateWithLifecycle()
    val ingestResult by vm.currentIngestResult.collectAsStateWithLifecycle()
    var viewerBatch by rememberSaveable { mutableStateOf<List<String>>(arrayListOf()) }
    var restoreSourceUri by remember { mutableStateOf<Uri?>(null) }
    var restorePassword by remember { mutableStateOf("") }

    val attachRequestSaver = remember {
        Saver<AttachRequest?, ArrayList<String>>(
            save = { req -> arrayListOf(req?.encode().orEmpty()) },
            restore = { saved -> saved.firstOrNull()?.takeIf { it.isNotBlank() }?.let { AttachRequest.decode(it) } }
        )
    }
    var attachRequest by rememberSaveable(stateSaver = attachRequestSaver) { mutableStateOf<AttachRequest?>(null) }
    var encounterAttachMenuTick by rememberSaveable { mutableIntStateOf(0) }
    var detailScrollDocId by remember { mutableStateOf<String?>(null) }

    data class RootPickerRequest(
        val requestId: String,
        val memberId: String,
        val docIds: List<String>,
        val ingestToConsume: com.cdcloud.medarchive.data.IngestBatchResult? = null,
        val allowPrefill: Boolean = false
    )
    val rootPickerSaver = remember {
        Saver<RootPickerRequest?, ArrayList<String>>(
            save = { r -> arrayListOf(r?.let { listOf(it.requestId, it.memberId, it.docIds.joinToString("\u001F"), if (it.allowPrefill) "1" else "0").joinToString("|") } ?: "") },
            restore = { saved ->
                val s = saved.firstOrNull().orEmpty()
                if (s.isBlank()) null else {
                    val p = s.split("|")
                    if (p.size >= 3) RootPickerRequest(p[0], p[1], p[2].split("\u001F").filter { it.isNotEmpty() }, allowPrefill = p.getOrNull(3) == "1") else null
                }
            }
        )
    }
    var rootPicker by rememberSaveable(stateSaver = rootPickerSaver) { mutableStateOf<RootPickerRequest?>(null) }
    var reviewSubsetIds by remember { mutableStateOf<List<String>?>(null) }
    var reviewSubsetMemberId by remember { mutableStateOf<String?>(null) }

    fun navigate(page: SubPage, id: String? = null) {
        backStack = backStack + NavEntry(page, id)
    }
    fun openViewer(docId: String, batch: List<String> = emptyList()) {
        viewerBatch = ArrayList(batch)
        navigate(SubPage.VIEWER, docId)
    }
    fun openEncounterDedup(encId: String) {
        val existingIdx = backStack.indexOfLast { it.page == SubPage.ENCOUNTER && it.id == encId }
        backStack = if (existingIdx >= 0) backStack.take(existingIdx + 1) else backStack + NavEntry(SubPage.ENCOUNTER, encId)
    }
    fun navigateBack() {
        if (backStack.isNotEmpty()) backStack = backStack.dropLast(1)
        else if (tab != 0) tab = 0
    }
    fun goHome(newTab: Int = 0) {
        tab = newTab
        backStack = emptyList()
    }

    LaunchedEffect(incomingBackupUri) {
        if (incomingBackupUri != null) {
            restorePassword = ""
            restoreSourceUri = incomingBackupUri
            activity.intent?.data = null
            onBackupUriHandled()
        }
    }

    val snackbarHostState = remember { SnackbarHostState() }
    val feedbackBus = remember(snackbarHostState) { com.cdcloud.medarchive.ui.FeedbackBus(snackbarHostState) }
    LaunchedEffect(Unit) {
        launch { vm.toastEvents.collectLatest { msg -> feedbackBus.show(message = msg) } }
    }
    LaunchedEffect(showResultTick) {
        if (showResultTick > 0) goHome(0)
    }

    var lastHandledIntentIds by remember { mutableStateOf<List<String>>(emptyList()) }
    LaunchedEffect(onNewIntentIds) {
        if (onNewIntentIds.isNotEmpty() && onNewIntentIds != lastHandledIntentIds) {
            lastHandledIntentIds = onNewIntentIds
            goHome(0)
            vm.enqueueReview(onNewIntentIds)
        }
    }

    DisposableEffect(lockEnabled) {
        if (lockEnabled) {
            activity.window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        onDispose {}
    }

    LaunchedEffect(isLocked, lockEnabled) {
        if (!(isLocked && lockEnabled)) vm.refreshPendingShares()
    }
    LaunchedEffect(pendingShareTick, isLocked) {
        if (pendingShareTick > 0 && !isLocked) vm.refreshPendingShares(promptNewest = true)
    }

    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(20)) { uris ->
        val req = attachRequest
        attachRequest = null
        if (!uris.isNullOrEmpty()) vm.importUris(uris, req)
    }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        val req = attachRequest
        attachRequest = null
        if (!uris.isNullOrEmpty()) vm.importUris(uris, req)
    }
    val restorePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) { restorePassword = ""; restoreSourceUri = uri }
    }
    val scanLauncher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { res ->
        val req = attachRequest
        attachRequest = null
        val paths = res.data?.getStringArrayListExtra(ScanActivity.EXTRA_PAGES)
        if (res.resultCode == android.app.Activity.RESULT_OK && !paths.isNullOrEmpty()) vm.importScannedPages(paths, req)
    }

    // 打开选择器前固化不可变目标请求；锁屏期间保留该目标（内含已固化的 memberId，不随切成员串号），解锁后仍能正常入库
    fun launchCaptureSource(source: String, memberId: String, encounterId: String?) {
        if (members.none { it.id == memberId }) {
            attachRequest = null
            vm.toast("目标家庭成员已不存在，请重新选择归属")
            return
        }
        attachRequest = AttachRequest(memberId = memberId, encounterId = encounterId, source = source)
        try {
            when (source) {
                "scan" -> scanLauncher.launch(Intent(context, ScanActivity::class.java))
                "photos" -> photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
                else -> filePicker.launch(arrayOf("application/pdf", "image/*"))
            }
        } catch (e: Exception) {
            attachRequest = null
            vm.toast("无法打开选择器：${e.message ?: "请稍后重试"}")
        }
    }

    LaunchedEffect(isLocked) {
        if (isLocked) restorePassword = ""
    }

    LaunchedEffect(Unit) {
        vm.attachEvents.collect { ev ->
            when (ev) {
                is AttachUiEvent.Snackbar -> {
                    val r = if (ev.preferRootHost) {
                        snackbarHostState.showSnackbar(
                            message = ev.message,
                            actionLabel = ev.actionLabel,
                            duration = SnackbarDuration.Long
                        )
                    } else {
                        feedbackBus.show(message = ev.message, actionLabel = ev.actionLabel, duration = SnackbarDuration.Long)
                    }
                    if (r == SnackbarResult.ActionPerformed) {
                        when {
                            ev.undoToken != null -> vm.undoAttach(ev.undoToken)
                            ev.groupUndoReceipt != null -> vm.undoGroupAttach(ev.groupUndoReceipt)
                        }
                    }
                }
            }
        }
    }

    BackHandler(enabled = !isLocked && reviewIds.isEmpty() && (backStack.isNotEmpty() || tab != 0)) {
        navigateBack()
    }

    // A-06：锁定状态下整棵业务页面与所有 Dialog / BottomSheet 一律不挂载，只渲染解锁页，杜绝独立窗口泄露病历
    if (isLocked && lockEnabled) {
        var lockHint by remember { mutableStateOf<String?>(null) }
        fun startUnlock() {
            if (!vm.lockManager.canAuthenticate(activity)) {
                lockHint = "当前设备未录入指纹或锁屏密码"
                return
            }
            vm.lockManager.authenticate(activity) { ok ->
                if (!ok) lockHint = vm.lockManager.lastAuthMessage
            }
        }
        LaunchedEffect(Unit) { startUnlock() }
        Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(
                modifier = Modifier.fillMaxSize().padding(32.dp),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Icon(Icons.Default.Lock, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(48.dp))
                Spacer(Modifier.height(16.dp))
                Text("就诊档案已锁定", style = MaterialTheme.typography.titleLarge)
                Spacer(Modifier.height(8.dp))
                Text("验证身份后查看家人病历", color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                Spacer(Modifier.height(24.dp))
                Button(onClick = { lockHint = null; startUnlock() }, modifier = Modifier.height(48.dp)) { Text("解锁") }
                lockHint?.let {
                    Spacer(Modifier.height(12.dp))
                    Text(it, color = Brand.abnormal, style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center)
                }
            }
        }
        return
    }

    val promptBatchId by vm.promptShareBatchId.collectAsStateWithLifecycle()
    val realMembers = members.filter { !it.isDemo }
    val promptBatch = pendingBatches.firstOrNull { it.id == promptBatchId }
    val issueReport = ingestResult?.takeIf { it.hasIssues && reviewIds.isEmpty() && !isLocked }
    var showAllItems by remember(issueReport) { mutableStateOf(false) }
    var moveConflictTarget by remember(issueReport) { mutableStateOf<com.cdcloud.medarchive.data.IngestConflictItem?>(null) }
    var movedConflictIds by remember(issueReport) { mutableStateOf(setOf<String>()) }
    var moveBusy by remember(issueReport) { mutableStateOf(false) }
    val activeDialog = selectRootDialog(
        reviewActive = reviewIds.isNotEmpty(),
        groupPlanActive = groupPlanSession != null,
        reviewSubsetActive = reviewSubsetIds != null,
        rootPickerActive = rootPicker != null,
        restoreActive = restoreSourceUri != null,
        issueReportActive = issueReport != null,
        promptBatchActive = promptBatch != null && reviewIds.isEmpty() && realMembers.isNotEmpty(),
        batchListActive = showBatchList && pendingBatches.isNotEmpty() && realMembers.isNotEmpty(),
        wechatGuideActive = showWechatGuideInCapture,
        captureActive = showCapture,
        manualVisitActive = showManualVisit,
        manualObsActive = showManualObs
    )

    CompositionLocalProvider(com.cdcloud.medarchive.ui.LocalFeedbackBus provides feedbackBus) {
    Scaffold(
        modifier = Modifier.imePadding(),
        snackbarHost = { SnackbarHost(snackbarHostState, modifier = Modifier.navigationBarsPadding()) },
        contentWindowInsets = WindowInsets(0, 0, 0, 0),
        bottomBar = {
            if (initialDataLoaded && seedReady && members.isNotEmpty() && reviewIds.isEmpty() && backStack.isEmpty()) {
                NavigationBar(containerColor = MaterialTheme.colorScheme.surface) {
                    NavigationBarItem(
                        selected = tab == 0, onClick = { goHome(0) },
                        icon = { Icon(Icons.Default.Description, contentDescription = null) }, label = { Text("病历") }
                    )
                    NavigationBarItem(
                        selected = false,
                        onClick = {
                            if (currentEntry?.page == SubPage.ENCOUNTER && encounters.any { it.id == currentEntry?.id }) {
                                encounterAttachMenuTick++
                            } else {
                                showCapture = true
                            }
                        },
                        icon = {
                            Surface(
                                color = MaterialTheme.colorScheme.primary,
                                shape = MaterialTheme.shapes.large
                            ) {
                                Icon(Icons.Default.Add, contentDescription = "添加", tint = MaterialTheme.colorScheme.onPrimary, modifier = Modifier.padding(horizontal = 18.dp, vertical = 6.dp))
                            }
                        },
                        label = { Text("录入") }
                    )
                    NavigationBarItem(
                        selected = tab == 1, onClick = { goHome(1) },
                        icon = { Icon(Icons.Default.Person, contentDescription = null) }, label = { Text("我的") }
                    )
                }
            }
        }
    ) { padding ->
        Box(modifier = Modifier.fillMaxSize().padding(padding)) {
            CompositionLocalProvider(com.cdcloud.medarchive.ui.LocalSuppressPageDialogs provides (activeDialog != null)) {
            when {
                !seedReady || !initialDataLoaded -> {
                    Column(
                        modifier = Modifier.fillMaxSize().statusBarsPadding().padding(horizontal = 16.dp, vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        ListRowSkeleton(showThumbnail = false, trailingSlot = false, itemHeight = 48.dp, contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp))
                        ListRowSkeleton(showThumbnail = false, trailingSlot = false, itemHeight = 52.dp, contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp))
                        repeat(4) {
                            ListRowSkeleton(showThumbnail = true, thumbnailSize = 48.dp, trailingSlot = false, itemHeight = 84.dp)
                        }
                    }
                }
                members.isEmpty() -> OnboardingScreen(
                    onCreate = { vm.createMember(it) },
                    onDemo = { vm.loadDemo() },
                    onRestoreBackup = { restorePicker.launch(arrayOf("*/*")) }
                )
                else -> when (currentEntry?.page) {
                    SubPage.INBOX -> InboxScreen(
                        vm = vm, onBack = { navigateBack() },
                        onOpenDoc = { openViewer(it) },
                        onOpenEncounter = { encId -> openEncounterDedup(encId) }
                    )
                    SubPage.ALL_FILES -> AllFilesScreen(
                        vm = vm, onBack = { navigateBack() },
                        onOpenDoc = { openViewer(it) }
                    )
                    SubPage.SEARCH -> GlobalSearchScreen(
                        vm = vm,
                        onBack = { navigateBack() },
                        onOpenEncounter = { encId -> openEncounterDedup(encId) },
                        onOpenDoc = { openViewer(it) },
                        onOpenIndicator = { navigate(SubPage.INDICATOR_DETAIL, it) }
                    )
                    SubPage.ENCOUNTER -> EncounterDetailScreen(
                        vm = vm, encounterId = currentEntry?.id,
                        onBack = { navigateBack() },
                        onOpenDoc = { openViewer(it) },
                        onOpenIndicator = { navigate(SubPage.INDICATOR_DETAIL, it) },
                        attachMenuTick = encounterAttachMenuTick,
                        scrollToDocId = detailScrollDocId,
                        onScrollHandled = { detailScrollDocId = null },
                        onLaunchCapture = { source, mid, eid -> launchCaptureSource(source, mid, eid) }
                    )
                    SubPage.VIEWER -> DocumentViewerScreen(
                        vm = vm, docId = currentEntry?.id, onBack = { navigateBack() },
                        batchIds = viewerBatch,
                        onSelectBatchDoc = { id ->
                            backStack = backStack.dropLast(1) + NavEntry(SubPage.VIEWER, id)
                        },
                        onOpenEncounter = { encId -> openEncounterDedup(encId) }
                    )
                    SubPage.INDICATOR_DETAIL -> {
                        val rawIndRoute = currentEntry?.id.orEmpty()
                        val routeParts = rawIndRoute.split("|")
                        IndicatorTrendScreen(
                            vm = vm, indicatorId = routeParts.firstOrNull()?.takeIf { it.isNotBlank() },
                            targetMemberId = routeParts.getOrNull(1)?.takeIf { it.isNotBlank() },
                            onBack = { navigateBack() }
                        )
                    }
                    SubPage.CHECKUP -> CheckupComparisonScreen(vm = vm, onBack = { navigateBack() })
                    SubPage.EXPENSES -> ExpensesScreen(vm = vm, onBack = { navigateBack() }, onOpenDoc = { openViewer(it) })
                    SubPage.CONDITIONS -> ConditionsScreen(vm = vm, onBack = { navigateBack() }, onOpenEncounter = { navigate(SubPage.ENCOUNTER, it) })
                    SubPage.SETTINGS -> SettingsScreen(vm = vm, activity = activity, onBack = { navigateBack() })
                    null -> if (tab == 0) {
                        HomeTimelineScreen(
                            vm = vm,
                            recordsSub = recordsSub,
                            onRecordsSubChange = { recordsSub = it },
                            onOpenInbox = { navigate(SubPage.INBOX) },
                            onOpenAllFiles = { navigate(SubPage.ALL_FILES) },
                            onOpenDoc = { openViewer(it) },
                            onOpenEncounter = { navigate(SubPage.ENCOUNTER, it) },
                            onOpenSearch = {
                                vm.searchMemberId.value = null
                                vm.searchQuery.value = ""
                                vm.searchYear.value = null
                                vm.searchHospital.value = null
                                vm.searchKindRaw.value = null
                                vm.searchUnrecognizedOnly.value = false
                                vm.searchScrollIndex = 0
                                vm.searchScrollOffset = 0
                                navigate(SubPage.SEARCH)
                            },
                            onOpenIndicator = { navigate(SubPage.INDICATOR_DETAIL, it) },
                            onManualAddObs = { showManualObs = true },
                            onReview = { vm.enqueueReview(listOf(it)) },
                            pendingShareBatchCount = pendingBatches.size,
                            onOpenPendingShares = { showBatchList = true },
                            onAdd = { showCapture = true }
                        )
                    } else {
                        MoreScreen(
                            vm = vm,
                            onOpenCheckup = { navigate(SubPage.CHECKUP) },
                            onOpenExpenses = { navigate(SubPage.EXPENSES) },
                            onOpenConditions = { navigate(SubPage.CONDITIONS) },
                            onOpenSettings = { navigate(SubPage.SETTINGS) }
                        )
                    }
                }
            }

            }
            // 导入/备份等慢操作进行中的可见反馈，避免大文件处理时用户以为“点了没反应”
            val busyMessage by vm.busyMessage.collectAsStateWithLifecycle()
            busyMessage?.let { busyText ->
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primaryContainer),
                    elevation = CardDefaults.cardElevation(defaultElevation = 4.dp),
                    modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(12.dp)
                ) {
                    Row(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
                        Text(busyText, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
                    }
                }
            }

            // 详情内发起的目标导入（且无异常需弹明细时）：完成后留在当前详情并滚动定位；已离开详情不强制跳回，不叠全局成功卡
            LaunchedEffect(ingestResult, currentEntry?.page, currentEntry?.id, isLocked) {
                val r = ingestResult ?: return@LaunchedEffect
                val targetEncId = r.targetEncounterId ?: return@LaunchedEffect
                if (isLocked || r.hasIssues) return@LaunchedEffect
                if (r.attachedDocIds.isNotEmpty()) {
                    val undoToken = ArchiveRepository.AttachToken(
                        memberId = r.memberId, encounterId = targetEncId, addedDocIds = r.attachedDocIds
                    )
                    val stillOnTarget = currentEntry?.page == SubPage.ENCOUNTER && currentEntry?.id == targetEncId
                    if (stillOnTarget) detailScrollDocId = r.attachedDocIds.first()
                    scope.launch {
                        val extra = if (r.inboxSavedCount > 0) "，${r.inboxSavedCount} 份已存到待整理" else ""
                        val sr = snackbarHostState.showSnackbar(
                            message = "已添加 ${r.attachedDocIds.size} 份文件$extra",
                            actionLabel = "撤销",
                            duration = SnackbarDuration.Long
                        )
                        if (sr == SnackbarResult.ActionPerformed) vm.undoAttach(undoToken)
                    }
                } else if (r.added.isNotEmpty()) {
                    val missingMsg = "目标就诊已变动，${r.added.size} 份新文件已先存到「待整理」"
                    scope.launch { snackbarHostState.showSnackbar(message = missingMsg, duration = SnackbarDuration.Long) }
                }
                vm.dismissIngestResult(r)
            }

            // 首页等无预设目标导入成功卡：缩略图进原件，主按钮「添加到就诊」，次级「稍后整理」
            val successResult = ingestResult?.takeIf { !it.hasIssues && it.added.isNotEmpty() && it.targetEncounterId == null }
            if (successResult != null && !isLocked) {
                val orderMap = successResult.added.withIndex().associate { it.value.first to it.index }
                val batchDocs = documents.filter { d -> d.id in orderMap.keys }.sortedBy { orderMap[it.id] ?: Int.MAX_VALUE }
                val unfiledBatch = batchDocs.filter { it.encounterId == null }
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primaryContainer),
                    elevation = CardDefaults.cardElevation(defaultElevation = 4.dp),
                    modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(12.dp)
                ) {
                    Column(Modifier.padding(horizontal = 14.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            batchDocs.take(3).forEach { d ->
                                Box(Modifier.clickable {
                                    vm.dismissIngestResult(successResult)
                                    openViewer(d.id, batchDocs.map { it.id })
                                }) {
                                    DocThumbnail(vm.repo, d, size = 44.dp)
                                }
                            }
                            Column(Modifier.weight(1f)) {
                                Text("已保存到「${successResult.memberName}」的档案", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold, maxLines = 2)
                                Text(
                                    if (successResult.added.size > 1) "共 ${successResult.added.size} 份 · 暂放待整理" else "原件已存好，暂放待整理",
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                        val singleDoc = batchDocs.singleOrNull()?.takeIf { successResult.added.size == 1 }
                        if (singleDoc != null) {
                            key(singleDoc.id) {
                                var nameDraft by remember { mutableStateOf(singleDoc.title) }
                                var nameDirty by remember { mutableStateOf(false) }
                                var renameSaving by remember { mutableStateOf(false) }
                                var renameError by remember { mutableStateOf<String?>(null) }
                                LaunchedEffect(singleDoc.title) {
                                    if (!nameDirty) nameDraft = singleDoc.title
                                }
                                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    OutlinedTextField(
                                        value = nameDraft,
                                        onValueChange = { if (it.length <= 60) { nameDraft = it; nameDirty = true; renameError = null } },
                                        label = { Text("单据名称") },
                                        singleLine = true,
                                        modifier = Modifier.weight(1f)
                                    )
                                    TextButton(
                                        enabled = !renameSaving && nameDirty && nameDraft.isNotBlank() && nameDraft.trim() != singleDoc.title,
                                        onClick = {
                                            if (renameSaving) return@TextButton
                                            renameSaving = true
                                            scope.launch {
                                                val r = vm.repo.renameDocument(singleDoc.id, nameDraft)
                                                renameSaving = false
                                                r.onSuccess { nameDirty = false; vm.toast("名称已保存") }.onFailure { renameError = it.message ?: "保存失败" }
                                            }
                                        }
                                    ) { Text(if (renameSaving) "保存中" else "保存名称", maxLines = 1) }
                                }
                                renameError?.let { Text(it, style = MaterialTheme.typography.labelSmall, color = Brand.abnormal) }
                            }
                        }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            TextButton(
                                onClick = { vm.dismissIngestResult(successResult) },
                                modifier = Modifier.weight(1f).height(46.dp)
                            ) { Text("稍后整理", maxLines = 1) }
                            Button(
                                onClick = {
                                    val ids = unfiledBatch.map { it.id }
                                    if (ids.isEmpty()) {
                                        vm.dismissIngestResult(successResult)
                                        vm.toast("本批文件均已添加到就诊")
                                    } else if (ids.size == 1) {
                                        vm.dismissIngestResult(successResult)
                                        rootPicker = RootPickerRequest(java.util.UUID.randomUUID().toString(), successResult.memberId, ids, ingestToConsume = null, allowPrefill = true)
                                    } else {
                                        vm.dismissIngestResult(successResult)
                                        vm.startGroupPlanPreview(successResult.memberId, ids)
                                    }
                                },
                                enabled = unfiledBatch.isNotEmpty(),
                                modifier = Modifier.weight(1.5f).heightIn(min = 46.dp)
                            ) {
                                Text(if (unfiledBatch.size > 1) "预览这 ${unfiledBatch.size} 份分组" else "添加到就诊", maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
            }
        }
    }

    when (activeDialog) {
        RootDialogKind.GROUP_PLAN -> {
            groupPlanSession?.let { session ->
                GroupPlanPreviewDialog(
                    vm = vm,
                    session = session,
                    onOpenEncounter = { encId -> vm.closeGroupPlanPreview(); openEncounterDedup(encId) }
                )
            }
        }
        RootDialogKind.REVIEW -> {
        ReviewDialog(
            vm = vm, docIds = reviewIds, onClose = { vm.dismissReview() },
            onOpenEncounter = { encId -> vm.dismissReview(); openEncounterDedup(encId) },
            onBatchAttachToEncounter = { mid, ids ->
                reviewSubsetMemberId = mid
                reviewSubsetIds = ids
            }
        )
        }
        RootDialogKind.REVIEW_SUBSET -> reviewSubsetIds?.let { ids ->
        PreAttachSubsetPickerDialog(
            vm = vm, title = "调整要一起添加的文件", candidateDocIds = ids,
            onDismiss = { reviewSubsetIds = null; reviewSubsetMemberId = null },
            onConfirm = { chosen ->
                val mid = reviewSubsetMemberId ?: documents.firstOrNull { it.id == chosen.firstOrNull() }?.memberId
                reviewSubsetIds = null
                reviewSubsetMemberId = null
                if (mid != null && chosen.isNotEmpty()) {
                    rootPicker = RootPickerRequest(java.util.UUID.randomUUID().toString(), mid, chosen, ingestToConsume = null, allowPrefill = true)
                }
            }
        )
        }
        RootDialogKind.ROOT_PICKER -> rootPicker?.let { req ->
        key(req.requestId) {
            EncounterPickerSheet(
                vm = vm, memberId = req.memberId, docIds = req.docIds,
                prefillProvider = if (req.allowPrefill) {
                    { vm.repo.encounterPrefillFor(vm.documents.value.filter { d -> d.id in req.docIds }) }
                } else null,
                onDismiss = { rootPicker = null },
                onAttached = { res ->
                    req.ingestToConsume?.let { vm.dismissIngestResult(it) }
                    rootPicker = null
                    detailScrollDocId = res.addedDocIds.firstOrNull() ?: res.alreadyDocIds.firstOrNull()
                    if (res.status != ArchiveRepository.AttachStatus.FAILED && res.encounterId.isNotEmpty()) {
                        if (!(currentEntry?.page == SubPage.ENCOUNTER && currentEntry?.id == res.encounterId)) {
                            tab = 0
                            openEncounterDedup(res.encounterId)
                        }
                    }
                }
            )
        }
        }
        RootDialogKind.RESTORE -> restoreSourceUri?.let { uri ->
        key(uri) {
            var restoring by remember { mutableStateOf(false) }
            var restoreErr by remember { mutableStateOf<String?>(null) }
            AlertDialog(
                onDismissRequest = { if (!restoring) restoreSourceUri = null },
                modifier = Modifier.imePadding(),
                title = { Text("从备份恢复档案") },
                text = {
                    Column(Modifier.heightIn(max = 320.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text("安全合并：不会删除或覆盖本机已有的病历、原件和修改；同一备份重复恢复也不会重复添加。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        PasswordTextField(
                            label = "备份密码（未加密码可留空）",
                            value = restorePassword, onValueChange = { restorePassword = it }, enabled = !restoring
                        )
                        restoreErr?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal) }
                    }
                },
                confirmButton = {
                    Button(
                        enabled = !restoring,
                        modifier = Modifier.width(136.dp),
                        onClick = {
                            if (restoring) return@Button
                            restoring = true
                            restoreErr = null
                            scope.launch {
                                val r = vm.importBackupAwait(uri, restorePassword)
                                restoring = false
                                r.onSuccess { msg ->
                                    restoreSourceUri = null
                                    vm.toast(msg)
                                }.onFailure { restoreErr = it.message ?: "恢复失败，请检查密码或文件" }
                            }
                        }
                    ) { Text(if (restoring) "正在恢复…" else "开始恢复", maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis) }
                },
                dismissButton = { TextButton(onClick = { restoreSourceUri = null }, enabled = !restoring) { Text("取消") } }
            )
        }
        }
        RootDialogKind.INGEST_ISSUE -> issueReport?.let { report ->
        val remainingConflicts = report.conflicts.filter { c ->
            c.existingDocId !in movedConflictIds &&
                documents.firstOrNull { d -> d.id == c.existingDocId }?.memberId != report.memberId
        }
        val targetEncValid = report.targetEncounterId?.let { tid -> encounters.any { it.id == tid && it.memberId == report.memberId } } == true
        AlertDialog(
            onDismissRequest = { if (moveConflictTarget != null) moveConflictTarget = null else vm.dismissIngestResult(report) },
            title = { Text(if (moveConflictTarget == null) "导入结果" else "转到「${report.memberName}」？") },
            text = {
                val mc = moveConflictTarget
                if (mc != null) {
                    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                        Text("将「${mc.fileName}」从「${mc.ownerName}」的档案移出（原件照片与已确认指标保留），改放到「${report.memberName}」的待整理。")
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
                            TextButton(onClick = { if (!moveBusy) moveConflictTarget = null }) { Text("取消") }
                            Button(
                                enabled = !moveBusy,
                                modifier = Modifier.width(136.dp),
                                onClick = {
                                    val itemToMove = mc
                                    moveBusy = true
                                    scope.launch {
                                        val r = vm.reassignDocumentMemberAwait(itemToMove.existingDocId, report.memberId)
                                        moveBusy = false
                                        r.onSuccess { msg ->
                                            movedConflictIds = movedConflictIds + itemToMove.existingDocId
                                            moveConflictTarget = null
                                            vm.toast(msg)
                                            val leftConflicts = report.conflicts.filter { c ->
                                                c.existingDocId != itemToMove.existingDocId && c.existingDocId !in movedConflictIds &&
                                                    documents.firstOrNull { d -> d.id == c.existingDocId }?.memberId != report.memberId
                                            }
                                            if (leftConflicts.isEmpty() && report.existing.isEmpty() && report.failed.isEmpty()) {
                                                vm.dismissIngestResult(report)
                                            }
                                        }.onFailure { e ->
                                            vm.toast("转移未完成：${e.message ?: "请重试"}")
                                        }
                                    }
                                }
                            ) { Text(if (moveBusy) "正在转移…" else "确认转移", maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis) }
                        }
                    }
                } else {
                Column(Modifier.fillMaxWidth()) {
                    Column(Modifier.weight(1f, fill = false).heightIn(max = 320.dp).verticalScroll(androidx.compose.foundation.rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (movedConflictIds.isEmpty()) {
                            Text(report.summaryText, style = MaterialTheme.typography.bodyMedium)
                        } else {
                            Text(
                                "已转移到「${report.memberName}」待整理 ${movedConflictIds.size} 份" +
                                    (if (remainingConflicts.isNotEmpty()) "；还有 ${remainingConflicts.size} 份冲突待处理" else "") +
                                    (if (report.existing.isNotEmpty()) "；${report.existing.size} 份之前已导入" else "") +
                                    (if (report.failed.isNotEmpty()) "；${report.failed.size} 份未读入" else ""),
                                style = MaterialTheme.typography.bodyMedium
                            )
                        }
                        if (report.added.isNotEmpty()) {
                            Text("本次新存 ${report.added.size} 份：", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            report.added.take(if (showAllItems) Int.MAX_VALUE else 5).forEach { (docId, name) ->
                                val addedDoc = documents.firstOrNull { it.id == docId }
                                val displayName = if (addedDoc != null && addedDoc.title.isNotBlank() && addedDoc.title != "新保存的单据") addedDoc.title else name
                                SingleActionViewRow(onClick = { vm.dismissIngestResult(report); openViewer(docId) }) {
                                    Text("· $displayName", style = MaterialTheme.typography.bodySmall, maxLines = 2)
                                }
                            }
                        }
                        if (report.existing.isNotEmpty()) {
                            Text("以下 ${report.existing.size} 份之前已导入过（未重复保存）：", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            report.existing.take(if (showAllItems) Int.MAX_VALUE else 5).forEach { (docId, name) ->
                                val exDoc = documents.firstOrNull { it.id == docId }
                                val displayName = if (exDoc != null && exDoc.title.isNotBlank() && exDoc.title != "新保存的单据") exDoc.title else name
                                val targetEncId = report.targetEncounterId
                                when {
                                    exDoc != null && targetEncId != null && exDoc.encounterId == targetEncId -> {
                                        SingleActionViewRow(onClick = { vm.dismissIngestResult(report); openViewer(docId) }) {
                                            Text("· $displayName（已在本次就诊）", style = MaterialTheme.typography.bodySmall, maxLines = 2)
                                        }
                                    }
                                    exDoc != null && exDoc.memberId == report.memberId && exDoc.encounterId == null && targetEncId != null && targetEncValid -> {
                                        Column(Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
                                            Text("· $displayName（已在待整理）", style = MaterialTheme.typography.bodySmall, maxLines = 2)
                                            Row(verticalAlignment = Alignment.CenterVertically) {
                                                TextButton(
                                                    onClick = {
                                                        scope.launch {
                                                            val res = vm.attachDocuments(report.memberId, targetEncId, listOf(docId))
                                                            if (res.status != ArchiveRepository.AttachStatus.FAILED) {
                                                                vm.dismissIngestResult(report)
                                                                detailScrollDocId = docId
                                                                if (!(currentEntry?.page == SubPage.ENCOUNTER && currentEntry?.id == targetEncId)) {
                                                                    tab = 0
                                                                    openEncounterDedup(targetEncId)
                                                                }
                                                            }
                                                        }
                                                    },
                                                    modifier = Modifier.weight(1f),
                                                    contentPadding = PaddingValues(horizontal = 4.dp)
                                                ) { Text("把已有文件添加到本次就诊", style = MaterialTheme.typography.bodySmall, maxLines = 2) }
                                                TextButton(onClick = { vm.dismissIngestResult(report); openViewer(docId) }, contentPadding = PaddingValues(horizontal = 4.dp)) {
                                                    Text("查看", style = MaterialTheme.typography.bodySmall)
                                                }
                                            }
                                        }
                                    }
                                    exDoc != null && exDoc.memberId == report.memberId && exDoc.encounterId != null -> {
                                        val otherEnc = encounters.firstOrNull { it.id == exDoc.encounterId }
                                        SingleActionViewRow(onClick = { vm.dismissIngestResult(report); openViewer(docId) }) {
                                            Column {
                                                Text("· $displayName", style = MaterialTheme.typography.bodySmall, maxLines = 2)
                                                Text(
                                                    otherEnc?.let { "已在：${encounterDisplayTitle(it)}" } ?: "已在另一次就诊",
                                                    style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2
                                                )
                                            }
                                        }
                                    }
                                    else -> {
                                        SingleActionViewRow(onClick = { vm.dismissIngestResult(report); openViewer(docId) }) {
                                            Text("· $displayName（已在待整理）", style = MaterialTheme.typography.bodySmall, maxLines = 2)
                                        }
                                    }
                                }
                            }
                        }
                        if (remainingConflicts.isNotEmpty()) {
                            Text("其他家人档案已有同名文件（未保存到当前家人）：", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            remainingConflicts.take(if (showAllItems) Int.MAX_VALUE else 5).forEach { item ->
                                Column(Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
                                    Text("· ${item.fileName}（原在「${item.ownerName}」）", style = MaterialTheme.typography.bodySmall, maxLines = 2)
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        TextButton(
                                            onClick = { vm.dismissIngestResult(report); openViewer(item.existingDocId) },
                                            contentPadding = PaddingValues(horizontal = 4.dp)
                                        ) { Text("查看原单据", style = MaterialTheme.typography.bodySmall) }
                                        TextButton(
                                            onClick = { moveConflictTarget = item },
                                            contentPadding = PaddingValues(horizontal = 4.dp)
                                        ) { Text("转到「${report.memberName}」", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary) }
                                    }
                                }
                            }
                        }
                        if (report.failed.isNotEmpty()) {
                            Text("未读入（原文件未改动，可重新选择）：", style = MaterialTheme.typography.labelMedium, color = Brand.abnormal)
                            report.failed.take(if (showAllItems) Int.MAX_VALUE else 5).forEach { name ->
                                Text("· $name", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                        val hasHiddenItems = report.added.size > 5 || report.existing.size > 5 || remainingConflicts.size > 5 || report.failed.size > 5
                        if (!showAllItems && hasHiddenItems) {
                            TextButton(onClick = { showAllItems = true }, contentPadding = PaddingValues(0.dp)) {
                                Text("展开全部")
                            }
                        }
                    }

                    Spacer(Modifier.height(12.dp))
                    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        val unfiledAddedIds = report.added.map { it.first }.filter { id -> documents.firstOrNull { it.id == id }?.encounterId == null }
                        if (unfiledAddedIds.isNotEmpty() && !targetEncValid) {
                            Button(
                                onClick = {
                                    val ids = unfiledAddedIds
                                    if (ids.size == 1) {
                                        rootPicker = RootPickerRequest(java.util.UUID.randomUUID().toString(), report.memberId, ids, ingestToConsume = report, allowPrefill = true)
                                    } else {
                                        val mid = report.memberId
                                        vm.dismissIngestResult(report)
                                        vm.startGroupPlanPreview(mid, ids)
                                    }
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Text(
                                    if (unfiledAddedIds.size > 1) "预览这 ${unfiledAddedIds.size} 份分组" else "添加到就诊（1 份）",
                                    maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                                )
                            }
                        }
                        if (report.attachedCount > 0 && report.targetEncounterId != null) {
                            TextButton(
                                onClick = {
                                    val targetEncId = report.targetEncounterId ?: return@TextButton
                                    vm.dismissIngestResult(report)
                                    vm.undoAttach(
                                        ArchiveRepository.AttachToken(
                                            memberId = report.memberId, encounterId = targetEncId, addedDocIds = report.attachedDocIds
                                        )
                                    )
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) { Text("撤销已添加（${report.attachedCount} 份）", maxLines = 1) }
                        }
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (report.added.isNotEmpty()) {
                                OutlinedButton(
                                    onClick = {
                                        vm.dismissIngestResult(report)
                                        vm.enqueueReview(report.added.map { it.first })
                                    },
                                    modifier = Modifier.weight(1f)
                                ) { Text("核对指标", maxLines = 1, style = MaterialTheme.typography.bodySmall) }
                            }
                            if (report.failed.isNotEmpty()) {
                                OutlinedButton(
                                    onClick = {
                                        vm.dismissIngestResult(report)
                                        launchCaptureSource("files", report.memberId, if (targetEncValid) report.targetEncounterId else null)
                                    },
                                    modifier = Modifier.weight(1f)
                                ) { Text("重新选择文件", maxLines = 1, style = MaterialTheme.typography.bodySmall) }
                            }
                        }
                        TextButton(onClick = { vm.dismissIngestResult(report) }, modifier = Modifier.fillMaxWidth()) { Text("完成") }
                    }
                }
                }
            },
            confirmButton = {}
        )
        }
        RootDialogKind.PROMPT_BATCH -> {
            if (promptBatch != null) {
        AlertDialog(
            onDismissRequest = { vm.dismissPendingBatchPrompt() },
            title = { Text("保存给哪位家人？") },
            text = {
                Column(Modifier.heightIn(max = 380.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    val batchIdx = pendingBatches.indexOfFirst { it.id == promptBatch.id }
                    val recvTime = java.text.SimpleDateFormat("HH:mm", java.util.Locale.getDefault()).format(java.util.Date(promptBatch.createdAtMillis))
                    Text(
                        "第 ${(if (batchIdx >= 0) batchIdx + 1 else 1)}/${pendingBatches.size.coerceAtLeast(1)} 批 · $recvTime 收到 · 共 ${promptBatch.fileCount} 份（只影响本批，不改首页家人）",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Spacer(Modifier.height(4.dp))
                    realMembers.forEach { m ->
                        OutlinedButton(
                            onClick = { vm.assignPendingBatchTo(promptBatch.id, m.id) },
                            modifier = Modifier.fillMaxWidth().height(48.dp)
                        ) { Text(m.displayName + (m.birthYear?.let { "（$it）" } ?: ""), style = MaterialTheme.typography.titleSmall) }
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton(onClick = { vm.dismissPendingBatchPrompt() }) { Text("稍后再选") } }
        )
            }
        }
        RootDialogKind.BATCH_LIST -> {
            if (showBatchList && pendingBatches.isNotEmpty() && realMembers.isNotEmpty()) {
        AlertDialog(
            onDismissRequest = { showBatchList = false },
            title = { Text("待处理的分享资料（${pendingBatches.size} 批）") },
            text = {
                Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    pendingBatches.forEachIndexed { idx, batch ->
                        val attempted = vm.wasBatchAutoAttempted(batch.id)
                        val timeStr = java.time.Instant.ofEpochMilli(batch.createdAtMillis).atZone(java.time.ZoneId.systemDefault())
                            .format(java.time.format.DateTimeFormatter.ofPattern("MM-dd HH:mm"))
                        Card(Modifier.fillMaxWidth()) {
                            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text("第 ${idx + 1} 批 · ${batch.fileCount} 份文件 · $timeStr", fontWeight = FontWeight.SemiBold)
                                if (attempted) {
                                    Text("含暂无法读取的文件（已暂停自动重试）", style = MaterialTheme.typography.bodySmall, color = Brand.abnormal)
                                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                        OutlinedButton(onClick = { vm.retryPendingBatch(batch.id) }) { Text("重试") }
                                        TextButton(onClick = {
                                            vm.discardPendingBatchRemainder(batch.id)
                                            if (pendingBatches.size <= 1) showBatchList = false
                                        }) { Text("移除失败件") }
                                    }
                                }
                                if (realMembers.size > 1) {
                                    realMembers.forEach { m ->
                                        OutlinedButton(
                                            onClick = {
                                                vm.assignPendingBatchTo(batch.id, m.id)
                                                if (pendingBatches.size <= 1) showBatchList = false
                                            },
                                            modifier = Modifier.fillMaxWidth()
                                        ) { Text("保存给「${m.displayName}」") }
                                    }
                                }
                            }
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { showBatchList = false }) { Text("稍后处理") } }
        )
            }
        }
        RootDialogKind.WECHAT_GUIDE -> {
        WechatImportGuideDialog(onDismiss = { showWechatGuideInCapture = false })
        }
        RootDialogKind.CAPTURE -> {
        ModalBottomSheet(onDismissRequest = { showCapture = false }) {
            CaptureSheetContent(
                memberName = currentMember?.displayName.orEmpty(),
                memberOptions = members.map { m -> m.id to (m.displayName + if (m.isDemo) "（演示）" else "") },
                onSelectMember = { mid -> vm.selectMember(mid) },
                onScan = {
                    val mid = currentMember?.id
                    showCapture = false
                    if (mid != null) launchCaptureSource("scan", mid, null)
                },
                onPhotos = {
                    val mid = currentMember?.id
                    showCapture = false
                    if (mid != null) launchCaptureSource("photos", mid, null)
                },
                onFiles = {
                    val mid = currentMember?.id
                    showCapture = false
                    if (mid != null) launchCaptureSource("files", mid, null)
                },
                onManualVisit = { showCapture = false; showManualVisit = true },
                onWechatGuide = { showCapture = false; showWechatGuideInCapture = true }
            )
        }
        }
        RootDialogKind.MANUAL_VISIT -> {
        val mid = currentMember?.id
        val formId = rememberSaveable { java.util.UUID.randomUUID().toString() }
        val submission by vm.visitSubmission.collectAsStateWithLifecycle()
        LaunchedEffect(submission.savedId) {
            val id = submission.savedId ?: return@LaunchedEffect
            vm.manualVisitDraft = null
            showManualVisit = false
            tab = 0
            openEncounterDedup(id)
            vm.clearVisitSubmission()
        }
        val hospitalSugs = remember(encounters, mid) {
            encounters.filter { it.memberId == mid }.sortedByDescending { it.createdAt }
                .mapNotNull { it.hospital?.takeIf { h -> h.isNotBlank() } }.distinct().take(8)
        }
        val deptSugs = remember(encounters, mid) {
            encounters.filter { it.memberId == mid }.sortedByDescending { it.createdAt }
                .mapNotNull { it.department?.takeIf { d -> d.isNotBlank() } }.distinct().take(10)
        }
        ManualVisitDialog(
            onDismiss = { vm.clearVisitSubmission(); showManualVisit = false },
            title = "记一次就诊",
            confirmLabel = "保存就诊",
            memberName = currentMember?.displayName,
            hospitalSuggestions = hospitalSugs,
            departmentSuggestions = deptSugs,
            saving = submission.saving || submission.savedId != null,
            asyncError = submission.error,
            draftMemberId = mid,
            externalDraft = vm.manualVisitDraft?.takeIf { it.memberId == mid },
            onDraftChange = { vm.manualVisitDraft = it },
            onDraftClear = { vm.manualVisitDraft = null; vm.clearVisitSubmission() },
            onSave = { d, h, dep, diag, sum, type ->
                vm.submitManualVisit(formId, mid, d, h, dep, diag, sum, type)
            }
        )
        }
        RootDialogKind.MANUAL_OBS -> {
        ManualObservationDialog(vm = vm, encounterId = null, onDismiss = { showManualObs = false }, saveScope = vm.viewModelScope)
        }
        null -> Unit
    }
    }
}

@Composable
private fun CaptureSheetContent(
    memberName: String,
    memberOptions: List<Pair<String, String>>,
    onSelectMember: (String) -> Unit,
    onScan: () -> Unit,
    onPhotos: () -> Unit,
    onFiles: () -> Unit,
    onManualVisit: () -> Unit,
    onWechatGuide: () -> Unit
) {
    var memberMenu by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).navigationBarsPadding().padding(horizontal = 20.dp).padding(bottom = 18.dp)) {
        Text("添加资料", style = MaterialTheme.typography.titleLarge)
        if (memberName.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            Column(Modifier.fillMaxWidth()) {
                OutlinedButton(
                    onClick = { memberMenu = !memberMenu },
                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                    shape = MaterialTheme.shapes.medium
                ) {
                    Text(
                        "保存给：$memberName ▾",
                        style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold,
                        maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                    )
                }
                if (memberMenu) {
                    BackHandler(enabled = true) { memberMenu = false }
                    Surface(
                        shape = MaterialTheme.shapes.medium,
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                        color = MaterialTheme.colorScheme.surface,
                        modifier = Modifier.fillMaxWidth().padding(top = 4.dp)
                    ) {
                        Column(Modifier.fillMaxWidth().heightIn(max = 180.dp).verticalScroll(rememberScrollState())) {
                            memberOptions.forEach { (id, label) ->
                                TextButton(
                                    onClick = { memberMenu = false; onSelectMember(id) },
                                    modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp)
                                ) { Text(label) }
                            }
                        }
                    }
                }
            }
        }
        Spacer(Modifier.height(12.dp))
        Button(onClick = onScan, modifier = Modifier.fillMaxWidth().heightIn(min = 64.dp), shape = MaterialTheme.shapes.large) {
            Column(horizontalAlignment = Alignment.Start, modifier = Modifier.fillMaxWidth()) {
                Text("拍照扫描单据", style = MaterialTheme.typography.titleMedium)
                Text("支持连拍多页", style = MaterialTheme.typography.bodySmall)
            }
        }
        Spacer(Modifier.height(10.dp))
        OutlinedButton(onClick = onManualVisit, modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp), shape = MaterialTheme.shapes.large) {
            Column(horizontalAlignment = Alignment.Start, modifier = Modifier.fillMaxWidth()) {
                Text("记一次就诊", style = MaterialTheme.typography.titleMedium)
                Text("没有单据也能先记一句医嘱或复查安排", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Spacer(Modifier.height(10.dp))
        OutlinedButton(onClick = onPhotos, modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp)) {
            Text("从相册选图", maxLines = 1, modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center)
        }
        Spacer(Modifier.height(8.dp))
        OutlinedButton(onClick = onFiles, modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp)) {
            Text("导入 PDF / 文件", maxLines = 1, modifier = Modifier.fillMaxWidth(), textAlign = TextAlign.Center)
        }
        TextButton(onClick = onWechatGuide, modifier = Modifier.fillMaxWidth()) {
            Text("微信导入指引", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary, maxLines = 1)
        }
    }
}

@Composable
private fun SingleActionViewRow(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .clickable(onClick = onClick)
            .padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(modifier = Modifier.weight(1f)) { content() }
        Icon(
            Icons.AutoMirrored.Filled.KeyboardArrowRight,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(20.dp)
        )
    }
}
