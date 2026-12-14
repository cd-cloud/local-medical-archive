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
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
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

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            incomingReviewIds.value = intent?.getStringArrayListExtra(EXTRA_REVIEW_DOC_IDS)?.toList().orEmpty()
            if (intent?.action == Intent.ACTION_VIEW) incomingBackupUri.value = intent.data
        }
        enableEdgeToEdge()
        setContent {
            MedArchiveTheme {
                val ids by incomingReviewIds
                val backupUri by incomingBackupUri
                RootHost(onNewIntentIds = ids, incomingBackupUri = backupUri, onBackupUriHandled = { incomingBackupUri.value = null })
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val ids = intent.getStringArrayListExtra(EXTRA_REVIEW_DOC_IDS)?.toList().orEmpty()
        if (ids.isNotEmpty()) incomingReviewIds.value = ids
        if (intent.action == Intent.ACTION_VIEW && intent.data != null) incomingBackupUri.value = intent.data
    }

    companion object {
        const val EXTRA_REVIEW_DOC_IDS = "review_doc_ids"
        const val EXTRA_IMPORT_PENDING_SHARE = "import_pending_share"
    }
}

private enum class SubPage { INBOX, SEARCH, ALL_FILES, ENCOUNTER, INDICATOR_DETAIL, VIEWER, CHECKUP, EXPENSES, CONDITIONS, SETTINGS }
private data class NavEntry(val page: SubPage, val id: String? = null)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun RootHost(onNewIntentIds: List<String>, incomingBackupUri: Uri? = null, onBackupUriHandled: () -> Unit = {}) {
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

    var tab by remember { mutableStateOf(0) } // 0 病历, 1 我的
    var recordsSub by remember { mutableStateOf(0) } // 0 按次就诊, 1 指标趋势
    var backStack by remember { mutableStateOf<List<NavEntry>>(emptyList()) }
    val currentEntry = backStack.lastOrNull()
    var showCapture by remember { mutableStateOf(false) }
    var showManualVisit by remember { mutableStateOf(false) }
    var showManualObs by remember { mutableStateOf(false) }
    var restoreSourceUri by remember { mutableStateOf<Uri?>(null) }
    var restorePassword by remember { mutableStateOf("") }

