package com.cdcloud.medarchive.ui.screens

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.cdcloud.medarchive.core.model.DocumentKind
import com.cdcloud.medarchive.core.parser.ObservationAbnormality
import com.cdcloud.medarchive.core.search.DocumentSearchEngine
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import java.time.Instant
import java.time.ZoneId

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GlobalSearchScreen(
    vm: MainViewModel,
    onBack: () -> Unit,
    onOpenEncounter: (String) -> Unit,
    onOpenDoc: (String) -> Unit,
    onOpenIndicator: (String) -> Unit
) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val documents by vm.documents.collectAsStateWithLifecycle()
    val observations by vm.observations.collectAsStateWithLifecycle()
    val medications by vm.medications.collectAsStateWithLifecycle()
    val expenses by vm.expenses.collectAsStateWithLifecycle()
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    val indById = indicators.associateBy { it.id }
    val encById = encounters.associateBy { it.id }

    val query by vm.searchQuery.collectAsStateWithLifecycle()
    val yearFilter by vm.searchYear.collectAsStateWithLifecycle()
    val hospitalFilter by vm.searchHospital.collectAsStateWithLifecycle()
    val kindFilter by vm.searchKindRaw.collectAsStateWithLifecycle()
    val unrecognizedOnly by vm.searchUnrecognizedOnly.collectAsStateWithLifecycle()

    // 仅在成员真正切换时清空医院/年份筛选；从原件返回搜索（成员未变）时完整保留原筛选
    LaunchedEffect(member?.id) {
        val mid = member?.id
        if (mid != null) {
            if (vm.lastSearchMemberId != null && vm.lastSearchMemberId != mid) {
                vm.searchHospital.value = null
                vm.searchYear.value = null
            }
            vm.lastSearchMemberId = mid
        }
    }

    val listState = rememberLazyListState(initialFirstVisibleItemIndex = vm.searchScrollIndex, initialFirstVisibleItemScrollOffset = vm.searchScrollOffset)
    DisposableEffect(Unit) {
        onDispose {
            vm.searchScrollIndex = listState.firstVisibleItemIndex
            vm.searchScrollOffset = listState.firstVisibleItemScrollOffset
        }
    }

    val filter = DocumentSearchEngine.Filter(
        year = yearFilter, hospital = hospitalFilter, documentTypeRaw = kindFilter
    )
    val searchable = remember(documents, encById) {
        documents.map { d ->
            val enc = d.encounterId?.let { encById[it] }
            DocumentSearchEngine.SearchableDocument(
                id = d.id, title = d.title, hospital = d.hospital,
                documentTypeLabel = DocumentKind.fromRaw(d.documentType)?.label,
                documentTypeRaw = d.documentType,
                originalFilename = d.originalFilename, ocrText = d.ocrText,
                documentDateEpochMillis = d.documentDate, createdAtEpochMillis = d.createdAt,
                memberId = d.memberId, encounterHospital = enc?.hospital, encounterDiagnosis = enc?.diagnosisText
            )
        }
    }
    val docById = remember(documents) { documents.associateBy { it.id } }

    val mDocs = remember(searchable, query, member?.id, filter, unrecognizedOnly) {
        val base = if (unrecognizedOnly) searchable.filter { docById[it.id]?.isReady != true } else searchable
        DocumentSearchEngine.search(base, query, member?.id, filter)
    }

    val terms = remember(query) { DocumentSearchEngine.tokenize(query).flatMap { DocumentSearchEngine.expandTerms(it) } }
    fun String?.hitAll(): Boolean {
        val tokens = DocumentSearchEngine.tokenize(query)
        if (tokens.isEmpty() || this == null) return false
        return tokens.all { tok -> DocumentSearchEngine.expandTerms(tok).any { contains(it, ignoreCase = true) } }
    }
    val hasKeyword = query.isNotBlank()
    val mEnc = remember(query, encounters, member, filter) {
        if (!hasKeyword || filter.isActive || unrecognizedOnly) emptyList() else encounters.filter { e ->
            e.memberId == member?.id && (e.hospital.hitAll() || e.department.hitAll() || e.diagnosisText.hitAll() || e.summaryText.hitAll())
        }
    }
    val mObs = remember(query, observations, indById, member, filter) {
        if (!hasKeyword || filter.isActive || unrecognizedOnly) emptyList() else observations.filter { o ->
            val ind = indById[o.indicatorId]
            o.memberId == member?.id && (ind?.canonicalName.hitAll() || o.valueText.hitAll())
        }.sortedByDescending { it.observedAt }
    }
    val mMeds = remember(query, medications, member, filter) {
        if (!hasKeyword || filter.isActive || unrecognizedOnly) emptyList() else medications.filter { it.memberId == member?.id && it.drugName.hitAll() }
    }
    val mExps = remember(query, expenses, member, filter) {
        if (!hasKeyword || filter.isActive || unrecognizedOnly) emptyList() else expenses.filter { it.memberId == member?.id && it.notes.hitAll() }
    }

    val availableYears = remember(documents, member?.id) {
        documents.filter { it.memberId == member?.id }
            .mapNotNull { d ->
                d.documentDate?.let { com.cdcloud.medarchive.core.backup.CalendarDates.utcMillisToLocalDate(it).year }
                    ?: Instant.ofEpochMilli(d.createdAt).atZone(ZoneId.systemDefault()).year
            }
            .distinct().sortedDescending()
    }
    val availableHospitals = remember(documents, member?.id) {
        documents.filter { it.memberId == member?.id }.mapNotNull { it.hospital?.takeIf { h -> h.isNotBlank() } }.distinct().sorted()
    }
    val isEmpty = mDocs.isEmpty() && mEnc.isEmpty() && mObs.isEmpty() && mMeds.isEmpty() && mExps.isEmpty()

    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = {
                OutlinedTextField(
                    value = query, onValueChange = { vm.searchQuery.value = it; vm.searchUnrecognizedOnly.value = false },
                    placeholder = { Text("搜医院、月份、报告名，如「3月 血常规」") },
                    singleLine = true,
                    leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                    trailingIcon = {
                        if (query.isNotEmpty()) IconButton(onClick = { vm.searchQuery.value = "" }) { Icon(Icons.Default.Close, contentDescription = "清空") }
                    },
                    modifier = Modifier.fillMaxWidth()
                )
            },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } }
        )
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("正在查", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.width(4.dp))
            MemberSwitcherMenu(vm = vm, current = member)
        }
        LazyRow(
            Modifier.fillMaxWidth(),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            item {
                FilterDropdownChip(
                    label = yearFilter?.let { "${it}年" } ?: "年份",
                    selected = yearFilter != null,
                    options = listOf(null to "全部年份") + availableYears.map { it to "${it}年" },
                    onPick = { vm.searchYear.value = it }
                )
            }
            if (availableHospitals.isNotEmpty()) {
                item {
                    FilterDropdownChip(
                        label = hospitalFilter ?: "医院",
                        selected = hospitalFilter != null,
                        options = listOf(null to "全部医院") + availableHospitals.map { it to it },
                        onPick = { vm.searchHospital.value = it }
                    )
                }
            }
            item {
                FilterDropdownChip(
                    label = kindFilter?.let { DocumentKind.fromRaw(it)?.label } ?: "类型",
                    selected = kindFilter != null,
                    options = listOf(null to "全部类型") + DocumentKind.entries.map { it.raw to it.label },
                    onPick = { vm.searchKindRaw.value = it }
                )
            }
            if (filter.isActive || unrecognizedOnly) {
                item {
                    AssistChip(onClick = {
                        vm.searchYear.value = null; vm.searchHospital.value = null; vm.searchKindRaw.value = null; vm.searchUnrecognizedOnly.value = false
                    }, label = { Text("清除筛选") })
                }
            }
        }

        LazyColumn(state = listState, modifier = Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (isEmpty) {
                item {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(
                            if (hasKeyword || filter.isActive) "没有找到符合条件的资料，可以试试减少条件"
                            else "还没有保存单据，点底部「＋」拍照或导入",
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        if (hasKeyword || filter.isActive) {
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                if (yearFilter != null) AssistChip(onClick = { vm.searchYear.value = null }, label = { Text("去掉年份") })
                                if (hospitalFilter != null) AssistChip(onClick = { vm.searchHospital.value = null }, label = { Text("去掉医院") })
                                if (kindFilter != null) AssistChip(onClick = { vm.searchKindRaw.value = null }, label = { Text("去掉类型") })
                            }
                            if (!unrecognizedOnly) {
                                TextButton(onClick = { vm.searchUnrecognizedOnly.value = true; vm.searchQuery.value = ""; vm.searchYear.value = null; vm.searchHospital.value = null; vm.searchKindRaw.value = null }) {
                                    Text("浏览尚未识别的原件 ›")
                                }
                            }
                        }
                    }
                }
            }
            if (mDocs.isNotEmpty()) {
                item {
                    Text(
                        if (!hasKeyword && !filter.isActive) "单据文件 · 最近保存（${mDocs.size}）" else "单据文件（${mDocs.size}）",
                        style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary
                    )
                }
                items(mDocs, key = { it.id }) { hit ->
                    val entity = docById[hit.id]
                    val bySavedDate = hasKeyword && DocumentSearchEngine.matchedBySavedDateOnly(hit, query)
                    val showSaveTime = DocumentSearchEngine.hasSimilarSibling(hit, searchable)
                    val discriminator = DocumentSearchEngine.distinguishingLabel(hit)
                    Card(onClick = { onOpenDoc(hit.id) }, modifier = Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Text(
                                listOfNotNull(
                                    hit.documentTypeLabel ?: "单据",
                                    hit.hospital?.takeIf { it.isNotBlank() }
                                ).joinToString(" · "),
                                fontWeight = FontWeight.SemiBold
                            )
                            val dateLine = when {
                                bySavedDate -> "报告日期待补 · 按保存日期 ${ArchiveRepository.formatInstantDate(hit.createdAtEpochMillis)} 匹配"
                                else -> hit.documentDateEpochMillis?.let { ArchiveRepository.formatDate(it) } ?: "报告日期待补"
                            }
                            Text(
                                listOfNotNull(
                                    dateLine,
                                    if (showSaveTime) "存于 " + java.time.Instant.ofEpochMilli(hit.createdAtEpochMillis).atZone(ZoneId.systemDefault()).format(java.time.format.DateTimeFormatter.ofPattern("HH:mm")) else null,
                                    if (entity?.isReady != true) "未识别文字也可看原件" else null
                                ).joinToString(" · "),
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                            val snip = if (hasKeyword) DocumentSearchEngine.snippet(hit, query) else discriminator
                            snip?.let {
                                Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
                            }
                        }
                    }
                }
            }
            if (mEnc.isNotEmpty()) {
                item { Text("看病记录(${mEnc.size})", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary) }
                items(mEnc, key = { it.id }) { enc ->
                    Card(onClick = { onOpenEncounter(enc.id) }, modifier = Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(12.dp)) {
                            Text("${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: "未知医院"}", fontWeight = FontWeight.SemiBold)
                            if (!enc.diagnosisText.isNullOrBlank()) Text(enc.diagnosisText.replace(";", " · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            if (mObs.isNotEmpty()) {
                item { Text("指标记录(${mObs.size})", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary) }
                items(mObs, key = { it.id }) { obs ->
                    val ind = indById[obs.indicatorId]
                    val flag = ObservationAbnormality.flag(obs.valueNumeric, obs.valueText, obs.referenceLow, obs.referenceHigh)
                    Card(onClick = { obs.documentId?.let(onOpenDoc) ?: ind?.let { onOpenIndicator(it.id) } }, modifier = Modifier.fillMaxWidth()) {
                        Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text(ind?.canonicalName ?: "指标", fontWeight = FontWeight.SemiBold, color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                                Text(
                                    ArchiveRepository.formatInstantDate(obs.observedAt) + (if (obs.documentId != null) " · 点击查看原件" else ""),
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            Text("${obs.valueText ?: obs.valueNumeric ?: ""} ${obs.unit.orEmpty()}${flag?.let { " $it" } ?: ""}", fontWeight = FontWeight.SemiBold, color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                        }
                    }
                }
            }
            if (mMeds.isNotEmpty()) {
                item { Text("用药记录(${mMeds.size})", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary) }
                items(mMeds, key = { it.id }) { med ->
                    Card(onClick = { med.documentId?.let(onOpenDoc) ?: med.encounterId?.let(onOpenEncounter) }, modifier = Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(12.dp)) {
                            Text(med.drugName, fontWeight = FontWeight.SemiBold)
                            Text(listOfNotNull(med.dosage, med.frequency).joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            if (mExps.isNotEmpty()) {
                item { Text("费用记录(${mExps.size})", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary) }
                items(mExps, key = { it.id }) { exp ->
                    Card(onClick = { exp.documentId?.let(onOpenDoc) ?: exp.encounterId?.let(onOpenEncounter) }, modifier = Modifier.fillMaxWidth()) {
                        Text("${exp.expenseDate?.let { ArchiveRepository.formatDate(it) } ?: ""} · ${exp.notes.orEmpty()}", modifier = Modifier.padding(12.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun <T> FilterDropdownChip(
    label: String,
    selected: Boolean,
    options: List<Pair<T?, String>>,
    onPick: (T?) -> Unit
) {
    var expanded by remember { mutableStateOf(false) }
    Box {
        FilterChip(
            selected = selected,
            onClick = { expanded = true },
            label = { Text(label, maxLines = 1) },
            trailingIcon = { Icon(Icons.Default.ArrowDropDown, contentDescription = null) }
        )
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            options.forEach { (value, text) ->
                DropdownMenuItem(text = { Text(text, maxLines = 1) }, onClick = { expanded = false; onPick(value) })
            }
        }
    }
}
