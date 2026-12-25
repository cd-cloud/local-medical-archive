package com.cdcloud.medarchive.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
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
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.cdcloud.medarchive.core.backup.CalendarDates
import com.cdcloud.medarchive.core.model.DocumentKind
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import java.time.ZoneId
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
        label = { Text(label, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis) },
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

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CalendarDateField(
    label: String,
    selectedUtcMillis: Long?,
    onSelect: (Long?) -> Unit,
    allowClear: Boolean = false,
    placeholderText: String = "请选择日期"
) {
    var showPicker by remember { mutableStateOf(false) }
    Box(Modifier.fillMaxWidth()) {
        OutlinedTextField(
            value = selectedUtcMillis?.let { ArchiveRepository.formatDate(it) } ?: placeholderText,
            onValueChange = {},
            readOnly = true,
            label = { Text(label, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis) },
            modifier = Modifier.fillMaxWidth().clearAndSetSemantics {},
            trailingIcon = { Icon(Icons.Default.CalendarMonth, contentDescription = null) }
        )
        Box(
            Modifier.matchParentSize().clickable { showPicker = true }.semantics {
                role = Role.Button
                contentDescription = "选择$label"
                stateDescription = selectedUtcMillis?.let { ArchiveRepository.formatDate(it) } ?: placeholderText
            }
        )
    }
    if (showPicker) {
        val state = rememberDatePickerState(
            initialSelectedDateMillis = selectedUtcMillis ?: CalendarDates.todayUtcMillis()
        )
        DatePickerDialog(
            onDismissRequest = { showPicker = false },
            confirmButton = {
                TextButton(onClick = {
                    onSelect(state.selectedDateMillis)
                    showPicker = false
                }) { Text("确定") }
            },
            dismissButton = {
                Row {
                    if (allowClear) {
                        TextButton(onClick = { onSelect(null); showPicker = false }) { Text("清除日期") }
                    }
                    TextButton(onClick = { showPicker = false }) { Text("取消") }
                }
            }
        ) { DatePicker(state) }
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
                val items = listOf<Pair<DocumentKind?, String>>(null to "未分类（暂不指定类型）") + DocumentKind.entries.map { it to it.label }
                items.forEach { (k, label) ->
                    val selected = k == current
                    Row(
                        Modifier.fillMaxWidth().clickable { onPick(k); onDismiss() }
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
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
    )
}

/** 轻量修改单据名称/类型/日期/医院：绝不连带确认未核对指标 */
@Composable
fun DocumentMetaEditDialog(vm: MainViewModel, doc: DocumentEntity, onDismiss: () -> Unit) {
    var title by rememberSaveable(doc.id) { mutableStateOf(doc.title) }
    var kindRaw by rememberSaveable(doc.id) { mutableStateOf(doc.documentType) }
    var dateMillis by rememberSaveable(doc.id) { mutableStateOf<Long?>(doc.documentDate) }
    var hospital by rememberSaveable(doc.id) { mutableStateOf(doc.hospital.orEmpty()) }
    var showKindPicker by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()

    AlertDialog(
        onDismissRequest = { if (!saving) onDismiss() },
        modifier = Modifier.imePadding(),
        title = { Text("修改单据信息", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold) },
        text = {
            Column(Modifier.fillMaxWidth().heightIn(max = 420.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    DocThumbnail(vm.repo, doc, size = 48.dp)
                    Text(
                        "只修改这几项信息，不确认也不改动指标与归属",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f)
                    )
                }
                OutlinedTextField(
                    value = title, onValueChange = { title = it }, label = { Text("单据名称") },
                    singleLine = true, enabled = !saving, modifier = Modifier.fillMaxWidth()
                )
                Text("${title.length}/60", style = MaterialTheme.typography.labelSmall, color = if (title.length > 60) Brand.abnormal else MaterialTheme.colorScheme.onSurfaceVariant)
                OutlinedButton(onClick = { showKindPicker = true }, enabled = !saving, modifier = Modifier.fillMaxWidth()) {
                    Text("类型：${DocumentKind.fromRaw(kindRaw)?.label ?: "未分类"}")
                }
                CalendarDateField("报告日期（可留空）", dateMillis, { dateMillis = it }, allowClear = true, placeholderText = "日期待补（可留空）")
                OutlinedTextField(
                    value = hospital, onValueChange = { hospital = it }, label = { Text("医院（可留空）") },
                    singleLine = true, enabled = !saving, modifier = Modifier.fillMaxWidth()
                )
                errorText?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal) }
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    if (saving) return@Button
                    saving = true
                    errorText = null
                    scope.launch {
                        val r = vm.updateDocumentMetaAwait(doc.id, title, DocumentKind.fromRaw(kindRaw), dateMillis, hospital)
                        saving = false
                        r.onSuccess { onDismiss() }.onFailure { errorText = it.message ?: "保存失败，请重试" }
                    }
                },
                enabled = !saving && title.isNotBlank()
            ) { Text(if (saving) "正在保存…" else "保存修改") }
        },
        dismissButton = { TextButton(onClick = onDismiss, enabled = !saving) { Text("取消") } }
    )
    if (showKindPicker) {
        DocumentKindPickerDialog(
            current = DocumentKind.fromRaw(kindRaw),
            onPick = { kindRaw = it?.raw },
            onDismiss = { showKindPicker = false }
        )
    }
}

