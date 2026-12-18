package com.cdcloud.medarchive.ui.screens

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.cdcloud.medarchive.core.backup.CalendarDates
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import java.time.ZoneId

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CalendarDateField(
    label: String,
    selectedUtcMillis: Long?,
    onSelect: (Long?) -> Unit,
    allowClear: Boolean = false
) {
    var showPicker by remember { mutableStateOf(false) }
    OutlinedTextField(
        value = selectedUtcMillis?.let { ArchiveRepository.formatDate(it) } ?: "请选择日期",
        onValueChange = {},
        readOnly = true,
        label = { Text(label) },
        modifier = Modifier.fillMaxWidth(),
        trailingIcon = {
            TextButton(onClick = { showPicker = true }) { Text("选择") }
        }
    )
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

private fun localStartMillisOf(utcDateMillis: Long): Long =
    CalendarDates.utcMillisToLocalDate(utcDateMillis).atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli()

@Composable
fun ObservationEditDialog(
    vm: MainViewModel,
    obs: ObservationEntity,
    indicatorName: String,
    onDismiss: () -> Unit
) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    var value by remember { mutableStateOf(obs.valueText ?: obs.valueNumeric?.let { if (it % 1.0 == 0.0) it.toLong().toString() else it.toString() }.orEmpty()) }
    var unit by remember { mutableStateOf(obs.unit.orEmpty()) }
    var low by remember { mutableStateOf(obs.referenceLow?.let { if (it % 1.0 == 0.0) it.toLong().toString() else it.toString() }.orEmpty()) }
    var high by remember { mutableStateOf(obs.referenceHigh?.let { if (it % 1.0 == 0.0) it.toLong().toString() else it.toString() }.orEmpty()) }
    var dateMillis by remember { mutableStateOf<Long?>(localDateUtcOfInstant(obs.observedAt)) }
    var encounterId by remember { mutableStateOf(obs.encounterId) }
    var showDeleteConfirm by remember { mutableStateOf(false) }
    val memberEncounters = remember(encounters, member?.id) { encounters.filter { it.memberId == obs.memberId } }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("修改指标 · $indicatorName") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(value = value, onValueChange = { value = it }, label = { Text("数值或结果") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = unit, onValueChange = { unit = it }, label = { Text("单位") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(value = low, onValueChange = { low = it }, label = { Text("参考下限") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f))
                    OutlinedTextField(value = high, onValueChange = { high = it }, label = { Text("参考上限") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f))
                }
                CalendarDateField("检测日期", dateMillis, { dateMillis = it })
                SimpleDropdownRow(
                    label = "所属看病",
                    selectedText = encounterId?.let { id -> memberEncounters.firstOrNull { it.id == id }?.let { "${ArchiveRepository.formatDate(it.encounterDate ?: it.createdAt)} · ${it.hospital ?: "看病"}" } } ?: "不关联就诊",
                    options = listOf(null to "不关联就诊") + memberEncounters.map { enc ->
                        (enc.id as String?) to "${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: "看病"}"
                    },
                    onSelect = { encounterId = it }
                )
                TextButton(onClick = { showDeleteConfirm = true }) { Text("删除这条指标记录", color = Brand.abnormal) }
            }
        },
        confirmButton = {
            TextButton(onClick = {
                val targetDate = dateMillis ?: localDateUtcOfInstant(System.currentTimeMillis())
                vm.updateObservation(obs.id, value, unit, low, high, localStartMillisOf(targetDate), encounterId)
                onDismiss()
            }) { Text("保存修改") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
    )
    if (showDeleteConfirm) {
        AlertDialog(
            onDismissRequest = { showDeleteConfirm = false },
            title = { Text("删除这条指标？") },
            text = { Text("将从趋势与记录中移除这条「$indicatorName」数据；原始单据照片仍会保留。") },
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
    var name by remember { mutableStateOf(med.drugName) }
    var dosage by remember { mutableStateOf(med.dosage.orEmpty()) }
    var frequency by remember { mutableStateOf(med.frequency.orEmpty()) }
    var duration by remember { mutableStateOf(med.durationText.orEmpty()) }
    var startDate by remember { mutableStateOf<Long?>(med.startDate) }
    var showDelete by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("用药记录") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("药品名称") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = dosage, onValueChange = { dosage = it }, label = { Text("每次剂量（如 0.5g）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = frequency, onValueChange = { frequency = it }, label = { Text("频次与用法（如 每日2次 口服）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = duration, onValueChange = { duration = it }, label = { Text("疗程（如 7天 / 长期）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                CalendarDateField("开始日期（可选）", startDate, { startDate = it }, allowClear = true)
                TextButton(onClick = { showDelete = true }) { Text("删除这条用药记录", color = Brand.abnormal) }
            }
        },
        confirmButton = {
            TextButton(onClick = { vm.updateMedication(med.id, name, dosage, frequency, duration, startDate); onDismiss() }) { Text("保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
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
    var total by remember { mutableStateOf(centsToYuanText(exp.totalAmountCents)) }
    var selfPay by remember { mutableStateOf(centsToYuanText(exp.selfPayAmountCents)) }
    var insurance by remember { mutableStateOf(centsToYuanText(exp.insurancePaidAmountCents)) }
    var reimbursed by remember { mutableStateOf(centsToYuanText(exp.reimbursedAmountCents)) }
    var status by remember { mutableStateOf(exp.reimbursementStatus.ifBlank { "not_required" }) }
    var dateMillis by remember { mutableStateOf<Long?>(exp.expenseDate) }
    var showDelete by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("费用与报销") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                CalendarDateField("费用日期（可选）", dateMillis, { dateMillis = it }, allowClear = true)
                OutlinedTextField(value = total, onValueChange = { total = it }, label = { Text("总金额（元）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.fillMaxWidth())
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(value = selfPay, onValueChange = { selfPay = it }, label = { Text("自付（元）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f))
                    OutlinedTextField(value = insurance, onValueChange = { insurance = it }, label = { Text("医保（元）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.weight(1f))
                }
                OutlinedTextField(value = reimbursed, onValueChange = { reimbursed = it }, label = { Text("已报销金额（元，可选）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true, modifier = Modifier.fillMaxWidth())
                SimpleDropdownRow(
                    label = "报销状态",
                    selectedText = reimbursementLabels[status] ?: "无需报销",
                    options = reimbursementLabels.entries.map { it.key as String? to it.value },
                    onSelect = { status = it ?: "not_required" }
                )
                if (exp.documentId != null && onOpenDoc != null) {
                    TextButton(onClick = { onDismiss(); onOpenDoc(exp.documentId) }) { Text("查看关联单据原件 ›") }
                }
                TextButton(onClick = { showDelete = true }) { Text("删除这条费用记录", color = Brand.abnormal) }
            }
        },
        confirmButton = {
            TextButton(onClick = { vm.updateExpense(exp.id, total, selfPay, insurance, reimbursed, status, dateMillis); onDismiss() }) { Text("保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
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
    var name by remember { mutableStateOf(member.displayName) }
    var birthYear by remember { mutableStateOf(member.birthYear?.toString().orEmpty()) }
    var notes by remember { mutableStateOf(member.notes.orEmpty()) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("编辑家人信息") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("称呼（如 爸爸、妈妈）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = birthYear, onValueChange = { birthYear = it.filter { ch -> ch.isDigit() }.take(4) }, label = { Text("出生年份（可选，便于区分同名）") }, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), singleLine = true, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(value = notes, onValueChange = { notes = it }, label = { Text("备注（如过敏史，可选）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
            }
        },
        confirmButton = {
            TextButton(onClick = {
                if (name.isNotBlank()) { vm.updateMember(member, name, birthYear, notes); onDismiss() }
            }) { Text("保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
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
            Text("$label：$selectedText", maxLines = 1)
        }
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            options.forEach { (value, text) ->
                DropdownMenuItem(text = { Text(text) }, onClick = { expanded = false; onSelect(value) })
            }
        }
    }
}
