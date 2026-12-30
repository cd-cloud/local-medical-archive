package com.cdcloud.medarchive.ui.screens

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Edit
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.*
import com.cdcloud.medarchive.ui.AppAlertDialog as AlertDialog
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.launch
import com.cdcloud.medarchive.core.backup.CalendarDates
import com.cdcloud.medarchive.core.model.DocumentKind
import com.cdcloud.medarchive.core.model.EncounterPrefill
import com.cdcloud.medarchive.core.parser.MoneyParser
import com.cdcloud.medarchive.core.parser.ObservationAbnormality
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.LocalSuppressPageDialogs
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EncounterDetailScreen(
    vm: MainViewModel, encounterId: String?, onBack: () -> Unit,
    onOpenDoc: (String) -> Unit, onOpenIndicator: (String) -> Unit,
    attachMenuTick: Int = 0,
    scrollToDocId: String? = null,
    onScrollHandled: () -> Unit = {},
    onLaunchCapture: (source: String, memberId: String, encounterId: String) -> Unit = { _, _, _ -> }
) {
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val members by vm.members.collectAsStateWithLifecycle()
    val docs by vm.documents.collectAsStateWithLifecycle()
    val observations by vm.observations.collectAsStateWithLifecycle()
    val medications by vm.medications.collectAsStateWithLifecycle()
    val expenses by vm.expenses.collectAsStateWithLifecycle()
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    var showAddObs by remember { mutableStateOf(false) }
    var showEditEnc by remember { mutableStateOf(false) }
    var showDeleteEnc by remember { mutableStateOf(false) }
    var encMoreMenu by remember { mutableStateOf(false) }
    var shareSelectMode by rememberSaveable(encounterId) { mutableStateOf(false) }
    var shareSelectedIds by rememberSaveable(encounterId) { mutableStateOf<ArrayList<String>>(arrayListOf()) }
    var showSharePreview by remember { mutableStateOf(false) }
    var editingObs by remember { mutableStateOf<ObservationEntity?>(null) }
    var editingMed by remember { mutableStateOf<MedicationEntity?>(null) }
    var editingExp by remember { mutableStateOf<ExpenseEntity?>(null) }
    val listState = androidx.compose.foundation.lazy.rememberLazyListState()

    val enc = encounters.firstOrNull { it.id == encounterId }
    if (enc == null) {
        if (!initialDataLoaded) {
            Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                ListRowSkeleton(showThumbnail = false, itemHeight = 96.dp)
                repeat(3) { ListRowSkeleton(thumbnailSize = 56.dp, itemHeight = 88.dp) }
            }
        } else {
        Column(Modifier.fillMaxSize().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Spacer(Modifier.weight(1f))
            Text("这次就诊记录已不存在", style = MaterialTheme.typography.titleSmall)
            Text("原单据一般已退回待整理，可在「待整理」或「最近保存」中找回。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Button(onClick = onBack) { Text("返回") }
            Spacer(Modifier.weight(1f))
        }
        }
        return
    }
    val memberName = members.firstOrNull { it.id == enc.memberId }?.displayName ?: "当前成员"
    var showAttachMenu by rememberSaveable(enc.id) { mutableStateOf(false) }
    var scopeScrollDoc by remember(enc.id) { mutableStateOf<String?>(null) }
    var docToMoveOut by remember(enc.id) { mutableStateOf<DocumentEntity?>(null) }
    var editingMetaDoc by remember(enc.id) { mutableStateOf<DocumentEntity?>(null) }
    var reassignDoc by remember(enc.id) { mutableStateOf<DocumentEntity?>(null) }
    var lastHandledTick by rememberSaveable(enc.id) { mutableIntStateOf(attachMenuTick) }
    LaunchedEffect(attachMenuTick) {
        if (attachMenuTick != lastHandledTick) {
            lastHandledTick = attachMenuTick
            showAttachMenu = true
        }
    }

    val encDocs = docs.filter { it.encounterId == enc.id }.sortedByDescending { it.createdAt }
    val reviewDoneMap = remember(encDocs) {
        encDocs.associate { it.id to (vm.repo.isReviewComplete(it) && (it.confirmedIndices.isNotEmpty() || vm.repo.decodeCandidates(it).isEmpty())) }
    }
    val reviewableEncIds = remember(encDocs, reviewDoneMap, enc.memberId) {
        encDocs.filter { it.memberId == enc.memberId && it.isReady && reviewDoneMap[it.id] != true }.map { it.id }
    }
    BackHandler(enabled = shareSelectMode) {
        shareSelectMode = false
        shareSelectedIds = arrayListOf()
    }
    val encObs = observations.filter { it.encounterId == enc.id }
    val encMeds = medications.filter { it.encounterId == enc.id }
    val encExps = expenses.filter { it.encounterId == enc.id }
    val indById = indicators.associateBy { it.id }

    LaunchedEffect(scrollToDocId, scopeScrollDoc, encDocs) {
        val target = scrollToDocId ?: scopeScrollDoc ?: return@LaunchedEffect
        val idx = encDocs.indexOfFirst { it.id == target }
        if (idx >= 0) {
            runCatching { listState.animateScrollToItem(2 + idx) }
            scopeScrollDoc = null
            if (scrollToDocId != null) onScrollHandled()
        }
    }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text(enc.hospital?.takeIf { it.isNotBlank() } ?: encounterKindLabel(enc.encounterType), maxLines = 1, overflow = TextOverflow.Ellipsis) },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } },
            actions = {
                TextButton(onClick = { showAddObs = true }) { Text("记指标", maxLines = 1) }
                TextButton(onClick = { showEditEnc = true }) { Text("编辑", maxLines = 1) }
                Box {
                    IconButton(onClick = { encMoreMenu = true }) {
                        Icon(Icons.Default.MoreVert, contentDescription = "就诊更多操作")
                    }
                    DropdownMenu(expanded = encMoreMenu, onDismissRequest = { encMoreMenu = false }) {
                        DropdownMenuItem(
                            text = { Text("删除这次就诊（保留文件）", color = Brand.abnormal) },
                            onClick = { encMoreMenu = false; showDeleteEnc = true }
                        )
                    }
                }
            }
        )
        LazyColumn(
            state = listState,
            modifier = Modifier.weight(1f).fillMaxWidth(),
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            item(key = "enc_info") {
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text("档案：$memberName", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text(listOfNotNull(enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定日期", enc.hospital, enc.department).filterNotNull().filter { it.isNotBlank() }.joinToString(" · "),
                            style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurface)
                        if (!enc.diagnosisText.isNullOrBlank()) {
                            Text(enc.diagnosisText.replace(";", " · ").replace("；", " · "), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        }
                        if (!enc.summaryText.isNullOrBlank()) {
                            Text(enc.summaryText, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            item(key = "files_header") {
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text("本次就诊的文件（${encDocs.size}）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                        if (!shareSelectMode && encDocs.isNotEmpty()) {
                            TextButton(onClick = { shareSelectMode = true; shareSelectedIds = arrayListOf() }, contentPadding = PaddingValues(horizontal = 6.dp)) {
                                Text("选择分享", maxLines = 1, style = MaterialTheme.typography.bodyMedium)
                            }
                        }
                        TextButton(onClick = { showAttachMenu = true }, contentPadding = PaddingValues(horizontal = 6.dp), enabled = !shareSelectMode) {
                            Text("＋ 添加文件", maxLines = 1, style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                    if (!shareSelectMode && reviewableEncIds.isNotEmpty()) {
                        FilledTonalButton(
                            onClick = { vm.enqueueReview(reviewableEncIds, originEncounterId = enc.id) },
                            modifier = Modifier.fillMaxWidth().heightIn(min = 46.dp),
                            shape = RoundedCornerShape(12.dp)
                        ) {
                            Text("核对剩余 ${reviewableEncIds.size} 份", style = MaterialTheme.typography.titleSmall)
                        }
                    }
                    if (encDocs.isEmpty() && initialDataLoaded) {
                        Text("暂无文件", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            items(encDocs, key = { "file_${it.id}" }) { doc ->
                val reviewDone = reviewDoneMap[doc.id] == true
                val shareChecked = doc.id in shareSelectedIds
                val candCount = remember(doc.id, doc.candidatesJson) { vm.repo.decodeCandidates(doc).size }
                val statusLine = when {
                    !doc.isReady && doc.recognitionError == null -> "识别中…可先查看原件"
                    !doc.isReady && doc.recognitionError == "PDF_ENCRYPTED" -> "加密 PDF · 可解锁"
                    !doc.isReady -> "未识别出文字 · 原件可查看"
                    candCount == 0 -> "已存原件（无提取指标）"
                    !reviewDone -> "指标待核对"
                    else -> null
                }
                val statusWarn = doc.isReady && !reviewDone && candCount > 0 || (doc.recognitionError != null && doc.recognitionError != "PDF_ENCRYPTED")
                val contextMismatch = (doc.documentDate != null && enc.encounterDate != null && doc.documentDate != enc.encounterDate) ||
                    (!doc.hospital.isNullOrBlank() && !enc.hospital.isNullOrBlank() && doc.hospital!!.trim() != enc.hospital!!.trim())
                Card(onClick = {
                    if (shareSelectMode) {
                        shareSelectedIds = ArrayList(if (shareChecked) shareSelectedIds - doc.id else shareSelectedIds + doc.id)
                    } else onOpenDoc(doc.id)
                }, modifier = Modifier.fillMaxWidth()) {
                    Row(
                        Modifier.fillMaxWidth().padding(12.dp),
                        verticalAlignment = Alignment.Top,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        if (shareSelectMode) {
                            Checkbox(checked = shareChecked, onCheckedChange = {
                                shareSelectedIds = ArrayList(if (shareChecked) shareSelectedIds - doc.id else shareSelectedIds + doc.id)
                            }, modifier = Modifier.padding(top = 2.dp))
                        }
                        DocThumbnail(vm.repo, doc, size = 56.dp)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(doc.title.ifBlank { doc.originalFilename }, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            if (statusLine != null) {
                                Text(
                                    statusLine, style = MaterialTheme.typography.bodySmall,
                                    color = if (statusWarn) Brand.abnormal else MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            if (contextMismatch) {
                                Text("与本次就诊的日期或医院不同，请留意是否放错", style = MaterialTheme.typography.labelSmall, color = Brand.abnormal)
                                Text(
                                    listOfNotNull(
                                        doc.documentDate?.let { ArchiveRepository.formatDate(it) } ?: "报告日期待补",
                                        doc.hospital?.takeIf { h -> h.isNotBlank() }
                                    ).joinToString(" · "),
                                    style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            if (!shareSelectMode) {
                                DocumentKindBadge(doc = doc, onPick = { vm.setDocumentKind(doc.id, it) })
                            }
                        }
                        if (!shareSelectMode) {
                            var menuOpen by remember { mutableStateOf(false) }
                            Box {
                                IconButton(onClick = { menuOpen = true }) {
                                    Icon(Icons.Default.MoreVert, contentDescription = "文件更多操作")
                                }
                                DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                                    DropdownMenuItem(text = { Text("查看原件") }, onClick = {
                                        menuOpen = false
                                        onOpenDoc(doc.id)
                                    })
                                    DropdownMenuItem(text = { Text("修改名称/信息…") }, onClick = {
                                        menuOpen = false
                                        editingMetaDoc = doc
                                    })
                                    DropdownMenuItem(text = { Text(if (doc.recognitionError == "PDF_ENCRYPTED") "解锁 PDF" else if (reviewDone) "查看核对" else "核对指标") }, onClick = {
                                        menuOpen = false
                                        vm.enqueueReview(listOf(doc.id), originEncounterId = enc.id)
                                    })
                                    DropdownMenuItem(text = { Text("转给其他家人…") }, onClick = {
                                        menuOpen = false
                                        reassignDoc = doc
                                    })
                                    DropdownMenuItem(text = { Text("从本次就诊移出") }, onClick = {
                                        menuOpen = false
                                        docToMoveOut = doc
                                    })
                                }
                            }
                        }
                    }
                }
            }
            if (encObs.isNotEmpty()) {
                item(key = "obs_header") { Text("检验指标(${encObs.size})", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold) }
                items(encObs, key = { "obs_${it.id}" }) { obs ->
                    val ind = indById[obs.indicatorId]
                    val flag = ObservationAbnormality.flag(obs.valueNumeric, obs.valueText, obs.referenceLow, obs.referenceHigh)
                    val v = obs.valueText ?: obs.valueNumeric?.toString().orEmpty()
                    Card(onClick = { editingObs = obs }, modifier = Modifier.fillMaxWidth()) {
                        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 12.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text(ind?.canonicalName ?: "指标", color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface, modifier = Modifier.weight(1f))
                            Text("$v ${obs.unit.orEmpty()}${flag?.let { " $it" } ?: ""}", fontWeight = FontWeight.SemiBold, color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
                        }
                    }
                }
            }
            if (encMeds.isNotEmpty()) {
                item(key = "med_header") { Text("用药(${encMeds.size})", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold) }
                items(encMeds, key = { "med_${it.id}" }) { med ->
                    Card(onClick = { editingMed = med }, modifier = Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(12.dp)) {
                            Text(med.drugName, fontWeight = FontWeight.SemiBold)
                            Text(listOfNotNull(med.dosage, med.frequency, med.durationText).joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            if (encExps.isNotEmpty()) {
                item(key = "exp_header") { Text("费用(${encExps.size})", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold) }
                items(encExps, key = { "exp_${it.id}" }) { exp ->
                    Card(onClick = { editingExp = exp }, modifier = Modifier.fillMaxWidth()) {
                        Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text("总额 ${MoneyParser.formatYuan(exp.totalAmountCents)}", fontWeight = FontWeight.SemiBold)
                                Text("自付 ${MoneyParser.formatYuan(exp.selfPayAmountCents)}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
                        }
                    }
                }
            }
        }
        var showBatchMoveOut by remember(enc.id) { mutableStateOf(false) }
        if (shareSelectMode) {
            val validSel = shareSelectedIds.filter { id -> encDocs.any { it.id == id } }
            ShareSelectionBottomBar(
                selectedCount = validSel.size,
                allSelected = validSel.size == encDocs.size && encDocs.isNotEmpty(),
                onSelectAll = {
                    shareSelectedIds = if (validSel.size == encDocs.size) arrayListOf() else ArrayList(encDocs.map { it.id })
                },
                onShare = { showSharePreview = true },
                onExit = { shareSelectMode = false; shareSelectedIds = arrayListOf() },
                extraActionLabel = "移出到待整理",
                onExtraAction = { if (validSel.isNotEmpty()) showBatchMoveOut = true }
            )
        }
        if (showBatchMoveOut) {
            val selIds = shareSelectedIds.filter { id -> encDocs.any { it.id == id } }
            AlertDialog(
                onDismissRequest = { showBatchMoveOut = false },
                title = { Text("移出选中的 ${selIds.size} 份文件？") },
                text = { Text("原件不会删除，会退回「待整理」；已确认的指标内容也会保留。") },
                confirmButton = {
                    TextButton(onClick = {
                        showBatchMoveOut = false
                        shareSelectMode = false
                        shareSelectedIds = arrayListOf()
                        vm.moveOutFromEncounter(enc.memberId, enc.id, selIds)
                    }) { Text("移出到待整理") }
                },
                dismissButton = { TextButton(onClick = { showBatchMoveOut = false }) { Text("取消") } }
            )
        }
        editingMetaDoc?.let { target ->
            val fresh = docs.firstOrNull { it.id == target.id } ?: target
            DocumentMetaEditDialog(vm = vm, doc = fresh, onDismiss = { editingMetaDoc = null })
        }
        reassignDoc?.let { target ->
            val fresh = docs.firstOrNull { it.id == target.id } ?: target
            ReassignMemberDialog(vm = vm, doc = fresh, onDismiss = { reassignDoc = null })
        }
    }
    if (showSharePreview) {
        val selectedDocs = encDocs.filter { it.id in shareSelectedIds }
        if (selectedDocs.isNotEmpty()) {
            SharePreviewDialog(
                vm = vm, memberName = memberName, docs = selectedDocs,
                onDismiss = { showSharePreview = false }
            )
        } else {
            LaunchedEffect(Unit) { showSharePreview = false }
        }
    }
    if (showAttachMenu) {
        AttachToVisitMenuDialog(
            vm = vm, encounter = enc, memberName = memberName,
            onDismiss = { showAttachMenu = false },
            onLaunchSource = { source, mid, eid ->
                showAttachMenu = false
                onLaunchCapture(source, mid, eid)
            },
            onAttached = { res ->
                if (res.addedDocIds.isNotEmpty()) {
                    scopeScrollDoc = res.addedDocIds.first()
                }
            }
        )
    }
    docToMoveOut?.let { targetDoc ->
        AlertDialog(
            onDismissRequest = { docToMoveOut = null },
            title = { Text("从本次就诊移出？") },
            text = { Text("原件不会删除，会退回「待整理」；已确认的指标内容也会保留。") },
            confirmButton = {
                TextButton(onClick = {
                    val d = targetDoc
                    docToMoveOut = null
                    vm.moveOutFromEncounter(enc.memberId, enc.id, listOf(d.id))
                }) { Text("移出到待整理") }
            },
            dismissButton = { TextButton(onClick = { docToMoveOut = null }) { Text("取消") } }
        )
    }
    if (showAddObs) ManualObservationDialog(vm = vm, encounterId = enc.id, onDismiss = { showAddObs = false })
    if (showEditEnc) {
        ManualVisitDialog(
            onDismiss = { showEditEnc = false },
            onSave = { date, h, dep, diag, sum, type ->
                vm.updateEncounter(enc.id, date, h, dep, type, diag, sum)
                showEditEnc = false
            },
            initial = enc
        )
    }
    if (showDeleteEnc) {
        AlertDialog(
            onDismissRequest = { showDeleteEnc = false },
            title = { Text("删除这次就诊？") },
            text = { Text("只会删除这次就诊记录：关联的 ${encDocs.size} 份原始单据会退回「待整理」，指标、用药和费用数据保留。不会删除病历照片。") },
            confirmButton = {
                TextButton(onClick = {
                    showDeleteEnc = false
                    vm.deleteEncounterKeepingData(enc.id)
                    onBack()
                }) { Text("删除这次就诊", color = Brand.abnormal) }
            },
            dismissButton = { TextButton(onClick = { showDeleteEnc = false }) { Text("取消") } }
        )
    }
    editingObs?.let { obs -> ObservationEditDialog(vm, obs, indById[obs.indicatorId]?.canonicalName ?: "指标", onDismiss = { editingObs = null }) }
    editingMed?.let { med -> MedicationEditDialog(vm, med, onDismiss = { editingMed = null }) }
    editingExp?.let { exp -> ExpenseEditDialog(vm, exp, onDismiss = { editingExp = null }, onOpenDoc = onOpenDoc) }
}

@Composable
fun DocumentKindBadge(doc: DocumentEntity, onPick: (DocumentKind?) -> Unit) {
    var showPicker by remember { mutableStateOf(false) }
    val kind = DocumentKind.fromRaw(doc.documentType)
    FilterChip(
        selected = false,
        onClick = { showPicker = true },
        label = { Text(kind?.label ?: "未分类", style = MaterialTheme.typography.labelMedium, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        trailingIcon = { Icon(Icons.Default.ArrowDropDown, contentDescription = null, modifier = Modifier.size(16.dp)) },
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        colors = FilterChipDefaults.filterChipColors(
            containerColor = Color.Transparent,
            labelColor = MaterialTheme.colorScheme.onSurfaceVariant,
            iconColor = MaterialTheme.colorScheme.onSurfaceVariant
        ),
        modifier = Modifier.heightIn(min = 32.dp)
    )
    if (showPicker) {
        DocumentKindPickerDialog(
            current = kind,
            onPick = { onPick(it) },
            onDismiss = { showPicker = false }
        )
    }
}

private val inboxTimeFormat = java.time.format.DateTimeFormatter.ofPattern("HH:mm")

private fun inboxLocalDate(millis: Long): java.time.LocalDate =
    java.time.Instant.ofEpochMilli(millis).atZone(java.time.ZoneId.systemDefault()).toLocalDate()

/** 待整理卡片上的可读添加时间：今天/昨天/月日 + HH:mm */
internal fun formatInboxAddedTime(millis: Long, today: java.time.LocalDate = java.time.LocalDate.now()): String {
    val day = inboxLocalDate(millis)
    val hm = java.time.Instant.ofEpochMilli(millis).atZone(java.time.ZoneId.systemDefault()).format(inboxTimeFormat)
    return when {
        day == today -> "今天 $hm 添加"
        day == today.minusDays(1) -> "昨天 $hm 添加"
        day.year == today.year -> "${day.monthValue}月${day.dayOfMonth}日 $hm 添加"
        else -> "${day.year}-${"%02d".format(day.monthValue)}-${"%02d".format(day.dayOfMonth)} $hm 添加"
    }
}

/** 待整理按添加日期分组的小标题（带该组份数） */
internal fun formatInboxDayGroupTitle(millis: Long, count: Int, today: java.time.LocalDate = java.time.LocalDate.now()): String {
    val day = inboxLocalDate(millis)
    val label = when {
        day == today -> "今天添加"
        day == today.minusDays(1) -> "昨天添加"
        day.year == today.year -> "${day.monthValue}月${day.dayOfMonth}日添加"
        else -> "${day.year}年${day.monthValue}月${day.dayOfMonth}日添加"
    }
    return "$label · $count 份"
}

internal fun inboxMetaText(title: String, knownKindLabel: String?, statusText: String?): String? {
    val kindPart = knownKindLabel?.takeIf { it.isNotBlank() && !title.contains(it) }
    val st = statusText?.takeIf { it.isNotBlank() }
    return listOfNotNull(kindPart, st).takeIf { it.isNotEmpty() }?.joinToString(" · ")
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun InboxScreen(vm: MainViewModel, onBack: () -> Unit, onOpenDoc: (String) -> Unit, onOpenEncounter: (String) -> Unit = {}) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val docs by vm.documents.collectAsStateWithLifecycle()
    val inboxQuery by vm.inboxQuery.collectAsStateWithLifecycle()
    val groupByReportDate by vm.inboxGroupByReportDate.collectAsStateWithLifecycle()
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()

    val inbox = remember(docs, member?.id) {
        docs.filter { it.memberId == member?.id && it.encounterId == null }.sortedByDescending { it.createdAt }
    }
    val detailCandidateKinds = setOf(
        com.cdcloud.medarchive.core.model.CandidateKind.OBSERVATION,
        com.cdcloud.medarchive.core.model.CandidateKind.MEDICATION,
        com.cdcloud.medarchive.core.model.CandidateKind.EXPENSE,
        com.cdcloud.medarchive.core.model.CandidateKind.CONDITION_LINK
    )
    val reviewedById = remember(inbox) {
        inbox.associate { doc ->
            val cands = vm.repo.decodeCandidates(doc)
            val confirmedDetail = doc.confirmedIndices.any { idx -> idx in cands.indices && cands[idx].kind in detailCandidateKinds }
            doc.id to (vm.repo.isReviewComplete(doc) && confirmedDetail)
        }
    }

    val visibleByQuery = remember(inbox, inboxQuery) {
        inbox.filter { d ->
            com.cdcloud.medarchive.core.flow.InboxQueryHelper.matches(
                inboxQuery, d.title, d.hospital, d.ocrText, d.originalFilename,
                DocumentKind.fromRaw(d.documentType)?.label, d.documentDate?.let { ArchiveRepository.formatDate(it) }
            )
        }
    }
    val visibleReviewableIds = remember(visibleByQuery, reviewedById) {
        visibleByQuery.filter { it.isReady && reviewedById[it.id] != true }.map { it.id }
    }

    var selectionMode by rememberSaveable { mutableStateOf(false) }
    var selectedIds by rememberSaveable { mutableStateOf<ArrayList<String>>(arrayListOf()) }
    var attachDocIds by rememberSaveable { mutableStateOf<ArrayList<String>?>(null) }
    var viewingSelectedOnly by rememberSaveable { mutableStateOf(false) }

    var prevInboxMemberId by rememberSaveable { mutableStateOf<String?>(member?.id) }
    LaunchedEffect(member?.id) {
        val mid = member?.id
        if (prevInboxMemberId != null && prevInboxMemberId != mid) {
            selectionMode = false
            selectedIds = arrayListOf()
            attachDocIds = null
            viewingSelectedOnly = false
        }
        prevInboxMemberId = mid
    }

    fun exitSelection() {
        selectionMode = false
        selectedIds = arrayListOf()
        viewingSelectedOnly = false
    }

    val inboxIdSet = remember(inbox) { inbox.map { it.id }.toSet() }
    val effectiveSelected = remember(selectedIds, inboxIdSet) { selectedIds.filter { it in inboxIdSet }.toSet() }
    // 全部已选（不受当前搜索词过滤影响）：「添加所选」与「核对所选」共享同一组选中 ID
    val selectedInbox = remember(inbox, effectiveSelected) { inbox.filter { it.id in effectiveSelected } }
    val visibleInbox = if (selectionMode && viewingSelectedOnly) selectedInbox else visibleByQuery
    val visibleIdSet = remember(visibleInbox) { visibleInbox.map { it.id }.toSet() }
    val allVisibleSelected = visibleInbox.isNotEmpty() && visibleInbox.all { it.id in effectiveSelected }
    val outsideSelectedCount = if (selectionMode && !viewingSelectedOnly) {
        (selectedInbox.size - visibleInbox.count { it.id in effectiveSelected }).coerceAtLeast(0)
    } else 0
    val hasSearchFilter = inboxQuery.isNotBlank()

    LaunchedEffect(selectionMode, selectedInbox.isEmpty(), viewingSelectedOnly) {
        if ((!selectionMode || selectedInbox.isEmpty()) && viewingSelectedOnly) viewingSelectedOnly = false
    }

    BackHandler(enabled = selectionMode) {
        if (viewingSelectedOnly) viewingSelectedOnly = false else exitSelection()
    }

    val listState = androidx.compose.foundation.lazy.rememberLazyListState(
        initialFirstVisibleItemIndex = vm.inboxScrollIndex,
        initialFirstVisibleItemScrollOffset = vm.inboxScrollOffset
    )
    var skipFirstViewModeScroll by remember { mutableStateOf(true) }
    LaunchedEffect(viewingSelectedOnly) {
        if (skipFirstViewModeScroll) skipFirstViewModeScroll = false
        else listState.scrollToItem(0)
    }
    DisposableEffect(Unit) {
        onDispose {
            vm.inboxScrollIndex = listState.firstVisibleItemIndex
            vm.inboxScrollOffset = listState.firstVisibleItemScrollOffset
        }
    }

    data class GroupBlock(val key: String, val title: String, val docs: List<DocumentEntity>)
    val groups = remember(visibleInbox, groupByReportDate) {
        if (!groupByReportDate) {
            visibleInbox.groupBy { inboxLocalDate(it.createdAt) }.entries.map { (day, list) ->
                GroupBlock("add_$day", formatInboxDayGroupTitle(list.first().createdAt, list.size), list)
            }
        } else {
            visibleInbox.groupBy { d -> d.documentDate to d.hospital?.trim()?.takeIf { h -> h.isNotBlank() } }
                .entries.sortedWith(compareByDescending<Map.Entry<Pair<Long?, String?>, List<DocumentEntity>>> { it.key.first ?: Long.MIN_VALUE }.thenBy { it.key.second.orEmpty() })
                .map { (k, list) ->
                    val datePart = k.first?.let { ArchiveRepository.formatDate(it) } ?: "报告日期待补"
                    val hospPart = k.second ?: "医院待补"
                    GroupBlock("rep_${k.first}_${k.second}", "$datePart · $hospPart（${list.size}）", list)
                }
        }
    }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = {
                Text(
                    when {
                        selectionMode && viewingSelectedOnly -> "查看已选（${selectedInbox.size}）"
                        else -> "${member?.displayName ?: "当前家人"} · 待整理"
                    },
                    maxLines = 1, overflow = TextOverflow.Ellipsis
                )
            },
            navigationIcon = {
                IconButton(onClick = {
                    when {
                        selectionMode && viewingSelectedOnly -> viewingSelectedOnly = false
                        selectionMode -> exitSelection()
                        else -> onBack()
                    }
                }) {
                    Icon(
                        Icons.AutoMirrored.Filled.ArrowBack,
                        contentDescription = when {
                            selectionMode && viewingSelectedOnly -> "返回筛选列表"
                            selectionMode -> "退出批量选择"
                            else -> "返回"
                        }
                    )
                }
            },
            actions = {
                if (inbox.isNotEmpty() || selectionMode) {
                    TextButton(onClick = {
                        if (selectionMode) exitSelection() else { selectionMode = true; viewingSelectedOnly = false }
                    }) {
                        Text(if (selectionMode) "取消" else "选择", maxLines = 1)
                    }
                }
            }
        )

        Column(Modifier.weight(1f).fillMaxWidth()) {
            val focusManager = androidx.compose.ui.platform.LocalFocusManager.current
            if (inbox.isNotEmpty()) {
                if (selectionMode && viewingSelectedOnly) {
                    Surface(color = Brand.primarySoft, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                        Row(Modifier.padding(start = 12.dp, end = 6.dp, top = 2.dp, bottom = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text("正在查看全部已选（原搜索词已保留）", style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f), maxLines = 1)
                            TextButton(onClick = { viewingSelectedOnly = false }, contentPadding = PaddingValues(horizontal = 6.dp)) {
                                Text("返回筛选结果", style = MaterialTheme.typography.bodySmall)
                            }
                        }
                    }
                } else {
                    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(top = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        OutlinedTextField(
                            value = inboxQuery, onValueChange = { vm.inboxQuery.value = it },
                            placeholder = { Text("搜文件名、医院或识别文字") },
                            leadingIcon = { Icon(Icons.Default.Search, contentDescription = null, modifier = Modifier.size(20.dp)) },
                            trailingIcon = {
                                if (inboxQuery.isNotEmpty()) IconButton(onClick = { vm.inboxQuery.value = "" }) {
                                    Icon(Icons.Default.Close, contentDescription = "清除搜索")
                                }
                            },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                            keyboardActions = KeyboardActions(onSearch = { focusManager.clearFocus() }),
                            modifier = Modifier.fillMaxWidth()
                        )
                        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                            SegmentedButton(
                                selected = !groupByReportDate, onClick = { vm.inboxGroupByReportDate.value = false; focusManager.clearFocus() },
                                shape = SegmentedButtonDefaults.itemShape(index = 0, count = 2), icon = {}
                            ) { Text("按添加时间", style = MaterialTheme.typography.bodySmall) }
                            SegmentedButton(
                                selected = groupByReportDate, onClick = { vm.inboxGroupByReportDate.value = true; focusManager.clearFocus() },
                                shape = SegmentedButtonDefaults.itemShape(index = 1, count = 2), icon = {}
                            ) { Text("按报告日期", style = MaterialTheme.typography.bodySmall) }
                        }
                    }
                }
            }

            LazyColumn(
                state = listState,
                modifier = Modifier.weight(1f).fillMaxWidth().then(if (!selectionMode) Modifier.navigationBarsPadding() else Modifier),
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (!initialDataLoaded) {
                    items(count = 4, key = { "inbox_skeleton_$it" }) {
                        ListRowSkeleton(thumbnailSize = 52.dp, trailingSlot = false, footerSlot = !selectionMode, itemHeight = if (selectionMode) 76.dp else 116.dp)
                    }
                } else if (inbox.isEmpty()) {
                    item(key = "empty_inbox") {
                        Text("没有待整理的单据", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                } else if (visibleInbox.isEmpty()) {
                    item(key = "no_match_inbox") {
                        Text("没有匹配的待整理文件，可换个关键词", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                } else {
                    if (outsideSelectedCount > 0) {
                        item(key = "outside_selected_banner") {
                            Surface(onClick = { viewingSelectedOnly = true }, shape = RoundedCornerShape(10.dp), color = Brand.primarySoft, modifier = Modifier.fillMaxWidth()) {
                                Row(Modifier.fillMaxWidth().padding(start = 12.dp, end = 10.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        "已选 ${selectedInbox.size} 份，其中 ${outsideSelectedCount} 份不在当前结果",
                                        style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f)
                                    )
                                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
                                }
                            }
                        }
                    }
                    if (!selectionMode) {
                        item(key = "inbox_review_entry") {
                            OutlinedButton(
                                onClick = {
                                    if (visibleReviewableIds.isNotEmpty()) {
                                        vm.enqueueReview(visibleReviewableIds, originEncounterId = null, attachCandidateIds = visibleReviewableIds)
                                    }
                                },
                                enabled = visibleReviewableIds.isNotEmpty(),
                                modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                                shape = RoundedCornerShape(12.dp)
                            ) {
                                Text(
                                    if (hasSearchFilter) "核对搜索结果（${visibleReviewableIds.size}）" else "全部核对（${visibleReviewableIds.size}）",
                                    style = MaterialTheme.typography.bodyMedium, maxLines = 1
                                )
                            }
                        }
                    }
                    groups.forEach { block ->
                        item(key = "grp_${block.key}") {
                            Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    block.title,
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.SemiBold,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.weight(1f),
                                    maxLines = 2, overflow = TextOverflow.Ellipsis
                                )
                                if (selectionMode) {
                                    TextButton(
                                        onClick = {
                                            val blockIds = block.docs.map { it.id }.toSet()
                                            val allIn = blockIds.all { it in effectiveSelected }
                                            val next = if (allIn) selectedIds.filter { it !in blockIds } else (selectedIds + blockIds).distinct()
                                            selectedIds = ArrayList(next)
                                        },
                                        contentPadding = PaddingValues(horizontal = 6.dp)
                                    ) {
                                        val allIn = block.docs.isNotEmpty() && block.docs.all { it.id in effectiveSelected }
                                        Text(if (allIn) "取消本组" else "选本组", style = MaterialTheme.typography.bodySmall, maxLines = 1)
                                    }
                                }
                            }
                        }
                        items(block.docs, key = { it.id }) { doc ->
                            val reviewed = reviewedById[doc.id] == true
                            val checked = doc.id in effectiveSelected
                            val knownKindLabel = DocumentKind.fromRaw(doc.documentType)?.label?.takeIf { doc.documentType != null }
                            val candsForStatus = remember(doc.id, doc.candidatesJson) { vm.repo.decodeCandidates(doc) }
                            val detailCandCount = candsForStatus.count { it.kind in detailCandidateKinds }
                            val statusText: String? = when {
                                !doc.isReady && doc.recognitionError == null -> "识别中…可先添加"
                                !doc.isReady && doc.recognitionError == "PDF_ENCRYPTED" -> "加密 PDF · 可解锁"
                                !doc.isReady -> "未识别出文字 · 可看原件"
                                detailCandCount == 0 -> "未提取到检验明细 · 可补录"
                                doc.confirmedIndices.isEmpty() && doc.rejectedIndices.isNotEmpty() -> "已忽略识别项 · 未写指标"
                                reviewed -> null
                                else -> "指标待核对"
                            }
                            val isFailure = !doc.isReady && doc.recognitionError != null && doc.recognitionError != "PDF_ENCRYPTED"
                            val displayTitle = if (doc.title == "新保存的单据" || doc.title.isBlank()) doc.originalFilename else doc.title
                            val metaText = inboxMetaText(displayTitle, knownKindLabel, statusText)

                            Card(
                                onClick = {
                                    if (selectionMode) selectedIds = ArrayList(if (checked) selectedIds - doc.id else selectedIds + doc.id)
                                    else onOpenDoc(doc.id)
                                },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Row(
                                    Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    if (selectionMode) {
                                        Checkbox(checked = checked, onCheckedChange = {
                                            selectedIds = ArrayList(if (checked) selectedIds - doc.id else selectedIds + doc.id)
                                        })
                                    }
                                    DocThumbnail(vm.repo, doc, size = 52.dp)
                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                        Text(displayTitle, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                        Text(
                                            formatInboxAddedTime(doc.createdAt),
                                            style = MaterialTheme.typography.bodySmall,
                                            fontWeight = FontWeight.Medium,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                        if (metaText != null) {
                                            Text(
                                                metaText, style = MaterialTheme.typography.bodySmall,
                                                color = if (isFailure) Brand.abnormal else MaterialTheme.colorScheme.onSurfaceVariant
                                            )
                                        }
                                    }
                                }
                                if (!selectionMode) {
                                    Row(
                                        Modifier.fillMaxWidth().padding(horizontal = 8.dp).padding(bottom = 2.dp),
                                        horizontalArrangement = Arrangement.End
                                    ) {
                                        when {
                                            doc.isReady -> TextButton(
                                                onClick = { vm.enqueueReview(listOf(doc.id), originEncounterId = null, attachCandidateIds = listOf(doc.id)) },
                                                contentPadding = PaddingValues(horizontal = 10.dp)
                                            ) { Text(if (reviewed) "查看核对结果" else "核对指标", maxLines = 1) }
                                            doc.recognitionError == "PDF_ENCRYPTED" -> TextButton(
                                                onClick = { vm.enqueueReview(listOf(doc.id), originEncounterId = null, attachCandidateIds = listOf(doc.id)) },
                                                contentPadding = PaddingValues(horizontal = 10.dp)
                                            ) { Text("解锁 PDF", maxLines = 1) }
                                        }
                                        TextButton(
                                            onClick = { attachDocIds = arrayListOf(doc.id) },
                                            contentPadding = PaddingValues(horizontal = 10.dp)
                                        ) { Text("添加到就诊", maxLines = 1) }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if (selectionMode) {
                val selectedDocs = selectedInbox
                val reviewableSelected = selectedDocs.filter { it.isReady && reviewedById[it.id] != true }
                val readyCount = reviewableSelected.size
                val recognizingCount = selectedDocs.count { !it.isReady && it.recognitionError == null }
                val unrecognizedCount = selectedDocs.count { !it.isReady && it.recognitionError != null }
                val alreadyReviewedCount = selectedDocs.count { it.isReady && reviewedById[it.id] == true }
                Surface(tonalElevation = 3.dp, modifier = Modifier.fillMaxWidth()) {
                    Column(
                        Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 14.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Text("已选 ${selectedDocs.size} 份", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f), maxLines = 1)
                            TextButton(
                                onClick = {
                                    selectedIds = if (allVisibleSelected) {
                                        ArrayList(selectedIds.filter { it !in visibleIdSet })
                                    } else {
                                        ArrayList((selectedIds + visibleInbox.map { it.id }).distinct().filter { it in inboxIdSet })
                                    }
                                },
                                enabled = visibleInbox.isNotEmpty(),
                                contentPadding = PaddingValues(horizontal = 8.dp)
                            ) { Text(if (allVisibleSelected) "取消全选" else "全选当前", maxLines = 1, style = MaterialTheme.typography.bodySmall) }
                            if (selectedDocs.isNotEmpty()) {
                                TextButton(
                                    onClick = { selectedIds = arrayListOf() },
                                    contentPadding = PaddingValues(horizontal = 8.dp)
                                ) { Text(if (outsideSelectedCount > 0) "清空全部已选" else "清空已选", maxLines = 1, style = MaterialTheme.typography.bodySmall) }
                            }
                        }
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Button(
                                onClick = {
                                    if (selectedDocs.isEmpty()) return@Button
                                    attachDocIds = ArrayList(selectedDocs.map { it.id })
                                },
                                enabled = selectedDocs.isNotEmpty(),
                                modifier = Modifier.weight(1f).height(46.dp),
                                shape = RoundedCornerShape(12.dp)
                            ) {
                                Text(
                                    "添加到就诊（${selectedDocs.size} 份）",
                                    style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis
                                )
                            }
                            OutlinedButton(
                                onClick = {
                                    val ids = reviewableSelected.map { it.id }
                                    if (ids.isNotEmpty()) {
                                        vm.enqueueReview(ids, originEncounterId = null, attachCandidateIds = selectedDocs.map { it.id })
                                    }
                                },
                                enabled = readyCount > 0,
                                modifier = Modifier.weight(1f).height(46.dp),
                                shape = RoundedCornerShape(12.dp)
                            ) {
                                Text("核对所选（$readyCount）", style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                        if (selectedDocs.isNotEmpty() && (recognizingCount > 0 || unrecognizedCount > 0 || alreadyReviewedCount > 0)) {
                            val notes = listOfNotNull(
                                if (recognizingCount > 0) "$recognizingCount 份识别中" else null,
                                if (unrecognizedCount > 0) "$unrecognizedCount 份未识别" else null,
                                if (alreadyReviewedCount > 0) "$alreadyReviewedCount 份已核对过" else null
                            ).joinToString("，")
                            Text(
                                "$notes，未放进核对（仍可一起归档）",
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.fillMaxWidth(), maxLines = 1, overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }
    }

    attachDocIds?.let { rawIds ->
        val ids = rawIds.toList()
        val ownerMemberId = docs.firstOrNull { it.id == ids.firstOrNull() }?.memberId ?: member?.id ?: ""
        EncounterPickerSheet(
            vm = vm, memberId = ownerMemberId, docIds = ids,
            onDismiss = { attachDocIds = null },
            onAttached = { res ->
                attachDocIds = null
                exitSelection()
                if (res.status != ArchiveRepository.AttachStatus.FAILED && res.encounterId.isNotEmpty()) {
                    onOpenEncounter(res.encounterId)
                }
            }
        )
    }
}

private class ViewerPdfHolder(
    private val pfd: ParcelFileDescriptor,
    val renderer: PdfRenderer,
    val count: Int
) {
    fun closeQuietly() {
        runCatching { renderer.close() }
        runCatching { pfd.close() }
    }
}

private fun openViewerPdfHolder(file: File): ViewerPdfHolder? {
    if (!file.exists() || !file.canRead()) return null
    val pfd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    return try {
        val r = PdfRenderer(pfd)
        ViewerPdfHolder(pfd, r, r.pageCount)
    } catch (e: Exception) {
        runCatching { pfd.close() }
        null
    }
}

private fun suggestedSaveName(doc: DocumentEntity): String =
    planShareExportNames(listOf(doc)).firstOrNull() ?: "单据原件"

@Composable
private fun ViewerTopActions(
    vm: MainViewModel, doc: DocumentEntity?,
    onEdit: () -> Unit, onShare: () -> Unit, onMore: () -> Unit
) {
    if (doc == null) return
    TextButton(onClick = onEdit) { Text("编辑", maxLines = 1) }
    IconButton(onClick = onShare) { Icon(Icons.Default.Share, contentDescription = "分享原件") }
    IconButton(onClick = onMore) { Icon(Icons.Default.MoreVert, contentDescription = "查看器更多操作") }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DocumentViewerScreen(
    vm: MainViewModel, docId: String?, onBack: () -> Unit,
    batchIds: List<String> = emptyList(), onSelectBatchDoc: (String) -> Unit = {},
    onOpenEncounter: (String) -> Unit = {}
) {
    val docs by vm.documents.collectAsStateWithLifecycle()
    val members by vm.members.collectAsStateWithLifecycle()
    val doc = docs.firstOrNull { it.id == docId }
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()
    var showSharePreview by remember { mutableStateOf(false) }
    var showMetaEdit by remember { mutableStateOf(false) }
    var showReassign by remember { mutableStateOf(false) }
    var showMoreMenu by remember { mutableStateOf(false) }

    val saveLauncher = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument(doc?.mimeType ?: "application/pdf")) { uri ->
        val d = doc
        if (uri != null && d != null) {
            scope.launch(Dispatchers.IO) {
                val ok = runCatching {
                    val src = vm.repo.originalFile(d)
                    val out = context.contentResolver.openOutputStream(uri, "wt") ?: return@runCatching false
                    out.use { os -> src.inputStream().use { it.copyTo(os) } }
                    true
                }.getOrDefault(false)
                withContext(Dispatchers.Main) { vm.toast(if (ok) "原件已另存（档案内原件未改动）" else "另存失败，请检查存储空间") }
            }
        }
    }

    Column(Modifier.fillMaxSize().navigationBarsPadding()) {
        TopAppBar(
            title = { Text(doc?.title ?: "查看原件", maxLines = 1, overflow = TextOverflow.Ellipsis) },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } },
            actions = {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    ViewerTopActions(vm, doc, onEdit = { showMetaEdit = true }, onShare = { showSharePreview = true }, onMore = { showMoreMenu = true })
                    DropdownMenu(expanded = showMoreMenu, onDismissRequest = { showMoreMenu = false }) {
                        DropdownMenuItem(text = { Text("另存原件到…") }, onClick = {
                            showMoreMenu = false
                            doc?.let { saveLauncher.launch(suggestedSaveName(it)) }
                        })
                        DropdownMenuItem(text = { Text("转到其他家人…") }, onClick = {
                            showMoreMenu = false
                            showReassign = true
                        })
                    }
                }
            }
        )
        DocumentViewerBody(vm = vm, doc = doc, docsLoaded = vm.documentsLoaded.collectAsStateWithLifecycle().value, onBack = onBack, modifier = Modifier.fillMaxWidth().weight(1f))
        val batchPos = batchIds.indexOf(docId)
        if (batchIds.size > 1 && batchPos >= 0) {
            Surface(tonalElevation = 2.dp) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 0.dp),
                    horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically
                ) {
                    TextButton(onClick = { onSelectBatchDoc(batchIds[batchPos - 1]) }, enabled = batchPos > 0) { Text("‹ 上一份") }
                    Text("本批第 ${batchPos + 1} / ${batchIds.size} 份", style = MaterialTheme.typography.bodySmall)
                    TextButton(onClick = { onSelectBatchDoc(batchIds[batchPos + 1]) }, enabled = batchPos < batchIds.size - 1) { Text("下一份 ›") }
                }
            }
        }
        DocumentOwnershipActions(vm = vm, doc = doc, onOpenEncounter = onOpenEncounter, showReviewButton = true)
    }

    if (showSharePreview && doc != null) {
        val ownerName = members.firstOrNull { it.id == doc.memberId }?.displayName ?: "当前家人"
        SharePreviewDialog(vm = vm, memberName = ownerName, docs = listOf(doc), onDismiss = { showSharePreview = false })
    }
    if (showMetaEdit && doc != null) {
        DocumentMetaEditDialog(vm = vm, doc = doc, onDismiss = { showMetaEdit = false })
    }
    if (showReassign && doc != null) {
        ReassignMemberDialog(vm = vm, doc = doc, onDismiss = { showReassign = false })
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DocumentViewerPane(
    vm: MainViewModel,
    docId: String,
    onClose: () -> Unit,
    showActions: Boolean = false,
    onOpenEncounter: (String) -> Unit = {},
    onEditMeta: (() -> Unit)? = null,
    onShare: (() -> Unit)? = null,
    modifier: Modifier = Modifier
) {
    val docs by vm.documents.collectAsStateWithLifecycle()
    val documentsLoaded by vm.documentsLoaded.collectAsStateWithLifecycle()
    val doc = docs.firstOrNull { it.id == docId }
    Surface(modifier = modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
            TopAppBar(
                title = { Text(doc?.title ?: "查看原件", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = { IconButton(onClick = onClose) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "关闭预览") } },
                actions = {
                    if (doc != null) {
                        if (onEditMeta != null) TextButton(onClick = onEditMeta) { Text("编辑", maxLines = 1) }
                        if (onShare != null) IconButton(onClick = onShare) { Icon(Icons.Default.Share, contentDescription = "分享原件") }
                    }
                }
            )
            DocumentViewerBody(vm = vm, doc = doc, docsLoaded = documentsLoaded, onBack = onClose, modifier = Modifier.fillMaxWidth().weight(1f))
            if (showActions) {
                DocumentOwnershipActions(
                    vm = vm, doc = doc,
                    onOpenEncounter = { eid -> onClose(); onOpenEncounter(eid) },
                    showReviewButton = false
                )
            }
        }
    }
}

@Composable
fun DocumentViewerDialog(
    vm: MainViewModel, docId: String, onClose: () -> Unit,
    showActions: Boolean = false, onOpenEncounter: (String) -> Unit = {}
) {
    val suppressDialog = LocalSuppressPageDialogs.current
    val docs by vm.documents.collectAsStateWithLifecycle()
    val members by vm.members.collectAsStateWithLifecycle()
    val lockEnabled by vm.lockManager.lockEnabled.collectAsStateWithLifecycle()
    val doc = docs.firstOrNull { it.id == docId }
    val snackbarState = com.cdcloud.medarchive.ui.rememberDialogSnackbarState()
    var viewerSubView by rememberSaveable(docId) { mutableStateOf("main") }
    val stateHolder = rememberSaveableStateHolder()
    val ownerName = members.firstOrNull { it.id == doc?.memberId }?.displayName ?: "当前家人"

    if (!suppressDialog) {
        androidx.compose.ui.window.Dialog(
            onDismissRequest = { if (viewerSubView != "main") viewerSubView = "main" else onClose() },
            properties = androidx.compose.ui.window.DialogProperties(
                usePlatformDefaultWidth = false,
                decorFitsSystemWindows = false,
                dismissOnBackPress = false,
                dismissOnClickOutside = false,
                securePolicy = if (lockEnabled) androidx.compose.ui.window.SecureFlagPolicy.SecureOn else androidx.compose.ui.window.SecureFlagPolicy.Inherit
            )
        ) {
            com.cdcloud.medarchive.ui.DialogImeFullscreenEffect()
            BackHandler(enabled = true) {
                if (viewerSubView != "main") viewerSubView = "main" else onClose()
            }
            Box(Modifier.fillMaxSize()) {
                when (viewerSubView) {
                    "metaEdit" -> {
                        val d = doc
                        if (d != null) {
                            key(d.id) {
                                DocumentMetaEditPane(vm = vm, doc = d, onClose = { viewerSubView = "main" })
                            }
                        } else {
                            LaunchedEffect(Unit) { viewerSubView = "main" }
                        }
                    }
                    "share" -> {
                        val d = doc
                        if (d != null) {
                            key(d.id) {
                                SharePreviewPane(vm = vm, memberName = ownerName, docs = listOf(d), onClose = { viewerSubView = "main" })
                            }
                        } else {
                            LaunchedEffect(Unit) { viewerSubView = "main" }
                        }
                    }
                    else -> {
                        stateHolder.SaveableStateProvider("viewer_main") {
                            DocumentViewerPane(
                                vm = vm, docId = docId, onClose = onClose,
                                showActions = showActions, onOpenEncounter = onOpenEncounter,
                                onEditMeta = { viewerSubView = "metaEdit" },
                                onShare = { viewerSubView = "share" }
                            )
                        }
                    }
                }
                SnackbarHost(snackbarState, modifier = Modifier.align(Alignment.BottomCenter))
            }
        }
    }
}

@Composable
internal fun DocumentViewerBody(
    vm: MainViewModel, doc: DocumentEntity?, docsLoaded: Boolean, onBack: () -> Unit,
    modifier: Modifier = Modifier,
    inlinePreview: Boolean = false,
    onExpandFull: (() -> Unit)? = null
) {
    val docId = doc?.id
    var bitmap by remember(docId) { mutableStateOf<Bitmap?>(null) }
    var renderedPage by remember(docId) { mutableIntStateOf(-1) }
    var pageCount by remember(docId) { mutableIntStateOf(0) }
    var pageIdx by rememberSaveable(docId) { mutableIntStateOf(0) }
    var loadFailed by remember(docId) { mutableStateOf(false) }
    var loading by remember(docId) { mutableStateOf(true) }
    var reloadTick by remember(docId) { mutableIntStateOf(0) }
    var scale by remember { mutableFloatStateOf(1f) }
    var offsetX by remember { mutableFloatStateOf(0f) }
    var offsetY by remember { mutableFloatStateOf(0f) }
    var fitWidth by remember(docId) { mutableStateOf(false) }
    var showJump by remember { mutableStateOf(false) }
    var boxSize by remember { mutableStateOf(IntSize.Zero) }
    val scrollState = rememberScrollState()
    val pdfHolderRef = remember(docId) { arrayOfNulls<ViewerPdfHolder>(1) }
    val renderMutex = remember(docId) { kotlinx.coroutines.sync.Mutex() }
    val pdfCloseScope = remember { kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + Dispatchers.IO) }

    var lastScrolledDocId by rememberSaveable { mutableStateOf<String?>(docId) }
    LaunchedEffect(pageCount, pageIdx) {
        if (pageCount > 0 && pageIdx !in 0 until pageCount) {
            pageIdx = pageIdx.coerceIn(0, pageCount - 1)
        }
    }
    LaunchedEffect(docId) {
        if (lastScrolledDocId != docId) {
            lastScrolledDocId = docId
            runCatching { scrollState.scrollTo(0) }
        }
    }

    DisposableEffect(docId, reloadTick) {
        onDispose {
            val h = pdfHolderRef[0]
            pdfHolderRef[0] = null
            if (h != null) {
                pdfCloseScope.launch {
                    renderMutex.withLock { h.closeQuietly() }
                }
            }
        }
    }

    LaunchedEffect(docId, pageIdx, reloadTick) {
        val d = doc ?: run { loading = false; return@LaunchedEffect }
        scale = 1f; offsetX = 0f; offsetY = 0f
        loadFailed = false
        loading = true
        bitmap = null
        val file = vm.repo.originalFile(d)
        if (d.mimeType == "application/pdf") {
            if (pdfHolderRef[0] == null) {
                var opened: ViewerPdfHolder? = null
                try {
                    withContext(Dispatchers.IO) {
                        openViewerPdfHolder(file).also { opened = it }
                    }
                    val jobActive = kotlinx.coroutines.currentCoroutineContext()[kotlinx.coroutines.Job]?.isActive != false
                    if (!jobActive) {
                        opened?.closeQuietly()
                        opened = null
                        return@LaunchedEffect
                    }
                    pdfHolderRef[0] = opened
                    opened = null
                } finally {
                    opened?.closeQuietly()
                }
            }
            val holder = pdfHolderRef[0]
            if (holder == null || holder.count <= 0) {
                loadFailed = true
                loading = false
                return@LaunchedEffect
            }
            pageCount = holder.count
            val safeIdx = pageIdx.coerceIn(0, holder.count - 1)
            val bmp = renderMutex.withLock {
                withContext(Dispatchers.IO) {
                    runCatching {
                        holder.renderer.openPage(safeIdx).use { page ->
                            val metrics = android.content.res.Resources.getSystem().displayMetrics.widthPixels
                            val targetW = (metrics * 1.5f).toInt().coerceIn(1080, 2200)
                            val ratio = targetW.toFloat() / page.width.toFloat().coerceAtLeast(1f)
                            val targetH = (page.height * ratio).toInt().coerceAtMost(3200).coerceAtLeast(1)
                            Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888).also { b ->
                                b.eraseColor(android.graphics.Color.WHITE)
                                page.render(b, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                            }
                        }
                    }.getOrElse { e ->
                        if (e is kotlinx.coroutines.CancellationException) throw e else null
                    }
                }
            }
            if (bmp != null) {
                bitmap = bmp
                renderedPage = safeIdx
            } else loadFailed = true
        } else {
            val decoded = withContext(Dispatchers.IO) {
                runCatching {
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(file.absolutePath, bounds)
                    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return@runCatching null
                    var sample = 1
                    if (bounds.outHeight > bounds.outWidth * 2.2) {
                        while (bounds.outWidth / (sample * 2) >= 1400) sample *= 2
                    } else {
                        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= 2200) sample *= 2
                    }
                    BitmapFactory.decodeFile(file.absolutePath, BitmapFactory.Options().apply { inSampleSize = sample })
                }.getOrNull()
            }
            if (decoded != null) {
                bitmap = decoded
                pageCount = 1
                renderedPage = 0
                fitWidth = decoded.height > decoded.width * 2.4f
            } else loadFailed = true
        }
        loading = false
    }

    fun resetZoom() { scale = 1f; offsetX = 0f; offsetY = 0f }

    Column(modifier) {
        Box(
            modifier = Modifier.fillMaxWidth().weight(1f).onSizeChanged { boxSize = it }
                .then(
                    if (!inlinePreview && !fitWidth) Modifier.pointerInput(docId) {
                        detectTransformGestures { _, pan, zoom, _ ->
                            val newScale = (scale * zoom).coerceIn(1f, 10f)
                            if (newScale <= 1.01f) { resetZoom() } else {
                                scale = newScale
                                val maxX = boxSize.width * (newScale - 1f) / 2f
                                val maxY = boxSize.height * (newScale - 1f) / 2f
                                offsetX = (offsetX + pan.x).coerceIn(-maxX, maxX)
                                offsetY = (offsetY + pan.y).coerceIn(-maxY, maxY)
                            }
                        }
                    } else Modifier
                )
                .then(
                    if (!inlinePreview && !fitWidth) Modifier.pointerInput(docId) {
                        detectTapGestures(onDoubleTap = {
                            if (scale > 1.01f) resetZoom() else scale = 2.5f
                        })
                    } else if (inlinePreview) Modifier.clickable { onExpandFull?.invoke() } else Modifier
                ),
            contentAlignment = Alignment.Center
        ) {
            when {
                loadFailed || (doc == null && docsLoaded) -> Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(if (doc == null) "未找到该单据记录" else "原件暂时无法打开", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        if (doc != null) OutlinedButton(onClick = { reloadTick++ }) { Text("重试") }
                        Button(onClick = onBack) { Text("返回") }
                    }
                }
                bitmap != null && !loading -> {
                    val bmp = bitmap!!
                    if (fitWidth) {
                        Box(Modifier.fillMaxSize().verticalScroll(scrollState), contentAlignment = Alignment.TopCenter) {
                            Image(
                                bitmap = bmp.asImageBitmap(), contentDescription = "单据原件",
                                contentScale = ContentScale.FillWidth,
                                modifier = Modifier.fillMaxWidth()
                            )
                        }
                    } else {
                        Image(
                            bitmap = bmp.asImageBitmap(), contentDescription = "单据原件",
                            contentScale = ContentScale.Fit,
                            modifier = Modifier.fillMaxSize().graphicsLayer(
                                scaleX = scale, scaleY = scale, translationX = offsetX, translationY = offsetY
                            )
                        )
                    }
                }
                else -> Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.35f)))
            }
            if (!inlinePreview) {
                val showLoader = bitmap == null && !loadFailed && !(doc == null && docsLoaded)
                CircularProgressIndicator(
                    modifier = Modifier
                        .alpha(if (showLoader) 1f else 0f)
                        .then(if (showLoader) Modifier else Modifier.clearAndSetSemantics {})
                )
            }
            if (inlinePreview) {
                Surface(
                    shape = RoundedCornerShape(8.dp), color = MaterialTheme.colorScheme.surface.copy(alpha = 0.9f),
                    modifier = Modifier.align(Alignment.TopEnd).padding(8.dp)
                ) {
                    Text("查看大图", style = MaterialTheme.typography.labelSmall, modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp))
                }
            } else {
                Column(Modifier.align(Alignment.TopEnd).padding(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp), horizontalAlignment = Alignment.End) {
                    Box(modifier = Modifier.height(40.dp), contentAlignment = Alignment.CenterEnd) {
                        val b = bitmap
                        if (b != null && b.height > b.width * 2.2) {
                            Surface(shape = RoundedCornerShape(8.dp), color = MaterialTheme.colorScheme.surface.copy(alpha = 0.92f), tonalElevation = 2.dp) {
                                TextButton(
                                    onClick = { fitWidth = !fitWidth; resetZoom() },
                                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                                    modifier = Modifier.height(36.dp)
                                ) {
                                    Text(if (fitWidth) "整页查看" else "按宽铺满", style = MaterialTheme.typography.labelSmall)
                                }
                            }
                        }
                    }
                    if (scale > 1.01f || offsetX != 0f || offsetY != 0f) {
                        Surface(shape = RoundedCornerShape(8.dp), color = MaterialTheme.colorScheme.surface.copy(alpha = 0.92f), tonalElevation = 2.dp) {
                            TextButton(
                                onClick = { resetZoom() },
                                contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp),
                                modifier = Modifier.height(36.dp)
                            ) {
                                Text("取消放大", style = MaterialTheme.typography.labelSmall)
                            }
                        }
                    }
                }
            }
        }
        Column(Modifier.fillMaxWidth()) {
            if (showJump && pageCount > 0) {
                var jumpText by remember(showJump, pageIdx) { mutableStateOf((pageIdx + 1).toString()) }
                val target = jumpText.toIntOrNull()
                val valid = target != null && target in 1..pageCount
                BackHandler(enabled = true) { showJump = false }
                Surface(tonalElevation = 3.dp, modifier = Modifier.fillMaxWidth().imePadding()) {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        OutlinedTextField(
                            value = jumpText, onValueChange = { jumpText = it.filter { ch -> ch.isDigit() } },
                            label = { Text("页码（1–$pageCount）", maxLines = 1) },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number, imeAction = ImeAction.Go),
                            keyboardActions = KeyboardActions(onGo = { if (valid) { pageIdx = target!! - 1; showJump = false } }),
                            singleLine = true, modifier = Modifier.weight(1f)
                        )
                        TextButton(enabled = valid, onClick = { if (valid) { pageIdx = target!! - 1; showJump = false } }) { Text("跳转", maxLines = 1) }
                        TextButton(onClick = { showJump = false }) { Text("取消", maxLines = 1) }
                    }
                }
            }
            if (doc?.mimeType == "application/pdf") {
                Box(modifier = Modifier.fillMaxWidth().height(48.dp), contentAlignment = Alignment.Center) {
                    if (pageCount > 1) {
                        Row(
                            Modifier.fillMaxWidth().padding(horizontal = 4.dp),
                            horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically
                        ) {
                            TextButton(onClick = { if (pageIdx > 0) pageIdx-- }, enabled = pageIdx > 0 && !loading) { Text("上一页", maxLines = 1) }
                            TextButton(onClick = { showJump = !showJump }, enabled = !loading) {
                                Text("第 ${renderedPage.takeIf { it >= 0 }?.plus(1) ?: (pageIdx + 1)} / $pageCount 页 · 跳页", style = MaterialTheme.typography.bodySmall, maxLines = 1)
                            }
                            TextButton(onClick = { if (pageIdx < pageCount - 1) pageIdx++ }, enabled = pageIdx < pageCount - 1 && !loading) { Text("下一页", maxLines = 1) }
                        }
                    }
                }
            }
        }
    }
}

private const val SCENE_HOSPITAL = "hospital"
private const val SCENE_EXAM = "exam"
private const val SCENE_CHECKUP = "checkup"

@Composable
private fun SceneOptionCard(
    glyph: VisitGlyph,
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    compact: Boolean = false
) {
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(14.dp),
        color = if (selected) Brand.primarySoft else MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f),
        border = if (selected) BorderStroke(1.5.dp, MaterialTheme.colorScheme.primary) else BorderStroke(1.dp, Color.Transparent),
        modifier = modifier
    ) {
        if (compact) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 36.dp).padding(vertical = 4.dp, horizontal = 2.dp),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically
            ) {
                VisitGlyphIcon(
                    glyph,
                    if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(15.dp)
                )
                Spacer(Modifier.width(4.dp))
                Text(
                    label, style = MaterialTheme.typography.labelMedium,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                    color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                    maxLines = 1, overflow = TextOverflow.Ellipsis
                )
            }
        } else {
            Column(
                Modifier.fillMaxWidth().padding(vertical = 6.dp, horizontal = 4.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(3.dp)
            ) {
                VisitGlyphIcon(
                    glyph,
                    if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(21.dp)
                )
                Text(
                    label, style = MaterialTheme.typography.labelLarge,
                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                    color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                    maxLines = 2, overflow = TextOverflow.Ellipsis, textAlign = androidx.compose.ui.text.style.TextAlign.Center
                )
            }
        }
    }
}

private class VisitForm(
    val scene: MutableState<String>,
    val visitSub: MutableState<String>,
    val hospital: MutableState<String>,
    val dept: MutableState<String>,
    val diagnosis: MutableState<String>,
    val summary: MutableState<String>,
    val dateMillis: MutableState<Long?>,
    val showExtras: MutableState<Boolean>,
    val draftBanner: MutableState<Boolean>
)

@Composable
private fun rememberVisitForm(
    initial: EncounterEntity?,
    prefill: EncounterPrefill?,
    defaultDateToToday: Boolean,
    externalDraft: MainViewModel.ManualVisitDraft?,
    draftMemberId: String?,
    onDraftChange: ((MainViewModel.ManualVisitDraft) -> Unit)?
): Pair<VisitForm, EncounterPrefill?> {
    val activePrefill = if (initial == null) prefill else null
    val d = externalDraft
    val initKind = initial?.encounterType ?: d?.let { if (it.scene == SCENE_HOSPITAL) it.visitSub else if (it.scene == SCENE_EXAM) "exam" else "checkup" } ?: activePrefill?.kindRaw ?: "outpatient"
    val key = initial?.id ?: "new"
    val scene = rememberSaveable(key) {
        mutableStateOf(d?.scene ?: when (initKind) { "exam" -> SCENE_EXAM; "checkup" -> SCENE_CHECKUP; else -> SCENE_HOSPITAL })
    }
    val visitSub = rememberSaveable(key) {
        mutableStateOf(d?.visitSub ?: when (initKind) { "emergency" -> "emergency"; "inpatient" -> "inpatient"; else -> "outpatient" })
    }
    val hospital = rememberSaveable(key) { mutableStateOf(d?.hospital ?: initial?.hospital ?: activePrefill?.hospital.orEmpty()) }
    val dept = rememberSaveable(key) { mutableStateOf(d?.dept ?: initial?.department.orEmpty()) }
    val diagnosis = rememberSaveable(key) { mutableStateOf(d?.diagnosis ?: initial?.diagnosisText.orEmpty()) }
    val summary = rememberSaveable(key) { mutableStateOf(d?.summary ?: initial?.summaryText.orEmpty()) }
    val dateMillis = rememberSaveable(key) {
        mutableStateOf<Long?>(d?.dateMillis ?: initial?.encounterDate ?: activePrefill?.dateUtcMillis ?: (if (defaultDateToToday) CalendarDates.todayUtcMillis() else null))
    }
    val showExtras = rememberSaveable(key) { mutableStateOf(d?.showExtras ?: (initial != null && !initial.diagnosisText.isNullOrBlank())) }
    val draftBanner = remember {
        mutableStateOf(initial == null && d != null && (d.hospital.isNotBlank() || d.dept.isNotBlank() || d.summary.isNotBlank() || d.diagnosis.isNotBlank()))
    }
    LaunchedEffect(scene.value, visitSub.value, hospital.value, dept.value, summary.value, diagnosis.value, dateMillis.value, showExtras.value) {
        if (onDraftChange != null && initial == null && draftMemberId != null) {
            onDraftChange(MainViewModel.ManualVisitDraft(draftMemberId, scene.value, visitSub.value, hospital.value, dept.value, summary.value, diagnosis.value, dateMillis.value, showExtras.value))
        }
    }
    val form = remember(scene, visitSub, hospital, dept, diagnosis, summary, dateMillis, showExtras, draftBanner) {
        VisitForm(scene, visitSub, hospital, dept, diagnosis, summary, dateMillis, showExtras, draftBanner)
    }
    return form to activePrefill
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ManualVisitFields(
    form: VisitForm,
    initial: EncounterEntity?,
    activePrefill: EncounterPrefill?,
    memberName: String?,
    hospitalSuggestions: List<String>,
    departmentSuggestions: List<String>,
    defaultDateToToday: Boolean,
    imeVisible: Boolean,
    onDraftClear: (() -> Unit)?,
    saving: Boolean = false
) {
    var scene by form.scene
    var visitSub by form.visitSub
    var hospital by form.hospital
    var dept by form.dept
    var diagnosis by form.diagnosis
    var summary by form.summary
    var dateMillis by form.dateMillis
    var showExtras by form.showExtras
    var draftBanner by form.draftBanner

    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(if (imeVisible) 6.dp else 8.dp)) {
        if (memberName != null) {
            Text("档案家人：$memberName", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
        }
        if (draftBanner && !imeVisible) {
            Surface(shape = RoundedCornerShape(10.dp), color = Brand.primarySoft, modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(start = 10.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("已恢复上次未保存的草稿", style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                    TextButton(enabled = !saving, onClick = {
                        draftBanner = false
                        onDraftClear?.invoke()
                        hospital = activePrefill?.hospital.orEmpty()
                        dept = ""
                        summary = ""
                        diagnosis = ""
                        dateMillis = activePrefill?.dateUtcMillis ?: (if (defaultDateToToday) CalendarDates.todayUtcMillis() else null)
                    }) { Text("清空重填", style = MaterialTheme.typography.bodySmall) }
                }
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            SceneOptionCard(VisitGlyph.HOSPITAL, if (imeVisible) "医院" else "医院\n就诊", scene == SCENE_HOSPITAL, { if (!saving) scene = SCENE_HOSPITAL }, Modifier.weight(1f), compact = imeVisible)
            SceneOptionCard(VisitGlyph.LAB_TUBE, if (imeVisible) "检查" else "检查\n检验", scene == SCENE_EXAM, { if (!saving) scene = SCENE_EXAM }, Modifier.weight(1f), compact = imeVisible)
            SceneOptionCard(VisitGlyph.CHECKUP_SHIELD, if (imeVisible) "体检" else "体检\n中心", scene == SCENE_CHECKUP, { if (!saving) scene = SCENE_CHECKUP }, Modifier.weight(1f), compact = imeVisible)
        }

        if (scene == SCENE_HOSPITAL) {
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                listOf("outpatient" to "门诊", "emergency" to "急诊", "inpatient" to "住院").forEachIndexed { i, (raw, label) ->
                    SegmentedButton(
                        selected = visitSub == raw, onClick = { visitSub = raw },
                        shape = SegmentedButtonDefaults.itemShape(index = i, count = 3),
                        icon = {}, enabled = !saving
                    ) { Text(label) }
                }
            }
        }

        CalendarDateField(
            when (scene) {
                SCENE_HOSPITAL -> "就诊日期（可留空）"
                SCENE_EXAM -> "检查日期（可留空）"
                else -> "体检日期（可留空）"
            },
            dateMillis, { dateMillis = it }, allowClear = true,
            placeholderText = "日期待补（可选）"
        )
        if (activePrefill != null && !activePrefill.hasConfidentDate && dateMillis == null && initial == null) {
            Text("未识别到整批一致的日期，未替你填今天", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }

        OutlinedTextField(
            value = hospital, onValueChange = { hospital = it },
            label = {
                Text(
                    when (scene) {
                        SCENE_HOSPITAL -> "医院（可选）"
                        SCENE_EXAM -> "医院名称（可选）"
                        else -> "体检机构（可选）"
                    }
                )
            },
            singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving
        )
        run {
            val hospHints = hospitalSuggestions.filter { it != hospital && (hospital.isBlank() || it.contains(hospital, true)) }.distinct().take(4)
            if (hospHints.isNotEmpty()) {
                LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    items(hospHints, key = { "h_$it" }) { h ->
                        AssistChip(onClick = { hospital = h }, label = { Text(h, style = MaterialTheme.typography.labelSmall, maxLines = 1) })
                    }
                }
            }
        }

        OutlinedTextField(
            value = dept, onValueChange = { dept = it },
            label = { Text(if (scene == SCENE_CHECKUP) "科室 / 部门（可选）" else "科室（可选）") },
            singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving
        )
        run {
            val presets = if (scene == SCENE_EXAM) listOf("检验科", "放射科", "超声科", "内镜室", "心电图室", "病理科") else emptyList()
            val deptHints = (presets + departmentSuggestions).distinct().filter { it != dept && (dept.isBlank() || it.contains(dept, true)) }.take(5)
            if (deptHints.isNotEmpty()) {
                LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    items(deptHints, key = { "d_$it" }) { tag ->
                        FilterChip(
                            selected = dept == tag,
                            onClick = { dept = if (dept == tag) "" else tag },
                            label = { Text(tag, style = MaterialTheme.typography.labelSmall) },
                            modifier = Modifier.height(32.dp), enabled = !saving
                        )
                    }
                }
            }
        }

        OutlinedTextField(
            value = summary, onValueChange = { summary = it },
            label = { Text("一句话记录（可选）", maxLines = 1, overflow = TextOverflow.Ellipsis) },
            placeholder = { Text("如 两周后带报告复查") },
            minLines = 1, maxLines = 3, modifier = Modifier.fillMaxWidth(), enabled = !saving
        )

        if (!showExtras) {
            TextButton(onClick = { showExtras = true }, contentPadding = PaddingValues(0.dp), enabled = !saving) {
                Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(4.dp))
                Text("展开诊断", style = MaterialTheme.typography.bodySmall)
            }
        } else {
            OutlinedTextField(
                value = diagnosis, onValueChange = { diagnosis = it },
                label = { Text(if (scene == SCENE_HOSPITAL) "诊断（可选）" else "结论 / 诊断（可选）") },
                modifier = Modifier.fillMaxWidth(), enabled = !saving
            )
            TextButton(onClick = { showExtras = false }, contentPadding = PaddingValues(0.dp), enabled = !saving) {
                Text("收起诊断", style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ManualVisitDialog(
    onDismiss: () -> Unit,
    onSave: (Long?, String, String, String, String, String) -> Unit,
    initial: EncounterEntity? = null,
    title: String? = null,
    confirmLabel: String? = null,
    prefill: EncounterPrefill? = null,
    memberName: String? = null,
    hospitalSuggestions: List<String> = emptyList(),
    departmentSuggestions: List<String> = emptyList(),
    saving: Boolean = false,
    asyncError: String? = null,
    defaultDateToToday: Boolean = true,
    draftMemberId: String? = null,
    externalDraft: MainViewModel.ManualVisitDraft? = null,
    onDraftChange: ((MainViewModel.ManualVisitDraft) -> Unit)? = null,
    onDraftClear: (() -> Unit)? = null
) {
    val (form, activePrefill) = rememberVisitForm(initial, prefill, defaultDateToToday, externalDraft, draftMemberId, onDraftChange)

    fun submitForm() {
        if (saving) return
        val type = when (form.scene.value) {
            SCENE_HOSPITAL -> form.visitSub.value
            SCENE_EXAM -> "exam"
            else -> "checkup"
        }
        onSave(form.dateMillis.value, form.hospital.value, form.dept.value, form.diagnosis.value, form.summary.value, type)
    }

    val imeVisible = WindowInsets.ime.getBottom(androidx.compose.ui.platform.LocalDensity.current) > 0
    AlertDialog(
        onDismissRequest = { if (!saving) onDismiss() },
        title = {
            Text(
                title ?: if (initial != null) "编辑就诊记录" else "记一次就诊",
                style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold
            )
        },
        text = {
            Column(Modifier.fillMaxWidth()) {
                Column(
                    Modifier.weight(1f, fill = false).fillMaxWidth().verticalScroll(androidx.compose.foundation.rememberScrollState()),
                ) {
                    ManualVisitFields(
                        form = form, initial = initial, activePrefill = activePrefill,
                        memberName = memberName, hospitalSuggestions = hospitalSuggestions,
                        departmentSuggestions = departmentSuggestions, defaultDateToToday = defaultDateToToday,
                        imeVisible = imeVisible, onDraftClear = onDraftClear, saving = saving
                    )
                }
                asyncError?.let {
                    Text(it, style = MaterialTheme.typography.bodyMedium, color = Brand.abnormal, modifier = Modifier.fillMaxWidth().padding(top = 8.dp))
                }
            }
        },
        confirmButton = {
            Button(
                onClick = { submitForm() },
                enabled = !saving,
                modifier = Modifier.widthIn(min = 136.dp).heightIn(min = 48.dp),
                shape = RoundedCornerShape(14.dp)
            ) {
                Text(if (saving) "正在保存…" else (confirmLabel ?: if (initial != null) "保存修改" else "保存就诊"), style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        },
        dismissButton = {
            TextButton(onClick = { onDraftClear?.invoke(); onDismiss() }, enabled = !saving) {
                Text("取消", style = MaterialTheme.typography.titleSmall)
            }
        }
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ManualVisitInlineScaffold(
    title: String,
    confirmLabel: String,
    onCancel: () -> Unit,
    onSave: (Long?, String, String, String, String, String) -> Unit,
    modifier: Modifier = Modifier,
    prefill: EncounterPrefill? = null,
    memberName: String? = null,
    hospitalSuggestions: List<String> = emptyList(),
    departmentSuggestions: List<String> = emptyList(),
    defaultDateToToday: Boolean = true,
    externalBusy: Boolean = false
) {
    val (form, activePrefill) = rememberVisitForm(null, prefill, defaultDateToToday, null, null, null)
    val imeVisible = WindowInsets.ime.getBottom(androidx.compose.ui.platform.LocalDensity.current) > 0
    Scaffold(
        modifier = modifier.fillMaxSize().imePadding(),
        topBar = {
            TopAppBar(
                title = { Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = {
                    IconButton(onClick = onCancel, enabled = !externalBusy) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                }
            )
        },
        bottomBar = {
            Surface(tonalElevation = 2.dp) {
                Row(
                    Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 16.dp, vertical = 10.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.End),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    TextButton(onClick = onCancel, enabled = !externalBusy) { Text("取消") }
                    Button(
                        onClick = {
                            val type = when (form.scene.value) {
                                SCENE_HOSPITAL -> form.visitSub.value
                                SCENE_EXAM -> "exam"
                                else -> "checkup"
                            }
                            onSave(form.dateMillis.value, form.hospital.value, form.dept.value, form.diagnosis.value, form.summary.value, type)
                        },
                        enabled = !externalBusy,
                        modifier = Modifier.widthIn(min = 136.dp).heightIn(min = 48.dp),
                        shape = RoundedCornerShape(14.dp)
                    ) {
                        Text(if (externalBusy) "正在添加…" else confirmLabel, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    ) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).verticalScroll(androidx.compose.foundation.rememberScrollState()).padding(16.dp)
        ) {
            ManualVisitFields(
                form = form, initial = null, activePrefill = activePrefill,
                memberName = memberName, hospitalSuggestions = hospitalSuggestions,
                departmentSuggestions = departmentSuggestions, defaultDateToToday = defaultDateToToday,
                imeVisible = imeVisible, onDraftClear = null
            )
        }
    }
}

@Composable
fun ManualObservationDialog(
    vm: MainViewModel,
    encounterId: String?,
    preselectedIndicator: IndicatorEntity? = null,
    targetMemberId: String? = null,
    onDismiss: () -> Unit,
    saveScope: kotlinx.coroutines.CoroutineScope? = null
) {
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val allMembers by vm.members.collectAsStateWithLifecycle()
    val currentGlobal by vm.currentMember.collectAsStateWithLifecycle()
    val member = allMembers.firstOrNull { it.id == targetMemberId }
        ?: encounterId?.let { eid -> encounters.firstOrNull { it.id == eid }?.let { enc -> allMembers.firstOrNull { it.id == enc.memberId } } }
        ?: currentGlobal
    val draftKey = "${member?.id}|$encounterId|${preselectedIndicator?.id.orEmpty()}"
    val draft = vm.manualObsDraft?.takeIf { it.key == draftKey }
    var query by rememberSaveable(draftKey) { mutableStateOf(draft?.query ?: preselectedIndicator?.canonicalName ?: "") }
    var value by rememberSaveable(draftKey) { mutableStateOf(draft?.value ?: "") }
    var unit by rememberSaveable(draftKey) { mutableStateOf(draft?.unit ?: preselectedIndicator?.commonUnits?.firstOrNull() ?: "") }
    var low by rememberSaveable(draftKey) { mutableStateOf(draft?.low ?: "") }
    var high by rememberSaveable(draftKey) { mutableStateOf(draft?.high ?: "") }
    var dateMillis by rememberSaveable(draftKey) { mutableStateOf<Long?>(draft?.dateMillis ?: com.cdcloud.medarchive.core.backup.CalendarDates.todayUtcMillis()) }
    var selectedEncounterId by rememberSaveable(draftKey) { mutableStateOf(draft?.encounterId ?: encounterId) }
    var saving by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val memberEncounters = remember(encounters, member?.id) { encounters.filter { it.memberId == member?.id } }
    val suggestions = remember(query, indicators) {
        if (query.isBlank()) indicators.take(8)
        else indicators.filter { it.canonicalName.contains(query, true) || it.aliases.any { a -> a.contains(query, true) } }.take(6)
    }
    LaunchedEffect(query, value, unit, low, high, dateMillis, selectedEncounterId) {
        vm.manualObsDraft = MainViewModel.ManualObsDraft(draftKey, query, value, unit, low, high, dateMillis, selectedEncounterId)
    }
    LaunchedEffect(query, indicators) {
        if (unit.isBlank() && query.isNotBlank()) {
            val exact = indicators.firstOrNull { it.canonicalName.equals(query.trim(), ignoreCase = true) }
            val commonUnit = exact?.commonUnits?.firstOrNull()
            if (!commonUnit.isNullOrBlank()) unit = commonUnit
        }
    }
    AlertDialog(
        onDismissRequest = { if (!saving) onDismiss() },
        title = { Text("录入指标") },
        text = {
            Column(Modifier.fillMaxWidth()) {
                Column(
                    Modifier.weight(1f, fill = false).fillMaxWidth().verticalScroll(androidx.compose.foundation.rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text("保存到：${member?.displayName ?: "当前家人"} 的档案", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
                    OutlinedTextField(value = query, onValueChange = { query = it; errorText = null }, label = { Text("指标名称（如 空腹血糖）") }, singleLine = true, enabled = !saving, modifier = Modifier.fillMaxWidth())
                    if (preselectedIndicator == null && query.isNotBlank()) {
                        LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            items(suggestions, key = { it.id }) { ind ->
                                AssistChip(onClick = { query = ind.canonicalName; if (unit.isBlank()) unit = ind.commonUnits.firstOrNull().orEmpty(); errorText = null }, label = { Text(ind.canonicalName) })
                            }
                        }
                    }
                    OutlinedTextField(value = value, onValueChange = { value = it; errorText = null }, label = { Text("数值或结果（如 7.2 / 阴性）") }, singleLine = true, enabled = !saving, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(value = unit, onValueChange = { unit = it; errorText = null }, label = { Text("单位") }, singleLine = true, enabled = !saving, modifier = Modifier.fillMaxWidth())
                    CalendarDateField("检测日期", dateMillis, { dateMillis = it; errorText = null })
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedTextField(value = low, onValueChange = { low = it; errorText = null }, label = { Text("参考下限（可选）") }, modifier = Modifier.weight(1f), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, enabled = !saving)
                        OutlinedTextField(value = high, onValueChange = { high = it; errorText = null }, label = { Text("参考上限（可选）") }, modifier = Modifier.weight(1f), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, enabled = !saving)
                    }
                    if (preselectedIndicator == null) {
                        SimpleDropdownRow(
                            label = "关联就诊（可选）",
                            selectedText = selectedEncounterId?.let { id -> memberEncounters.firstOrNull { it.id == id }?.let { "${it.encounterDate?.let { d -> ArchiveRepository.formatDate(d) } ?: "未定"} · ${it.hospital ?: "就诊"}" } } ?: "不关联就诊",
                            options = listOf(null to "不关联就诊") + memberEncounters.map { enc ->
                                (enc.id as String?) to "${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: "就诊"}"
                            },
                            onSelect = { selectedEncounterId = it; errorText = null },
                            inline = true
                        )
                    }
                }
                errorText?.let {
                    Text(it, style = MaterialTheme.typography.bodyMedium, color = Brand.abnormal, modifier = Modifier.fillMaxWidth().padding(top = 8.dp))
                }
            }
        },
        confirmButton = {
            Button(
                enabled = query.isNotBlank() && value.isNotBlank() && !saving && member?.id != null,
                modifier = Modifier.widthIn(min = 136.dp),
                onClick = {
                    if (saving) return@Button
                    val mid = member?.id ?: return@Button
                    val safeEncounterId = selectedEncounterId?.takeIf { id -> memberEncounters.any { it.id == id } }
                    saving = true
                    errorText = null
                    (saveScope ?: scope).launch {
                        val utcDay = dateMillis ?: com.cdcloud.medarchive.core.backup.CalendarDates.todayUtcMillis()
                        val localStart = com.cdcloud.medarchive.core.backup.CalendarDates.utcMillisToLocalDate(utcDay)
                            .atStartOfDay(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli()
                        val r = vm.addManualObservationAwait(mid, query.trim(), value, unit, low, high, localStart, safeEncounterId)
                        saving = false
                        r.onSuccess { vm.manualObsDraft = null; onDismiss() }.onFailure { errorText = it.message ?: "保存失败，请检查输入" }
                    }
                }
            ) { Text(if (saving) "保存中…" else "保存", maxLines = 1, overflow = TextOverflow.Ellipsis) }
        },
        dismissButton = { TextButton(onClick = { vm.manualObsDraft = null; onDismiss() }, enabled = !saving) { Text("取消") } }
    )
}
