package com.cdcloud.medarchive.ui.screens

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Cancel
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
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
import com.cdcloud.medarchive.data.DocumentEntity
import com.cdcloud.medarchive.ocr.DocumentPipeline
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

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
    var archiveTarget by remember(doc?.id) { mutableStateOf<String>("new") } // "new", "inbox", or encounterId
    var showOriginal by remember(doc?.id) { mutableStateOf(false) }
    var previewBitmap by remember(doc?.id) { mutableStateOf<Bitmap?>(null) }
    var pdfPassword by remember(doc?.id) { mutableStateOf("") }

    LaunchedEffect(doc?.id, doc?.storedFileName, showOriginal) {
        val d = doc ?: return@LaunchedEffect
        if (!showOriginal) return@LaunchedEffect
        val file = vm.repo.originalFile(d)
        if (!file.exists()) return@LaunchedEffect
        previewBitmap = withContext(Dispatchers.IO) {
            if (d.mimeType == "application/pdf") {
                runCatching {
                    android.os.ParcelFileDescriptor.open(file, android.os.ParcelFileDescriptor.MODE_READ_ONLY).use { pfd ->
                        android.graphics.pdf.PdfRenderer(pfd).use { r ->
                            if (r.pageCount == 0) return@use null
                            r.openPage(0).use { page ->
                                val bmp = Bitmap.createBitmap((page.width * 1.5f).toInt().coerceAtLeast(1), (page.height * 1.5f).toInt().coerceAtLeast(1), Bitmap.Config.ARGB_8888)
                                bmp.eraseColor(android.graphics.Color.WHITE)
                                page.render(bmp, null, null, android.graphics.pdf.PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                bmp
                            }
                        }
                    }
                }.getOrNull()
            } else {
                val bytes = file.readBytes()
                DocumentPipeline.decodeDownsampled(bytes, 1400)
            }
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

    Dialog(onDismissRequest = {
        doc?.let { d -> scope.launch { vm.repo.saveDrafts(d.id, candidates) } }
        onClose()
    }, properties = DialogProperties(
        usePlatformDefaultWidth = false,
        securePolicy = if (lockEnabled) androidx.compose.ui.window.SecureFlagPolicy.SecureOn else androidx.compose.ui.window.SecureFlagPolicy.Inherit
    )) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text("核对单据") },
                    navigationIcon = {
                        TextButton(onClick = {
                            doc?.let { d -> scope.launch { vm.repo.saveDrafts(d.id, candidates) } }
                            onClose()
                        }) { Text("关闭") }
                    },
                    actions = {
                        if (doc != null) {
                            TextButton(onClick = { showOriginal = !showOriginal }) {
                                Text(if (showOriginal) "收起原图" else "看原图")
                            }
                            TextButton(onClick = { scope.launch { vm.repo.deleteDocument(doc.id); onClose() } }) {
                                Text("删除", color = Brand.abnormal)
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
                        "new" -> "新建看病" + listOfNotNull(dateCand?.dateString, hospCand?.hospital).takeIf { it.isNotEmpty() }?.let { " · " + it.joinToString(" · ") }.orEmpty()
                        "inbox" -> "留在待整理"
                        else -> memberEncounters.firstOrNull { it.id == archiveTarget }?.let { "并入：${it.encounterDate?.let { d -> ArchiveRepository.formatDate(d) } ?: ""} · ${it.hospital ?: ""}" } ?: "选择看病记录"
                    }
                    Surface(tonalElevation = 4.dp) {
                        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text("保存到", color = MaterialTheme.colorScheme.onSurfaceVariant)
                                Spacer(Modifier.width(8.dp))
                                var showTargetMenu by remember { mutableStateOf(false) }
                                Box {
                                    TextButton(onClick = { showTargetMenu = true }, contentPadding = PaddingValues(horizontal = 4.dp)) {
                                        Text(targetTitle, maxLines = 1)
                                    }
                                    DropdownMenu(expanded = showTargetMenu, onDismissRequest = { showTargetMenu = false }) {
                                        DropdownMenuItem(text = { Text("新建一次看病") }, onClick = { archiveTarget = "new"; showTargetMenu = false })
                                        memberEncounters.take(5).forEach { enc ->
                                            DropdownMenuItem(
                                                text = { Text("${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: ""}") },
                                                onClick = { archiveTarget = enc.id; showTargetMenu = false }
                                            )
                                        }
                                        DropdownMenuItem(text = { Text("先放一边，留在待整理") }, onClick = { archiveTarget = "inbox"; showTargetMenu = false })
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
                                        runCatching {
                                            val err = vm.repo.confirmAll(d.id, candidates)
                                            if (err != null) {
                                                confirmError = err
                                                val badIdx = candidates.indexOfFirst { c ->
                                                    val lo = c.referenceLow
                                                    val hi = c.referenceHigh
                                                    c.kind == CandidateKind.OBSERVATION && lo != null && hi != null && lo > hi
                                                }
                                                if (badIdx >= 0) errorCandidateId = candidates[badIdx].id
                                                return@runCatching
                                            }
                                            if (index < activeIds.size - 1) {
                                                index++
                                                confirmError = null
                                                errorCandidateId = null
                                                editingId = null
                                            } else {
                                                val mid = member?.id ?: return@runCatching
                                                if (archiveTarget != "inbox") {
                                                    val diag = candidates.firstOrNull { it.kind == CandidateKind.CONDITION_LINK }?.name
                                                    vm.repo.organizeDocuments(
                                                        activeIds, mid,
                                                        dateCand?.dateString?.let { ArchiveRepository.parseIsoMillis(it) } ?: System.currentTimeMillis(),
                                                        hospCand?.hospital, diag,
                                                        existingEncounterId = archiveTarget.takeIf { it != "new" }
                                                    )
                                                    vm.toast(if (archiveTarget == "new") "已确认并记为一次看病" else "已并入看病记录")
                                                } else {
                                                    vm.toast("已保存，留在待整理")
                                                }
                                                onClose()
                                            }
                                        }.onFailure {
                                            vm.toast("保存失败：${it.message ?: "请稍后重试"}")
                                        }
                                    }
                                },
                                modifier = Modifier.fillMaxWidth().height(50.dp),
                                shape = MaterialTheme.shapes.large
                            ) {
                                Text(if (index < activeIds.size - 1) "确认本张（还剩 ${activeIds.size - 1 - index} 张）" else "确认并保存")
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
                                    runCatching { vm.repo.mergeDocument(sourceId, targetId) }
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

                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (doc.ocrEngine == "mlkit_chinese_pdf_partial") {
                        item(key = "partial_pdf_notice") {
                            Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.tertiaryContainer)) {
                                Text(
                                    "这份扫描 PDF 页数超过 100 页，目前只识别了前 100 页；后面的页面可点右上角「看原图」对照并手动补录。",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onTertiaryContainer,
                                    modifier = Modifier.padding(12.dp)
                                )
                            }
                        }
                    }
                    if (showOriginal) {
                        item(key = "inline_original") {
                            Card(Modifier.fillMaxWidth()) {
                                Box(Modifier.fillMaxWidth().heightIn(min = 180.dp, max = 320.dp).padding(8.dp), contentAlignment = Alignment.Center) {
                                    previewBitmap?.let { bmp ->
                                        Image(bitmap = bmp.asImageBitmap(), contentDescription = "单据原件", contentScale = ContentScale.Fit, modifier = Modifier.fillMaxSize())
                                    } ?: CircularProgressIndicator()
                                }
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
                                    if (doc.recognitionError != null) {
                                        TextButton(onClick = {
                                            scope.launch {
                                                val updated = vm.repo.addManualCandidate(doc.id, CandidateKind.OBSERVATION)
                                                if (updated != null) {
                                                    candidates = updated
                                                    editingId = updated.lastOrNull()?.id
                                                }
                                            }
                                        }) { Text("查看原件后手动补录") }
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
