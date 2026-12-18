package com.cdcloud.medarchive.ui.screens

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.DocumentKind
import com.cdcloud.medarchive.core.model.ParsedCandidate
import com.cdcloud.medarchive.core.parser.ObservationAbnormality
import com.cdcloud.medarchive.data.ArchiveRepository
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReviewDialog(vm: MainViewModel, docIds: List<String>, onClose: () -> Unit) {
    val documents by vm.documents.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val listState = rememberLazyListState()

    var activeIds by remember(docIds) { mutableStateOf(docIds) }
    var index by remember(docIds) { mutableIntStateOf(0) }
    val doc = documents.firstOrNull { it.id == activeIds.getOrNull(index) }
    var candidates by remember(doc?.id, doc?.candidatesJson) { mutableStateOf(doc?.let { vm.repo.decodeCandidates(it) } ?: emptyList()) }
    var editingId by remember(doc?.id) { mutableStateOf<String?>(null) }
    var confirmError by remember(doc?.id) { mutableStateOf<String?>(null) }
    var errorCandidateId by remember(doc?.id) { mutableStateOf<String?>(null) }
    var showManualMenu by remember { mutableStateOf(false) }
    // 多份文件或识别未完成的单据默认留在待整理，绝不默认并成同一次看病或建空看病；单份识别完成时默认新建看病
    var archiveTarget by remember(doc?.id) { mutableStateOf(if (docIds.size > 1 || doc?.isReady != true) "inbox" else "new") }
    var newVisitType by remember(doc?.id) { mutableStateOf("outpatient") }
    var showViewer by remember(doc?.id) { mutableStateOf(false) }
    var showMoreMenu by remember { mutableStateOf(false) }
    var showDeleteConfirm by remember { mutableStateOf(false) }
    var showEncounterSearch by remember { mutableStateOf(false) }
    var pdfPassword by remember(doc?.id) { mutableStateOf("") }

    fun advanceOrClose() {
        if (index < activeIds.size - 1) {
            index++
            confirmError = null
            errorCandidateId = null
            editingId = null
        } else {
            onClose()
        }
    }

    val memberEncounters = remember(encounters, member) { encounters.filter { it.memberId == member?.id } }

    LaunchedEffect(editingId, candidates) {
        val id = editingId ?: return@LaunchedEffect
        val pos = candidates.indexOfFirst { it.id == id }
        if (pos >= 0) {
            delay(120)
            runCatching { listState.animateScrollToItem(minOf(pos + 1, listState.layoutInfo.totalItemsCount - 1).coerceAtLeast(0)) }
        }
    }

    // A-06：切后台触发锁屏前先把当前未确认草稿落盘，解锁后可无损恢复核对进度。
    // 锁屏会立即卸载本 Dialog，因此草稿保存必须挂在 appScope 上，避免随 rememberCoroutineScope 一起被取消。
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

    fun saveDraftsAndClose() {
        val d = doc
        val snapshot = candidates
        if (d != null && d.isReady && snapshot.isNotEmpty()) {
            (appContext as com.cdcloud.medarchive.MedArchiveApp).appScope.launch(Dispatchers.IO) {
                runCatching { vm.repo.saveDrafts(d.id, snapshot) }
            }
        }
        onClose()
    }

    Dialog(onDismissRequest = { saveDraftsAndClose() }, properties = DialogProperties(
        usePlatformDefaultWidth = false,
        securePolicy = if (lockEnabled) androidx.compose.ui.window.SecureFlagPolicy.SecureOn else androidx.compose.ui.window.SecureFlagPolicy.Inherit
    )) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text("核对单据") },
                    navigationIcon = {
                        TextButton(onClick = { saveDraftsAndClose() }) { Text("完成") }
                    },
                    actions = {
                        if (doc != null) {
                            TextButton(onClick = { showViewer = true }) { Text("看原件") }
                            Box {
                                IconButton(onClick = { showMoreMenu = true }) {
                                    Icon(Icons.Default.MoreVert, contentDescription = "更多")
                                }
                                DropdownMenu(expanded = showMoreMenu, onDismissRequest = { showMoreMenu = false }) {
                                    DropdownMenuItem(text = { Text("重新识别文字") }, onClick = {
                                        showMoreMenu = false
                                        vm.retryRecognition(doc.id)
                                    })
                                    DropdownMenuItem(text = { Text("忽略本张识别内容（保留原件）") }, onClick = {
                                        showMoreMenu = false
                                        val d = doc
                                        scope.launch {
                                            for (idx in candidates.indices) {
                                                if (idx !in d.confirmedIndices && idx !in d.rejectedIndices) {
                                                    vm.repo.setCandidateIgnored(d.id, idx, true, candidates)
                                                }
                                            }
                                            advanceOrClose()
                                        }
                                    })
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
                if (doc != null) {
                    val dateCand = candidates.firstOrNull { it.kind == CandidateKind.DATE && candidates.indexOf(it) !in doc.rejectedIndices }
                    val hospCand = candidates.firstOrNull { it.kind == CandidateKind.HOSPITAL && candidates.indexOf(it) !in doc.rejectedIndices }
                    val targetTitle = when (archiveTarget) {
                        "new" -> "记为新看病 · ${dateCand?.dateString ?: "日期待补"}" + (hospCand?.hospital?.let { " · $it" } ?: "")
                        "inbox" -> "留在待整理（稍后再归类）"
                        else -> memberEncounters.firstOrNull { it.id == archiveTarget }?.let { "并入：${it.encounterDate?.let { d -> ArchiveRepository.formatDate(d) } ?: "未定"} · ${it.hospital ?: ""}" } ?: "选择看病记录"
                    }
                    Surface(tonalElevation = 4.dp) {
                        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text("本张去向", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                Spacer(Modifier.width(8.dp))
                                var showTargetMenu by remember { mutableStateOf(false) }
                                Box(Modifier.weight(1f)) {
                                    TextButton(onClick = { showTargetMenu = true }, contentPadding = PaddingValues(horizontal = 4.dp)) {
                                        Text(targetTitle, maxLines = 1, style = MaterialTheme.typography.bodyMedium)
                                    }
                                    DropdownMenu(expanded = showTargetMenu, onDismissRequest = { showTargetMenu = false }) {
                                        DropdownMenuItem(text = { Text("留在待整理（稍后再归类）") }, onClick = { archiveTarget = "inbox"; showTargetMenu = false })
                                        DropdownMenuItem(text = { Text("记为一次新看病") }, onClick = { archiveTarget = "new"; showTargetMenu = false })
                                        memberEncounters.take(5).forEach { enc ->
                                            DropdownMenuItem(
                                                text = { Text("${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: ""}") },
                                                onClick = { archiveTarget = enc.id; showTargetMenu = false }
                                            )
                                        }
                                        DropdownMenuItem(text = { Text("查找更早的就诊…") }, onClick = { showTargetMenu = false; showEncounterSearch = true })
                                    }
                                }
                            }
                            if (archiveTarget == "new") {
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Text("类型", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    listOf("outpatient" to "门诊", "emergency" to "急诊", "inpatient" to "住院", "checkup" to "体检").forEach { (raw, label) ->
                                        FilterChip(
                                            selected = newVisitType == raw,
                                            onClick = { newVisitType = raw },
                                            label = { Text(label, style = MaterialTheme.typography.labelSmall) },
                                            modifier = Modifier.height(32.dp)
                                        )
                                    }
                                }
                            }
                            confirmError?.let { err ->
                                TextButton(onClick = { errorCandidateId?.let { editingId = it } }, contentPadding = PaddingValues(0.dp)) {
                                    Text(err, color = Brand.abnormal, style = MaterialTheme.typography.bodySmall)
                                }
                            }
                            Button(
                                onClick = {
                                    val d = doc
                                    scope.launch {
                                        confirmError = null
                                        com.cdcloud.medarchive.ui.runCancellableCatching {
                                            val err = vm.repo.confirmAll(d.id, candidates)
                                            if (err != null) {
                                                confirmError = err
                                                val badIdx = candidates.indexOfFirst { c ->
                                                    val lo = c.referenceLow
                                                    val hi = c.referenceHigh
                                                    c.kind == CandidateKind.OBSERVATION && lo != null && hi != null && lo > hi
                                                }
                                                if (badIdx >= 0) errorCandidateId = candidates[badIdx].id
                                            } else {
                                                // 逐份生效：每张按自己的选择独立归档，不再由最后一张决定整批去向
                                                val mid = member?.id
                                                if (mid != null) {
                                                    when (archiveTarget) {
                                                        "inbox" -> vm.toast("已保存到「${member?.displayName ?: "当前成员"}」的待整理")
                                                        "new" -> {
                                                            val diag = candidates.firstOrNull { it.kind == CandidateKind.CONDITION_LINK && candidates.indexOf(it) !in d.rejectedIndices }?.name
                                                            vm.repo.organizeDocuments(
                                                                listOf(d.id), mid,
                                                                dateCand?.dateString?.let { ArchiveRepository.parseIsoMillis(it) },
                                                                hospCand?.hospital, diag,
                                                                existingEncounterId = null,
                                                                encounterType = newVisitType
                                                            )
                                                            vm.toast("已确认并记为一次看病")
                                                        }
                                                        else -> {
                                                            vm.repo.organizeDocuments(
                                                                listOf(d.id), mid, null, null, null,
                                                                existingEncounterId = archiveTarget
                                                            )
                                                            vm.toast("已并入看病记录")
                                                        }
                                                    }
                                                    advanceOrClose()
                                                }
                                            }
                                        }.onFailure {
                                            vm.toast("保存失败：${it.message ?: "请稍后重试"}")
                                        }
                                    }
                                },
                                modifier = Modifier.fillMaxWidth().height(50.dp),
                                shape = MaterialTheme.shapes.large
                            ) {
                                val remaining = activeIds.size - 1 - index
                                Text(when {
                                    archiveTarget == "inbox" -> if (remaining > 0) "确认本张指标，下一张（$remaining）" else "确认指标（留在待整理）"
                                    archiveTarget == "new" -> if (remaining > 0) "记为新看病，下一张（$remaining）" else "确认并记为一次看病"
                                    else -> if (remaining > 0) "并入就诊，下一张（$remaining）" else "确认并并入这次看病"
                                })
                            }
                        }
                    }
                }
            }
        ) { padding ->
            if (doc == null) {
                Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                return@Scaffold
            }
            Column(Modifier.fillMaxSize().padding(padding)) {
                if (activeIds.size > 1) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("第 ${index + 1} / ${activeIds.size} 张", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
                        Spacer(Modifier.width(12.dp))
                        LinearProgressIndicator(progress = { (index + 1).toFloat() / activeIds.size }, modifier = Modifier.weight(1f))
                        if (index > 0) {
                            TextButton(onClick = {
                                val sourceId = activeIds[index]
                                val targetId = activeIds[index - 1]
                                scope.launch {
                                    com.cdcloud.medarchive.ui.runCancellableCatching { vm.repo.mergeDocument(sourceId, targetId) }
                                        .onSuccess { merged ->
                                            if (merged != null) {
                                                // 被合并的 sourceId 已从库中删除，必须同步移出核对队列，否则下一张会卡在加载页
                                                activeIds = activeIds.toMutableList().apply { removeAt(index) }
                                                index = (index - 1).coerceAtLeast(0)
                                                candidates = vm.repo.decodeCandidates(merged)
                                                editingId = null
                                                vm.toast("已与上一张合并为同一份单据")
                                            } else {
                                                vm.toast("合并失败：单据不存在")
                                            }
                                        }
                                        .onFailure { vm.toast("合并失败：${it.message ?: "文件无法读取"}") }
                                }
                            }) { Text("与上一张合并", style = MaterialTheme.typography.labelMedium) }
                        }
                    }
                }
                val confirmed = doc.confirmedIndices.toSet()
                val rejected = doc.rejectedIndices.toSet()
                val visible = candidates.indices.filter { it !in rejected }
                val keyOrder = listOf(CandidateKind.DOCUMENT_TYPE, CandidateKind.DATE, CandidateKind.HOSPITAL, CandidateKind.EXPENSE)
                val prioritized = visible.sortedWith(compareBy({ idx ->
                    val c = candidates[idx]
                    val k = keyOrder.indexOf(c.kind)
                    when {
                        k >= 0 -> k
                        c.kind == CandidateKind.OBSERVATION && ObservationAbnormality.isAbnormal(c.valueNumeric, c.valueText, c.referenceLow, c.referenceHigh, c.flag) -> 4
                        c.provider == "manual_add" -> 5
                        else -> 6
                    }
                }, { it }))

                val batchContexts = remember(documents, activeIds) {
                    val byId = documents.associateBy { it.id }
                    activeIds.map { id ->
                        val d = byId[id]
                        (d?.documentDate?.let { ArchiveRepository.formatDate(it) }) to d?.hospital
                    }
                }
                val spansMultipleContexts = remember(batchContexts) {
                    com.cdcloud.medarchive.core.flow.ProductFlowHelpers.distinctContextGroups(batchContexts) > 1
                }

                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    item(key = "saved_reassurance") {
                        Text(
                            "原件已保存到「${member?.displayName ?: "当前成员"}」，随时可点「完成」退出；核对只影响指标和看病归类。",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    if (spansMultipleContexts && activeIds.size > 1) {
                        item(key = "multi_context_hint") {
                            Card(colors = CardDefaults.cardColors(containerColor = Brand.primarySoft)) {
                                Text(
                                    "这批单据包含不同日期或医院，每张可分别选择去向，不会自动并成同一次看病。",
                                    style = MaterialTheme.typography.bodySmall,
                                    modifier = Modifier.padding(12.dp)
                                )
                            }
                        }
                    }
                    if (doc.ocrEngine == "mlkit_chinese_pdf_partial") {
                        item(key = "partial_pdf_notice") {
                            Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.tertiaryContainer)) {
                                Text(
                                    "这份扫描 PDF 页数超过 100 页，目前只识别了前 100 页；后面的页面可点右上角「看原件」翻页对照并手动补录。",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onTertiaryContainer,
                                    modifier = Modifier.padding(12.dp)
                                )
                            }
                        }
                    }
                    if (!doc.isReady) {
                        item {
                            Card(Modifier.fillMaxWidth()) {
                                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        if (doc.recognitionError == null) CircularProgressIndicator(modifier = Modifier.size(20.dp))
                                        if (doc.recognitionError == null) Spacer(Modifier.width(12.dp))
                                        Text(
                                            when (doc.recognitionError) {
                                                "PDF_ENCRYPTED" -> "这是一份加密 PDF，输入打开密码即可在本机解锁识别"
                                                null -> "正在本机识别第 ${index + 1} 张单据…"
                                                else -> doc.recognitionError ?: "识别未完成"
                                            },
                                            style = MaterialTheme.typography.bodyMedium
                                        )
                                    }
                                    if (doc.recognitionError == "PDF_ENCRYPTED") {
                                        OutlinedTextField(
                                            value = pdfPassword, onValueChange = { pdfPassword = it },
                                            label = { Text("PDF 打开密码") },
                                            visualTransformation = PasswordVisualTransformation(),
                                            singleLine = true, modifier = Modifier.fillMaxWidth()
                                        )
                                        Button(
                                            onClick = { if (pdfPassword.isNotEmpty()) vm.unlockPdf(doc.id, pdfPassword) },
                                            enabled = pdfPassword.isNotEmpty(), modifier = Modifier.fillMaxWidth()
                                        ) { Text("解锁并识别 PDF") }
                                    }
                                    if (doc.recognitionError != null && doc.recognitionError != "PDF_ENCRYPTED") {
                                        Text("原件已安全保存，可点右上角「看原件」随时查看。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                            OutlinedButton(onClick = { vm.retryRecognition(doc.id) }) { Text("重新识别") }
                                            TextButton(onClick = {
                                                scope.launch {
                                                    val updated = vm.repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION)
                                                    if (updated != null) {
                                                        candidates = updated
                                                        editingId = updated.lastOrNull()?.id
                                                    }
                                                }
                                            }) { Text("手动补录") }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    items(prioritized, key = { candidates[it].id }) { idx ->
                        val cand = candidates[idx]
                        CandidateCard(
                            candidate = cand,
                            isConfirmed = idx in confirmed,
                            isEditing = editingId == cand.id,
                            onToggle = {
                                val dId = doc.id
                                if (editingId == cand.id) {
                                    scope.launch { vm.repo.saveDrafts(dId, candidates) }
                                    editingId = null
                                } else {
                                    editingId = cand.id
                                }
                            },
                            onChange = { updated ->
                                candidates = candidates.toMutableList().also { it[idx] = updated }
                            },
                            onIgnore = {
                                val dId = doc.id
                                editingId = null
                                scope.launch { vm.repo.setCandidateIgnored(dId, idx, true, candidates) }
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
                                        scope.launch {
                                            val updated = vm.repo.addManualCandidate(doc.id, kind)
                                            if (updated != null) {
                                                candidates = updated
                                                editingId = updated.lastOrNull()?.id
                                            }
                                        }
                                    })
                                }
                            }
                        }
                    }
                    if (rejected.isNotEmpty()) {
                        item {
                            Text("已忽略 ${rejected.size} 项", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 8.dp))
                        }
                        items(rejected.sorted(), key = { "rej_$it" }) { idx ->
                            if (idx in candidates.indices) {
                                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                    Text(candidates[idx].name ?: candidates[idx].kind.name, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
                                    TextButton(onClick = { scope.launch { vm.repo.setCandidateIgnored(doc.id, idx, false, candidates) } }) { Text("恢复") }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if (showViewer && doc != null) {
        DocumentViewerDialog(vm = vm, docId = doc.id, onClose = { showViewer = false })
    }

    if (showDeleteConfirm && doc != null) {
        val d = doc
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            title = { Text("删除这份原件？") },
            text = {
                Text("将从「${member?.displayName ?: "当前成员"}」的档案中永久删除 ${d.originalFilename}（${d.title}），删除后无法恢复。\n\n如果只是不需要识别出的文字，可选择「更多 → 忽略本张识别内容」，原件会继续保留。")
            },
            confirmButton = {
                TextButton(onClick = {
                    showDeleteConfirm = false
                    scope.launch {
                        vm.repo.deleteDocument(d.id)
                        val remaining = activeIds.filterNot { it == d.id }
                        if (remaining.isEmpty()) {
                            onClose()
                        } else {
                            activeIds = remaining
                            index = index.coerceAtMost(remaining.size - 1)
                        }
                    }
                }) { Text("删除原件", color = Brand.abnormal) }
            },
            dismissButton = { TextButton(onClick = { showDeleteConfirm = false }) { Text("取消") } }
        )
    }

    if (showEncounterSearch) {
        var encQuery by remember { mutableStateOf("") }
        val filteredEnc = remember(memberEncounters, encQuery) {
            val q = encQuery.trim()
            if (q.isEmpty()) memberEncounters else memberEncounters.filter { e ->
                e.hospital?.contains(q, true) == true || e.department?.contains(q, true) == true ||
                    e.diagnosisText?.contains(q, true) == true ||
                    e.encounterDate?.let { ArchiveRepository.formatDate(it).contains(q) } == true
            }
        }
        AlertDialog(
            onDismissRequest = { showEncounterSearch = false },
            title = { Text("选择就诊记录") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = encQuery, onValueChange = { encQuery = it },
                        label = { Text("搜日期、医院、科室或诊断") }, singleLine = true, modifier = Modifier.fillMaxWidth()
                    )
                    LazyColumn(Modifier.heightIn(max = 360.dp)) {
                        items(filteredEnc, key = { it.id }) { enc ->
                            TextButton(onClick = {
                                archiveTarget = enc.id
                                showEncounterSearch = false
                            }, modifier = Modifier.fillMaxWidth()) {
                                Text(
                                    "${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定日期"} · ${enc.hospital ?: "未知医院"}${enc.department?.let { " · $it" } ?: ""}",
                                    modifier = Modifier.fillMaxWidth()
                                )
                            }
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { showEncounterSearch = false }) { Text("取消") } }
        )
    }
}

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
        CandidateKind.DOCUMENT_TYPE -> DocumentKind.fromRaw(candidate.documentType)?.label ?: "未知类型"
        CandidateKind.DATE -> candidate.dateString.orEmpty()
        CandidateKind.HOSPITAL -> candidate.hospital.orEmpty()
        CandidateKind.OBSERVATION -> "${candidate.name ?: "点击填写"}  ${candidate.valueText ?: candidate.valueNumeric?.toString().orEmpty()} ${candidate.unit.orEmpty()}${candidate.flag?.let { " $it" } ?: ""}"
        CandidateKind.EXPENSE -> "总费用 ¥${candidate.amountYuan ?: "?"}"
        CandidateKind.CONDITION_LINK -> candidate.name.orEmpty()
        CandidateKind.MEDICATION -> listOfNotNull(candidate.name, candidate.dosage, candidate.frequency).filter { it.isNotBlank() }.joinToString(" · ").ifEmpty { "点击填写" }
        CandidateKind.ACTION_ITEM, CandidateKind.UNKNOWN -> (candidate.snippet ?: candidate.name).orEmpty()
    }

    Card(modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = { if (!isConfirmed) onToggle() }, contentPadding = PaddingValues(0.dp), modifier = Modifier.weight(1f)) {
                    Badge(containerColor = Brand.primarySoft, contentColor = MaterialTheme.colorScheme.primary) { Text(label) }
                    Spacer(Modifier.width(8.dp))
                    Text(
                        summary.ifEmpty { "点击填写" },
                        fontWeight = FontWeight.SemiBold,
                        color = if (isAbnormal) Brand.abnormal else MaterialTheme.colorScheme.onSurface
                    )
                }
                if (isConfirmed) {
                    Icon(Icons.Default.CheckCircle, contentDescription = "已确认", tint = androidx.compose.ui.graphics.Color(0xFF43A047))
                } else {
                    IconButton(onClick = onIgnore, modifier = Modifier.size(36.dp)) {
                        Icon(Icons.Default.Cancel, contentDescription = "忽略此项", tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            if (!isConfirmed && isEditing) {
                HorizontalDivider(Modifier.padding(vertical = 8.dp))
                when (candidate.kind) {
                    CandidateKind.DOCUMENT_TYPE -> {
                        var expanded by remember { mutableStateOf(false) }
                        Box {
                            OutlinedButton(onClick = { expanded = true }) { Text(DocumentKind.fromRaw(candidate.documentType)?.label ?: "选择类型") }
                            DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
                                DocumentKind.entries.forEach { k ->
                                    DropdownMenuItem(text = { Text(k.label) }, onClick = { expanded = false; onChange(candidate.copy(documentType = k.raw)) })
                                }
                            }
                        }
                    }
                    CandidateKind.DATE -> EditField("单据日期（YYYY-MM-DD）", candidate.dateString.orEmpty()) { onChange(candidate.copy(dateString = it)) }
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
                            Box(Modifier.weight(1f)) { EditField("参考下限", candidate.referenceLow?.toString().orEmpty(), true) { onChange(candidate.copy(referenceLow = it.toDoubleOrNull())) } }
                            Box(Modifier.weight(1f)) { EditField("参考上限", candidate.referenceHigh?.toString().orEmpty(), true) { onChange(candidate.copy(referenceHigh = it.toDoubleOrNull())) } }
                        }
                    }
                    CandidateKind.EXPENSE -> {
                        EditField("总费用（元）", candidate.amountYuan.orEmpty(), true) { onChange(candidate.copy(amountYuan = it)) }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f)) { EditField("自付（可选）", candidate.selfPayYuan.orEmpty(), true) { onChange(candidate.copy(selfPayYuan = it)) } }
                            Box(Modifier.weight(1f)) { EditField("医保（可选）", candidate.insurancePaidYuan.orEmpty(), true) { onChange(candidate.copy(insurancePaidYuan = it)) } }
                        }
                    }
                    CandidateKind.CONDITION_LINK -> EditField("疾病名称", candidate.name.orEmpty()) { onChange(candidate.copy(name = it)) }
                    CandidateKind.MEDICATION -> {
                        EditField("药品名称", candidate.name.orEmpty()) { onChange(candidate.copy(name = it)) }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f)) { EditField("每次剂量", candidate.dosage.orEmpty()) { onChange(candidate.copy(dosage = it)) } }
                            Box(Modifier.weight(1f)) { EditField("频次与用法", candidate.frequency.orEmpty()) { onChange(candidate.copy(frequency = it)) } }
                        }
                    }
                    CandidateKind.ACTION_ITEM, CandidateKind.UNKNOWN ->
                        EditField("内容", (candidate.snippet ?: candidate.name).orEmpty()) { onChange(candidate.copy(snippet = it)) }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    TextButton(onClick = onIgnore) { Text(if (candidate.provider == "manual_add") "取消添加" else "忽略此项") }
                    TextButton(onClick = onToggle) { Text("收起") }
                }
            }
        }
    }
}

@Composable
private fun EditField(label: String, value: String, decimal: Boolean = false, onValue: (String) -> Unit) {
    OutlinedTextField(
        value = value,
        onValueChange = onValue,
        label = { Text(label, style = MaterialTheme.typography.bodySmall) },
        singleLine = true,
        keyboardOptions = if (decimal) KeyboardOptions(keyboardType = KeyboardType.Decimal) else KeyboardOptions.Default,
        modifier = Modifier.fillMaxWidth().padding(vertical = 3.dp)
    )
}
