package com.cdcloud.medarchive.ui.screens

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Inbox
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import com.cdcloud.medarchive.ui.AppAlertDialog as AlertDialog
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.text.style.TextOverflow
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
fun MemberSwitcherMenu(
    vm: MainViewModel,
    current: MemberEntity?,
    onSelect: ((MemberEntity) -> Unit)? = null,
    compact: Boolean = true,
    showManagementActions: Boolean = true
) {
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
            label = {
                Text(
                    current?.displayName ?: "选择成员",
                    style = if (compact) MaterialTheme.typography.bodyMedium else MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1
                )
            },
            trailingIcon = { Icon(Icons.Default.ArrowDropDown, contentDescription = null) },
            modifier = if (compact) Modifier.heightIn(min = 38.dp) else Modifier.heightIn(min = 48.dp)
        )
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            members.forEach { m ->
                DropdownMenuItem(
                    leadingIcon = {
                        if (m.id == current?.id) Icon(Icons.Default.Check, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    },
                    text = {
                        Text(
                            m.displayName + (m.birthYear?.let { "（${it}）" } ?: "") + if (m.isDemo) "（演示）" else "",
                            fontWeight = if (m.id == current?.id) FontWeight.SemiBold else FontWeight.Normal,
                            color = if (m.id == current?.id) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface
                        )
                    },
                    onClick = {
                        if (onSelect != null) onSelect(m) else vm.selectMember(m.id)
                        expanded = false
                    }
                )
            }
            if (showManagementActions) {
                HorizontalDivider()
                if (current?.isDemo == true) {
                    DropdownMenuItem(text = { Text("建我自己的档案（退出演示）") }, onClick = {
                        expanded = false
                        exitDemoMode = true
                        migrateDemoDocs = true
                        scope.launch {
                            demoDocsToMigrate = vm.repo.countRealDocsInDemo()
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
    }
    if (exitDemoMode && !showAdd) {
        AlertDialog(
            onDismissRequest = { exitDemoMode = false; demoDocsToMigrate = 0 },
            title = { Text("退出演示，建立正式档案") },
            text = { Text("你真实导入的单据（$demoDocsToMigrate 份）和手录的就诊、指标都会保留迁入新档案；系统虚构的演示内容不会带入，原件不会删除。继续后请输入你的称呼。") },
            confirmButton = {
                TextButton(onClick = { migrateDemoDocs = true; showAdd = true }) { Text("继续") }
            },
            dismissButton = {
                TextButton(onClick = { exitDemoMode = false; demoDocsToMigrate = 0 }) { Text("取消") }
            }
        )
    }
    if (showAdd) {
        var name by rememberSaveable(exitDemoMode) { mutableStateOf("") }
        var birthYear by rememberSaveable(exitDemoMode) { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { showAdd = false; exitDemoMode = false },
            modifier = Modifier.imePadding(),
            title = { Text(if (exitDemoMode) "建立自己的正式档案" else "添加家庭成员") },
            text = {
                Column(Modifier.heightIn(max = 300.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("称呼（如 老伴、本人）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(
                        value = birthYear,
                        onValueChange = { birthYear = it.filter { ch -> ch.isDigit() }.take(4) },
                        label = { Text("出生年份（可选，便于区分同名）") },
                        keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(keyboardType = androidx.compose.ui.text.input.KeyboardType.Number),
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            },
            confirmButton = {
                TextButton(
                    enabled = name.isNotBlank(),
                    onClick = {
                        val year = birthYear.toIntOrNull()
                        if (name.isNotBlank()) {
                            vm.createMember(name, birthYear = year, exitDemo = exitDemoMode, migrateDemoDocs = true)
                            showAdd = false
                            exitDemoMode = false
                        }
                    }
                ) { Text("保存") }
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
        modifier = Modifier.fillMaxSize().statusBarsPadding(),
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        item {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                MemberSwitcherMenu(vm = vm, current = member, compact = false)
                Spacer(Modifier.width(8.dp))
                if (member?.isDemo == true) {
                    Text("虚构演示数据", style = MaterialTheme.typography.bodySmall, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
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
                    Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Default.Inbox, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                        Spacer(Modifier.width(8.dp))
                        Text(
                            "有 $pendingShareBatchCount 批分享资料待选家人",
                            style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.weight(1f)
                        )
                        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                    }
                }
            }
        }
        if (inboxDocs.isNotEmpty()) {
            item {
                Card(
                    onClick = onOpenInbox,
                    colors = CardDefaults.cardColors(containerColor = Brand.primarySoft),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Default.Inbox, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(22.dp))
                        Spacer(Modifier.width(10.dp))
                        Column(Modifier.weight(1f)) {
                            Text("待整理 ${inboxDocs.size} 份", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary)
                            Text("单据已存好，可核对指标或添加到就诊", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                    }
                }
            }
        }
        if (memberDocs.isNotEmpty()) {
            item {
                Row(
                    Modifier.fillMaxWidth().heightIn(min = 44.dp).clickable(onClick = onOpenAllFiles),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("最近保存", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                    Text("全部文件 (${memberDocs.size})", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.primary)
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(20.dp))
                }
            }
            items(memberDocs.take(3), key = { "recent_${it.id}" }) { doc ->
                RecentDocCard(vm = vm, doc = doc, siblings = memberDocs, onOpen = { onOpenDoc(doc.id) })
            }
        }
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
            if (memberEncounters.isEmpty() && memberDocs.isEmpty()) {
                item {
                    Card(Modifier.fillMaxWidth().padding(top = 12.dp)) {
                        Column(Modifier.padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                            Text("拍下第一张化验单", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                            Spacer(Modifier.height(8.dp))
                            Text("拍照、选图或导入 PDF，保存后随时可慢慢整理；也可切到上方「指标趋势」手动记指标", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                            Spacer(Modifier.height(16.dp))
                            Button(onClick = onAdd) { Text("拍第一张单据或传报告") }
                        }
                    }
                }
            } else {
                if (memberEncounters.isEmpty()) {
                    item {
                        Text("还没有就诊记录。可在上方「待整理」添加到就诊，或记一次就诊。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
                                    Text(encounterKindLabel(enc.encounterType), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    if (abnormal > 0) {
                                        Spacer(Modifier.width(6.dp))
                                        Surface(shape = RoundedCornerShape(6.dp), color = Brand.abnormal.copy(alpha = 0.12f)) {
                                            Text("$abnormal 项异常", style = MaterialTheme.typography.labelSmall, color = Brand.abnormal, modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp))
                                        }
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
private fun RecentDocCard(vm: MainViewModel, doc: DocumentEntity, siblings: List<DocumentEntity>, onOpen: () -> Unit) {
    val kind = com.cdcloud.medarchive.core.model.DocumentKind.fromRaw(doc.documentType)
    val kindLabel = kind?.label ?: "单据"
    val dateLabel = doc.documentDate?.let { ArchiveRepository.formatDate(it) } ?: "报告日期待补"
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
    val hasCustomTitle = !com.cdcloud.medarchive.core.flow.DocumentMetaRules.isAutoGeneratedTitle(doc.title)
    Card(onClick = onOpen, modifier = Modifier.fillMaxWidth()) {
        Row(
            Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            DocThumbnail(vm.repo, doc, size = 48.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    if (hasCustomTitle) doc.title else listOfNotNull(kindLabel, doc.hospital?.takeIf { it.isNotBlank() }).joinToString(" · "),
                    fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis
                )
                Text(
                    listOfNotNull(
                        dateLabel,
                        if (hasSimilar) "存于 $saveTime" else null,
                        if (!doc.isReady) "已存原件，识别未完成也可查看" else null
                    ).joinToString(" · "),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis
                )
                if (discriminator != null) {
                    Text(discriminator, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AllFilesScreen(vm: MainViewModel, onBack: () -> Unit, onOpenDoc: (String) -> Unit) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val docs by vm.documents.collectAsStateWithLifecycle()
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    var sortByReportDate by rememberSaveable { mutableStateOf(false) }
    val memberDocs = remember(docs, member, sortByReportDate) {
        val base = docs.filter { it.memberId == member?.id }
        if (sortByReportDate) base.sortedWith(compareByDescending<DocumentEntity> { it.documentDate ?: Long.MIN_VALUE }.thenByDescending { it.createdAt })
        else base.sortedByDescending { it.createdAt }
    }
    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text("${member?.displayName ?: "当前家人"} · 全部文件（${memberDocs.size}）", maxLines = 1, overflow = TextOverflow.Ellipsis) },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } }
        )
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(selected = !sortByReportDate, onClick = { sortByReportDate = false }, label = { Text("按保存时间") })
            FilterChip(selected = sortByReportDate, onClick = { sortByReportDate = true }, label = { Text("按报告日期") })
        }
        LazyColumn(Modifier.weight(1f).fillMaxWidth().navigationBarsPadding(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (!initialDataLoaded) {
                items(count = 5, key = { "allfiles_skeleton_$it" }) {
                    ListRowSkeleton(thumbnailSize = 48.dp, trailingSlot = false, itemHeight = 76.dp)
                }
            } else {
                if (memberDocs.isEmpty()) {
                    item { Text("还没有保存文件", color = MaterialTheme.colorScheme.onSurfaceVariant) }
                }
                items(memberDocs, key = { it.id }) { doc ->
                    RecentDocCard(vm = vm, doc = doc, siblings = memberDocs, onOpen = { onOpenDoc(doc.id) })
                }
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
        Row(Modifier.fillMaxWidth().padding(top = 4.dp), horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
            FilledTonalButton(onClick = onManualAdd) { Text("+ 手动记一项") }
        }
    }
    if (stats.active.isEmpty()) {
        item { Text("还没有指标记录。拍化验单确认后会自动绘制趋势。", color = MaterialTheme.colorScheme.onSurfaceVariant) }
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
fun IndicatorTrendScreen(vm: MainViewModel, indicatorId: String?, targetMemberId: String? = null, onBack: () -> Unit) {
    val globalMember by vm.currentMember.collectAsStateWithLifecycle()
    val allMembers by vm.members.collectAsStateWithLifecycle()
    val scopeMemberId = targetMemberId ?: globalMember?.id
    val ownerMember = allMembers.firstOrNull { it.id == scopeMemberId } ?: globalMember
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    val observations by vm.observations.collectAsStateWithLifecycle()
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    var showAdd by remember { mutableStateOf(false) }
    val ind = indicators.firstOrNull { it.id == indicatorId }
    var editingObs by remember { mutableStateOf<ObservationEntity?>(null) }

    if (ind == null) {
        Column(Modifier.fillMaxSize()) {
            TopAppBar(
                title = { Text("指标趋势", maxLines = 1) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } }
            )
            if (!initialDataLoaded) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    repeat(3) { ListRowSkeleton(showThumbnail = false, itemHeight = 76.dp) }
                }
            } else {
                Text("未找到该指标", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(24.dp))
            }
        }
        return
    }

    val records = observations.filter { it.memberId == ownerMember?.id && it.indicatorId == ind.id }
    val numericPoints = records.filter { it.valueNumeric != null }
    val unit = records.lastOrNull()?.unit ?: ind.commonUnits.firstOrNull().orEmpty()
    val ref = records.lastOrNull { it.referenceLow != null || it.referenceHigh != null }
    val latest = records.lastOrNull()

    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text("${ind.canonicalName} · ${ownerMember?.displayName ?: "当前家人"}", maxLines = 1, overflow = TextOverflow.Ellipsis) },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } },
            actions = { TextButton(onClick = { showAdd = true }) { Text("记一项", maxLines = 1) } }
        )
        LazyColumn(Modifier.weight(1f).fillMaxWidth().navigationBarsPadding(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item {
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(16.dp)) {
                        Text("所属档案：${ownerMember?.displayName ?: "当前家人"}（共 ${records.size} 条）", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (latest != null) {
                            val lv = latest.valueText ?: latest.valueNumeric?.let { if (it % 1.0 == 0.0) it.toLong().toString() else it.toString() }.orEmpty()
                            val lvAbn = ObservationAbnormality.isAbnormal(latest.valueNumeric, latest.valueText, latest.referenceLow, latest.referenceHigh)
                            Text(
                                "$lv ${latest.unit.orEmpty()}".trim(),
                                style = MaterialTheme.typography.headlineSmall,
                                fontWeight = FontWeight.Bold,
                                color = if (lvAbn) Brand.abnormal else MaterialTheme.colorScheme.onSurface,
                                modifier = Modifier.padding(top = 6.dp)
                            )
                        }
                        val refRange = if (ref?.referenceLow != null || ref?.referenceHigh != null) {
                            "参考范围 ${ref.referenceLow?.let { if (it % 1.0 == 0.0) it.toLong().toString() else it.toString() } ?: "-"} – ${ref.referenceHigh?.let { if (it % 1.0 == 0.0) it.toLong().toString() else it.toString() } ?: "-"} $unit".trim()
                        } else "单位：${unit.ifEmpty { "无单位" }}"
                        Text(refRange, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 2.dp))
                        Spacer(Modifier.height(10.dp))
                        Box(modifier = Modifier.fillMaxWidth().height(210.dp), contentAlignment = Alignment.Center) {
                            if (numericPoints.size >= 2) {
                                TrendChartCanvas(points = numericPoints, refLow = ref?.referenceLow, refHigh = ref?.referenceHigh, modifier = Modifier.fillMaxSize())
                            } else {
                                Text(if (numericPoints.isEmpty()) "已记录文字结果，见下方列表" else "已记录 1 次结果，下次复查录入后即可看到变化趋势", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                            }
                        }
                    }
                }
            }
            if (records.isNotEmpty()) {
                item { Text("历史记录", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold) }
            }
            items(records.asReversed(), key = { it.id }) { obs ->
                val flag = ObservationAbnormality.flag(obs.valueNumeric, obs.valueText, obs.referenceLow, obs.referenceHigh)
                val v = obs.valueText ?: obs.valueNumeric?.toString().orEmpty()
                Card(onClick = { editingObs = obs }, modifier = Modifier.fillMaxWidth()) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(ArchiveRepository.formatInstantDate(obs.observedAt), color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
                        Text("$v ${obs.unit.orEmpty()}${flag?.let { " $it" } ?: ""}", fontWeight = FontWeight.SemiBold, color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 4.dp).size(20.dp))
                    }
                }
            }
        }
    }
    if (showAdd) {
        ManualObservationDialog(vm = vm, encounterId = null, preselectedIndicator = ind, targetMemberId = ownerMember?.id, onDismiss = { showAdd = false })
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
