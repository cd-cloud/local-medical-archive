package com.cdcloud.medarchive.ui.screens

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.cdcloud.medarchive.core.flow.DocumentMetaRules
import com.cdcloud.medarchive.core.flow.SearchContextRules
import com.cdcloud.medarchive.core.model.DocumentKind
import com.cdcloud.medarchive.core.parser.MoneyParser
import com.cdcloud.medarchive.core.parser.ObservationAbnormality
import com.cdcloud.medarchive.core.search.DocumentSearchEngine
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import java.time.Instant
import java.time.ZoneId

internal fun DocumentEntity.toSearchableDocument(encounter: EncounterEntity?) =
    DocumentSearchEngine.SearchableDocument(
        id = id, title = title, hospital = hospital,
        documentTypeLabel = DocumentKind.fromRaw(documentType)?.label,
        documentTypeRaw = documentType,
        originalFilename = originalFilename, ocrText = ocrText,
        documentDateEpochMillis = documentDate, createdAtEpochMillis = createdAt,
        memberId = memberId, encounterHospital = encounter?.hospital, encounterDiagnosis = encounter?.diagnosisText,
        encounterDateEpochMillis = encounter?.encounterDate, encounterDepartment = encounter?.department
    )

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GlobalSearchScreen(
    vm: MainViewModel,
    onBack: () -> Unit,
    onOpenEncounter: (String) -> Unit,
    onOpenDoc: (String) -> Unit,
    onOpenIndicator: (String) -> Unit
) {
    val globalMember by vm.currentMember.collectAsStateWithLifecycle()
    val members by vm.members.collectAsStateWithLifecycle()
    val localMemberId by vm.searchMemberId.collectAsStateWithLifecycle()
    // 搜索页「正在查」只改本次搜索的成员范围，不改全局 selectedMemberId（避免回首页后拍给自己的存进别人名下）
    val member = remember(members, globalMember, localMemberId) {
        members.firstOrNull { it.id == localMemberId } ?: globalMember
    }
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val documents by vm.documents.collectAsStateWithLifecycle()
    val observations by vm.observations.collectAsStateWithLifecycle()
    val medications by vm.medications.collectAsStateWithLifecycle()
    val expenses by vm.expenses.collectAsStateWithLifecycle()
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    val indById = indicators.associateBy { it.id }
    val encById = encounters.associateBy { it.id }

    val query by vm.searchQuery.collectAsStateWithLifecycle()
    val yearFilter by vm.searchYear.collectAsStateWithLifecycle()
    val hospitalFilter by vm.searchHospital.collectAsStateWithLifecycle()
    val kindFilter by vm.searchKindRaw.collectAsStateWithLifecycle()
    val unrecognizedOnly by vm.searchUnrecognizedOnly.collectAsStateWithLifecycle()
    var shareMode by rememberSaveable { mutableStateOf(false) }
    var shareSelected by rememberSaveable { mutableStateOf<List<String>>(arrayListOf()) }
    var sharePrunedNotice by remember { mutableStateOf<String?>(null) }
    var previewSnapshot by remember { mutableStateOf<List<DocumentEntity>>(emptyList()) }
    var showSharePreview by remember { mutableStateOf(false) }
    var previewDocId by remember { mutableStateOf<String?>(null) }

    val focusManager = LocalFocusManager.current
    val focusRequester = remember { FocusRequester() }

    // 首次进入搜索自动聚焦弹键盘（方便立刻输入）；从原件返回不重弹键盘挡已恢复的列表
    LaunchedEffect(Unit) {
        if (!vm.searchAutoFocusDone) {
            vm.searchAutoFocusDone = true
            runCatching { focusRequester.requestFocus() }
        }
    }

    // 仅在搜索成员真正切换时清空选择分享与旧成员筛选；旋转重建或从原件返回（成员未变）完整保留
    var prevScopeMemberId by rememberSaveable { mutableStateOf<String?>(null) }
    LaunchedEffect(member?.id) {
        val mid = member?.id
        if (prevScopeMemberId != null && prevScopeMemberId != mid) {
            shareMode = false
            shareSelected = arrayListOf()
            showSharePreview = false
            previewSnapshot = emptyList()
            previewDocId = null
            sharePrunedNotice = null
        }
        if (mid != null) {
            if (vm.lastSearchMemberId != null && vm.lastSearchMemberId != mid) {
                vm.searchHospital.value = null
                vm.searchYear.value = null
                vm.searchKindRaw.value = null
            }
            vm.lastSearchMemberId = mid
        }
        prevScopeMemberId = mid
    }
    BackHandler(enabled = shareMode) {
        shareMode = false
        shareSelected = arrayListOf()
    }

    val listState = rememberLazyListState(initialFirstVisibleItemIndex = vm.searchScrollIndex, initialFirstVisibleItemScrollOffset = vm.searchScrollOffset)
    DisposableEffect(Unit) {
        onDispose {
            vm.searchScrollIndex = listState.firstVisibleItemIndex
            vm.searchScrollOffset = listState.firstVisibleItemScrollOffset
        }
    }
    val filterKey = listOf(query, yearFilter, hospitalFilter, kindFilter, unrecognizedOnly, member?.id).joinToString("|")
    var lastFilterKey by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(filterKey) {
        val prev = lastFilterKey
        lastFilterKey = filterKey
        if (prev != null && prev != filterKey) {
            runCatching { listState.scrollToItem(0) }
        }
    }

    val filter = DocumentSearchEngine.Filter(
        year = yearFilter, hospital = hospitalFilter, documentTypeRaw = kindFilter
    )
    val searchable = remember(documents, encById) {
        documents.map { d -> d.toSearchableDocument(d.encounterId?.let { encById[it] }) }
    }
    val docById = remember(documents) { documents.associateBy { it.id } }

    val mDocs = remember(searchable, query, member?.id, filter, unrecognizedOnly) {
        val base = if (unrecognizedOnly) searchable.filter { docById[it.id]?.isReady != true } else searchable
        DocumentSearchEngine.search(base, query, member?.id, filter)
    }

    val hasKeyword = query.isNotBlank()
    val mEnc = remember(query, encounters, member, filter) {
        if (!hasKeyword || filter.isActive || unrecognizedOnly) emptyList() else encounters.filter { e ->
            e.memberId == member?.id && SearchContextRules.textAndDateTokensMatch(
                query, listOf(e.hospital, e.department, e.diagnosisText, e.summaryText),
                e.encounterDate, dateIsUtcCalendar = true
            )
        }
    }
    val mObs = remember(query, observations, indById, member, filter) {
        if (!hasKeyword || filter.isActive || unrecognizedOnly) emptyList() else observations.filter { o ->
            val ind = indById[o.indicatorId]
            o.memberId == member?.id && SearchContextRules.observationMatches(
                query, ind?.canonicalName, ind?.aliases.orEmpty(), o.valueText, o.observedAt, valueNumeric = o.valueNumeric
            )
        }.sortedByDescending { it.observedAt }
    }
    val mMeds = remember(query, medications, member, filter) {
        if (!hasKeyword || filter.isActive || unrecognizedOnly) emptyList() else medications.filter { m ->
            m.memberId == member?.id && SearchContextRules.textAndDateTokensMatch(
                query, listOf(m.drugName, m.dosage, m.frequency), m.startDate, dateIsUtcCalendar = false
            )
        }
    }
    val mExps = remember(query, expenses, member, filter) {
        if (!hasKeyword || filter.isActive || unrecognizedOnly) emptyList() else expenses.filter { e ->
            e.memberId == member?.id && SearchContextRules.textAndDateTokensMatch(
                query, listOf(e.notes), e.expenseDate, dateIsUtcCalendar = true
            )
        }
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
    val selectedSet = remember(shareSelected) { shareSelected.toSet() }
    val mDocIds = remember(mDocs) { mDocs.map { it.id } }
    val memberByDocId = remember(documents) { documents.associate { it.id to it.memberId } }
    val orderedShareSelected = remember(mDocIds, shareSelected, member?.id, memberByDocId) {
        com.cdcloud.medarchive.core.flow.ShareSelectionVerifier.orderedVisibleSelection(
            mDocIds, shareSelected, member?.id, memberByDocId
        )
    }

    // 关键词/筛选/成员变化后剔除超出当前结果的隐藏勾选并提示；放宽筛选不自动选回，加载中临时空列表不清选择
    LaunchedEffect(mDocIds, member?.id, initialDataLoaded) {
        if (!shareMode || !initialDataLoaded) return@LaunchedEffect
        val (kept, removed) = com.cdcloud.medarchive.core.flow.ShareSelectionVerifier.pruneHiddenSelection(mDocIds, shareSelected)
        if (removed > 0) {
            shareSelected = ArrayList(kept)
            sharePrunedNotice = "已移除 $removed 份不在当前搜索结果中的选择"
        }
    }

    Column(Modifier.fillMaxSize().imePadding()) {
        TopAppBar(
            title = {
                OutlinedTextField(
                    value = query,
                    onValueChange = { vm.searchQuery.value = it; vm.searchUnrecognizedOnly.value = false },
                    placeholder = { Text("搜医院、月份、报告名", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    singleLine = true,
                    leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                    trailingIcon = {
                        if (query.isNotEmpty()) IconButton(onClick = { vm.searchQuery.value = "" }) { Icon(Icons.Default.Close, contentDescription = "清空") }
                    },
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { focusManager.clearFocus() }),
                    modifier = Modifier.fillMaxWidth().focusRequester(focusRequester)
                )
            },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } }
        )
        Row(
            Modifier.fillMaxWidth().height(48.dp).padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("查找成员", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Spacer(Modifier.width(4.dp))
            MemberSwitcherMenu(vm = vm, current = member, onSelect = { target -> vm.searchMemberId.value = target.id }, showManagementActions = false)
            Spacer(Modifier.weight(1f))
            Box(Modifier.widthIn(min = 96.dp).heightIn(min = 48.dp), contentAlignment = Alignment.CenterEnd) {
                if (mDocs.isNotEmpty() || shareMode) {
                    TextButton(onClick = {
                        if (shareMode) { shareMode = false; shareSelected = arrayListOf(); sharePrunedNotice = null } else { shareSelected = arrayListOf(); sharePrunedNotice = null; shareMode = true }
                    }) { Text(if (shareMode) "取消选择" else "选择分享", style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                }
            }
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
                    onPick = { focusManager.clearFocus(); vm.searchYear.value = it }
                )
            }
            if (availableHospitals.isNotEmpty()) {
                item {
                    FilterDropdownChip(
                        label = hospitalFilter ?: "医院",
                        selected = hospitalFilter != null,
                        options = listOf(null to "全部医院") + availableHospitals.map { it to it },
                        onPick = { focusManager.clearFocus(); vm.searchHospital.value = it }
                    )
                }
            }
            item {
                FilterDropdownChip(
                    label = kindFilter?.let { DocumentKind.fromRaw(it)?.label } ?: "类型",
                    selected = kindFilter != null,
                    options = listOf(null to "全部类型") + DocumentKind.entries.map { it.raw to it.label },
                    onPick = { focusManager.clearFocus(); vm.searchKindRaw.value = it }
                )
            }
            if (filter.isActive || unrecognizedOnly) {
                item {
                    AssistChip(onClick = {
                        focusManager.clearFocus()
                        vm.searchYear.value = null; vm.searchHospital.value = null; vm.searchKindRaw.value = null; vm.searchUnrecognizedOnly.value = false
                    }, label = { Text("清除筛选") })
                }
            }
        }

        Column(Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(
                state = listState, modifier = Modifier.weight(1f).fillMaxWidth().then(if (!shareMode) Modifier.navigationBarsPadding() else Modifier),
                contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (!initialDataLoaded) {
                    items(count = 5, key = { "search_skeleton_$it" }) {
                        ListRowSkeleton(thumbnailSize = 48.dp, trailingSlot = !shareMode, itemHeight = 88.dp)
                    }
                } else {
                if (isEmpty) {
                    item {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (unrecognizedOnly) {
                                Text("没有尚未识别的原件", color = MaterialTheme.colorScheme.onSurfaceVariant)
                                Button(onClick = {
                                    vm.searchUnrecognizedOnly.value = false
                                    vm.searchQuery.value = ""
                                    vm.searchYear.value = null
                                    vm.searchHospital.value = null
                                    vm.searchKindRaw.value = null
                                }) { Text("清除筛选") }
                            } else {
                                Text(
                                    if (hasKeyword || filter.isActive) "没有找到符合条件的资料"
                                    else "还没有保存单据",
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                                if (hasKeyword || filter.isActive) {
                                    LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                        if (query.isNotEmpty()) item { AssistChip(onClick = { vm.searchQuery.value = "" }, label = { Text("清空关键词") }) }
                                        if (yearFilter != null) item { AssistChip(onClick = { vm.searchYear.value = null }, label = { Text("去掉年份") }) }
                                        if (hospitalFilter != null) item { AssistChip(onClick = { vm.searchHospital.value = null }, label = { Text("去掉医院") }) }
                                        if (kindFilter != null) item { AssistChip(onClick = { vm.searchKindRaw.value = null }, label = { Text("去掉类型") }) }
                                    }
                                    if (!unrecognizedOnly) {
                                        TextButton(onClick = { vm.searchUnrecognizedOnly.value = true; vm.searchQuery.value = ""; vm.searchYear.value = null; vm.searchHospital.value = null; vm.searchKindRaw.value = null }) {
                                            Text("清空条件，浏览未识别原件 ›")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if (mDocs.isNotEmpty()) {
                    item {
                        Text(
                            when {
                                unrecognizedOnly -> "仅显示未识别原件（${mDocs.size}）"
                                !hasKeyword && !filter.isActive -> "单据文件 · 最近保存（${mDocs.size}）"
                                else -> "单据文件（${mDocs.size}）"
                            },
                            style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary
                        )
                    }
                    items(mDocs, key = { it.id }) { hit ->
                        val entity = docById[hit.id]
                        val bySavedDate = hasKeyword && DocumentSearchEngine.matchedBySavedDateOnly(hit, query)
                        val srcLabel = if (hasKeyword) DocumentSearchEngine.matchSourceLabel(hit, query) else null
                        val showSaveTime = DocumentSearchEngine.hasSimilarSibling(hit, searchable)
                        val discriminator = DocumentSearchEngine.distinguishingLabel(hit)
                        val shareChecked = hit.id in selectedSet
                        val hasCustomTitle = !DocumentMetaRules.isAutoGeneratedTitle(hit.title)
                        Card(onClick = {
                            focusManager.clearFocus()
                            if (shareMode) {
                                shareSelected = ArrayList(if (shareChecked) shareSelected - hit.id else (shareSelected + hit.id).distinct())
                            } else onOpenDoc(hit.id)
                        }, modifier = Modifier.fillMaxWidth()) {
                            Row(
                                Modifier.fillMaxWidth().padding(12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp)
                            ) {
                                if (shareMode) {
                                    Checkbox(
                                        checked = shareChecked,
                                        onCheckedChange = { shareSelected = ArrayList(if (shareChecked) shareSelected - hit.id else (shareSelected + hit.id).distinct()) }
                                    )
                                }
                                if (entity != null) DocThumbnail(vm.repo, entity, size = 48.dp)
                                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Text(
                                        if (hasCustomTitle) hit.title else listOfNotNull(hit.documentTypeLabel ?: "单据", hit.hospital?.takeIf { it.isNotBlank() }).joinToString(" · "),
                                        fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis
                                    )
                                    val dateLine = when {
                                        srcLabel != null -> {
                                            if (srcLabel.contains("报告")) srcLabel
                                            else {
                                                val rpt = hit.documentDateEpochMillis?.let { " · 报告 ${ArchiveRepository.formatDate(it)}" } ?: ""
                                                srcLabel + rpt
                                            }
                                        }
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
                                    val snip = (if (hasKeyword) DocumentSearchEngine.snippet(hit, query) else null) ?: discriminator
                                    snip?.let {
                                        Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
                                    }
                                }
                                if (shareMode) {
                                    TextButton(onClick = { previewDocId = hit.id }) { Text("预览", style = MaterialTheme.typography.bodySmall) }
                                }
                            }
                        }
                    }
                }
                if (!shareMode && mEnc.isNotEmpty()) {
                    item { Text("看病记录(${mEnc.size})", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary) }
                    items(mEnc, key = { it.id }) { enc ->
                        Card(onClick = { focusManager.clearFocus(); onOpenEncounter(enc.id) }, modifier = Modifier.fillMaxWidth()) {
                            Column(Modifier.padding(12.dp)) {
                                Text("${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: "未知医院"}", fontWeight = FontWeight.SemiBold)
                                if (!enc.diagnosisText.isNullOrBlank()) Text(enc.diagnosisText.replace(";", " · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                }
                if (!shareMode && mObs.isNotEmpty()) {
                    item { Text("指标记录(${mObs.size})", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary) }
                    items(mObs, key = { it.id }) { obs ->
                        val ind = indById[obs.indicatorId]
                        val flag = ObservationAbnormality.flag(obs.valueNumeric, obs.valueText, obs.referenceLow, obs.referenceHigh)
                        val target: (() -> Unit)? = obs.documentId?.let { id -> { onOpenDoc(id) } } ?: ind?.let { ii -> { onOpenIndicator("${ii.id}|${obs.memberId}") } }
                        val content: @Composable () -> Unit = {
                            Row(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                                Column(Modifier.weight(1f)) {
                                    Text(ind?.canonicalName ?: "指标", fontWeight = FontWeight.SemiBold, color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                                    Text(
                                        ArchiveRepository.formatInstantDate(obs.observedAt),
                                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                                Text("${obs.valueText ?: obs.valueNumeric ?: ""} ${obs.unit.orEmpty()}${flag?.let { " $it" } ?: ""}", fontWeight = FontWeight.SemiBold, color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                                if (target != null) {
                                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
                                }
                            }
                        }
                        if (target != null) Card(onClick = target, modifier = Modifier.fillMaxWidth()) { content() }
                        else Card(modifier = Modifier.fillMaxWidth()) { content() }
                    }
                }
                if (!shareMode && mMeds.isNotEmpty()) {
                    item { Text("用药记录(${mMeds.size})", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary) }
                    items(mMeds, key = { it.id }) { med ->
                        val target: (() -> Unit)? = med.documentId?.let { id -> { onOpenDoc(id) } } ?: med.encounterId?.let { eid -> { onOpenEncounter(eid) } }
                        val content: @Composable () -> Unit = {
                            Column(Modifier.padding(12.dp)) {
                                Text(med.drugName, fontWeight = FontWeight.SemiBold)
                                Text(listOfNotNull(med.dosage, med.frequency).joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                        if (target != null) Card(onClick = target, modifier = Modifier.fillMaxWidth()) { content() }
                        else Card(modifier = Modifier.fillMaxWidth()) { content() }
                    }
                }
                if (!shareMode && mExps.isNotEmpty()) {
                    item { Text("费用记录(${mExps.size})", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary) }
                    items(mExps, key = { it.id }) { exp ->
                        val target: (() -> Unit)? = exp.documentId?.let { id -> { onOpenDoc(id) } } ?: exp.encounterId?.let { eid -> { onOpenEncounter(eid) } }
                        val line = listOfNotNull(
                            exp.expenseDate?.let { ArchiveRepository.formatDate(it) },
                            exp.notes?.takeIf { it.isNotBlank() },
                            exp.totalAmountCents?.let { MoneyParser.formatYuan(it) }
                        ).joinToString(" · ")
                        val content: @Composable () -> Unit = { Text(line, modifier = Modifier.padding(12.dp)) }
                        if (target != null) Card(onClick = target, modifier = Modifier.fillMaxWidth()) { content() }
                        else Card(modifier = Modifier.fillMaxWidth()) { content() }
                    }
                }
                }
            }
            if (shareMode) {
                val visibleIds = mDocIds
                val visibleSelectedCount = visibleIds.count { it in selectedSet }
                val allVisibleIn = visibleIds.isNotEmpty() && visibleSelectedCount == visibleIds.size
                Column(Modifier.fillMaxWidth()) {
                    sharePrunedNotice?.let {
                        Text(
                            it, style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)
                        )
                    }
                    ShareSelectionBottomBar(
                        selectedCount = orderedShareSelected.size,
                        allSelected = allVisibleIn,
                        onSelectAll = {
                            focusManager.clearFocus()
                            sharePrunedNotice = null
                            shareSelected = if (allVisibleIn) {
                                ArrayList(shareSelected - visibleIds.toSet())
                            } else {
                                ArrayList(orderedShareSelected + visibleIds.filter { vid -> vid !in orderedShareSelected.toSet() })
                            }
                        },
                        onShare = {
                            if (orderedShareSelected.isNotEmpty()) {
                                previewSnapshot = orderedShareSelected.mapNotNull { id -> docById[id] }
                                sharePrunedNotice = null
                                showSharePreview = true
                            }
                        },
                        onExit = { shareMode = false; shareSelected = arrayListOf(); sharePrunedNotice = null }
                    )
                }
            }
        }
        if (showSharePreview) {
            val selectedEntities = previewSnapshot
            if (selectedEntities.isNotEmpty()) {
                SharePreviewDialog(
                    vm = vm, memberName = member?.displayName ?: "当前成员",
                    docs = selectedEntities, onDismiss = { showSharePreview = false }
                )
            } else {
                LaunchedEffect(Unit) { showSharePreview = false }
            }
        }
        previewDocId?.let { id ->
            DocumentViewerDialog(vm = vm, docId = id, onClose = { previewDocId = null }, showActions = false)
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
            label = { Text(label, maxLines = 1, overflow = TextOverflow.Ellipsis) },
            trailingIcon = { Icon(Icons.Default.ArrowDropDown, contentDescription = null) }
        )
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            options.forEach { (value, text) ->
                DropdownMenuItem(text = { Text(text, maxLines = 1) }, onClick = { expanded = false; onPick(value) })
            }
        }
    }
}
