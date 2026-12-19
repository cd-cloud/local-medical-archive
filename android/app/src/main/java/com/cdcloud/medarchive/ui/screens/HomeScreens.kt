package com.cdcloud.medarchive.ui.screens

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Inbox
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.cdcloud.medarchive.core.parser.ObservationAbnormality
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.ZoneId
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

@Composable
fun MemberSwitcherMenu(vm: MainViewModel, current: MemberEntity?) {
    val members by vm.members.collectAsStateWithLifecycle()
    var expanded by remember { mutableStateOf(false) }
    var showAdd by remember { mutableStateOf(false) }
    var exitDemoMode by remember { mutableStateOf(false) }
    var migrateDemoDocs by remember { mutableStateOf(true) }
    var demoDocsToMigrate by remember { mutableStateOf(0) }
    val scope = rememberCoroutineScope()
    Box {
        AssistChip(
            onClick = { expanded = true },
            label = { Text(current?.displayName ?: "选择成员", maxLines = 1) },
            trailingIcon = { Icon(Icons.Default.ArrowDropDown, contentDescription = null) }
        )
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            members.forEach { m ->
                DropdownMenuItem(
                    text = { Text(m.displayName + (m.birthYear?.let { "（${it}）" } ?: "") + if (m.id == current?.id) " ✓" else "") },
                    onClick = { vm.selectMember(m.id); expanded = false }
                )
            }
            HorizontalDivider()
            if (current?.isDemo == true) {
                DropdownMenuItem(text = { Text("建我自己的档案（退出演示）") }, onClick = {
                    expanded = false
                    exitDemoMode = true
                    migrateDemoDocs = true
                    scope.launch {
                        demoDocsToMigrate = vm.repo.countRealDocsInDemo()
                        if (demoDocsToMigrate == 0) showAdd = true
                    }
                })
            }
            DropdownMenuItem(text = { Text("添加家庭成员") }, onClick = {
                expanded = false
                exitDemoMode = false
                migrateDemoDocs = true
                showAdd = true
            })
        }
    }
    if (exitDemoMode && !showAdd && demoDocsToMigrate > 0) {
        AlertDialog(
            onDismissRequest = { exitDemoMode = false; demoDocsToMigrate = 0 },
            title = { Text("保留已导入的单据？") },
            text = { Text("演示档案中有 $demoDocsToMigrate 份你导入的真实单据。退出演示时可一并迁入你的新档案（放在待整理中）。") },
            confirmButton = {
                TextButton(onClick = { migrateDemoDocs = true; demoDocsToMigrate = 0; showAdd = true }) { Text("保留并迁出") }
            },
            dismissButton = {
                TextButton(onClick = { migrateDemoDocs = false; demoDocsToMigrate = 0; showAdd = true }) { Text("不保留") }
            }
        )
    }
    if (showAdd) {
        var name by remember { mutableStateOf("") }
        var birthYear by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { showAdd = false },
            title = { Text(if (exitDemoMode) "建立我的档案" else "添加家庭成员") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("称呼（如 爸爸、女儿）") }, singleLine = true)
                    OutlinedTextField(
                        value = birthYear,
                        onValueChange = { birthYear = it.filter { ch -> ch.isDigit() }.take(4) },
                        label = { Text("出生年份（可选，便于区分同名）") },
                        keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(keyboardType = androidx.compose.ui.text.input.KeyboardType.Number),
                        singleLine = true
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    val year = birthYear.toIntOrNull()
                    if (name.isNotBlank()) {
                        vm.createMember(name, birthYear = year, exitDemo = exitDemoMode, migrateDemoDocs = migrateDemoDocs)
                        showAdd = false
                        exitDemoMode = false
                    }
                }) { Text("保存") }
            },
            dismissButton = { TextButton(onClick = { showAdd = false; exitDemoMode = false }) { Text("取消") } }
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeTimelineScreen(
    vm: MainViewModel,
    recordsSub: Int,
    onRecordsSubChange: (Int) -> Unit,
    onOpenInbox: () -> Unit,
    onOpenAllFiles: () -> Unit,
    onOpenDoc: (String) -> Unit,
    onOpenEncounter: (String) -> Unit,
    onOpenSearch: () -> Unit,
    onOpenIndicator: (String) -> Unit,
    onManualAddObs: () -> Unit,
    onReview: (String) -> Unit,
    pendingShareBatchCount: Int = 0,
    onOpenPendingShares: () -> Unit = {},
    onAdd: () -> Unit
) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val docs by vm.documents.collectAsStateWithLifecycle()
    val observations by vm.observations.collectAsStateWithLifecycle()

    val indicators by vm.indicators.collectAsStateWithLifecycle()
    val memberEncounters = remember(encounters, member) { encounters.filter { it.memberId == member?.id } }
    val memberDocs = remember(docs, member) {
        docs.filter { it.memberId == member?.id }.sortedByDescending { it.createdAt }
    }
    val inboxDocs = remember(memberDocs) { memberDocs.filter { it.encounterId == null } }
    val indStats = remember(observations, member, indicators) { computeIndicatorStats(observations, indicators, member?.id) }
    val abnormalByEnc = remember(observations) {
        observations.groupBy { it.encounterId }.mapValues { (_, list) -> list.count {
            ObservationAbnormality.isAbnormal(it.valueNumeric, it.valueText, it.referenceLow, it.referenceHigh)
        } }
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        item {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                MemberSwitcherMenu(vm = vm, current = member)
                Spacer(Modifier.width(8.dp))
                if (member?.isDemo == true) {
                    Text("虚构演示数据", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary)
                }
            }
        }
        item {
            Surface(
                onClick = onOpenSearch,
                shape = MaterialTheme.shapes.large,
                tonalElevation = 2.dp,
                modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)
            ) {
                Row(Modifier.padding(horizontal = 16.dp, vertical = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.Search, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    Spacer(Modifier.width(10.dp))
                    Text("搜索报告、病历、发票", color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        if (pendingShareBatchCount > 0) {
            item {
                Card(
                    onClick = onOpenPendingShares,
                    colors = CardDefaults.cardColors(containerColor = Brand.primarySoft),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(Modifier.padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Default.Inbox, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(8.dp))
                        Text(
                            "有 $pendingShareBatchCount 批分享资料待选家人 ›",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.primary
                        )
                    }
                }
            }
        }
        if (memberDocs.isNotEmpty()) {
            item {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text("最近保存", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    Spacer(Modifier.weight(1f))
                    TextButton(onClick = onOpenAllFiles, contentPadding = PaddingValues(0.dp)) {
                        Text("全部文件 (${memberDocs.size}) ›", style = MaterialTheme.typography.bodyMedium)
                    }
                }
            }
            items(memberDocs.take(3), key = { "recent_${it.id}" }) { doc ->
                RecentDocCard(vm = vm, doc = doc, siblings = memberDocs, onOpen = { onOpenDoc(doc.id) }, onReview = { onReview(doc.id) })
            }
        }
        if (inboxDocs.isNotEmpty()) {
            item {
                Card(
                    onClick = onOpenInbox,
                    colors = CardDefaults.cardColors(containerColor = Brand.primarySoft),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Default.Inbox, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(10.dp))
                        Column(Modifier.weight(1f)) {
                            Text("待整理 ${inboxDocs.size} 份 ›", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
                            Text("单据已保存，可核对指标或添加到就诊", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        }
        if (memberEncounters.isEmpty() && memberDocs.isEmpty()) {
            item {
                Card(Modifier.fillMaxWidth().padding(top = 12.dp)) {
                    Column(Modifier.padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Text("拍下第一张化验单", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.height(8.dp))
                        Text("拍照、选图或导入 PDF，保存后随时可慢慢整理", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Spacer(Modifier.height(16.dp))
                        Button(onClick = onAdd) { Text("拍第一张单据或传报告") }
                    }
                }
            }
        } else {
            // 分段切换器始终位于同一列表固定位置，两个 tab 在同一个 LazyColumn 内切换，杜绝布局跳变
            item {
                SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(top = 4.dp)) {
                    SegmentedButton(selected = recordsSub == 0, onClick = { onRecordsSubChange(0) }, shape = SegmentedButtonDefaults.itemShape(index = 0, count = 2)) {
                        Text("按次就诊")
                    }
                    SegmentedButton(selected = recordsSub == 1, onClick = { onRecordsSubChange(1) }, shape = SegmentedButtonDefaults.itemShape(index = 1, count = 2)) {
                        Text("指标趋势")
                    }
                }
            }
            if (recordsSub == 1) {
                indicatorsOverviewItems(stats = indStats, onOpenIndicator = onOpenIndicator, onManualAdd = onManualAddObs)
            } else {
                if (memberEncounters.isEmpty()) {
                    item {
                        Text("还没有看病记录，可把上方「待整理」的文件添加到就诊，或点「新建就诊」。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                val grouped = memberEncounters.groupBy { enc ->
                    enc.encounterDate?.let { com.cdcloud.medarchive.core.backup.CalendarDates.utcMillisToLocalDate(it).year } ?: 0
                }.toSortedMap(compareByDescending { it })
                grouped.forEach { (year, list) ->
                    item { Text(if (year > 0) "${year}年" else "未定日期", style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 6.dp)) }
                    items(list, key = { it.id }) { enc ->
                        val encDocs = docs.count { it.encounterId == enc.id }
                        val abnormal = abnormalByEnc[enc.id] ?: 0
                        Card(onClick = { onOpenEncounter(enc.id) }, modifier = Modifier.fillMaxWidth()) {
                            Column(Modifier.padding(14.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定日期",
                                        fontWeight = FontWeight.SemiBold
                                    )
                                    Spacer(Modifier.width(8.dp))
                                    Badge { Text(encounterKindLabel(enc.encounterType)) }
                                    if (abnormal > 0) {
                                        Spacer(Modifier.width(6.dp))
                                        Badge(containerColor = Brand.abnormal.copy(alpha = 0.12f), contentColor = Brand.abnormal) { Text("$abnormal 项异常") }
                                    }
                                    Spacer(Modifier.weight(1f))
                                    if (encDocs > 0) Text("$encDocs 份单据", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                if (!enc.hospital.isNullOrBlank()) {
                                    Text(listOfNotNull(enc.hospital, enc.department?.takeIf { it.isNotBlank() }).joinToString(" · "),
                                        style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(top = 4.dp))
                                }
                                if (!enc.diagnosisText.isNullOrBlank()) {
                                    Text(enc.diagnosisText.replace(";", " · ").replace("；", " · "),
                                        style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 4.dp))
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
private fun RecentDocCard(vm: MainViewModel, doc: DocumentEntity, siblings: List<DocumentEntity>, onOpen: () -> Unit, onReview: () -> Unit) {
    val kind = com.cdcloud.medarchive.core.model.DocumentKind.fromRaw(doc.documentType)
    val kindLabel = kind?.label ?: "单据"
    val dateLabel = doc.documentDate?.let { ArchiveRepository.formatDate(it) } ?: "报告日期待补"
    val reviewComplete = remember(doc.id, doc.candidatesJson, doc.confirmedIndices, doc.rejectedIndices, doc.isReady) {
        vm.repo.isReviewComplete(doc)
    }
    val searchable = remember(doc.id, doc.title, doc.hospital, doc.ocrText, doc.documentDate, doc.originalFilename) {
        com.cdcloud.medarchive.core.search.DocumentSearchEngine.SearchableDocument(
            id = doc.id, title = doc.title, hospital = doc.hospital, documentTypeLabel = kindLabel,
            originalFilename = doc.originalFilename, ocrText = doc.ocrText,
            documentDateEpochMillis = doc.documentDate, createdAtEpochMillis = doc.createdAt, memberId = doc.memberId
        )
    }
    val hasSimilar = remember(doc.id, doc.documentDate, doc.hospital, doc.documentType, siblings.size) {
        siblings.any { it.id != doc.id && it.documentDate == doc.documentDate && it.hospital == doc.hospital && it.documentType == doc.documentType }
    }
    val discriminator = remember(searchable) { com.cdcloud.medarchive.core.search.DocumentSearchEngine.distinguishingLabel(searchable) }
    val saveTime = remember(doc.createdAt) {
        Instant.ofEpochMilli(doc.createdAt).atZone(ZoneId.systemDefault()).format(java.time.format.DateTimeFormatter.ofPattern("HH:mm"))
    }
    val needsReview = doc.isReady && !reviewComplete && doc.encounterId == null
    Card(onClick = onOpen, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    listOfNotNull(kindLabel, doc.hospital?.takeIf { it.isNotBlank() }).joinToString(" · "),
                    fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis
                )
                Text(
                    listOfNotNull(
                        dateLabel,
                        if (hasSimilar) "存于 $saveTime" else null,
                        if (!doc.isReady) "已存原件，识别未完成也可查看" else null
                    ).joinToString(" · "),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                if (discriminator != null) {
                    Text(discriminator, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                }
            }
            if (needsReview) {
                TextButton(onClick = onReview) { Text("核对") }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AllFilesScreen(vm: MainViewModel, onBack: () -> Unit, onOpenDoc: (String) -> Unit) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val docs by vm.documents.collectAsStateWithLifecycle()
    val memberDocs = remember(docs, member) {
        docs.filter { it.memberId == member?.id }.sortedByDescending { it.createdAt }
    }
    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text("全部文件（${memberDocs.size}）") },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } }
        )
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (memberDocs.isEmpty()) {
                item { Text("还没有保存文件", color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            items(memberDocs, key = { it.id }) { doc ->
                RecentDocCard(vm = vm, doc = doc, siblings = memberDocs, onOpen = { onOpenDoc(doc.id) }, onReview = { vm.enqueueReview(listOf(doc.id)) })
            }
        }
    }
}

fun encounterKindLabel(raw: String): String = when (raw) {
    "outpatient" -> "门诊"
    "emergency" -> "急诊"
    "inpatient" -> "住院"
    "exam" -> "检查检验"
    "checkup" -> "体检"
    else -> "其他"
}

private data class IndicatorStats(
    val byInd: Map<String, List<ObservationEntity>>,
    val active: List<IndicatorEntity>,
    val abnormal: List<IndicatorEntity>
)

private fun computeIndicatorStats(observations: List<ObservationEntity>, indicators: List<IndicatorEntity>, memberId: String?): IndicatorStats {
    val byInd = observations.filter { it.memberId == memberId }.groupBy { it.indicatorId }
    val active = indicators.filter { byInd[it.id]?.isNotEmpty() == true && it.isActive }
    val abnormal = active.filter { ind ->
        byInd[ind.id]?.lastOrNull()?.let {
            ObservationAbnormality.isAbnormal(it.valueNumeric, it.valueText, it.referenceLow, it.referenceHigh)
        } == true
    }
    return IndicatorStats(byInd, active, abnormal)
}

@Composable
fun IndicatorsOverviewScreen(vm: MainViewModel, onOpenIndicator: (String) -> Unit, onManualAdd: () -> Unit) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    val observations by vm.observations.collectAsStateWithLifecycle()
    val stats = remember(observations, member, indicators) { computeIndicatorStats(observations, indicators, member?.id) }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        indicatorsOverviewItems(stats = stats, onOpenIndicator = onOpenIndicator, onManualAdd = onManualAdd)
    }
}

private fun androidx.compose.foundation.lazy.LazyListScope.indicatorsOverviewItems(
    stats: IndicatorStats,
    onOpenIndicator: (String) -> Unit,
    onManualAdd: () -> Unit
) {
    item {
        Row(Modifier.fillMaxWidth().padding(top = 4.dp), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            Text("指标趋势", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            FilledTonalButton(onClick = onManualAdd) { Text("+ 手动记一项") }
        }
    }
    if (stats.active.isEmpty()) {
        item { Text("还没有指标记录。拍一张化验单确认后自动绘制曲线，也可点上方手动记一项。", color = MaterialTheme.colorScheme.onSurfaceVariant) }
    }
    if (stats.abnormal.isNotEmpty()) {
        item { Text("需要关注（${stats.abnormal.size} 项异常）", style = MaterialTheme.typography.labelLarge, color = Brand.abnormal) }
        items(stats.abnormal, key = { "abn_${it.id}" }) { ind ->
            IndicatorRowCard(ind, stats.byInd[ind.id].orEmpty(), onOpenIndicator)
        }
    }
    if (stats.active.isNotEmpty()) {
        item { Text("全部指标（${stats.active.size} 项）", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        items(stats.active, key = { it.id }) { ind ->
            IndicatorRowCard(ind, stats.byInd[ind.id].orEmpty(), onOpenIndicator)
        }
    }
}

@Composable
private fun IndicatorRowCard(ind: IndicatorEntity, records: List<ObservationEntity>, onClick: (String) -> Unit) {
    val latest = records.lastOrNull()
    val isAbn = latest?.let { ObservationAbnormality.isAbnormal(it.valueNumeric, it.valueText, it.referenceLow, it.referenceHigh) } == true
    Card(onClick = { onClick(ind.id) }, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(ind.canonicalName, fontWeight = FontWeight.SemiBold, color = if (isAbn) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                Text("${ind.categoryName} · ${records.size} 次记录", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (latest != null) {
                val flag = ObservationAbnormality.flag(latest.valueNumeric, latest.valueText, latest.referenceLow, latest.referenceHigh)
                val value = latest.valueText ?: latest.valueNumeric?.let { if (it % 1.0 == 0.0) it.toLong().toString() else it.toString() }.orEmpty()
                Text("$value ${latest.unit.orEmpty()}${flag?.let { " $it" } ?: ""}", fontWeight = FontWeight.SemiBold, color = if (isAbn) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun IndicatorTrendScreen(vm: MainViewModel, indicatorId: String?, onBack: () -> Unit) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    val observations by vm.observations.collectAsStateWithLifecycle()
    var showAdd by remember { mutableStateOf(false) }
    val ind = indicators.firstOrNull { it.id == indicatorId } ?: return
    val records = observations.filter { it.memberId == member?.id && it.indicatorId == ind.id }
    val numericPoints = records.filter { it.valueNumeric != null }
    val unit = records.lastOrNull()?.unit ?: ind.commonUnits.firstOrNull().orEmpty()
    val ref = records.lastOrNull { it.referenceLow != null || it.referenceHigh != null }
    var editingObs by remember { mutableStateOf<ObservationEntity?>(null) }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text("${ind.canonicalName} 趋势") },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } },
            actions = { TextButton(onClick = { showAdd = true }) { Text("记一项") } }
        )
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item {
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(16.dp)) {
                        Text("单位：${unit.ifEmpty { "无单位" }}（${records.size} 条）", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Spacer(Modifier.height(12.dp))
                        if (numericPoints.size >= 2) {
                            TrendChartCanvas(points = numericPoints, refLow = ref?.referenceLow, refHigh = ref?.referenceHigh, modifier = Modifier.fillMaxWidth().height(210.dp))
                        } else {
                            Text(if (numericPoints.isEmpty()) "已记录文字结果，见下方列表" else "已记录 1 次结果，下次复查录入后即可看到变化趋势", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            item { Text("点击单条记录可修改数值、参考范围或删除", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            items(records.asReversed(), key = { it.id }) { obs ->
                val flag = ObservationAbnormality.flag(obs.valueNumeric, obs.valueText, obs.referenceLow, obs.referenceHigh)
                val v = obs.valueText ?: obs.valueNumeric?.toString().orEmpty()
                Card(onClick = { editingObs = obs }, modifier = Modifier.fillMaxWidth()) {
                    Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                        Text(ArchiveRepository.formatInstantDate(obs.observedAt), color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text("$v ${obs.unit.orEmpty()}${flag?.let { " $it" } ?: ""}  ›", fontWeight = FontWeight.SemiBold, color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                    }
                }
            }
        }
    }
    if (showAdd) {
        ManualObservationDialog(vm = vm, encounterId = null, preselectedIndicator = ind, onDismiss = { showAdd = false })
    }
    editingObs?.let { obs -> ObservationEditDialog(vm, obs, ind.canonicalName, onDismiss = { editingObs = null }) }
}

@Composable
fun TrendChartCanvas(points: List<ObservationEntity>, refLow: Double?, refHigh: Double?, modifier: Modifier = Modifier) {
    val lineColor = MaterialTheme.colorScheme.primary
    val abnormalColor = Brand.abnormal
    val refColor = Color.Gray
    Canvas(modifier = modifier) {
        val nums = points.mapNotNull { it.valueNumeric } + listOfNotNull(refLow, refHigh)
        if (nums.size < 2) return@Canvas
        val lo0 = nums.min()
        val hi0 = nums.max()
        val span = (hi0 - lo0).takeIf { it > 1e-6 } ?: max(abs(hi0) * 0.2, 2.0)
        val pad = max(span * 0.14, 0.3)
        val minY = if (lo0 >= 0) max(0.0, lo0 - pad) else lo0 - pad
        val maxY = hi0 + pad
        fun yOf(v: Double): Float = (size.height - 20f - ((v - minY) / (maxY - minY)).toFloat() * (size.height - 40f))
        val stepX = if (points.size > 1) (size.width - 40f) / (points.size - 1) else 0f
        fun xOf(i: Int): Float = 20f + i * stepX

        listOfNotNull(refLow, refHigh).forEach { rv ->
            val y = yOf(rv)
            drawLine(refColor, Offset(16f, y), Offset(size.width - 16f, y), strokeWidth = 2f)
        }
        val path = Path()
        points.forEachIndexed { i, p ->
            val v = p.valueNumeric ?: return@forEachIndexed
            if (i == 0) path.moveTo(xOf(i), yOf(v)) else path.lineTo(xOf(i), yOf(v))
        }
        drawPath(path, lineColor, style = Stroke(width = 5f))
        points.forEachIndexed { i, p ->
            val v = p.valueNumeric ?: return@forEachIndexed
            val abn = (refHigh != null && v > refHigh) || (refLow != null && v < refLow)
            drawCircle(if (abn) abnormalColor else lineColor, radius = 7f, center = Offset(xOf(i), yOf(v)))
        }
    }
}
