package com.cdcloud.medarchive.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.SecureFlagPolicy
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.cdcloud.medarchive.core.flow.BatchArchivePlanner
import com.cdcloud.medarchive.data.ArchiveRepository
import com.cdcloud.medarchive.data.DocumentEntity
import com.cdcloud.medarchive.data.EncounterEntity
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel

/**
 * 分组预览页（A07）：单个全屏 Dialog 窗口内互斥切换主预览、内联原件预览与内联同次就诊选择。
 * 所有手调状态由 ViewModel GroupPlanSession 持有：旋转不丢，取消/返回不写库，提交成功关闭并发一条整体撤销结果。
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupPlanPreviewDialog(
    vm: MainViewModel,
    session: MainViewModel.GroupPlanSession,
    onOpenEncounter: (String) -> Unit
) {
    val lockEnabled by vm.lockManager.lockEnabled.collectAsStateWithLifecycle()
    val securePolicy = if (lockEnabled) SecureFlagPolicy.SecureOn else SecureFlagPolicy.Inherit

    Dialog(
        onDismissRequest = {
            if (!session.submitting && !session.showSameVisitPicker) vm.closeGroupPlanPreview()
        },
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            decorFitsSystemWindows = false,
            dismissOnBackPress = false,
            dismissOnClickOutside = false,
            securePolicy = securePolicy
        )
    ) {
        com.cdcloud.medarchive.ui.DialogImeFullscreenEffect()
        BackHandler(enabled = true) {
            when {
                session.submitting -> Unit
                session.viewingDocId != null -> vm.setGroupPlanViewingDoc(null)
                session.showSameVisitPicker -> Unit // EncounterPickerPane 自带 BackHandler 优先处理
                session.pickingGroupKey != null -> vm.toggleGroupPlanGroupPicker(session.pickingGroupKey)
                else -> vm.closeGroupPlanPreview()
            }
        }

        when {
            session.viewingDocId != null -> {
                DocumentViewerPane(
                    vm = vm,
                    docId = session.viewingDocId,
                    onClose = { vm.setGroupPlanViewingDoc(null) },
                    showActions = false,
                    onEditMeta = null,
                    onShare = null,
                    modifier = Modifier.fillMaxSize()
                )
            }
            session.showSameVisitPicker -> {
                val checkedIds = session.checkedIds.distinct()
                EncounterPickerPane(
                    vm = vm,
                    memberId = session.memberId,
                    docIds = checkedIds,
                    onClose = { vm.setGroupPlanShowSameVisitPicker(false) },
                    onAttached = { res ->
                        vm.setGroupPlanShowSameVisitPicker(false)
                        if (res.status != ArchiveRepository.AttachStatus.FAILED && res.encounterId.isNotEmpty()) {
                            vm.closeGroupPlanPreview()
                            onOpenEncounter(res.encounterId)
                        }
                    },
                    prefillProvider = null,
                    modifier = Modifier.fillMaxSize()
                )
            }
            else -> {
                GroupPlanMainScaffold(vm = vm, session = session)
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun GroupPlanMainScaffold(vm: MainViewModel, session: MainViewModel.GroupPlanSession) {
    val docs by vm.documents.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val docById = remember(docs) { docs.associateBy { it.id } }
    val encById = remember(encounters) { encounters.associateBy { it.id } }

    val uncheckedIds = remember(session.candidateIds, session.checkedIds) {
        session.candidateIds.filter { it !in session.checkedIds.toSet() }
    }

    Scaffold(
        modifier = Modifier.fillMaxSize().imePadding(),
        topBar = {
            TopAppBar(
                title = { Text("归档预览", maxLines = 1) },
                navigationIcon = {
                    IconButton(onClick = { vm.closeGroupPlanPreview() }, enabled = !session.submitting) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                },
                actions = {
                    TextButton(
                        onClick = { vm.setGroupPlanAllChecked(session.checkedIds.isEmpty()) },
                        enabled = !session.submitting
                    ) {
                        Text(if (session.checkedIds.isEmpty()) "全选" else "全不选", maxLines = 1)
                    }
                    IconButton(
                        onClick = { vm.refreshGroupPlanClues() },
                        enabled = !session.submitting
                    ) {
                        Icon(Icons.Default.Refresh, contentDescription = "刷新识别建议")
                    }
                }
            )
        },
        bottomBar = {
            Surface(tonalElevation = 3.dp) {
                Column(
                    Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    session.errorMessage?.let {
                        Text(it, color = Brand.abnormal, style = MaterialTheme.typography.bodySmall)
                    }
                    Button(
                        onClick = { vm.submitGroupPlanSession() },
                        enabled = !session.submitting && session.plan.archiveCount > 0,
                        modifier = Modifier.fillMaxWidth().heightIn(min = 50.dp),
                        shape = RoundedCornerShape(14.dp)
                    ) {
                        Text(
                            if (session.submitting) "正在归档…" else "归档 ${session.plan.archiveCount} 份",
                            style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis
                        )
                    }
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        TextButton(
                            onClick = { vm.setGroupPlanShowSameVisitPicker(true) },
                            enabled = !session.submitting && session.checkedIds.isNotEmpty(),
                            modifier = Modifier.weight(1f)
                        ) {
                            Text("加到同一次就诊", maxLines = 1, style = MaterialTheme.typography.bodyMedium)
                        }
                        TextButton(
                            onClick = { vm.closeGroupPlanPreview() },
                            enabled = !session.submitting
                        ) {
                            Text("取消预览", maxLines = 1, style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                }
            }
        }
    ) { padding ->
        LazyColumn(
            modifier = Modifier.fillMaxSize().padding(padding),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            item(key = "summary") {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        "已选 ${session.checkedIds.size} 份 · 归档 ${session.plan.archiveCount} 份 · 暂留 ${session.plan.inboxCount} 份",
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface
                    )
                    Text(
                        "成员：${vm.members.collectAsStateWithLifecycle().value.firstOrNull { it.id == session.memberId }?.displayName ?: "当前家人"}",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    session.noticeMessage?.let {
                        Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }

            items(session.plan.groups, key = { group -> BatchArchivePlanner.targetKey(group.target) }) { group ->
                val gKey = BatchArchivePlanner.targetKey(group.target)
                GroupCard(
                    vm = vm,
                    group = group,
                    groupKey = gKey,
                    session = session,
                    docById = docById,
                    encById = encById
                )
            }

            if (uncheckedIds.isNotEmpty()) {
                item(key = "unchecked_header") {
                    Text(
                        "未勾选（本次不处理 · ${uncheckedIds.size} 份）",
                        style = MaterialTheme.typography.titleSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(top = 4.dp)
                    )
                }
                items(uncheckedIds, key = { "unchecked_$it" }) { id ->
                    val d = docById[id]
                    if (d != null) {
                        Card(Modifier.fillMaxWidth()) {
                            UncheckedDocRow(
                                vm = vm,
                                doc = d,
                                enabled = !session.submitting,
                                onToggle = { vm.toggleGroupPlanDocChecked(id) },
                                onPreview = { vm.setGroupPlanViewingDoc(id) }
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun GroupCard(
    vm: MainViewModel,
    group: BatchArchivePlanner.PlannedGroup,
    groupKey: String,
    session: MainViewModel.GroupPlanSession,
    docById: Map<String, DocumentEntity>,
    encById: Map<String, EncounterEntity>
) {
    val title = when (val t = group.target) {
        is BatchArchivePlanner.TargetSpec.Existing -> {
            val enc = encById[t.encounterId]
            if (enc != null) "已有就诊：${encounterDisplayTitle(enc)}" else "目标就诊已失效"
        }
        is BatchArchivePlanner.TargetSpec.NewGroup -> {
            val parts = listOfNotNull(
                t.dateIso ?: "日期待补",
                t.hospital?.takeIf { it.isNotBlank() },
                t.department?.takeIf { it.isNotBlank() }
            )
            "新建就诊：${parts.joinToString(" · ")}"
        }
        BatchArchivePlanner.TargetSpec.Inbox -> "留在待整理（本次不归档）"
    }

    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.fillMaxWidth().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 3)
                    Text("${group.count} 份", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                TextButton(
                    onClick = { vm.toggleGroupPlanGroupPicker(groupKey) },
                    enabled = !session.submitting
                ) { Text(if (session.pickingGroupKey == groupKey) "收起" else "改目标", maxLines = 1) }
            }

            if (session.pickingGroupKey == groupKey) {
                InlineTargetPicker(
                    vm = vm,
                    memberId = session.memberId,
                    clueIds = group.docIds,
                    explicitChoices = session.explicitChoices,
                    isGroup = true,
                    groupKey = groupKey,
                    currentTarget = group.target
                )
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

            group.docIds.forEach { id ->
                val d = docById[id]
                if (d != null) {
                    val reason = group.reasonsById[id] ?: BatchArchivePlanner.InboxReason.NONE
                    val pickerKey = "doc:$id"
                    Column(Modifier.fillMaxWidth()) {
                        Row(
                            Modifier.fillMaxWidth().padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Checkbox(
                                checked = true, // 本组内的都在 checkedIds 中
                                onCheckedChange = { if (!session.submitting) vm.toggleGroupPlanDocChecked(id) },
                                enabled = !session.submitting
                            )
                            Row(
                                Modifier.weight(1f).clickable(enabled = !session.submitting) {
                                    vm.toggleGroupPlanDocPicker(id)
                                }.padding(vertical = 4.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                    Text(
                                        if (d.title.isBlank() || d.title == "新保存的单据") d.originalFilename else d.title,
                                        style = MaterialTheme.typography.bodyMedium,
                                        fontWeight = FontWeight.Medium,
                                        maxLines = 2, overflow = TextOverflow.Ellipsis
                                    )
                                    val meta = listOfNotNull(
                                        d.documentDate?.let { ArchiveRepository.formatDate(it) },
                                        d.hospital?.takeIf { h -> h.isNotBlank() }
                                    ).joinToString(" · ")
                                    if (meta.isNotEmpty()) {
                                        Text(meta, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    }
                                    when (reason) {
                                        BatchArchivePlanner.InboxReason.AMBIGUOUS -> Text("同日有多个候选，请选目标", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
                                        BatchArchivePlanner.InboxReason.TARGET_INVALID -> Text("原目标已失效，请重选目标", style = MaterialTheme.typography.labelSmall, color = Brand.abnormal)
                                        else -> Unit
                                    }
                                }
                                Icon(
                                    Icons.AutoMirrored.Filled.KeyboardArrowRight,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.size(18.dp)
                                )
                            }
                            TextButton(
                                onClick = { vm.setGroupPlanViewingDoc(id) },
                                enabled = !session.submitting,
                                contentPadding = PaddingValues(horizontal = 6.dp)
                            ) { Text("原件", style = MaterialTheme.typography.bodySmall, maxLines = 1) }
                        }
                        if (session.pickingGroupKey == pickerKey) {
                            InlineTargetPicker(
                                vm = vm,
                                memberId = session.memberId,
                                clueIds = listOf(id),
                                explicitChoices = session.explicitChoices,
                                isGroup = false,
                                groupKey = pickerKey,
                                currentTarget = group.target
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun UncheckedDocRow(
    vm: MainViewModel,
    doc: DocumentEntity,
    enabled: Boolean,
    onToggle: () -> Unit,
    onPreview: () -> Unit
) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Checkbox(checked = false, onCheckedChange = { if (enabled) onToggle() }, enabled = enabled)
        Column(Modifier.weight(1f).clickable(enabled = enabled, onClick = onToggle)) {
            Text(
                if (doc.title.isBlank() || doc.title == "新保存的单据") doc.originalFilename else doc.title,
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2, overflow = TextOverflow.Ellipsis
            )
        }
        TextButton(onClick = onPreview, enabled = enabled, contentPadding = PaddingValues(horizontal = 6.dp)) {
            Text("原件", style = MaterialTheme.typography.bodySmall)
        }
    }
}

@Composable
private fun InlineTargetPicker(
    vm: MainViewModel,
    memberId: String,
    clueIds: List<String>,
    explicitChoices: Map<String, BatchArchivePlanner.TargetSpec>,
    isGroup: Boolean,
    groupKey: String,
    currentTarget: BatchArchivePlanner.TargetSpec
) {
    BackHandler(enabled = true) { vm.toggleGroupPlanGroupPicker(groupKey) }
    val docs by vm.documents.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val docById = remember(docs) { docs.associateBy { it.id } }

    // 以第一份文件的线索作为新建建议日期医院
    val firstDoc = clueIds.firstNotNullOfOrNull { docById[it] }
    val firstDateIso = firstDoc?.documentDate?.let { ArchiveRepository.formatDate(it) }
    val firstHosp = BatchArchivePlanner.cleanHospitalDisplay(firstDoc?.hospital)

    val memberEncs = remember(encounters, memberId) {
        encounters.filter { it.memberId == memberId }
            .sortedWith(compareByDescending<EncounterEntity> { it.encounterDate ?: Long.MIN_VALUE }.thenByDescending { it.createdAt })
    }

    val opts = remember(memberEncs, memberId) {
        memberEncs.map {
            BatchArchivePlanner.EncounterOption(
                id = it.id, memberId = it.memberId,
                dateIso = it.encounterDate?.let { d -> ArchiveRepository.formatDate(d) },
                hospital = it.hospital, department = it.department
            )
        }
    }
    val candidateOpts = remember(opts, firstDateIso, firstHosp, memberId) {
        BatchArchivePlanner.candidateEncounters(firstDateIso, firstHosp, opts, memberId)
    }
    val candidateIds = candidateOpts.map { it.id }.toSet()
    val orderedEncOptions = remember(opts, candidateOpts) {
        candidateOpts + opts.filter { it.id !in candidateIds }
    }

    fun choose(target: BatchArchivePlanner.TargetSpec) {
        if (isGroup) vm.setGroupPlanGroupTarget(groupKey, target)
        else clueIds.firstOrNull()?.let { vm.setGroupPlanDocTarget(it, target) }
    }

    Surface(
        shape = RoundedCornerShape(10.dp),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.35f),
        modifier = Modifier.fillMaxWidth().padding(bottom = 4.dp)
    ) {
        Column(Modifier.fillMaxWidth().padding(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("改到：", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)

            Surface(
                onClick = { choose(BatchArchivePlanner.TargetSpec.Inbox) },
                color = if (currentTarget is BatchArchivePlanner.TargetSpec.Inbox) Brand.primarySoft else MaterialTheme.colorScheme.surface,
                shape = RoundedCornerShape(8.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Text("留在待整理（本次不归档）", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(horizontal = 10.dp, vertical = 10.dp))
            }

            Surface(
                onClick = {
                    choose(
                        BatchArchivePlanner.TargetSpec.NewGroup(
                            key = if (firstDateIso != null) BatchArchivePlanner.newClusterKey(firstDateIso, firstHosp) else "manual|${firstHosp.orEmpty()}",
                            dateIso = firstDateIso,
                            hospital = firstHosp
                        )
                    )
                },
                color = if (currentTarget is BatchArchivePlanner.TargetSpec.NewGroup) Brand.primarySoft else MaterialTheme.colorScheme.surface,
                shape = RoundedCornerShape(8.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(
                    if (firstDateIso != null || firstHosp != null) "新建就诊（${listOfNotNull(firstDateIso, firstHosp).joinToString(" · ")}）" else "新建就诊（不填日期）",
                    style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 10.dp)
                )
            }

            Column(Modifier.fillMaxWidth().heightIn(max = 220.dp).verticalScroll(rememberScrollState())) {
                orderedEncOptions.forEach { opt ->
                    val isCand = opt.id in candidateIds
                    Surface(
                        onClick = { choose(BatchArchivePlanner.TargetSpec.Existing(opt.id)) },
                        color = if (currentTarget is BatchArchivePlanner.TargetSpec.Existing && currentTarget.encounterId == opt.id) Brand.primarySoft else MaterialTheme.colorScheme.surface,
                        shape = RoundedCornerShape(8.dp),
                        modifier = Modifier.fillMaxWidth().padding(vertical = 2.dp)
                    ) {
                        Column(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 8.dp)) {
                            Text(
                                listOfNotNull(
                                    opt.dateIso ?: "未定日期",
                                    opt.hospital?.takeIf { it.isNotBlank() } ?: "未定医院",
                                    opt.department?.takeIf { it.isNotBlank() }
                                ).joinToString(" · "),
                                style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis
                            )
                            if (isCand) {
                                Text("与本组日期医院相符", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                }
                if (orderedEncOptions.isEmpty()) {
                    Text("该家人暂无已有就诊，可选新建就诊或留在待整理", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(8.dp))
                }
            }
        }
    }
}
