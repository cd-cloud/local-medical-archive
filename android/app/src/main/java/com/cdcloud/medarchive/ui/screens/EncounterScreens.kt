package com.cdcloud.medarchive.ui.screens

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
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
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.Dispatchers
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
    var showAddObs by remember { mutableStateOf(false) }
    var showEditEnc by remember { mutableStateOf(false) }
    var showDeleteEnc by remember { mutableStateOf(false) }
    var editingObs by remember { mutableStateOf<ObservationEntity?>(null) }
    var editingMed by remember { mutableStateOf<MedicationEntity?>(null) }
    var editingExp by remember { mutableStateOf<ExpenseEntity?>(null) }
    val listState = androidx.compose.foundation.lazy.rememberLazyListState()

    val enc = encounters.firstOrNull { it.id == encounterId }
    if (enc == null) {
        Column(Modifier.fillMaxSize().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Spacer(Modifier.weight(1f))
            Text("这条看病分组已不存在", style = MaterialTheme.typography.titleSmall)
            Text("原单据一般已退回待整理，可在「待整理」或「最近保存」中找回。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Button(onClick = onBack) { Text("返回") }
            Spacer(Modifier.weight(1f))
        }
        return
    }
    val memberName = members.firstOrNull { it.id == enc.memberId }?.displayName ?: "当前成员"
    var showAttachMenu by rememberSaveable(enc.id) { mutableStateOf(false) }
    var scopeScrollDoc by remember(enc.id) { mutableStateOf<String?>(null) }
    var docToMoveOut by remember(enc.id) { mutableStateOf<DocumentEntity?>(null) }
    var lastHandledTick by rememberSaveable(enc.id) { mutableIntStateOf(attachMenuTick) }
    LaunchedEffect(attachMenuTick) {
        if (attachMenuTick != lastHandledTick) {
            lastHandledTick = attachMenuTick
            showAttachMenu = true
        }
    }

    val encDocs = docs.filter { it.encounterId == enc.id }.sortedByDescending { it.createdAt }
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
            title = { Text(listOfNotNull(encounterKindLabel(enc.encounterType), enc.department?.takeIf { it.isNotBlank() }).distinct().joinToString(" · ")) },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } },
            actions = {
                TextButton(onClick = { showAddObs = true }) { Text("记指标") }
                TextButton(onClick = { showEditEnc = true }) { Text("编辑") }
            }
        )
        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            item(key = "enc_info") {
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(listOfNotNull(enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定日期", enc.hospital, enc.department).filterNotNull().filter { it.isNotBlank() }.joinToString(" · "),
                            style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (!enc.diagnosisText.isNullOrBlank()) {
                            Text(enc.diagnosisText.replace(";", " · ").replace("；", " · "), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        }
                        if (!enc.summaryText.isNullOrBlank()) {
                            Text(enc.summaryText, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        TextButton(onClick = { showDeleteEnc = true }, contentPadding = PaddingValues(0.dp)) {
                            Text("删除这次看病分组", color = Brand.abnormal, style = MaterialTheme.typography.bodySmall)
                        }
                    }
                }
            }
            if (encDocs.isNotEmpty()) {
                item(key = "files_header") {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text("本次就诊的文件（${encDocs.size}）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.weight(1f))
                        TextButton(onClick = { showAttachMenu = true }) { Text("＋ 添加文件") }
                    }
                }
            } else {
                item(key = "files_empty") {
                    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("本次就诊的文件（0）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        Button(onClick = { showAttachMenu = true }, modifier = Modifier.fillMaxWidth().height(50.dp)) {
                            Text("＋ 添加文件")
                        }
                    }
                }
            }
            items(encDocs, key = { "file_${it.id}" }) { doc ->
                val reviewDone = remember(doc.id, doc.candidatesJson, doc.confirmedIndices, doc.rejectedIndices, doc.isReady) {
                    vm.repo.isReviewComplete(doc)
                }
                Card(onClick = { onOpenDoc(doc.id) }, modifier = Modifier.fillMaxWidth()) {
                    Row(
                        Modifier.fillMaxWidth().padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        DocThumbnail(vm.repo, doc, size = 56.dp)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(doc.title, fontWeight = FontWeight.SemiBold, maxLines = 2)
                            Text(
                                listOfNotNull(
                                    doc.documentDate?.let { ArchiveRepository.formatDate(it) },
                                    doc.hospital?.takeIf { it.isNotBlank() },
                                    when {
                                        !doc.isReady && doc.recognitionError == null -> "识别中"
                                        !doc.isReady -> "未识别文字"
                                        !reviewDone -> "指标待核对"
                                        else -> null
                                    }
                                ).joinToString(" · ").ifEmpty { "原件已保存" },
                                style = MaterialTheme.typography.bodySmall,
                                color = if (doc.isReady && !reviewDone) Brand.abnormal else MaterialTheme.colorScheme.onSurfaceVariant
                            )
                            DocumentKindBadge(doc = doc, onPick = { vm.setDocumentKind(doc.id, it) })
                        }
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
                                DropdownMenuItem(text = { Text("核对指标") }, onClick = {
                                    menuOpen = false
                                    vm.enqueueReview(listOf(doc.id))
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
            if (encObs.isNotEmpty()) {
                item(key = "obs_header") { Text("检验指标(${encObs.size})", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold) }
                items(encObs, key = { "obs_${it.id}" }) { obs ->
                    val ind = indById[obs.indicatorId]
                    val flag = ObservationAbnormality.flag(obs.valueNumeric, obs.valueText, obs.referenceLow, obs.referenceHigh)
                    val v = obs.valueText ?: obs.valueNumeric?.toString().orEmpty()
                    Card(onClick = { ind?.let { onOpenIndicator(it.id) } }, modifier = Modifier.fillMaxWidth()) {
                        Row(Modifier.padding(horizontal = 12.dp, vertical = 4.dp), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                            Text(ind?.canonicalName ?: "指标", color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface, modifier = Modifier.weight(1f))
                            Text("$v ${obs.unit.orEmpty()}${flag?.let { " $it" } ?: ""}", fontWeight = FontWeight.SemiBold, color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                            TextButton(onClick = { editingObs = obs }) { Text("修改", style = MaterialTheme.typography.bodySmall) }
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
                            Text("点击修改或删除", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            if (encExps.isNotEmpty()) {
                item(key = "exp_header") { Text("费用(${encExps.size})", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold) }
                items(encExps, key = { "exp_${it.id}" }) { exp ->
                    Card(onClick = { editingExp = exp }, modifier = Modifier.fillMaxWidth()) {
                        Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                            Column {
                                Text("总额 ${MoneyParser.formatYuan(exp.totalAmountCents)}", fontWeight = FontWeight.SemiBold)
                                Text("自付 ${MoneyParser.formatYuan(exp.selfPayAmountCents)} · 点击编辑报销", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                }
            }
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
                }) { Text("移出") }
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
            title = { Text("删除这次看病分组？") },
            text = { Text("只会移除这条看病分组：关联的 ${encDocs.size} 份原始单据会退回「待整理」，指标、用药和费用数据保留。不会删除病历照片。") },
            confirmButton = {
                TextButton(onClick = {
                    showDeleteEnc = false
                    vm.deleteEncounterKeepingData(enc.id)
                    onBack()
                }) { Text("删除分组", color = Brand.abnormal) }
            },
            dismissButton = { TextButton(onClick = { showDeleteEnc = false }) { Text("取消") } }
        )
    }
    editingObs?.let { obs -> ObservationEditDialog(vm, obs, indById[obs.indicatorId]?.canonicalName ?: "指标", onDismiss = { editingObs = null }) }
    editingMed?.let { med -> MedicationEditDialog(vm, med, onDismiss = { editingMed = null }) }
    editingExp?.let { exp -> ExpenseEditDialog(vm, exp, onDismiss = { editingExp = null }, onOpenDoc = onOpenDoc) }
}

@Composable
fun DocumentKindBadge(doc: DocumentEntity, onPick: (DocumentKind) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    val kind = DocumentKind.fromRaw(doc.documentType)
    val tint = if (kind == null) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.primary
    Box {
        FilterChip(
            selected = kind != null,
            onClick = { expanded = true },
            label = { Text(kind?.label ?: "未分类", style = MaterialTheme.typography.labelMedium) },
            trailingIcon = { Icon(Icons.Default.ArrowDropDown, contentDescription = null, modifier = Modifier.size(16.dp)) },
            colors = FilterChipDefaults.filterChipColors(
                containerColor = tint.copy(alpha = 0.10f),
                selectedContainerColor = tint.copy(alpha = 0.14f),
                labelColor = tint,
                selectedLabelColor = tint
            ),
            modifier = Modifier.height(30.dp)
        )
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            DocumentKind.entries.forEach { k ->
                DropdownMenuItem(
                    text = { Text(k.label + if (k == kind) " ✓" else "") },
                    onClick = { expanded = false; onPick(k) }
                )
            }
        }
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

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun InboxScreen(vm: MainViewModel, onBack: () -> Unit, onOpenDoc: (String) -> Unit, onOpenEncounter: (String) -> Unit = {}) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val docs by vm.documents.collectAsStateWithLifecycle()
    val inbox = remember(docs, member?.id) {
        docs.filter { it.memberId == member?.id && it.encounterId == null }.sortedByDescending { it.createdAt }
    }
    val reviewedById = remember(inbox) { inbox.associate { it.id to vm.repo.isReviewComplete(it) } }
    val reviewableIds = remember(inbox, reviewedById) {
        inbox.filter { it.isReady && reviewedById[it.id] != true }.map { it.id }
    }

    var selectionMode by rememberSaveable { mutableStateOf(false) }
    var selectedIds by rememberSaveable { mutableStateOf<ArrayList<String>>(arrayListOf()) }
    var attachDocIds by rememberSaveable { mutableStateOf<ArrayList<String>?>(null) }

    LaunchedEffect(member?.id) {
        selectionMode = false
        selectedIds = arrayListOf()
        attachDocIds = null
    }

    fun exitSelection() {
        selectionMode = false
        selectedIds = arrayListOf()
    }

    val inboxIdSet = remember(inbox) { inbox.map { it.id }.toSet() }
    val effectiveSelected = remember(selectedIds, inboxIdSet) {
        selectedIds.filter { it in inboxIdSet }.toSet()
    }

    BackHandler(enabled = selectionMode) { exitSelection() }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text(if (selectionMode) "已选 ${effectiveSelected.size} 份" else "待整理单据") },
            navigationIcon = {
                IconButton(onClick = { if (selectionMode) exitSelection() else onBack() }) {
                    Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = if (selectionMode) "退出批量选择" else "返回")
                }
            },
            actions = {
                if (inbox.isNotEmpty() || selectionMode) {
                    TextButton(onClick = { if (selectionMode) exitSelection() else selectionMode = true }) {
                        Text(if (selectionMode) "取消" else "选择")
                    }
                }
                if (!selectionMode && inbox.isNotEmpty()) {
                    TextButton(onClick = {
                        if (reviewableIds.isNotEmpty()) {
                            vm.enqueueReview(reviewableIds)
                        } else {
                            vm.toast("待整理单据都已核对过或还在识别中，可直接添加到就诊")
                        }
                    }) { Text("全部核对") }
                }
            }
        )

        Column(Modifier.fillMaxSize()) {
            LazyColumn(
                modifier = Modifier.weight(1f).fillMaxWidth(),
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                if (inbox.isEmpty()) {
                    item(key = "empty_inbox") {
                        Text("所有文件都已添加到就诊，没有待整理的单据", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                } else {
                    item(key = "inbox_hint") {
                        Text("点卡片看原件，或勾选后一起添加到就诊", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    val byDay = inbox.groupBy { inboxLocalDate(it.createdAt) }
                    byDay.forEach { (day, groupDocs) ->
                        item(key = "day_hdr_${day}") {
                            Text(
                                formatInboxDayGroupTitle(groupDocs.first().createdAt, groupDocs.size),
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(top = 4.dp)
                            )
                        }
                        items(groupDocs, key = { it.id }) { doc ->
                            val reviewed = reviewedById[doc.id] == true
                            val checked = doc.id in effectiveSelected
                            val knownKindLabel = DocumentKind.fromRaw(doc.documentType)?.label?.takeIf { doc.documentType != null }
                            val statusText = when {
                                !doc.isReady && doc.recognitionError == null -> "识别中…可先添加"
                                !doc.isReady -> "未识别出文字 · 原件可查看"
                                reviewed -> "指标已核对"
                                else -> "待核对指标"
                            }
                            val metaText = listOfNotNull(knownKindLabel, statusText).joinToString(" · ")

                            Card(
                                onClick = { if (selectionMode) {
                                    selectedIds = ArrayList(if (checked) selectedIds - doc.id else selectedIds + doc.id)
                                } else {
                                    onOpenDoc(doc.id)
                                } },
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Row(
                                    Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    if (selectionMode) {
                                        Checkbox(
                                            checked = checked,
                                            onCheckedChange = { selectedIds = ArrayList(if (checked) selectedIds - doc.id else selectedIds + doc.id) }
                                        )
                                    }
                                    DocThumbnail(vm.repo, doc, size = 56.dp)
                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                        Text(doc.title, fontWeight = FontWeight.SemiBold, maxLines = 2)
                                        Text(
                                            formatInboxAddedTime(doc.createdAt),
                                            style = MaterialTheme.typography.bodySmall,
                                            fontWeight = FontWeight.Medium,
                                            color = MaterialTheme.colorScheme.onSurface
                                        )
                                        Text(
                                            metaText,
                                            style = MaterialTheme.typography.bodySmall,
                                            color = if (!doc.isReady && doc.recognitionError != null) Brand.abnormal else MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                    }
                                }
                                if (!selectionMode) {
                                    Row(
                                        Modifier.fillMaxWidth().padding(horizontal = 12.dp).padding(bottom = 4.dp),
                                        horizontalArrangement = Arrangement.End
                                    ) {
                                        if (doc.isReady) {
                                            TextButton(
                                                onClick = { vm.enqueueReview(listOf(doc.id)) },
                                                contentPadding = PaddingValues(horizontal = 10.dp)
                                            ) { Text("核对指标", maxLines = 1) }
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
                Surface(tonalElevation = 3.dp, modifier = Modifier.fillMaxWidth()) {
                    Column(
                        Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Text("已勾选 ${effectiveSelected.size} 份", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
                            TextButton(onClick = {
                                selectedIds = if (effectiveSelected.size == inbox.size) arrayListOf() else ArrayList(inbox.map { it.id })
                            }) { Text(if (effectiveSelected.size == inbox.size) "全不选" else "全选") }
                        }
                        Button(
                            onClick = {
                                if (effectiveSelected.isEmpty()) return@Button
                                attachDocIds = ArrayList(inbox.filter { it.id in effectiveSelected }.map { it.id })
                            },
                            enabled = effectiveSelected.isNotEmpty(),
                            modifier = Modifier.fillMaxWidth().height(50.dp),
                            shape = RoundedCornerShape(14.dp)
                        ) {
                            Text(
                                if (effectiveSelected.isEmpty()) "请先勾选文件" else "添加到就诊（${effectiveSelected.size} 份）",
                                maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                            )
                        }
                        OutlinedButton(
                            onClick = {
                                val chosenIds = inbox.filter { it.id in effectiveSelected && it.isReady }.map { it.id }
                                if (chosenIds.isEmpty()) {
                                    vm.toast("所选文件还在识别中，可稍后再核对或直接添加到就诊")
                                } else {
                                    exitSelection()
                                    vm.enqueueReview(chosenIds)
                                }
                            },
                            enabled = effectiveSelected.isNotEmpty(),
                            modifier = Modifier.fillMaxWidth().height(46.dp),
                            shape = RoundedCornerShape(14.dp)
                        ) {
                            Text("核对所选（${effectiveSelected.size}）", maxLines = 1)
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

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DocumentViewerScreen(
    vm: MainViewModel, docId: String?, onBack: () -> Unit,
    batchIds: List<String> = emptyList(), onSelectBatchDoc: (String) -> Unit = {},
    onOpenEncounter: (String) -> Unit = {}
) {
    val docs by vm.documents.collectAsStateWithLifecycle()
    val doc = docs.firstOrNull { it.id == docId }
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()
    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text(doc?.title ?: "查看原件", maxLines = 1) },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } },
            actions = {
                if (doc != null) {
                    IconButton(onClick = {
                        scope.launch {
                            val ok = shareOriginal(context, vm.repo, doc)
                            if (!ok) vm.toast("暂时无法分享该原件")
                        }
                    }) {
                        Icon(Icons.Default.Share, contentDescription = "分享原件")
                    }
                }
            }
        )
        DocumentViewerBody(vm = vm, doc = doc, docsLoaded = vm.documentsLoaded.collectAsStateWithLifecycle().value, onBack = onBack, modifier = Modifier.fillMaxWidth().weight(1f))
        DocumentOwnershipActions(vm = vm, doc = doc, onOpenEncounter = onOpenEncounter, showReviewButton = true)
        val batchPos = batchIds.indexOf(docId)
        if (batchIds.size > 1 && batchPos >= 0) {
            Surface(tonalElevation = 2.dp) {
                Row(
                    Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 12.dp, vertical = 4.dp),
                    horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically
                ) {
                    TextButton(onClick = { onSelectBatchDoc(batchIds[batchPos - 1]) }, enabled = batchPos > 0) { Text("‹ 上一份") }
                    Text("本批第 ${batchPos + 1} / ${batchIds.size} 份", style = MaterialTheme.typography.bodySmall)
                    TextButton(onClick = { onSelectBatchDoc(batchIds[batchPos + 1]) }, enabled = batchPos < batchIds.size - 1) { Text("下一份 ›") }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DocumentViewerDialog(
    vm: MainViewModel, docId: String, onClose: () -> Unit,
    showActions: Boolean = true, onOpenEncounter: (String) -> Unit = {}
) {
    val docs by vm.documents.collectAsStateWithLifecycle()
    val lockEnabled by vm.lockManager.lockEnabled.collectAsStateWithLifecycle()
    val doc = docs.firstOrNull { it.id == docId }
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()
    androidx.compose.ui.window.Dialog(
        onDismissRequest = onClose,
        properties = androidx.compose.ui.window.DialogProperties(
            usePlatformDefaultWidth = false,
            securePolicy = if (lockEnabled) androidx.compose.ui.window.SecureFlagPolicy.SecureOn else androidx.compose.ui.window.SecureFlagPolicy.Inherit
        )
    ) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize().statusBarsPadding()) {
                TopAppBar(
                    title = { Text(doc?.title ?: "查看原件", maxLines = 1) },
                    navigationIcon = { TextButton(onClick = onClose) { Text("返回核对") } },
                    actions = {
                        if (doc != null) {
                            IconButton(onClick = {
                                scope.launch {
                                    val ok = shareOriginal(context, vm.repo, doc)
                                    if (!ok) vm.toast("暂时无法分享该原件")
                                }
                            }) {
                                Icon(Icons.Default.Share, contentDescription = "分享原件")
                            }
                        }
                    }
                )
                DocumentViewerBody(vm = vm, doc = doc, docsLoaded = true, onBack = onClose, modifier = Modifier.fillMaxWidth().weight(1f))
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
}

@Composable
private fun DocumentViewerBody(vm: MainViewModel, doc: DocumentEntity?, docsLoaded: Boolean, onBack: () -> Unit, modifier: Modifier = Modifier) {
    val docId = doc?.id
    var bitmap by remember(docId) { mutableStateOf<Bitmap?>(null) }
    var pageCount by remember(docId) { mutableIntStateOf(0) }
    var pageIdx by remember(docId) { mutableIntStateOf(0) }
    var loadFailed by remember(docId) { mutableStateOf(false) }
    var reloadTick by remember(docId) { mutableIntStateOf(0) }
    var scale by remember { mutableFloatStateOf(1f) }
    var offsetX by remember { mutableFloatStateOf(0f) }
    var offsetY by remember { mutableFloatStateOf(0f) }

    LaunchedEffect(docId, pageIdx, reloadTick) {
        val d = doc ?: return@LaunchedEffect
        loadFailed = false
        val rendered = withContext(Dispatchers.IO) {
            runCatching {
                val file = vm.repo.originalFile(d)
                if (!file.exists()) return@runCatching null
                if (d.mimeType == "application/pdf") {
                    ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { pfd ->
                        PdfRenderer(pfd).use { r ->
                            val count = r.pageCount
                            if (count <= 0) return@runCatching null
                            r.openPage(pageIdx.coerceIn(0, count - 1)).use { page ->
                                val bmp = Bitmap.createBitmap((page.width * 2).coerceAtLeast(1), (page.height * 2).coerceAtLeast(1), Bitmap.Config.ARGB_8888)
                                bmp.eraseColor(android.graphics.Color.WHITE)
                                page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                count to bmp
                            }
                        }
                    }
                } else {
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(file.absolutePath, bounds)
                    var sample = 1
                    while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= 2200) sample *= 2
                    val bmp = BitmapFactory.decodeFile(file.absolutePath, BitmapFactory.Options().apply { inSampleSize = sample })
                        ?: return@runCatching null
                    1 to bmp
                }
            }.getOrNull()
        }
        if (rendered != null) {
            pageCount = rendered.first
            bitmap = rendered.second
            scale = 1f; offsetX = 0f; offsetY = 0f
        } else {
            loadFailed = true
        }
    }

    Column(modifier) {
        Box(
            modifier = Modifier.fillMaxWidth().weight(1f).pointerInput(Unit) {
                detectTransformGestures { _, pan, zoom, _ ->
                    scale = (scale * zoom).coerceIn(1f, 5f)
                    offsetX += pan.x
                    offsetY += pan.y
                }
            },
            contentAlignment = Alignment.Center
        ) {
            when {
                bitmap != null -> Image(
                    bitmap = bitmap!!.asImageBitmap(), contentDescription = "单据原件",
                    contentScale = ContentScale.Fit,
                    modifier = Modifier.fillMaxSize().graphicsLayer(
                        scaleX = scale, scaleY = scale, translationX = offsetX, translationY = offsetY
                    )
                )
                loadFailed || (doc == null && docsLoaded) -> Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(if (doc == null) "未找到该单据记录" else "原件暂时无法打开", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        if (doc != null) OutlinedButton(onClick = { reloadTick++ }) { Text("重试") }
                        Button(onClick = onBack) { Text("返回") }
                    }
                }
                else -> CircularProgressIndicator()
            }
        }
        if (pageCount > 1) {
            Row(Modifier.fillMaxWidth().navigationBarsPadding().padding(12.dp), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = { if (pageIdx > 0) pageIdx-- }, enabled = pageIdx > 0) { Text("上一页") }
                Text("${pageIdx + 1} / $pageCount 页")
                TextButton(onClick = { if (pageIdx < pageCount - 1) pageIdx++ }, enabled = pageIdx < pageCount - 1) { Text("下一页") }
            }
        }
    }
}

private suspend fun shareOriginal(context: android.content.Context, repo: ArchiveRepository, doc: DocumentEntity): Boolean =
    withContext(Dispatchers.IO) {
        runCatching {
            val src = repo.originalFile(doc)
            if (!src.exists()) return@runCatching false
            val exportDir = File(context.cacheDir, "share_exports").apply { mkdirs() }
            val safeName = doc.originalFilename.replace(Regex("[\\\\/:*?\"<>|]"), "_").ifBlank { "单据原件" }
            val dest = File(exportDir, "${System.currentTimeMillis()}_$safeName")
            src.copyTo(dest, overwrite = true)
            exportDir.listFiles()?.filter { it.name != dest.name && System.currentTimeMillis() - it.lastModified() > 3600_000 }?.forEach { it.delete() }
            val uri = androidx.core.content.FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", dest)
            val intent = android.content.Intent(android.content.Intent.ACTION_SEND).apply {
                type = doc.mimeType
                putExtra(android.content.Intent.EXTRA_STREAM, uri)
                clipData = android.content.ClipData.newRawUri(safeName, uri)
                addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            context.startActivity(android.content.Intent.createChooser(intent, "分享原件").addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        }.getOrDefault(false)
    }

private const val SCENE_HOSPITAL = "hospital"
private const val SCENE_EXAM = "exam"
private const val SCENE_CHECKUP = "checkup"

@Composable
private fun SceneOptionCard(glyph: VisitGlyph, label: String, selected: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(14.dp),
        color = if (selected) Brand.primarySoft else MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.45f),
        border = if (selected) BorderStroke(1.5.dp, MaterialTheme.colorScheme.primary) else BorderStroke(1.dp, Color.Transparent),
        modifier = modifier
    ) {
        Column(
            Modifier.fillMaxWidth().padding(vertical = 10.dp, horizontal = 4.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(5.dp)
        ) {
            VisitGlyphIcon(
                glyph,
                if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(24.dp)
            )
            Text(
                label, style = MaterialTheme.typography.labelLarge,
                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                maxLines = 1
            )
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
    prefill: EncounterPrefill? = null
) {
    val activePrefill = if (initial == null) prefill else null
    val initialRawKind = initial?.encounterType ?: activePrefill?.kindRaw ?: "outpatient"
    var scene by remember {
        mutableStateOf(
            when (initialRawKind) {
                "exam" -> SCENE_EXAM
                "checkup" -> SCENE_CHECKUP
                else -> SCENE_HOSPITAL
            }
        )
    }
    var visitSub by remember {
        mutableStateOf(
            when (initialRawKind) {
                "emergency" -> "emergency"
                "inpatient" -> "inpatient"
                else -> "outpatient"
            }
        )
    }
    var hospital by remember { mutableStateOf(initial?.hospital ?: activePrefill?.hospital.orEmpty()) }
    var dept by remember { mutableStateOf(initial?.department.orEmpty()) }
    var diagnosis by remember { mutableStateOf(initial?.diagnosisText.orEmpty()) }
    var summary by remember { mutableStateOf(initial?.summaryText.orEmpty()) }
    var dateMillis by remember { mutableStateOf<Long?>(initial?.encounterDate ?: activePrefill?.dateUtcMillis ?: CalendarDates.todayUtcMillis()) }
    var showExtras by remember {
        mutableStateOf(initial != null && (!initial.diagnosisText.isNullOrBlank() || !initial.summaryText.isNullOrBlank()))
    }

    val prefillParts = buildList {
        if (activePrefill?.hasConfidentDate == true) add("日期")
        if (!activePrefill?.hospital.isNullOrBlank()) add(if (activePrefill?.kindRaw == "checkup") "机构" else "医院")
        if (activePrefill?.kindRaw != null) add("类型")
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Text(
                title ?: if (initial != null) "编辑看病记录" else "记一次看病",
                style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold
            )
        },
        text = {
            Column(Modifier.fillMaxWidth()) {
                Column(
                    Modifier.weight(1f, fill = false).heightIn(max = 420.dp).verticalScroll(androidx.compose.foundation.rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text("类型", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        SceneOptionCard(VisitGlyph.HOSPITAL, "医院就诊", scene == SCENE_HOSPITAL, { scene = SCENE_HOSPITAL }, Modifier.weight(1f))
                        SceneOptionCard(VisitGlyph.LAB_TUBE, "检查检验", scene == SCENE_EXAM, { scene = SCENE_EXAM }, Modifier.weight(1f))
                        SceneOptionCard(VisitGlyph.CHECKUP_SHIELD, "体检中心", scene == SCENE_CHECKUP, { scene = SCENE_CHECKUP }, Modifier.weight(1f))
                    }

                    if (scene == SCENE_HOSPITAL) {
                        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
                            listOf("outpatient" to "门诊", "emergency" to "急诊", "inpatient" to "住院").forEachIndexed { i, (raw, label) ->
                                SegmentedButton(
                                    selected = visitSub == raw, onClick = { visitSub = raw },
                                    shape = SegmentedButtonDefaults.itemShape(index = i, count = 3),
                                    icon = {}
                                ) { Text(label) }
                            }
                        }
                    }

                    CalendarDateField(
                        when (scene) {
                            SCENE_HOSPITAL -> "就诊日期"
                            SCENE_EXAM -> "检查日期"
                            else -> "体检日期"
                        },
                        dateMillis, { dateMillis = it }
                    )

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
                        singleLine = true, modifier = Modifier.fillMaxWidth()
                    )

                    OutlinedTextField(
                        value = dept, onValueChange = { dept = it },
                        label = { Text(if (scene == SCENE_CHECKUP) "科室 / 部门（可选）" else "科室（可选）") },
                        singleLine = true, modifier = Modifier.fillMaxWidth()
                    )

                    if (scene == SCENE_EXAM) {
                        LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            items(listOf("检验科", "放射科", "超声科", "内镜室", "心电图室", "病理科"), key = { it }) { tag ->
                                FilterChip(
                                    selected = dept == tag,
                                    onClick = { dept = if (dept == tag) "" else tag },
                                    label = { Text(tag, style = MaterialTheme.typography.labelSmall) },
                                    modifier = Modifier.height(32.dp)
                                )
                            }
                        }
                    }

                    if (!showExtras) {
                        TextButton(onClick = { showExtras = true }, contentPadding = PaddingValues(0.dp)) {
                            Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(4.dp))
                            Text("补充诊断与备注（可选）", style = MaterialTheme.typography.bodySmall)
                        }
                    } else {
                        OutlinedTextField(
                            value = diagnosis, onValueChange = { diagnosis = it },
                            label = { Text(if (scene == SCENE_HOSPITAL) "诊断（可选）" else "结论 / 诊断（可选）") },
                            modifier = Modifier.fillMaxWidth()
                        )
                        OutlinedTextField(
                            value = summary, onValueChange = { summary = it },
                            label = { Text(if (scene == SCENE_HOSPITAL) "摘要 / 医嘱（可选）" else "摘要 / 备注（可选）") },
                            modifier = Modifier.fillMaxWidth()
                        )
                    }
                }

                if (prefillParts.isNotEmpty()) {
                    Spacer(Modifier.height(8.dp))
                    Text(
                        "已预填识别出的${prefillParts.joinToString("、")}，可修改",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary
                    )
                }

                Spacer(Modifier.height(12.dp))
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Button(
                        onClick = {
                            val type = when (scene) {
                                SCENE_HOSPITAL -> visitSub
                                SCENE_EXAM -> "exam"
                                else -> "checkup"
                            }
                            onSave(dateMillis ?: CalendarDates.todayUtcMillis(), hospital, dept, diagnosis, summary, type)
                        },
                        modifier = Modifier.fillMaxWidth().height(50.dp),
                        shape = RoundedCornerShape(14.dp)
                    ) {
                        Text(confirmLabel ?: if (initial != null) "保存修改" else "保存", style = MaterialTheme.typography.titleSmall)
                    }
                    TextButton(onClick = onDismiss, modifier = Modifier.fillMaxWidth()) {
                        Text("取消", style = MaterialTheme.typography.titleSmall)
                    }
                }
            }
        },
        confirmButton = {}
    )
}

@Composable
fun ManualObservationDialog(vm: MainViewModel, encounterId: String?, preselectedIndicator: IndicatorEntity? = null, onDismiss: () -> Unit) {
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val member by vm.currentMember.collectAsStateWithLifecycle()
    var query by remember { mutableStateOf(preselectedIndicator?.canonicalName ?: "") }
    var value by remember { mutableStateOf("") }
    var unit by remember { mutableStateOf(preselectedIndicator?.commonUnits?.firstOrNull() ?: "") }
    var low by remember { mutableStateOf("") }
    var high by remember { mutableStateOf("") }
    var dateMillis by remember { mutableStateOf<Long?>(com.cdcloud.medarchive.core.backup.CalendarDates.todayUtcMillis()) }
    var selectedEncounterId by remember { mutableStateOf(encounterId) }
    val memberEncounters = remember(encounters, member?.id) { encounters.filter { it.memberId == member?.id } }
    val suggestions = remember(query, indicators) {
        if (query.isBlank()) indicators.take(8)
        else indicators.filter { it.canonicalName.contains(query, true) || it.aliases.any { a -> a.contains(query, true) } }.take(6)
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("录入指标") },
        text = {
            Column(Modifier.verticalScroll(androidx.compose.foundation.rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(value = query, onValueChange = { query = it }, label = { Text("指标名称（可搜索或新建）") }, singleLine = true)
                if (preselectedIndicator == null && query.isNotBlank()) {
                    LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        items(suggestions, key = { it.id }) { ind ->
                            AssistChip(onClick = { query = ind.canonicalName; if (unit.isBlank()) unit = ind.commonUnits.firstOrNull().orEmpty() }, label = { Text(ind.canonicalName) })
                        }
                    }
                }
                OutlinedTextField(value = value, onValueChange = { value = it }, label = { Text("数值或结果（如 7.2 / 阴性）") }, singleLine = true)
                OutlinedTextField(value = unit, onValueChange = { unit = it }, label = { Text("单位") }, singleLine = true)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(value = low, onValueChange = { low = it }, label = { Text("参考下限") }, modifier = Modifier.weight(1f), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true)
                    OutlinedTextField(value = high, onValueChange = { high = it }, label = { Text("参考上限") }, modifier = Modifier.weight(1f), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true)
                }
                CalendarDateField("检测日期", dateMillis, { dateMillis = it })
                if (preselectedIndicator == null) {
                    SimpleDropdownRow(
                        label = "关联看病（可选）",
                        selectedText = selectedEncounterId?.let { id -> memberEncounters.firstOrNull { it.id == id }?.let { "${it.encounterDate?.let { d -> ArchiveRepository.formatDate(d) } ?: "未定"} · ${it.hospital ?: "看病"}" } } ?: "不关联就诊",
                        options = listOf(null to "不关联就诊") + memberEncounters.map { enc ->
                            (enc.id as String?) to "${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: "看病"}"
                        },
                        onSelect = { selectedEncounterId = it }
                    )
                }
            }
        },
        confirmButton = {
            TextButton(onClick = {
                if (query.isNotBlank() && value.isNotBlank()) {
                    val utcDay = dateMillis ?: com.cdcloud.medarchive.core.backup.CalendarDates.todayUtcMillis()
                    val localStart = com.cdcloud.medarchive.core.backup.CalendarDates.utcMillisToLocalDate(utcDay)
                        .atStartOfDay(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli()
                    vm.addManualObservation(query.trim(), value, unit, low, high, localStart, selectedEncounterId)
                    onDismiss()
                }
            }) { Text("保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
    )
}
