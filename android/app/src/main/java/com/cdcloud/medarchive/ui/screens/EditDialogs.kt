package com.cdcloud.medarchive.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.*
import com.cdcloud.medarchive.ui.AppAlertDialog as AlertDialog
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.cdcloud.medarchive.core.backup.CalendarDates
import com.cdcloud.medarchive.core.model.DocumentKind
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import java.time.ZoneId
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

@Composable
internal fun PasswordTextField(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true
) {
    var show by remember { mutableStateOf(false) }
    val focusManager = LocalFocusManager.current
    OutlinedTextField(
        value = value,
        onValueChange = onValueChange,
        label = { Text(label, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        enabled = enabled,
        singleLine = true,
        visualTransformation = if (show) VisualTransformation.None else PasswordVisualTransformation(),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
        keyboardActions = KeyboardActions(onDone = { focusManager.clearFocus() }),
        trailingIcon = {
            IconButton(onClick = { show = !show }, enabled = enabled) {
                Icon(
                    if (show) Icons.Default.VisibilityOff else Icons.Default.Visibility,
                    contentDescription = if (show) "隐藏密码" else "显示密码"
                )
            }
        },
        modifier = modifier.fillMaxWidth()
    )
}

internal fun inlineCalendarGridDays(monthFirstDay: java.time.LocalDate): List<java.time.LocalDate?> {
    val first = monthFirstDay.withDayOfMonth(1)
    val leadBlanks = first.dayOfWeek.value - 1 // Monday-first columns
    val daysInMonth = first.lengthOfMonth()
    return List(42) { idx ->
        val dayNum = idx - leadBlanks + 1
        if (dayNum in 1..daysInMonth) first.withDayOfMonth(dayNum) else null
    }
}

internal fun localCalendarDayToUtcMillis(d: java.time.LocalDate): Long =
    d.atStartOfDay(java.time.ZoneOffset.UTC).toInstant().toEpochMilli()

@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
internal fun InlineDatePickerPanel(
    initialSelectedDateMillis: Long?,
    allowClear: Boolean,
    onSelect: (Long?) -> Unit,
    onCancel: () -> Unit,
    modifier: Modifier = Modifier
) {
    val initialDay = initialSelectedDateMillis?.let { CalendarDates.utcMillisToLocalDate(it) }
        ?: CalendarDates.utcMillisToLocalDate(CalendarDates.todayUtcMillis())
    val selectedMs = rememberSaveable { mutableStateOf<Long>(localCalendarDayToUtcMillis(initialDay)) }
    val monthMs = rememberSaveable { mutableStateOf<Long>(localCalendarDayToUtcMillis(initialDay.withDayOfMonth(1))) }
    val selectedDay = CalendarDates.utcMillisToLocalDate(selectedMs.value)
    val monthFirst = CalendarDates.utcMillisToLocalDate(monthMs.value)
    val todayLocal = remember { CalendarDates.utcMillisToLocalDate(CalendarDates.todayUtcMillis()) }
    val gridDays = remember(monthFirst) { inlineCalendarGridDays(monthFirst) }
    val bringIntoView = remember { BringIntoViewRequester() }
    BackHandler(enabled = true) { onCancel() }
    LaunchedEffect(Unit) { runCatching { bringIntoView.bringIntoView() } }

    Surface(
        shape = RoundedCornerShape(12.dp),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        color = MaterialTheme.colorScheme.surface,
        modifier = modifier.fillMaxWidth().padding(top = 4.dp)
    ) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 6.dp)) {
            Row(
                Modifier.fillMaxWidth().height(40.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    "${monthFirst.year}年${monthFirst.monthValue}月",
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f).padding(start = 8.dp),
                    maxLines = 1
                )
                IconButton(onClick = { monthMs.value = localCalendarDayToUtcMillis(monthFirst.minusMonths(1)) }, modifier = Modifier.size(36.dp)) {
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, contentDescription = "上个月", modifier = Modifier.size(20.dp))
                }
                IconButton(onClick = { monthMs.value = localCalendarDayToUtcMillis(monthFirst.plusMonths(1)) }, modifier = Modifier.size(36.dp)) {
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = "下个月", modifier = Modifier.size(20.dp))
                }
            }
            Row(Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
                listOf("一", "二", "三", "四", "五", "六", "日").forEach { w ->
                    Text(
                        w, modifier = Modifier.weight(1f),
                        textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
            gridDays.chunked(7).forEach { week ->
                Row(Modifier.fillMaxWidth()) {
                    week.forEach { day ->
                        Box(
                            modifier = Modifier.weight(1f).height(38.dp).then(
                                if (day != null) Modifier.clickable { selectedMs.value = localCalendarDayToUtcMillis(day) } else Modifier
                            ),
                            contentAlignment = Alignment.Center
                        ) {
                            if (day != null) {
                                val isSel = day == selectedDay
                                if (isSel) {
                                    Surface(
                                        shape = androidx.compose.foundation.shape.CircleShape,
                                        color = MaterialTheme.colorScheme.primary,
                                        modifier = Modifier.size(32.dp)
                                    ) {
                                        Box(contentAlignment = Alignment.Center) {
                                            Text(
                                                "${day.dayOfMonth}",
                                                color = MaterialTheme.colorScheme.onPrimary,
                                                fontWeight = FontWeight.SemiBold,
                                                style = MaterialTheme.typography.bodyMedium
                                            )
                                        }
                                    }
                                } else {
                                    Text(
                                        "${day.dayOfMonth}",
                                        color = if (day == todayLocal) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                                        style = MaterialTheme.typography.bodyMedium
                                    )
                                }
                            }
                        }
                    }
                }
            }
            Row(
                modifier = Modifier.fillMaxWidth().bringIntoViewRequester(bringIntoView).height(44.dp).padding(horizontal = 2.dp),
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (allowClear) {
                    TextButton(onClick = { onSelect(null); onCancel() }, contentPadding = PaddingValues(horizontal = 8.dp)) { Text("清除日期", maxLines = 1) }
                }
                TextButton(onClick = onCancel, contentPadding = PaddingValues(horizontal = 8.dp)) { Text("取消", maxLines = 1) }
                TextButton(
                    onClick = { onSelect(localCalendarDayToUtcMillis(selectedDay)); onCancel() },
                    contentPadding = PaddingValues(horizontal = 8.dp)
                ) { Text("确定", maxLines = 1) }
            }
        }
    }
}

