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
import androidx.compose.foundation.clickable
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
import com.cdcloud.medarchive.data.ArchiveRepository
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
    var showCapture by remember { mutableStateOf(false) }
    var showManualVisit by remember { mutableStateOf(false) }
    var showManualObs by remember { mutableStateOf(false) }
    var showBatchList by remember { mutableStateOf(false) }
    val pendingBatches by vm.pendingShareBatches.collectAsStateWithLifecycle()
    val ingestResult by vm.currentIngestResult.collectAsStateWithLifecycle()
    var viewerBatch by remember { mutableStateOf<List<String>>(emptyList()) }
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
    val rootBatchIdsSaver = remember {
        Saver<List<String>?, ArrayList<String>>(
            save = { ids -> arrayListOf(ids?.joinToString("\u001F") ?: "") },
            restore = { saved ->
                val s = saved.firstOrNull().orEmpty()
                if (s.isEmpty()) null else s.split("\u001F").filter { it.isNotEmpty() }.takeIf { it.isNotEmpty() }
            }
        )
    }
    var rootPicker by rememberSaveable(stateSaver = rootPickerSaver) { mutableStateOf<RootPickerRequest?>(null) }
    var rootBatchIds by rememberSaveable(stateSaver = rootBatchIdsSaver) { mutableStateOf<List<String>?>(null) }
    var rootBatchIngestReport by remember { mutableStateOf<com.cdcloud.medarchive.data.IngestBatchResult?>(null) }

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

    // 打开选择器前固化不可变目标请求；启动失败、锁屏或切换归属环境时清除，绝不复用到下一次导入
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
        if (isLocked) attachRequest = null
    }

    // 归属变更 Snackbar（带撤销）：SharedFlow 无重放，旋转后不会重复弹出
    LaunchedEffect(Unit) {
        vm.attachEvents.collect { ev ->
            when (ev) {
                is AttachUiEvent.Snackbar -> {
                    val r = snackbarHostState.showSnackbar(
                        message = ev.message,
                        actionLabel = ev.actionLabel,
                        duration = SnackbarDuration.Long
                    )
                    if (r == SnackbarResult.ActionPerformed && ev.undoToken != null) {
                        vm.undoAttach(ev.undoToken)
                    }
                }
            }
        }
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
                        onOpenDoc = { openViewer(it) },
                        onOpenEncounter = { encId -> navigate(SubPage.ENCOUNTER, encId) }
                    )
                    SubPage.ALL_FILES -> AllFilesScreen(
                        vm = vm, onBack = { navigateBack() },
                        onOpenDoc = { openViewer(it) }
                    )
                    SubPage.SEARCH -> GlobalSearchScreen(
                        vm = vm,
                        onBack = { navigateBack() },
                        onOpenEncounter = { navigate(SubPage.ENCOUNTER, it) },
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
                        onOpenEncounter = { encId -> navigate(SubPage.ENCOUNTER, encId) }
                    )
                    SubPage.INDICATOR_DETAIL -> IndicatorTrendScreen(
                        vm = vm, indicatorId = currentEntry?.id,
                        onBack = { navigateBack() }
                    )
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
                val pickerOpen = rootPicker != null || rootBatchIds != null || showCapture || reviewIds.isNotEmpty()
                LaunchedEffect(successResult, pickerOpen) {
                    if (pickerOpen) return@LaunchedEffect
                    kotlinx.coroutines.delay(15_000)
                    if (vm.currentIngestResult.value === successResult) vm.dismissIngestResult()
                }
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
                                    DocThumbnail(vm.repo, d, size = 46.dp)
                                }
                            }
                            Column(Modifier.weight(1f)) {
                                Text("已保存到${successResult.memberName}的档案", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
                                if (successResult.added.size > 1) {
                                    Text("共 ${successResult.added.size} 份", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                            }
                            IconButton(onClick = { vm.dismissIngestResult(successResult) }) {
                                Icon(Icons.Default.Close, contentDescription = "稍后整理")
                            }
                        }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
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
                                        rootBatchIds = ids
                                        rootBatchIngestReport = successResult
                                    }
                                },
                                modifier = Modifier.weight(1f).height(46.dp)
                            ) {
                                Text(if (unfiledBatch.size > 1) "添加到就诊（${unfiledBatch.size} 份）" else "添加到就诊")
                            }
                            TextButton(onClick = { vm.dismissIngestResult(successResult) }) { Text("稍后整理") }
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
        ReviewDialog(
            vm = vm, docIds = reviewIds, onClose = { vm.dismissReview() },
            onOpenEncounter = { encId -> vm.dismissReview(); navigate(SubPage.ENCOUNTER, encId) }
        )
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
    val issueReport = ingestResult?.takeIf { it.hasIssues && reviewIds.isEmpty() && !isLocked }
    issueReport?.let { report ->
        var showAllItems by remember(report) { mutableStateOf(false) }
        val targetEncValid = report.targetEncounterId?.let { tid -> encounters.any { it.id == tid && it.memberId == report.memberId } } == true
        AlertDialog(
            onDismissRequest = { vm.dismissIngestResult(report) },
            title = { Text("导入结果") },
            text = {
                Column(Modifier.fillMaxWidth()) {
                    Column(Modifier.weight(1f, fill = false).heightIn(max = 320.dp).verticalScroll(androidx.compose.foundation.rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(report.summaryText, style = MaterialTheme.typography.bodyMedium)
                        if (report.targetMissingCount > 0) {
                            Text("目标就诊已变动，相关文件先存到了「待整理」，可重新选择要添加的就诊。", style = MaterialTheme.typography.bodySmall, color = Brand.abnormal)
                        }
                        if (report.attachedCount > 0) {
                            Text("已添加到本次就诊 ${report.attachedCount} 份", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary)
                        }
                        if (report.added.isNotEmpty()) {
                            Text("新保存 ${report.added.size} 份（已在本成员的档案中）", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (report.existing.isNotEmpty()) {
                            Text("本成员已有：", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            report.existing.take(if (showAllItems) Int.MAX_VALUE else 5).forEach { (docId, name) ->
                                val exDoc = documents.firstOrNull { it.id == docId }
                                val displayName = if (exDoc != null && exDoc.title.isNotBlank() && exDoc.title != "新保存的单据") exDoc.title else name
                                val targetEncId = report.targetEncounterId
                                when {
                                    exDoc != null && targetEncId != null && exDoc.encounterId == targetEncId -> {
                                        Row(verticalAlignment = Alignment.CenterVertically) {
                                            Text("· $displayName（已在本次就诊）", style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f), maxLines = 2)
                                            TextButton(onClick = { vm.dismissIngestResult(report); openViewer(docId) }, contentPadding = PaddingValues(horizontal = 4.dp)) { Text("查看") }
                                        }
                                    }
                                    exDoc != null && exDoc.memberId == report.memberId && exDoc.encounterId == null && targetEncId != null && targetEncValid -> {
                                        Column(Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
                                            Text("· $displayName", style = MaterialTheme.typography.bodySmall, maxLines = 2)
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
                                                                    navigate(SubPage.ENCOUNTER, targetEncId)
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
                                        Row(verticalAlignment = Alignment.CenterVertically) {
                                            Column(Modifier.weight(1f)) {
                                                Text("· $displayName", style = MaterialTheme.typography.bodySmall, maxLines = 2)
                                                Text(
                                                    otherEnc?.let { "已在：${encounterDisplayTitle(it)}" } ?: "已在另一次就诊",
                                                    style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2
                                                )
                                            }
                                            TextButton(onClick = { vm.dismissIngestResult(report); openViewer(docId) }, contentPadding = PaddingValues(horizontal = 4.dp)) { Text("查看") }
                                        }
                                    }
                                    else -> {
                                        TextButton(onClick = {
                                            if (currentMember?.id != report.memberId) vm.selectMember(report.memberId)
                                            vm.dismissIngestResult(report)
                                            openViewer(docId)
                                        }, contentPadding = PaddingValues(0.dp)) { Text("打开：$displayName", maxLines = 2) }
                                    }
                                }
                            }
                        }
                        if (report.conflicts.isNotEmpty()) {
                            Text("其他家人档案已有（未重复保存）：", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            report.conflicts.take(if (showAllItems) Int.MAX_VALUE else 5).forEach { item ->
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text("· ${item.fileName}（在「${item.ownerName}」）", style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                                    TextButton(onClick = {
                                        vm.selectMember(item.ownerMemberId)
                                        vm.dismissIngestResult(report)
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

                    Spacer(Modifier.height(12.dp))
                    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        if (report.added.isNotEmpty() && !targetEncValid) {
                            Button(
                                onClick = {
                                    val orderMap = report.added.withIndex().associate { it.value.first to it.index }
                                    val ids = documents.filter { d -> d.id in orderMap.keys && d.encounterId == null }.sortedBy { orderMap[it.id] ?: Int.MAX_VALUE }.map { it.id }
                                    if (ids.isEmpty()) {
                                        vm.dismissIngestResult(report)
                                        vm.toast("新保存的文件均已添加到就诊")
                                    } else if (ids.size == 1) {
                                        rootPicker = RootPickerRequest(java.util.UUID.randomUUID().toString(), report.memberId, ids, ingestToConsume = report, allowPrefill = true)
                                    } else {
                                        rootBatchIds = ids
                                        rootBatchIngestReport = report
                                    }
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) { Text("将已保存的 ${report.added.size} 份添加到就诊", maxLines = 2, textAlign = TextAlign.Center) }
                        }
                        if (report.attachedCount > 0 && report.targetEncounterId != null) {
                            OutlinedButton(
                                onClick = {
                                    val targetEncId = report.targetEncounterId ?: return@OutlinedButton
                                    vm.dismissIngestResult(report)
                                    vm.undoAttach(
                                        ArchiveRepository.AttachToken(
                                            memberId = report.memberId, encounterId = targetEncId, addedDocIds = report.attachedDocIds
                                        )
                                    )
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) { Text("撤销已添加的 ${report.attachedCount} 份") }
                        }
                        if (report.added.isNotEmpty()) {
                            OutlinedButton(
                                onClick = {
                                    if (currentMember?.id != report.memberId) vm.selectMember(report.memberId)
                                    vm.dismissIngestResult(report)
                                    vm.enqueueReview(report.added.map { it.first })
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) { Text("核对指标") }
                        }
                        if (report.failed.isNotEmpty()) {
                            OutlinedButton(
                                onClick = {
                                    vm.dismissIngestResult(report)
                                    launchCaptureSource("files", report.memberId, if (targetEncValid) report.targetEncounterId else null)
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) { Text("重新选择文件") }
                        }
                        TextButton(onClick = { vm.dismissIngestResult(report) }, modifier = Modifier.fillMaxWidth()) { Text("完成") }
                    }
                }
            },
            confirmButton = {}
        )
    }

    rootBatchIds?.let { batchIds ->
        val candDocs = documents.filter { d -> d.id in batchIds && d.encounterId == null }
            .sortedBy { d -> batchIds.indexOf(d.id).let { idx -> if (idx < 0) Int.MAX_VALUE else idx } }
        key(batchIds) {
            BatchAttachConfirmDialog(
                vm = vm, candidates = candDocs,
                onDismiss = { rootBatchIds = null },
                onConfirm = { chosen ->
                    val mid = chosen.firstOrNull()?.let { cid -> documents.firstOrNull { it.id == cid }?.memberId }
                    rootBatchIds = null
                    if (mid != null && chosen.isNotEmpty()) {
                        rootPicker = RootPickerRequest(
                            java.util.UUID.randomUUID().toString(), mid, chosen,
                            ingestToConsume = rootBatchIngestReport?.takeIf { r -> vm.currentIngestResult.value === r },
                            allowPrefill = true
                        )
                    }
                    rootBatchIngestReport = null
                }
            )
        }
    }

    rootPicker?.let { req ->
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
                            navigate(SubPage.ENCOUNTER, res.encounterId)
                        }
                    }
                }
            )
        }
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
