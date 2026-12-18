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
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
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
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.cdcloud.medarchive.capture.ScanActivity
import com.cdcloud.medarchive.ui.*
import com.cdcloud.medarchive.ui.screens.*
import kotlinx.coroutines.launch

class MainActivity : FragmentActivity() {
    private val incomingReviewIds = mutableStateOf<List<String>>(emptyList())
    private val incomingBackupUri = mutableStateOf<Uri?>(null)
    private val incomingPendingShareTick = mutableIntStateOf(0)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            incomingReviewIds.value = intent?.getStringArrayListExtra(EXTRA_REVIEW_DOC_IDS)?.toList().orEmpty()
            if (intent?.action == Intent.ACTION_VIEW) incomingBackupUri.value = intent.data
            if (intent?.getBooleanExtra(EXTRA_IMPORT_PENDING_SHARE, false) == true) incomingPendingShareTick.intValue++
        }
        enableEdgeToEdge()
        setContent {
            MedArchiveTheme {
                val ids by incomingReviewIds
                val backupUri by incomingBackupUri
                val shareTick by incomingPendingShareTick
                RootHost(
                    onNewIntentIds = ids,
                    incomingBackupUri = backupUri,
                    onBackupUriHandled = { incomingBackupUri.value = null },
                    pendingShareTick = shareTick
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

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun RootHost(
    onNewIntentIds: List<String>,
    incomingBackupUri: Uri? = null,
    onBackupUriHandled: () -> Unit = {},
    pendingShareTick: Int = 0
) {
    val vm: MainViewModel = viewModel()
    val context = LocalContext.current
    val activity = context as FragmentActivity
    val scope = rememberCoroutineScope()

    val members by vm.members.collectAsStateWithLifecycle()
    val currentMember by vm.currentMember.collectAsStateWithLifecycle()
    val seedReady by vm.seedReady.collectAsStateWithLifecycle()
    val lockEnabled by vm.lockManager.lockEnabled.collectAsStateWithLifecycle()
    val isLocked by vm.lockManager.isLocked.collectAsStateWithLifecycle()
    val toast by vm.toastMessage.collectAsStateWithLifecycle()
    val reviewIds by vm.reviewDocIds.collectAsStateWithLifecycle()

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
    var showCapture by remember { mutableStateOf(false) }
    var showManualVisit by remember { mutableStateOf(false) }
    var showManualObs by remember { mutableStateOf(false) }
    var showBatchList by remember { mutableStateOf(false) }
    val pendingBatches by vm.pendingShareBatches.collectAsStateWithLifecycle()
    val ingestResult by vm.currentIngestResult.collectAsStateWithLifecycle()
    var viewerBatch by remember { mutableStateOf<List<String>>(emptyList()) }
    var restoreSourceUri by remember { mutableStateOf<Uri?>(null) }
    var restorePassword by remember { mutableStateOf("") }

    fun navigate(page: SubPage, id: String? = null) {
        backStack = backStack + NavEntry(page, id)
    }
    fun openViewer(docId: String, batch: List<String> = emptyList()) {
        viewerBatch = batch
        navigate(SubPage.VIEWER, docId)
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
    LaunchedEffect(toast) {
        toast?.let {
            snackbarHostState.showSnackbar(it)
            vm.consumeToast()
        }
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

    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val obs = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) vm.lockManager.onBackground()
            if (event == Lifecycle.Event.ON_START && !vm.lockManager.isLocked.value) vm.refreshPendingShares()
        }
        lifecycleOwner.lifecycle.addObserver(obs)
        onDispose { lifecycleOwner.lifecycle.removeObserver(obs) }
    }

    LaunchedEffect(isLocked, lockEnabled) {
        if (!(isLocked && lockEnabled)) vm.refreshPendingShares()
    }
    LaunchedEffect(pendingShareTick, isLocked) {
        if (pendingShareTick > 0 && !isLocked) vm.refreshPendingShares(promptNewest = true)
    }

    val photoPicker = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(20)) { uris ->
        if (!uris.isNullOrEmpty()) vm.importUris(uris)
    }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (!uris.isNullOrEmpty()) vm.importUris(uris)
    }
    val restorePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) { restorePassword = ""; restoreSourceUri = uri }
    }
    val scanLauncher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { res ->
        val paths = res.data?.getStringArrayListExtra(ScanActivity.EXTRA_PAGES)
        if (res.resultCode == android.app.Activity.RESULT_OK && !paths.isNullOrEmpty()) vm.importScannedPages(paths)
    }

    // 左上角返回与系统返回统一走来源栈：搜索→原件→回搜索，就诊→原件→回就诊
    BackHandler(enabled = !isLocked && reviewIds.isEmpty() && (backStack.isNotEmpty() || tab != 0)) {
        navigateBack()
    }

    // A-06：锁定状态下整棵业务页面与所有 Dialog / BottomSheet 一律不挂载，只渲染解锁页，杜绝独立窗口泄露病历
    if (isLocked && lockEnabled) {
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
                Button(onClick = {
                    vm.lockManager.authenticate(activity) { ok ->
                        if (!ok) scope.launch { snackbarHostState.showSnackbar("已取消验证") }
                    }
                }) { Text("解锁") }
            }
        }
        return
    }

    Scaffold(
        snackbarHost = { SnackbarHost(snackbarHostState) },
        bottomBar = {
            if (seedReady && members.isNotEmpty() && reviewIds.isEmpty()) {
                NavigationBar(containerColor = MaterialTheme.colorScheme.surface) {
                    NavigationBarItem(
                        selected = tab == 0, onClick = { goHome(0) },
                        icon = { Icon(Icons.Default.Description, contentDescription = null) }, label = { Text("病历") }
                    )
                    NavigationBarItem(
                        selected = false,
                        onClick = { showCapture = true },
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
            when {
                !seedReady -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                members.isEmpty() -> OnboardingScreen(
                    onCreate = { vm.createMember(it) },
                    onDemo = { vm.loadDemo() },
                    onRestoreBackup = { restorePicker.launch(arrayOf("*/*")) }
                )
                else -> when (currentEntry?.page) {
                    SubPage.INBOX -> InboxScreen(
                        vm = vm, onBack = { navigateBack() },
                        onOpenDoc = { navigate(SubPage.VIEWER, it) }
                    )
                    SubPage.ALL_FILES -> AllFilesScreen(
                        vm = vm, onBack = { navigateBack() },
                        onOpenDoc = { navigate(SubPage.VIEWER, it) }
                    )
                    SubPage.SEARCH -> GlobalSearchScreen(
                        vm = vm,
                        onBack = { navigateBack() },
                        onOpenEncounter = { navigate(SubPage.ENCOUNTER, it) },
                        onOpenDoc = { navigate(SubPage.VIEWER, it) },
                        onOpenIndicator = { navigate(SubPage.INDICATOR_DETAIL, it) }
                    )
                    SubPage.ENCOUNTER -> EncounterDetailScreen(
                        vm = vm, encounterId = currentEntry?.id,
                        onBack = { navigateBack() },
                        onOpenDoc = { navigate(SubPage.VIEWER, it) },
                        onOpenIndicator = { navigate(SubPage.INDICATOR_DETAIL, it) }
                    )
                    SubPage.VIEWER -> DocumentViewerScreen(
                        vm = vm, docId = currentEntry?.id, onBack = { navigateBack() },
                        batchIds = viewerBatch,
                        onSelectBatchDoc = { id ->
                            backStack = backStack.dropLast(1) + NavEntry(SubPage.VIEWER, id)
                        }
                    )
                    SubPage.INDICATOR_DETAIL -> IndicatorTrendScreen(
                        vm = vm, indicatorId = currentEntry?.id,
                        onBack = { navigateBack() }
                    )
                    SubPage.CHECKUP -> CheckupComparisonScreen(vm = vm, onBack = { navigateBack() })
                    SubPage.EXPENSES -> ExpensesScreen(vm = vm, onBack = { navigateBack() }, onOpenDoc = { navigate(SubPage.VIEWER, it) })
                    SubPage.CONDITIONS -> ConditionsScreen(vm = vm, onBack = { navigateBack() }, onOpenEncounter = { navigate(SubPage.ENCOUNTER, it) })
                    SubPage.SETTINGS -> SettingsScreen(vm = vm, activity = activity, onBack = { navigateBack() })
                    null -> if (tab == 0) {
                        HomeTimelineScreen(
                            vm = vm,
                            recordsSub = recordsSub,
                            onRecordsSubChange = { recordsSub = it },
                            onOpenInbox = { navigate(SubPage.INBOX) },
                            onOpenAllFiles = { navigate(SubPage.ALL_FILES) },
                            onOpenDoc = { navigate(SubPage.VIEWER, it) },
                            onOpenEncounter = { navigate(SubPage.ENCOUNTER, it) },
                            onOpenSearch = { navigate(SubPage.SEARCH) },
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

            // 全部保存成功时的非阻塞轻提示条：停在底栏上方，可直接点「查看原件」「核对指标」或关闭
            val successResult = ingestResult?.takeIf { !it.hasIssues && it.added.isNotEmpty() }
            if (successResult != null) {
                LaunchedEffect(successResult) {
                    kotlinx.coroutines.delay(12_000)
                    if (vm.currentIngestResult.value === successResult) vm.dismissIngestResult()
                }
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primaryContainer),
                    elevation = CardDefaults.cardElevation(defaultElevation = 4.dp),
                    modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(12.dp)
                ) {
                    Row(Modifier.padding(start = 14.dp, end = 6.dp, top = 6.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(successResult.summaryText, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
                            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                TextButton(onClick = {
                                    if (currentMember?.id != successResult.memberId) vm.selectMember(successResult.memberId)
                                    vm.dismissIngestResult()
                                    successResult.added.firstOrNull()?.let { openViewer(it.first, successResult.added.map { a -> a.first }) }
                                }, contentPadding = PaddingValues(0.dp)) {
                                    Text(if (successResult.added.size > 1) "查看本批 ${successResult.added.size} 份" else "查看原件")
                                }
                                TextButton(onClick = {
                                    if (currentMember?.id != successResult.memberId) vm.selectMember(successResult.memberId)
                                    vm.dismissIngestResult()
                                    vm.enqueueReview(successResult.added.map { it.first })
                                }, contentPadding = PaddingValues(0.dp)) { Text("核对指标") }
                            }
                        }
                        IconButton(onClick = { vm.dismissIngestResult() }) {
                            Icon(Icons.Default.Close, contentDescription = "关闭提示")
                        }
                    }
                }
            }
        }
    }

    if (showCapture) {
        ModalBottomSheet(onDismissRequest = { showCapture = false }) {
            CaptureSheetContent(
                memberName = currentMember?.displayName.orEmpty(),
                onScan = { showCapture = false; scanLauncher.launch(Intent(context, ScanActivity::class.java)) },
                onPhotos = { showCapture = false; photoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                onFiles = { showCapture = false; filePicker.launch(arrayOf("application/pdf", "image/*")) },
                onManualVisit = { showCapture = false; showManualVisit = true }
            )
        }
    }

    if (showManualVisit) {
        ManualVisitDialog(onDismiss = { showManualVisit = false }, onSave = { d, h, dep, diag, sum, type ->
            showManualVisit = false
            vm.saveManualEncounter(d, h, dep, diag, sum, type)
        })
    }

    if (showManualObs) {
        ManualObservationDialog(vm = vm, encounterId = null, onDismiss = { showManualObs = false })
    }

    if (reviewIds.isNotEmpty()) {
        ReviewDialog(vm = vm, docIds = reviewIds, onClose = { vm.dismissReview() })
    }

    // 待分配的分享批次：收到新批次时弹出选择；点过「稍后再选」的批次仍可从首页横幅逐批找回
    val promptBatchId by vm.promptShareBatchId.collectAsStateWithLifecycle()
    val realMembers = members.filter { !it.isDemo }
    val promptBatch = pendingBatches.firstOrNull { it.id == promptBatchId }
    if (promptBatch != null && reviewIds.isEmpty() && realMembers.isNotEmpty()) {
        AlertDialog(
            onDismissRequest = { vm.dismissPendingBatchPrompt() },
            title = { Text("保存到哪位家人的档案？") },
            text = {
                Column {
                    Text("这批分享资料共 ${promptBatch.fileCount} 份，请选择归属（暂不选择也可稍后在首页处理）：", style = MaterialTheme.typography.bodyMedium)
                    Spacer(Modifier.height(12.dp))
                    realMembers.forEach { m ->
                        TextButton(onClick = { vm.assignPendingBatchTo(promptBatch.id, m.id) }, modifier = Modifier.fillMaxWidth()) {
                            Text(m.displayName, modifier = Modifier.fillMaxWidth())
                        }
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton(onClick = { vm.dismissPendingBatchPrompt() }) { Text("稍后再选") } }
        )
    }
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
                            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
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
                                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                        realMembers.forEach { m ->
                                            OutlinedButton(onClick = {
                                                vm.assignPendingBatchTo(batch.id, m.id)
                                                if (pendingBatches.size <= 1) showBatchList = false
                                            }) { Text("给${m.displayName}") }
                                        }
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

    // 有重复、跨家人冲突或读取失败时，展开可滚动明细，超过 5 项支持展开全部
    val issueReport = ingestResult?.takeIf { it.hasIssues && reviewIds.isEmpty() }
    issueReport?.let { report ->
        var showAllItems by remember(report) { mutableStateOf(false) }
        AlertDialog(
            onDismissRequest = { vm.dismissIngestResult() },
            title = { Text("导入结果") },
            text = {
                Column(Modifier.heightIn(max = 420.dp).verticalScroll(androidx.compose.foundation.rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(report.summaryText, style = MaterialTheme.typography.bodyMedium)
                    if (report.added.isNotEmpty()) {
                        Text("新保存 ${report.added.size} 份（已在本成员的「最近保存」中）", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    if (report.existing.isNotEmpty()) {
                        Text("本成员已有：", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        report.existing.take(if (showAllItems) Int.MAX_VALUE else 5).forEach { (docId, name) ->
                            TextButton(onClick = {
                                if (currentMember?.id != report.memberId) vm.selectMember(report.memberId)
                                vm.dismissIngestResult()
                                openViewer(docId)
                            }, contentPadding = PaddingValues(0.dp)) { Text("打开：$name", maxLines = 1) }
                        }
                    }
                    if (report.conflicts.isNotEmpty()) {
                        Text("其他家人档案已有（未重复保存）：", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        report.conflicts.take(if (showAllItems) Int.MAX_VALUE else 5).forEach { item ->
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text("· ${item.fileName}（在「${item.ownerName}」）", style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                                TextButton(onClick = {
                                    vm.selectMember(item.ownerMemberId)
                                    vm.dismissIngestResult()
                                    openViewer(item.existingDocId)
                                }, contentPadding = PaddingValues(0.dp)) { Text("查看") }
                            }
                        }
                    }
                    if (report.failed.isNotEmpty()) {
                        Text("未读入（原文件未改动，可重新选择）：", style = MaterialTheme.typography.labelMedium, color = Brand.abnormal)
                        report.failed.take(if (showAllItems) Int.MAX_VALUE else 5).forEach { name ->
                            Text("· $name", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                    val totalExtra = (report.existing.size + report.conflicts.size + report.failed.size)
                    if (!showAllItems && totalExtra > 5) {
                        TextButton(onClick = { showAllItems = true }, contentPadding = PaddingValues(0.dp)) {
                            Text("展开全部 $totalExtra 项 ›")
                        }
                    }
                }
            },
            confirmButton = {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (report.failed.isNotEmpty()) {
                        TextButton(onClick = {
                            vm.dismissIngestResult()
                            filePicker.launch(arrayOf("application/pdf", "image/*"))
                        }) { Text("重新选择") }
                    }
                    TextButton(onClick = { vm.dismissIngestResult() }) { Text("完成") }
                }
            },
            dismissButton = if (report.added.isNotEmpty()) {
                {
                    TextButton(onClick = {
                        if (currentMember?.id != report.memberId) vm.selectMember(report.memberId)
                        vm.dismissIngestResult()
                        vm.enqueueReview(report.added.map { it.first })
                    }) { Text("核对新增指标") }
                }
            } else null
        )
    }

    restoreSourceUri?.let { uri ->
        AlertDialog(
            onDismissRequest = { restoreSourceUri = null },
            title = { Text("从备份恢复档案") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("将从备份包恢复家人档案与单据，不会覆盖本机已有原件。")
                    OutlinedTextField(
                        value = restorePassword, onValueChange = { restorePassword = it },
                        label = { Text("备份密码（未加密可留空）") }, singleLine = true,
                        visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation()
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    vm.importBackup(uri, restorePassword)
                    restoreSourceUri = null
                }) { Text("开始恢复") }
            },
            dismissButton = { TextButton(onClick = { restoreSourceUri = null }) { Text("取消") } }
        )
    }
}

@Composable
private fun CaptureSheetContent(
    memberName: String,
    onScan: () -> Unit,
    onPhotos: () -> Unit,
    onFiles: () -> Unit,
    onManualVisit: () -> Unit
) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 28.dp)) {
        Text("添加就诊或单据", style = MaterialTheme.typography.titleLarge)
        if (memberName.isNotEmpty()) {
            Text("将保存到「$memberName」的本机档案", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Spacer(Modifier.height(16.dp))
        Button(onClick = onScan, modifier = Modifier.fillMaxWidth().height(64.dp), shape = MaterialTheme.shapes.large) {
            Column(horizontalAlignment = Alignment.Start, modifier = Modifier.fillMaxWidth()) {
                Text("拍照扫描单据", style = MaterialTheme.typography.titleMedium)
                Text("支持连拍多页", style = MaterialTheme.typography.bodySmall)
            }
        }
        Spacer(Modifier.height(12.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            OutlinedButton(onClick = onPhotos, modifier = Modifier.weight(1f).height(50.dp)) { Text("从相册选图") }
            OutlinedButton(onClick = onFiles, modifier = Modifier.weight(1f).height(50.dp)) { Text("导入 PDF / 文件") }
        }
        Spacer(Modifier.height(12.dp))
        TextButton(onClick = onManualVisit, modifier = Modifier.fillMaxWidth()) { Text("记一次看病（没有单据也能记）") }
        Text(
            "也可在微信里点「用其他应用打开」直接导入",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.fillMaxWidth(),
            textAlign = TextAlign.Center
        )
    }
}