@Composable
internal fun CalendarDateField(
    label: String,
    selectedUtcMillis: Long?,
    onSelect: (Long?) -> Unit,
    allowClear: Boolean = false,
    placeholderText: String = "请选择日期"
) {
    var showPicker by rememberSaveable { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth()) {
        Box(Modifier.fillMaxWidth()) {
            OutlinedTextField(
                value = selectedUtcMillis?.let { ArchiveRepository.formatDate(it) } ?: placeholderText,
                onValueChange = {},
                readOnly = true,
                label = { Text(label, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                modifier = Modifier.fillMaxWidth().clearAndSetSemantics {},
                trailingIcon = { Icon(Icons.Default.CalendarMonth, contentDescription = null) }
            )
            Box(
                Modifier.matchParentSize().clickable { showPicker = !showPicker }.semantics {
                    role = Role.Button
                    contentDescription = "选择$label"
                    stateDescription = selectedUtcMillis?.let { ArchiveRepository.formatDate(it) } ?: placeholderText
                }
            )
        }
        if (showPicker) {
            InlineDatePickerPanel(
                initialSelectedDateMillis = selectedUtcMillis,
                allowClear = allowClear,
                onSelect = onSelect,
                onCancel = { showPicker = false }
            )
        }
    }
}

private val documentKindOptions: List<Pair<DocumentKind?, String>> =
    listOf<Pair<DocumentKind?, String>>(null to "未分类（暂不指定类型）") + DocumentKind.entries.map { it to it.label }

@Composable
private fun DocumentKindOptionRows(current: DocumentKind?, onPick: (DocumentKind?) -> Unit) {
    documentKindOptions.forEach { (k, label) ->
        val selected = k == current
        Row(
            Modifier.fillMaxWidth().clickable { onPick(k) }
                .padding(horizontal = 4.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                label,
                modifier = Modifier.weight(1f),
                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface
            )
            if (selected) Icon(Icons.Default.Check, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
        }
        HorizontalDivider(color = MaterialTheme.colorScheme.surfaceVariant)
    }
}

@Composable
internal fun DocumentKindInlineOptions(
    current: DocumentKind?,
    onSelect: (DocumentKind?) -> Unit,
    onCancel: () -> Unit,
    modifier: Modifier = Modifier
) {
    BackHandler(enabled = true) { onCancel() }
    Surface(
        shape = RoundedCornerShape(12.dp),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        color = MaterialTheme.colorScheme.surface,
        modifier = modifier.fillMaxWidth().padding(top = 4.dp)
    ) {
        Column(Modifier.fillMaxWidth()) {
            Row(Modifier.fillMaxWidth().padding(start = 12.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("选择单据类型", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
                TextButton(onClick = onCancel) { Text("取消") }
            }
            Column(Modifier.fillMaxWidth().heightIn(max = 240.dp).verticalScroll(rememberScrollState())) {
                DocumentKindOptionRows(current = current, onPick = onSelect)
            }
        }
    }
}

@Composable
fun DocumentKindPickerDialog(
    current: DocumentKind?,
    onPick: (DocumentKind?) -> Unit,
    onDismiss: () -> Unit
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("选择单据类型", style = MaterialTheme.typography.titleLarge) },
        text = {
            Column(Modifier.fillMaxWidth().heightIn(max = 380.dp).verticalScroll(rememberScrollState())) {
                DocumentKindOptionRows(current = current, onPick = { onPick(it); onDismiss() })
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
    )
}

@Composable
internal fun InlineDangerConfirmBar(
    title: String,
    message: String,
    confirmLabel: String,
    onConfirm: () -> Unit,
    onCancel: () -> Unit,
    modifier: Modifier = Modifier,
    danger: Boolean = true,
    confirmEnabled: Boolean = true
) {
    BackHandler(enabled = true) { onCancel() }
    val accent = if (danger) Brand.abnormal else MaterialTheme.colorScheme.primary
    Surface(
        shape = RoundedCornerShape(10.dp),
        color = if (danger) Brand.abnormal.copy(alpha = 0.10f) else MaterialTheme.colorScheme.surfaceVariant,
        modifier = modifier.fillMaxWidth()
    ) {
        Column(Modifier.padding(horizontal = 10.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, color = accent)
            Text(
                message, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.fillMaxWidth().heightIn(max = 160.dp).verticalScroll(rememberScrollState())
            )
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = onCancel) { Text("取消") }
                TextButton(onClick = onConfirm, enabled = confirmEnabled) {
                    Text(confirmLabel, color = if (confirmEnabled) accent else MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

private class MetaEditForm(
    val title: MutableState<String>,
    val kindRaw: MutableState<String?>,
    val dateMillis: MutableState<Long?>,
    val hospital: MutableState<String>,
    val showKindPicker: MutableState<Boolean>,
    val saving: MutableState<Boolean>,
    val errorText: MutableState<String?>
)

@Composable
private fun rememberMetaEditForm(doc: DocumentEntity): MetaEditForm {
    val title = rememberSaveable(doc.id) { mutableStateOf(doc.title) }
    val kindRaw = rememberSaveable(doc.id) { mutableStateOf(doc.documentType) }
    val dateMillis = rememberSaveable(doc.id) { mutableStateOf<Long?>(doc.documentDate) }
    val hospital = rememberSaveable(doc.id) { mutableStateOf(doc.hospital.orEmpty()) }
    val showKindPicker = rememberSaveable(doc.id) { mutableStateOf(false) }
    val saving = remember { mutableStateOf(false) }
    val errorText = remember { mutableStateOf<String?>(null) }
    return remember(title, kindRaw, dateMillis, hospital, showKindPicker, saving, errorText) {
        MetaEditForm(title, kindRaw, dateMillis, hospital, showKindPicker, saving, errorText)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DocumentMetaEditFields(
    vm: MainViewModel,
    doc: DocumentEntity,
    form: MetaEditForm
) {
    var title by form.title
    var kindRaw by form.kindRaw
    var dateMillis by form.dateMillis
    var hospital by form.hospital
    var showKindPicker by form.showKindPicker
    val saving by form.saving
    val errorText by form.errorText
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            DocThumbnail(vm.repo, doc, size = 48.dp)
        }
        OutlinedTextField(
            value = title, onValueChange = { title = it }, label = { Text("单据名称") },
            singleLine = true, enabled = !saving, modifier = Modifier.fillMaxWidth()
        )
        Text("${title.length}/60", style = MaterialTheme.typography.labelSmall, color = if (title.length > 60) Brand.abnormal else MaterialTheme.colorScheme.onSurfaceVariant)
        OutlinedButton(
            onClick = { showKindPicker = !showKindPicker },
            enabled = !saving,
            modifier = Modifier.fillMaxWidth()
        ) {
            Text("类型：${DocumentKind.fromRaw(kindRaw)?.label ?: "未分类"}")
        }
        if (showKindPicker) {
            DocumentKindInlineOptions(
                current = DocumentKind.fromRaw(kindRaw),
                onSelect = { kindRaw = it?.raw; showKindPicker = false },
                onCancel = { showKindPicker = false }
            )
        }
        CalendarDateField("报告日期（可留空）", dateMillis, { dateMillis = it }, allowClear = true, placeholderText = "日期待补（可留空）")
        OutlinedTextField(
            value = hospital, onValueChange = { hospital = it }, label = { Text("医院（可留空）") },
            singleLine = true, enabled = !saving, modifier = Modifier.fillMaxWidth()
        )
        errorText?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal) }
    }
}

private fun saveMetaEdit(
    vm: MainViewModel,
    doc: DocumentEntity,
    form: MetaEditForm,
    scope: CoroutineScope,
    onDone: () -> Unit
) {
    if (form.saving.value) return
    form.saving.value = true
    form.errorText.value = null
    scope.launch {
        val r = vm.updateDocumentMetaAwait(doc.id, form.title.value, DocumentKind.fromRaw(form.kindRaw.value), form.dateMillis.value, form.hospital.value)
        form.saving.value = false
        r.onSuccess { onDone() }.onFailure { form.errorText.value = it.message ?: "保存失败，请重试" }
    }
}

@Composable
fun DocumentMetaEditDialog(vm: MainViewModel, doc: DocumentEntity, onDismiss: () -> Unit) {
    val form = rememberMetaEditForm(doc)
    val scope = rememberCoroutineScope()
    val saving by form.saving
    AlertDialog(
        onDismissRequest = { if (!saving) onDismiss() },
        modifier = Modifier.imePadding(),
        title = { Text("修改单据信息", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold) },
        text = {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())) {
                DocumentMetaEditFields(vm = vm, doc = doc, form = form)
            }
        },
        confirmButton = {
            if (!form.showKindPicker.value) {
                Button(
                    onClick = { saveMetaEdit(vm, doc, form, scope, onDismiss) },
                    enabled = !saving && form.title.value.isNotBlank(),
                    modifier = Modifier.widthIn(min = 136.dp)
                ) { Text(if (saving) "正在保存…" else "保存修改", maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
        },
        dismissButton = {
            if (!form.showKindPicker.value) {
                TextButton(onClick = onDismiss, enabled = !saving) { Text("取消") }
            }
        }
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DocumentMetaEditPane(
    vm: MainViewModel,
    doc: DocumentEntity,
    onClose: () -> Unit,
    modifier: Modifier = Modifier
) {
    val form = rememberMetaEditForm(doc)
    val scope = rememberCoroutineScope()
    val saving by form.saving
    Scaffold(
        modifier = modifier.fillMaxSize().imePadding(),
        topBar = {
            TopAppBar(
                title = { Text("修改单据信息", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold) },
                navigationIcon = {
                    IconButton(onClick = onClose, enabled = !saving) {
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
                    TextButton(onClick = onClose, enabled = !saving) { Text("取消") }
                    Button(
                        onClick = { saveMetaEdit(vm, doc, form, scope, onClose) },
                        enabled = !saving && form.title.value.isNotBlank(),
                        modifier = Modifier.widthIn(min = 136.dp)
                    ) { Text(if (saving) "正在保存…" else "保存修改", maxLines = 1, overflow = TextOverflow.Ellipsis) }
                }
            }
        }
    ) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            DocumentMetaEditFields(vm = vm, doc = doc, form = form)
        }
    }
}

@Composable
fun ReassignMemberDialog(vm: MainViewModel, doc: DocumentEntity, onDismiss: () -> Unit) {
    val members by vm.members.collectAsStateWithLifecycle()
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var confirmTarget by remember { mutableStateOf<MemberEntity?>(null) }
    var busy by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    val curName = members.firstOrNull { it.id == doc.memberId }?.displayName ?: "当前家人"
    val options = members.filter { !it.isDemo && it.id != doc.memberId }

    BackHandler(enabled = confirmTarget != null && !busy) { confirmTarget = null }
    AlertDialog(
        onDismissRequest = {
            if (!busy) {
                if (confirmTarget != null) confirmTarget = null else onDismiss()
            }
        },
        title = {
            Text(
                if (confirmTarget == null) "转到其他家人名下" else "确认转到「${confirmTarget!!.displayName}」？",
                style = MaterialTheme.typography.titleLarge
            )
        },
        text = {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                val t = confirmTarget
                if (t == null) {
                    Text("会移到目标家人的「待整理」，自动移出原就诊；已确认的指标和原件会一起转过去。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Box(Modifier.fillMaxWidth().heightIn(min = 120.dp)) {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            when {
                                !initialDataLoaded -> ListRowSkeleton(showThumbnail = false, trailingSlot = false, itemHeight = 56.dp, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 6.dp))
                                options.isEmpty() -> Text("还没有其他家人档案，可先在「我的」添加家庭成员。", style = MaterialTheme.typography.bodySmall, color = Brand.abnormal)
                                else -> options.forEach { m ->
                                    OutlinedButton(
                                        onClick = { confirmTarget = m; errorText = null }, enabled = !busy,
                                        modifier = Modifier.fillMaxWidth().height(48.dp)
                                    ) { Text(m.displayName + (m.birthYear?.let { "（$it）" } ?: "")) }
                                }
                            }
                        }
                    }
                    errorText?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal) }
                } else {
                    Text("原件会保留在这台手机上，转给「${t.displayName}」后将从「$curName」的列表中移出，放进「${t.displayName}」的待整理。")
                    errorText?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal) }
                }
            }
        },
        confirmButton = {
            if (confirmTarget != null) {
                Button(
                    modifier = Modifier.widthIn(min = 136.dp),
                    enabled = !busy,
                    onClick = {
                        val t = confirmTarget ?: return@Button
                        busy = true
                        errorText = null
                        scope.launch {
                            val r = vm.reassignDocumentMemberAwait(doc.id, t.id)
                            busy = false
                            r.onSuccess { msg ->
                                confirmTarget = null
                                vm.toast(msg)
                                onDismiss()
                            }.onFailure { errorText = it.message ?: "转移失败，请重试" }
                        }
                    }
                ) { Text(if (busy) "正在转移…" else "确认转移", maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
        },
        dismissButton = {
            if (confirmTarget == null) {
                TextButton(onClick = onDismiss, enabled = !busy) { Text("取消") }
            } else {
                TextButton(onClick = { confirmTarget = null }, enabled = !busy) { Text("取消") }
            }
        }
    )
}

private fun localStartMillisOf(utcDateMillis: Long): Long =
    CalendarDates.utcMillisToLocalDate(utcDateMillis).atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli()

@Composable
fun ObservationEditDialog(
    vm: MainViewModel,
    obs: ObservationEntity,
    indicatorName: String,
    onDismiss: () -> Unit
) {
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val allMembers by vm.members.collectAsStateWithLifecycle()
    val ownerName = allMembers.firstOrNull { it.id == obs.memberId }?.displayName ?: "当前家人"
    var value by rememberSaveable(obs.id) { mutableStateOf(obs.valueText ?: obs.valueNumeric?.let { if (it % 1.0 == 0.0) it.toLong().toString() else it.toString() }.orEmpty()) }
    var unit by rememberSaveable(obs.id) { mutableStateOf(obs.unit.orEmpty()) }
    var low by rememberSaveable(obs.id) { mutableStateOf(obs.referenceLow?.let { if (it % 1.0 == 0.0) it.toLong().toString() else it.toString() }.orEmpty()) }
    var high by rememberSaveable(obs.id) { mutableStateOf(obs.referenceHigh?.let { if (it % 1.0 == 0.0) it.toLong().toString() else it.toString() }.orEmpty()) }
    var dateMillis by rememberSaveable(obs.id) { mutableStateOf<Long?>(localDateUtcOfInstant(obs.observedAt)) }
    var encounterId by rememberSaveable(obs.id) { mutableStateOf(obs.encounterId) }
    var showDeleteConfirm by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val memberEncounters = remember(encounters, obs.memberId) { encounters.filter { it.memberId == obs.memberId } }

    AlertDialog(
        onDismissRequest = { if (!saving && !showDeleteConfirm) onDismiss() },
        modifier = Modifier.imePadding(),
        title = { Text("$ownerName · $indicatorName", maxLines = 1, overflow = TextOverflow.Ellipsis) },
        text = {
            Column(Modifier.fillMaxWidth()) {
                Column(
                    Modifier.weight(1f, fill = false).fillMaxWidth().verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    OutlinedTextField(value = value, onValueChange = { value = it; errorText = null }, label = { Text("数值或结果") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                    OutlinedTextField(value = unit, onValueChange = { unit = it; errorText = null }, label = { Text("单位") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                    CalendarDateField("检测日期", dateMillis, { dateMillis = it; errorText = null })
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedTextField(value = low, onValueChange = { low = it; errorText = null }, label = { Text("参考下限（可选）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f), enabled = !saving)
                        OutlinedTextField(value = high, onValueChange = { high = it; errorText = null }, label = { Text("参考上限（可选）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f), enabled = !saving)
                    }
                    SimpleDropdownRow(
                        label = "所属就诊",
                        selectedText = encounterId?.let { id -> memberEncounters.firstOrNull { it.id == id }?.let { "${ArchiveRepository.formatDate(it.encounterDate ?: it.createdAt)} · ${it.hospital ?: "就诊"}" } } ?: "不关联就诊",
                        options = listOf(null to "不关联就诊") + memberEncounters.map { enc ->
                            (enc.id as String?) to "${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: "就诊"}"
                        },
                        onSelect = { encounterId = it; errorText = null },
                        inline = true
                    )
                    TextButton(onClick = { showDeleteConfirm = true }, enabled = !saving) { Text("删除这条指标记录", color = Brand.abnormal) }
                }
                if (showDeleteConfirm) {
                    InlineDangerConfirmBar(
                        title = "删除这条指标？",
                        message = "将从「$ownerName」的趋势与记录中移除这条「$indicatorName」数据；原始单据照片仍会保留。",
                        confirmLabel = "确认删除",
                        onConfirm = { showDeleteConfirm = false; vm.deleteObservation(obs.id); onDismiss() },
                        onCancel = { showDeleteConfirm = false },
                        modifier = Modifier.padding(top = 8.dp)
                    )
                } else {
                    errorText?.let {
                        Text(it, style = MaterialTheme.typography.bodyMedium, color = Brand.abnormal, modifier = Modifier.fillMaxWidth().padding(top = 8.dp))
                    }
                }
            }
        },
        confirmButton = {
            if (!showDeleteConfirm) {
                Button(
                    enabled = value.isNotBlank() && !saving,
                    modifier = Modifier.widthIn(min = 136.dp),
                    onClick = {
                        if (saving) return@Button
                        saving = true
                        errorText = null
                        scope.launch {
                            val targetDate = dateMillis ?: localDateUtcOfInstant(System.currentTimeMillis())
                            val r = vm.updateObservationAwait(obs.id, value, unit, low, high, localStartMillisOf(targetDate), encounterId)
                            saving = false
                            r.onSuccess { onDismiss() }.onFailure { errorText = it.message ?: "保存失败，请检查输入" }
                        }
                    }
                ) { Text(if (saving) "保存中…" else "保存修改", maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
        },
        dismissButton = {
            if (!showDeleteConfirm) {
                TextButton(onClick = onDismiss, enabled = !saving) { Text("取消") }
            }
        }
    )
}

private fun localDateUtcOfInstant(epochMillis: Long): Long =
    java.time.Instant.ofEpochMilli(epochMillis).atZone(ZoneId.systemDefault()).toLocalDate()
        .atStartOfDay(java.time.ZoneOffset.UTC).toInstant().toEpochMilli()

@Composable
fun MedicationEditDialog(vm: MainViewModel, med: MedicationEntity, onDismiss: () -> Unit) {
    var name by rememberSaveable(med.id) { mutableStateOf(med.drugName) }
    var dosage by rememberSaveable(med.id) { mutableStateOf(med.dosage.orEmpty()) }
    var frequency by rememberSaveable(med.id) { mutableStateOf(med.frequency.orEmpty()) }
    var duration by rememberSaveable(med.id) { mutableStateOf(med.durationText.orEmpty()) }
    var startDate by rememberSaveable(med.id) { mutableStateOf<Long?>(med.startDate) }
    var showDelete by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = { if (!saving && !showDelete) onDismiss() },
        modifier = Modifier.imePadding(),
        title = { Text("用药记录") },
        text = {
            Column(Modifier.fillMaxWidth()) {
                Column(Modifier.weight(1f, fill = false).heightIn(max = 380.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("药品名称") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                    OutlinedTextField(value = dosage, onValueChange = { dosage = it }, label = { Text("每次剂量（如 0.5g）") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                    OutlinedTextField(value = frequency, onValueChange = { frequency = it }, label = { Text("频次与用法（如 每日2次 口服）") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                    OutlinedTextField(value = duration, onValueChange = { duration = it }, label = { Text("疗程（如 7天 / 长期）") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                    CalendarDateField("开始日期（可选）", startDate, { startDate = it }, allowClear = true)
                    TextButton(onClick = { showDelete = true }, enabled = !saving) { Text("删除这条用药记录", color = Brand.abnormal) }
                }
                if (showDelete) {
                    InlineDangerConfirmBar(
                        title = "删除这条用药？",
                        message = "仅删除「${med.drugName}」这条记录，原单据照片不受影响。",
                        confirmLabel = "确认删除",
                        onConfirm = { showDelete = false; vm.deleteMedication(med.id); onDismiss() },
                        onCancel = { showDelete = false },
                        modifier = Modifier.padding(top = 8.dp)
                    )
                } else {
                    errorText?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal, modifier = Modifier.padding(top = 4.dp)) }
                }
            }
        },
        confirmButton = {
            if (!showDelete) {
                Button(
                    enabled = name.isNotBlank() && !saving,
                    modifier = Modifier.widthIn(min = 136.dp),
                    onClick = {
                        if (saving) return@Button
                        saving = true
                        errorText = null
                        scope.launch {
                            val r = vm.updateMedicationAwait(med.id, name, dosage, frequency, duration, startDate)
                            saving = false
                            r.onSuccess { onDismiss() }.onFailure { errorText = it.message ?: "保存失败" }
                        }
                    }
                ) { Text(if (saving) "保存中…" else "保存", maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
        },
        dismissButton = {
            if (!showDelete) {
                TextButton(onClick = onDismiss, enabled = !saving) { Text("取消") }
            }
        }
    )
}

private val reimbursementLabels = mapOf(
    "not_required" to "无需报销",
    "pending" to "待报销",
    "partial" to "部分报销",
    "reimbursed" to "已报销"
)

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ExpenseEditDialog(
    vm: MainViewModel,
    exp: ExpenseEntity,
    onDismiss: () -> Unit,
    onOpenDoc: ((String) -> Unit)? = null
) {
    val allDocs by vm.documents.collectAsStateWithLifecycle()
    var total by rememberSaveable(exp.id) { mutableStateOf(centsToYuanText(exp.totalAmountCents)) }
    var selfPay by rememberSaveable(exp.id) { mutableStateOf(centsToYuanText(exp.selfPayAmountCents)) }
    var insurance by rememberSaveable(exp.id) { mutableStateOf(centsToYuanText(exp.insurancePaidAmountCents)) }
    var reimbursed by rememberSaveable(exp.id) { mutableStateOf(centsToYuanText(exp.reimbursedAmountCents)) }
    var status by rememberSaveable(exp.id) { mutableStateOf(exp.reimbursementStatus.ifBlank { "not_required" }) }
    var dateMillis by rememberSaveable(exp.id) { mutableStateOf<Long?>(exp.expenseDate) }
    var showDelete by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = { if (!saving && !showDelete) onDismiss() },
        modifier = Modifier.imePadding(),
        title = { Text("费用与报销") },
        text = {
            Column(Modifier.fillMaxWidth()) {
                Column(Modifier.weight(1f, fill = false).heightIn(max = 380.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    CalendarDateField("费用日期（可选）", dateMillis, { dateMillis = it }, allowClear = true)
                    OutlinedTextField(value = total, onValueChange = { total = it }, label = { Text("总金额（元）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedTextField(value = selfPay, onValueChange = { selfPay = it }, label = { Text("自付（元）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f), enabled = !saving)
                        OutlinedTextField(value = insurance, onValueChange = { insurance = it }, label = { Text("医保（元）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f), enabled = !saving)
                    }
                    OutlinedTextField(value = reimbursed, onValueChange = { reimbursed = it }, label = { Text("已报销金额（元，可选）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                    Text("报销状态", style = MaterialTheme.typography.labelLarge)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        reimbursementLabels.forEach { (key, label) ->
                            FilterChip(
                                selected = status == key,
                                onClick = { status = key; errorText = null },
                                label = { Text(label) }
                            )
                        }
                    }
                    if (exp.documentId != null && onOpenDoc != null && allDocs.any { it.id == exp.documentId }) {
                        TextButton(onClick = { onDismiss(); onOpenDoc(exp.documentId) }, modifier = Modifier.fillMaxWidth()) { Text("查看关联单据原件") }
                    }
                    TextButton(onClick = { showDelete = true }, enabled = !saving) { Text("删除这条费用记录", color = Brand.abnormal) }
                }
                if (showDelete) {
                    InlineDangerConfirmBar(
                        title = "删除这条费用？",
                        message = "仅删除这条费用记录，原发票照片会保留。",
                        confirmLabel = "确认删除",
                        onConfirm = { showDelete = false; vm.deleteExpense(exp.id); onDismiss() },
                        onCancel = { showDelete = false },
                        modifier = Modifier.padding(top = 8.dp)
                    )
                } else {
                    errorText?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal, modifier = Modifier.padding(top = 4.dp)) }
                }
            }
        },
        confirmButton = {
            if (!showDelete) {
                Button(
                    enabled = total.isNotBlank() && !saving,
                    modifier = Modifier.widthIn(min = 136.dp),
                    onClick = {
                        if (saving) return@Button
                        saving = true
                        errorText = null
                        scope.launch {
                            val r = vm.updateExpenseAwait(exp.id, total, selfPay, insurance, reimbursed, status, dateMillis)
                            saving = false
                            r.onSuccess { onDismiss() }.onFailure { errorText = it.message ?: "保存失败" }
                        }
                    }
                ) { Text(if (saving) "保存中…" else "保存", maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
        },
        dismissButton = {
            if (!showDelete) {
                TextButton(onClick = onDismiss, enabled = !saving) { Text("取消") }
            }
        }
    )
}

private fun centsToYuanText(cents: Long?): String = cents?.let {
    if (it % 100L == 0L) (it / 100L).toString() else "%.2f".format(java.util.Locale.US, it / 100.0)
}.orEmpty()

@Composable
fun MemberEditDialog(vm: MainViewModel, member: MemberEntity, onDismiss: () -> Unit) {
    var name by rememberSaveable(member.id) { mutableStateOf(member.displayName) }
    var birthYear by rememberSaveable(member.id) { mutableStateOf(member.birthYear?.toString().orEmpty()) }
    var notes by rememberSaveable(member.id) { mutableStateOf(member.notes.orEmpty()) }
    var saving by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = { if (!saving) onDismiss() },
        modifier = Modifier.imePadding(),
        title = { Text("编辑家人信息") },
        text = {
            Column(Modifier.heightIn(max = 360.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("称呼（如 老伴、爸爸）") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                OutlinedTextField(value = birthYear, onValueChange = { birthYear = it.filter { ch -> ch.isDigit() }.take(4) }, label = { Text("出生年份（可选，便于区分同名）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                OutlinedTextField(value = notes, onValueChange = { notes = it }, label = { Text("备注（如过敏史，可选）") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                errorText?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal) }
            }
        },
        confirmButton = {
            Button(
                enabled = name.isNotBlank() && !saving,
                modifier = Modifier.widthIn(min = 136.dp),
                onClick = {
                    if (saving) return@Button
                    saving = true
                    errorText = null
                    scope.launch {
                        val r = vm.updateMemberAwait(member, name, birthYear, notes)
                        saving = false
                        r.onSuccess { onDismiss() }.onFailure { errorText = it.message ?: "保存失败" }
                    }
                }
            ) { Text(if (saving) "保存中…" else "保存", maxLines = 1, overflow = TextOverflow.Ellipsis) }
        },
        dismissButton = { TextButton(onClick = onDismiss, enabled = !saving) { Text("取消") } }
    )
}

@Composable
internal fun SimpleDropdownRow(
    label: String,
    selectedText: String,
    options: List<Pair<String?, String>>,
    onSelect: (String?) -> Unit,
    inline: Boolean = false
) {
    var expanded by remember { mutableStateOf(false) }
    if (inline) {
        Column(Modifier.fillMaxWidth()) {
            OutlinedButton(onClick = { expanded = !expanded }, modifier = Modifier.fillMaxWidth()) {
                Text("$label：$selectedText", maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (expanded) {
                BackHandler(enabled = true) { expanded = false }
                Surface(
                    shape = RoundedCornerShape(8.dp),
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
                    color = MaterialTheme.colorScheme.surface,
                    modifier = Modifier.fillMaxWidth().padding(top = 4.dp)
                ) {
                    Column(Modifier.fillMaxWidth().heightIn(max = 180.dp).verticalScroll(rememberScrollState())) {
                        options.forEach { (value, text) ->
                            Row(
                                Modifier.fillMaxWidth().clickable { expanded = false; onSelect(value) }
                                    .padding(horizontal = 12.dp, vertical = 12.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(text, style = MaterialTheme.typography.bodyMedium)
                            }
                            HorizontalDivider(color = MaterialTheme.colorScheme.surfaceVariant)
                        }
                    }
                }
            }
        }
        return
    }
    Box(Modifier.fillMaxWidth()) {
        OutlinedButton(onClick = { expanded = true }, modifier = Modifier.fillMaxWidth()) {
            Text("$label：$selectedText", maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            options.forEach { (value, text) ->
                DropdownMenuItem(text = { Text(text) }, onClick = { expanded = false; onSelect(value) })
            }
        }
    }
}