@Composable
fun ReassignMemberDialog(vm: MainViewModel, doc: DocumentEntity, onDismiss: () -> Unit) {
    val members by vm.members.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var confirmTarget by remember { mutableStateOf<MemberEntity?>(null) }
    var busy by remember { mutableStateOf(false) }
    var errorText by remember { mutableStateOf<String?>(null) }
    val curName = members.firstOrNull { it.id == doc.memberId }?.displayName ?: "当前家人"
    val options = members.filter { !it.isDemo && it.id != doc.memberId }

    AlertDialog(
        onDismissRequest = { if (!busy) onDismiss() },
        title = { Text("转到其他家人名下", style = MaterialTheme.typography.titleLarge) },
        text = {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("把「$curName」名下的「${doc.title}」转到其他家人。", style = MaterialTheme.typography.bodyMedium)
                Text("会移到目标家人的「待整理」，自动移出原就诊；已确认的指标和原件会一起转过去。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (options.isEmpty()) Text("还没有其他家人档案，可先在「我的」添加家庭成员。", style = MaterialTheme.typography.bodySmall, color = Brand.abnormal)
                options.forEach { m ->
                    OutlinedButton(
                        onClick = { confirmTarget = m }, enabled = !busy,
                        modifier = Modifier.fillMaxWidth().height(48.dp)
                    ) { Text(m.displayName + (m.birthYear?.let { "（$it）" } ?: "")) }
                }
                errorText?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal) }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = onDismiss, enabled = !busy) { Text("取消") } }
    )
    confirmTarget?.let { t ->
        AlertDialog(
            onDismissRequest = { if (!busy) confirmTarget = null },
            title = { Text("确认转到「${t.displayName}」？") },
            text = { Text("原件会保留在这台手机上，转给「${t.displayName}」后将从「$curName」的列表中移出，放进「${t.displayName}」的待整理。") },
            confirmButton = {
                TextButton(
                    enabled = !busy,
                    onClick = {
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
                ) { Text(if (busy) "正在转移…" else "确认转移") }
            },
            dismissButton = { TextButton(onClick = { confirmTarget = null }, enabled = !busy) { Text("再想想") } }
        )
    }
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
        onDismissRequest = { if (!saving) onDismiss() },
        modifier = Modifier.imePadding(),
        title = { Text("$ownerName · $indicatorName", maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis) },
        text = {
            Column(Modifier.fillMaxWidth()) {
                Column(
                    Modifier.weight(1f, fill = false).fillMaxWidth().verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text("属于：$ownerName 的指标记录", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    OutlinedTextField(value = value, onValueChange = { value = it; errorText = null }, label = { Text("数值或结果") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                    OutlinedTextField(value = unit, onValueChange = { unit = it; errorText = null }, label = { Text("单位") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedTextField(value = low, onValueChange = { low = it; errorText = null }, label = { Text("参考下限") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f), enabled = !saving)
                        OutlinedTextField(value = high, onValueChange = { high = it; errorText = null }, label = { Text("参考上限") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f), enabled = !saving)
                    }
                    CalendarDateField("检测日期", dateMillis, { dateMillis = it; errorText = null })
                    SimpleDropdownRow(
                        label = "所属就诊",
                        selectedText = encounterId?.let { id -> memberEncounters.firstOrNull { it.id == id }?.let { "${ArchiveRepository.formatDate(it.encounterDate ?: it.createdAt)} · ${it.hospital ?: "就诊"}" } } ?: "不关联就诊",
                        options = listOf(null to "不关联就诊") + memberEncounters.map { enc ->
                            (enc.id as String?) to "${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: "就诊"}"
                        },
                        onSelect = { encounterId = it; errorText = null }
                    )
                    TextButton(onClick = { showDeleteConfirm = true }, enabled = !saving) { Text("删除这条指标记录", color = Brand.abnormal) }
                }
                errorText?.let {
                    Text(it, style = MaterialTheme.typography.bodyMedium, color = Brand.abnormal, modifier = Modifier.fillMaxWidth().padding(top = 8.dp))
                }
            }
        },
        confirmButton = {
            Button(
                enabled = value.isNotBlank() && !saving,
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
            ) { Text(if (saving) "保存中…" else "保存修改") }
        },
        dismissButton = { TextButton(onClick = onDismiss, enabled = !saving) { Text("取消") } }
    )
    if (showDeleteConfirm) {
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            title = { Text("删除这条指标？") },
            text = { Text("将从「$ownerName」的趋势与记录中移除这条「$indicatorName」数据；原始单据照片仍会保留。") },
            confirmButton = {
                TextButton(onClick = { showDeleteConfirm = false; vm.deleteObservation(obs.id); onDismiss() }) {
                    Text("确认删除", color = Brand.abnormal)
                }
            },
            dismissButton = { TextButton(onClick = { showDeleteConfirm = false }) { Text("取消") } }
        )
    }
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
        onDismissRequest = { if (!saving) onDismiss() },
        modifier = Modifier.imePadding(),
        title = { Text("用药记录") },
        text = {
            Column(Modifier.heightIn(max = 380.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("药品名称") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                OutlinedTextField(value = dosage, onValueChange = { dosage = it }, label = { Text("每次剂量（如 0.5g）") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                OutlinedTextField(value = frequency, onValueChange = { frequency = it }, label = { Text("频次与用法（如 每日2次 口服）") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                OutlinedTextField(value = duration, onValueChange = { duration = it }, label = { Text("疗程（如 7天 / 长期）") }, singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                CalendarDateField("开始日期（可选）", startDate, { startDate = it }, allowClear = true)
                TextButton(onClick = { showDelete = true }, enabled = !saving) { Text("删除这条用药记录", color = Brand.abnormal) }
                errorText?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal) }
            }
        },
        confirmButton = {
            Button(
                enabled = name.isNotBlank() && !saving,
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
            ) { Text(if (saving) "保存中…" else "保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss, enabled = !saving) { Text("取消") } }
    )
    if (showDelete) {
        AlertDialog(
            onDismissRequest = { showDelete = false },
            title = { Text("删除这条用药？") },
            text = { Text("仅删除「${med.drugName}」这条记录，原单据照片不受影响。") },
            confirmButton = { TextButton(onClick = { showDelete = false; vm.deleteMedication(med.id); onDismiss() }) { Text("确认删除", color = Brand.abnormal) } },
            dismissButton = { TextButton(onClick = { showDelete = false }) { Text("取消") } }
        )
    }
}

private val reimbursementLabels = mapOf(
    "not_required" to "无需报销",
    "pending" to "待报销",
    "partial" to "部分报销",
    "reimbursed" to "已报销"
)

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
        onDismissRequest = { if (!saving) onDismiss() },
        modifier = Modifier.imePadding(),
        title = { Text("费用与报销") },
        text = {
            Column(Modifier.heightIn(max = 380.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                CalendarDateField("费用日期（可选）", dateMillis, { dateMillis = it }, allowClear = true)
                OutlinedTextField(value = total, onValueChange = { total = it }, label = { Text("总金额（元）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(value = selfPay, onValueChange = { selfPay = it }, label = { Text("自付（元）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f), enabled = !saving)
                    OutlinedTextField(value = insurance, onValueChange = { insurance = it }, label = { Text("医保（元）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f), enabled = !saving)
                }
                OutlinedTextField(value = reimbursed, onValueChange = { reimbursed = it }, label = { Text("已报销金额（元，可选）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.fillMaxWidth(), enabled = !saving)
                SimpleDropdownRow(
                    label = "报销状态",
                    selectedText = reimbursementLabels[status] ?: "无需报销",
                    options = reimbursementLabels.entries.map { it.key as String? to it.value },
                    onSelect = { status = it ?: "not_required" }
                )
                if (exp.documentId != null && onOpenDoc != null && allDocs.any { it.id == exp.documentId }) {
                    TextButton(onClick = { onDismiss(); onOpenDoc(exp.documentId) }) { Text("查看关联单据原件 ›") }
                }
                TextButton(onClick = { showDelete = true }, enabled = !saving) { Text("删除这条费用记录", color = Brand.abnormal) }
                errorText?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal) }
            }
        },
        confirmButton = {
            Button(
                enabled = total.isNotBlank() && !saving,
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
            ) { Text(if (saving) "保存中…" else "保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss, enabled = !saving) { Text("取消") } }
    )
    if (showDelete) {
        AlertDialog(
            onDismissRequest = { showDelete = false },
            title = { Text("删除这条费用？") },
            text = { Text("仅删除这条费用记录，原发票照片会保留。") },
            confirmButton = { TextButton(onClick = { showDelete = false; vm.deleteExpense(exp.id); onDismiss() }) { Text("确认删除", color = Brand.abnormal) } },
            dismissButton = { TextButton(onClick = { showDelete = false }) { Text("取消") } }
        )
    }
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
            ) { Text(if (saving) "保存中…" else "保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss, enabled = !saving) { Text("取消") } }
    )
}

@Composable
internal fun SimpleDropdownRow(
    label: String,
    selectedText: String,
    options: List<Pair<String?, String>>,
    onSelect: (String?) -> Unit
) {
    var expanded by remember { mutableStateOf(false) }
    Box(Modifier.fillMaxWidth()) {
        OutlinedButton(onClick = { expanded = true }, modifier = Modifier.fillMaxWidth()) {
            Text("$label：$selectedText", maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            options.forEach { (value, text) ->
                DropdownMenuItem(text = { Text(text) }, onClick = { expanded = false; onSelect(value) })
            }
        }
    }
}
