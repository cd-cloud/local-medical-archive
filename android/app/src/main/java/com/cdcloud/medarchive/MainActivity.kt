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

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        incomingReviewIds.value = intent?.getStringArrayListExtra(EXTRA_REVIEW_DOC_IDS)?.toList().orEmpty()
        enableEdgeToEdge()
        setContent {
            MedArchiveTheme {
                val ids by incomingReviewIds
                RootHost(onNewIntentIds = ids)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val ids = intent.getStringArrayListExtra(EXTRA_REVIEW_DOC_IDS)?.toList().orEmpty()
        if (ids.isNotEmpty()) incomingReviewIds.value = ids
    }

    companion object {
        const val EXTRA_REVIEW_DOC_IDS = "review_doc_ids"
        const val EXTRA_IMPORT_PENDING_SHARE = "import_pending_share"
    }
}

private enum class SubPage { NONE, INBOX, SEARCH, ENCOUNTER, INDICATOR_DETAIL, VIEWER, CHECKUP, EXPENSES, CONDITIONS, SETTINGS }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun RootHost(onNewIntentIds: List<String>) {
    val vm: MainViewModel = viewModel()
    val context = LocalContext.current
    val activity = context as FragmentActivity
    val scope = rememberCoroutineScope()

    val members by vm.members.collectAsStateWithLifecycle()
    val seedReady by vm.seedReady.collectAsStateWithLifecycle()
    val lockEnabled by vm.lockManager.lockEnabled.collectAsStateWithLifecycle()
    val isLocked by vm.lockManager.isLocked.collectAsStateWithLifecycle()
    val toast by vm.toastMessage.collectAsStateWithLifecycle()
    val reviewIds by vm.reviewDocIds.collectAsStateWithLifecycle()

    var tab by remember { mutableStateOf(0) } // 0 病历, 1 我的
    var recordsSub by remember { mutableStateOf(0) } // 0 看病, 1 指标
    var subPage by remember { mutableStateOf(SubPage.NONE) }
    var selectedEncounterId by remember { mutableStateOf<String?>(null) }
    var selectedIndicatorId by remember { mutableStateOf<String?>(null) }
    var viewerDocId by remember { mutableStateOf<String?>(null) }
    var showCapture by remember { mutableStateOf(false) }
    var showManualVisit by remember { mutableStateOf(false) }
    var showManualObs by remember { mutableStateOf(false) }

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
            tab = 0
            subPage = SubPage.NONE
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
    val scanLauncher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { res ->
        val paths = res.data?.getStringArrayListExtra(ScanActivity.EXTRA_PAGES)
        if (res.resultCode == android.app.Activity.RESULT_OK && !paths.isNullOrEmpty()) vm.importScannedPages(paths)
    }

    BackHandler(enabled = !isLocked && reviewIds.isEmpty() && (subPage != SubPage.NONE || tab != 0)) {
        when {
            subPage != SubPage.NONE -> subPage = SubPage.NONE
            tab != 0 -> tab = 0
        }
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
                        selected = tab == 0, onClick = { tab = 0; subPage = SubPage.NONE },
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
                        selected = tab == 1, onClick = { tab = 1; subPage = SubPage.NONE },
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
                    onDemo = { vm.loadDemo() }
                )
                else -> when (subPage) {
                    SubPage.INBOX -> InboxScreen(vm = vm, onBack = { subPage = SubPage.NONE })
                    SubPage.SEARCH -> GlobalSearchScreen(
                        vm = vm,
                        onBack = { subPage = SubPage.NONE },
                        onOpenEncounter = { selectedEncounterId = it; subPage = SubPage.ENCOUNTER },
                        onOpenDoc = { viewerDocId = it; subPage = SubPage.VIEWER },
                        onOpenIndicator = { selectedIndicatorId = it; subPage = SubPage.INDICATOR_DETAIL }
                    )
                    SubPage.ENCOUNTER -> EncounterDetailScreen(
                        vm = vm, encounterId = selectedEncounterId,
                        onBack = { subPage = SubPage.NONE },
                        onOpenDoc = { viewerDocId = it; subPage = SubPage.VIEWER },
                        onOpenIndicator = { selectedIndicatorId = it; recordsSub = 1; subPage = SubPage.INDICATOR_DETAIL }
                    )
                    SubPage.VIEWER -> DocumentViewerScreen(vm = vm, docId = viewerDocId, onBack = { subPage = SubPage.ENCOUNTER })
                    SubPage.INDICATOR_DETAIL -> IndicatorTrendScreen(
                        vm = vm, indicatorId = selectedIndicatorId,
                        onBack = { subPage = SubPage.NONE }
                    )
                    SubPage.CHECKUP -> CheckupComparisonScreen(vm = vm, onBack = { subPage = SubPage.NONE })
                    SubPage.EXPENSES -> ExpensesScreen(vm = vm, onBack = { subPage = SubPage.NONE })
                    SubPage.CONDITIONS -> ConditionsScreen(vm = vm, onBack = { subPage = SubPage.NONE }, onOpenEncounter = { selectedEncounterId = it; subPage = SubPage.ENCOUNTER })
                    SubPage.SETTINGS -> SettingsScreen(vm = vm, activity = activity, onBack = { subPage = SubPage.NONE })
                    SubPage.NONE -> if (tab == 0) {
                        Column(Modifier.fillMaxSize()) {
                            TabRow(selectedTabIndex = recordsSub, containerColor = MaterialTheme.colorScheme.surface) {
                                Tab(selected = recordsSub == 0, onClick = { recordsSub = 0 }, text = { Text("看病") })
                                Tab(selected = recordsSub == 1, onClick = { recordsSub = 1 }, text = { Text("指标") })
                            }
                            if (recordsSub == 0) {
                                HomeTimelineScreen(
                                    vm = vm,
                                    onOpenInbox = { subPage = SubPage.INBOX },
                                    onOpenEncounter = { selectedEncounterId = it; subPage = SubPage.ENCOUNTER },
                                    onOpenSearch = { subPage = SubPage.SEARCH },
                                    onAdd = { showCapture = true }
                                )
                            } else {
                                IndicatorsOverviewScreen(
                                    vm = vm,
                                    onOpenIndicator = { selectedIndicatorId = it; subPage = SubPage.INDICATOR_DETAIL },
                                    onManualAdd = { showManualObs = true }
                                )
                            }
                        }
                    } else {
                        MoreScreen(
                            vm = vm,
                            onOpenCheckup = { subPage = SubPage.CHECKUP },
                            onOpenExpenses = { subPage = SubPage.EXPENSES },
                            onOpenConditions = { subPage = SubPage.CONDITIONS },
                            onOpenSettings = { subPage = SubPage.SETTINGS }
                        )
                    }
                }
            }
        }
    }

    if (showCapture) {
        ModalBottomSheet(onDismissRequest = { showCapture = false }) {
            CaptureSheetContent(
                memberName = vm.currentMember.value?.displayName.orEmpty(),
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