    fun navigate(page: SubPage, id: String? = null) {
        backStack = backStack + NavEntry(page, id)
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
        }
        lifecycleOwner.lifecycle.addObserver(obs)
        onDispose { lifecycleOwner.lifecycle.removeObserver(obs) }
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
                        vm = vm, docId = currentEntry?.id, onBack = { navigateBack() }
                    )
                    SubPage.INDICATOR_DETAIL -> IndicatorTrendScreen(
                        vm = vm, indicatorId = currentEntry?.id,
                        onBack = { navigateBack() }
                    )
                    SubPage.CHECKUP -> CheckupComparisonScreen(vm = vm, onBack = { navigateBack() })
                    SubPage.EXPENSES -> ExpensesScreen(vm = vm, onBack = { navigateBack() })
                    SubPage.CONDITIONS -> ConditionsScreen(vm = vm, onBack = { navigateBack() }, onOpenEncounter = { navigate(SubPage.ENCOUNTER, it) })
                    SubPage.SETTINGS -> SettingsScreen(vm = vm, activity = activity, onBack = { navigateBack() })
                    null -> if (tab == 0) {
                        if (recordsSub == 0) {
                            HomeTimelineScreen(
                                vm = vm,
                                recordsSub = recordsSub,
                                onRecordsSubChange = { recordsSub = it },
                                onOpenInbox = { navigate(SubPage.INBOX) },
                                onOpenAllFiles = { navigate(SubPage.ALL_FILES) },
                                onOpenDoc = { navigate(SubPage.VIEWER, it) },
                                onOpenEncounter = { navigate(SubPage.ENCOUNTER, it) },
                                onOpenSearch = { navigate(SubPage.SEARCH) },
                                onReview = { vm.enqueueReview(listOf(it)) },
                                onAdd = { showCapture = true }
                            )
                        } else {
                            Column(Modifier.fillMaxSize()) {
                                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                                    MemberSwitcherMenu(vm = vm, current = currentMember)
                                    Spacer(Modifier.weight(1f))
                                    IconButton(onClick = { navigate(SubPage.SEARCH) }) {
                                        Icon(Icons.Default.Search, contentDescription = "搜索")
                                    }
                                }
                                TabRow(selectedTabIndex = recordsSub) {
                                    Tab(selected = false, onClick = { recordsSub = 0 }, text = { Text("按次就诊") })
                                    Tab(selected = true, onClick = { recordsSub = 1 }, text = { Text("指标趋势") })
                                }
                                IndicatorsOverviewScreen(
                                    vm = vm,
                                    onOpenIndicator = { navigate(SubPage.INDICATOR_DETAIL, it) },
                                    onManualAdd = { showManualObs = true }
                                )
                            }
                        }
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

    val pendingShareNeedsMember by vm.pendingShareNeedsMember.collectAsStateWithLifecycle()
    if (pendingShareNeedsMember && reviewIds.isEmpty()) {
        val realMembers = members.filter { !it.isDemo }
        if (realMembers.isNotEmpty()) {
            AlertDialog(
                onDismissRequest = { vm.pendingShareNeedsMember.value = false },
                title = { Text("保存到哪位家人的档案？") },
                text = {
                    Column {
                        Text("你从其他应用分享了单据，请选择归属：", style = MaterialTheme.typography.bodyMedium)
                        Spacer(Modifier.height(12.dp))
                        realMembers.forEach { m ->
                            TextButton(onClick = {
                                vm.selectMember(m.id)
                                vm.resolvePendingShareTarget(m.id)
                            }, modifier = Modifier.fillMaxWidth()) {
                                Text(m.displayName, modifier = Modifier.fillMaxWidth())
                            }
                        }
                    }
                },
                confirmButton = {},
                dismissButton = {
                    TextButton(onClick = { vm.pendingShareNeedsMember.value = false }) { Text("稍后再选") }
                }
            )
        }
    }

    // 导入明细：新增、已存在、未读入的每份文件都有明确下一步
    val importReport by vm.lastImportReport.collectAsStateWithLifecycle()
    importReport?.let { report ->
        AlertDialog(
            onDismissRequest = { vm.lastImportReport.value = null },
            title = { Text("导入结果") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(report.summaryText, style = MaterialTheme.typography.bodyMedium)
                    if (report.existing.isNotEmpty()) {
                        Text("已存在的原件：", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        report.existing.take(5).forEach { (docId, name) ->
                            TextButton(onClick = {
                                vm.lastImportReport.value = null
                                navigate(SubPage.VIEWER, docId)
                            }, contentPadding = PaddingValues(0.dp)) { Text("打开：$name", maxLines = 1) }
                        }
                    }
                    if (report.failed.isNotEmpty()) {
                        Text("未读入（原件未改动，可重新选择）：", style = MaterialTheme.typography.labelMedium, color = Brand.abnormal)
                        report.failed.take(5).forEach { name ->
                            Text("· $name", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            },
            confirmButton = {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (report.failed.isNotEmpty()) {
                        TextButton(onClick = {
                            vm.lastImportReport.value = null
                            filePicker.launch(arrayOf("application/pdf", "image/*"))
                        }) { Text("重新选择") }
                    }
                    TextButton(onClick = { vm.lastImportReport.value = null }) { Text("完成") }
                }
            },
            dismissButton = if (report.addedIds.isNotEmpty() && reviewIds.isEmpty()) {
                { TextButton(onClick = { vm.lastImportReport.value = null; vm.enqueueReview(report.addedIds) }) { Text("去核对新增") } }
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
