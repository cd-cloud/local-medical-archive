package com.cdcloud.medarchive.ui.screens

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.CompareArrows
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.cdcloud.medarchive.core.parser.MoneyParser
import com.cdcloud.medarchive.core.parser.ObservationAbnormality
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.launch
import java.time.Instant
import java.time.ZoneId

@Composable
fun OnboardingScreen(onCreate: (String) -> Unit, onDemo: () -> Unit, onRestoreBackup: () -> Unit = {}) {
    var name by remember { mutableStateOf("") }
    Column(
        modifier = Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Icon(Icons.Default.MedicalServices, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(56.dp))
        Spacer(Modifier.height(16.dp))
        Text("拍一张，自动整理病历", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(8.dp))
        Text("化验单、门诊病历、发票拍照即存\n一眼看清指标变化与每次看病记录", textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.height(28.dp))
        Text("给谁建一份健康档案？", style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(12.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("本人", "爸爸", "妈妈", "孩子").forEach { preset ->
                AssistChip(onClick = { name = preset }, label = { Text(preset) })
            }
        }
        Spacer(Modifier.height(12.dp))
        OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("称呼（如 本人、妈妈）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
        Spacer(Modifier.height(20.dp))
        Button(
            onClick = { if (name.isNotBlank()) onCreate(name.trim()) },
            enabled = name.isNotBlank(),
            modifier = Modifier.fillMaxWidth().height(50.dp),
            shape = MaterialTheme.shapes.large
        ) { Text("开始建立我的档案") }
        Spacer(Modifier.height(10.dp))
        OutlinedButton(onClick = onRestoreBackup, modifier = Modifier.fillMaxWidth().height(46.dp)) {
            Text("从备份恢复旧档案")
        }
        TextButton(onClick = onDemo) { Text("先看看演示效果") }
        Spacer(Modifier.height(12.dp))
        Text("100% 开源 · 零数据收集 · 默认仅存本机", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MoreScreen(vm: MainViewModel, onOpenCheckup: () -> Unit, onOpenExpenses: () -> Unit, onOpenConditions: () -> Unit, onOpenSettings: () -> Unit) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val expenses by vm.expenses.collectAsStateWithLifecycle()
    val year = java.time.LocalDate.now().year
    val yearTotal = expenses.filter { exp ->
        exp.memberId == member?.id && exp.expenseDate?.let { com.cdcloud.medarchive.core.backup.CalendarDates.utcMillisToLocalDate(it).year == year } == true
    }.sumOf { it.totalAmountCents ?: 0L }

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        item {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("我的", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                MemberSwitcherMenu(vm = vm, current = member)
            }
        }
        item { Text("健康工具", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        item {
            Card(onClick = onOpenCheckup, modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.AutoMirrored.Filled.CompareArrows, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    Spacer(Modifier.width(12.dp))
                    Text("体检对比", modifier = Modifier.weight(1f))
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }
        }
        item {
            Card(onClick = onOpenExpenses, modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.Payments, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    Spacer(Modifier.width(12.dp))
                    Text("费用与报销", modifier = Modifier.weight(1f))
                    if (yearTotal > 0) Text(MoneyParser.formatYuan(yearTotal), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }
        }
        item {
            Card(onClick = onOpenConditions, modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.MedicalInformation, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    Spacer(Modifier.width(12.dp))
                    Text("疾病档案", modifier = Modifier.weight(1f))
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }
        }
        item {
            Card(onClick = onOpenSettings, modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.Settings, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    Spacer(Modifier.width(12.dp))
                    Text("设置与备份", modifier = Modifier.weight(1f))
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
            }
        }
        item {
            Text("数据仅保存在本机 · 本系统不提供诊断、治疗或用药建议", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(top = 12.dp))
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CheckupComparisonScreen(vm: MainViewModel, onBack: () -> Unit) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val observations by vm.observations.collectAsStateWithLifecycle()
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    val checkups = encounters.filter { it.memberId == member?.id && it.encounterType == "checkup" }
        .sortedBy { it.encounterDate ?: 0L }
    var prevIdx by remember(checkups.size) { mutableIntStateOf((checkups.size - 2).coerceAtLeast(0)) }
    var currIdx by remember(checkups.size) { mutableIntStateOf((checkups.size - 1).coerceAtLeast(0)) }
    val indById = indicators.associateBy { it.id }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(title = { Text("体检对比") }, navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } })
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (checkups.size < 2) {
                item {
                    Text(
                        "至少需要两次「体检」类型的就诊才能对比。\n在看病详情页点「编辑」可把就诊类型改为「体检」，或在核对单据「记为新看病」时选择「体检」。",
                        color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium
                    )
                }
            } else {
                val prev = checkups[prevIdx.coerceIn(0, checkups.size - 1)]
                val curr = checkups[currIdx.coerceIn(0, checkups.size - 1)]
                item {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        SimpleDropdownRow(
                            label = "上次",
                            selectedText = "${prev.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定日期"} · ${prev.hospital ?: "体检机构"}",
                            options = checkups.map { (it.id as String?) to "${it.encounterDate?.let { d -> ArchiveRepository.formatDate(d) } ?: "未定"} · ${it.hospital ?: "体检机构"}" },
                            onSelect = { id -> val i = checkups.indexOfFirst { it.id == id }; if (i >= 0) prevIdx = i }
                        )
                        SimpleDropdownRow(
                            label = "本次",
                            selectedText = "${curr.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定日期"} · ${curr.hospital ?: "体检机构"}",
                            options = checkups.map { (it.id as String?) to "${it.encounterDate?.let { d -> ArchiveRepository.formatDate(d) } ?: "未定"} · ${it.hospital ?: "体检机构"}" },
                            onSelect = { id -> val i = checkups.indexOfFirst { it.id == id }; if (i >= 0) currIdx = i }
                        )
                    }
                }
                val prevObs = observations.filter { it.encounterId == prev.id }.associateBy { it.indicatorId }
                val currObs = observations.filter { it.encounterId == curr.id }.associateBy { it.indicatorId }
                val sharedIds = (prevObs.keys intersect currObs.keys).toList()
                if (prev.id == curr.id) {
                    item { Text("请选择不同的两次体检进行对比。", color = Brand.abnormal) }
                } else {
                    item {
                        Text(
                            "共有 ${sharedIds.size} 项可比指标（另有 ${currObs.size - sharedIds.size} 项仅本次有、${prevObs.size - sharedIds.size} 项仅上次有）。标签仅反映参考范围，请结合具体数值判断。",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
                items(if (prev.id == curr.id) emptyList() else sharedIds, key = { it }) { iid ->
                    val p = prevObs[iid]!!
                    val c = currObs[iid]!!
                    val pAbn = ObservationAbnormality.isAbnormal(p.valueNumeric, p.valueText, p.referenceLow, p.referenceHigh)
                    val cAbn = ObservationAbnormality.isAbnormal(c.valueNumeric, c.valueText, c.referenceLow, c.referenceHigh)
                    val status = when {
                        pAbn && !cAbn -> "恢复至参考范围" to androidx.compose.ui.graphics.Color(0xFF2E7D32)
                        !pAbn && cAbn -> "新超出参考范围" to Brand.abnormal
                        cAbn -> "持续超出范围" to Brand.abnormal
                        else -> "均在参考范围" to MaterialTheme.colorScheme.primary
                    }
                    Card(Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Row(horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
                                Text(indById[iid]?.canonicalName ?: "指标", fontWeight = FontWeight.SemiBold)
                                Badge(containerColor = status.second.copy(alpha = 0.12f), contentColor = status.second) { Text(status.first) }
                            }
                            Text("上次：${p.valueText ?: p.valueNumeric ?: ""} ${p.unit.orEmpty()}    本次：${c.valueText ?: c.valueNumeric ?: ""} ${c.unit.orEmpty()}",
                                style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ExpensesScreen(vm: MainViewModel, onBack: () -> Unit, onOpenDoc: (String) -> Unit = {}) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val expenses by vm.expenses.collectAsStateWithLifecycle()
    val list = expenses.filter { it.memberId == member?.id }
    var editing by remember { mutableStateOf<ExpenseEntity?>(null) }
    val total = list.sumOf { it.totalAmountCents ?: 0L }
    val selfPay = list.sumOf { it.selfPayAmountCents ?: 0L }
    val insurance = list.sumOf { it.insurancePaidAmountCents ?: 0L }
    val reimbursed = list.sumOf { it.reimbursedAmountCents ?: 0L }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(title = { Text("费用与报销") }, navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } })
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            item {
                Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = Brand.primarySoft)) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text("累计总费用 ${MoneyParser.formatYuan(total)}", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                        Text("自付 ${MoneyParser.formatYuan(selfPay)} · 医保 ${MoneyParser.formatYuan(insurance)} · 已报销 ${MoneyParser.formatYuan(reimbursed)}",
                            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            if (list.isEmpty()) {
                item { Text("还没有费用记录。导入发票或费用清单并在核对时确认金额后，会出现在这里。", color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            items(list, key = { it.id }) { exp ->
                Card(onClick = { editing = exp }, modifier = Modifier.fillMaxWidth()) {
                    Row(Modifier.padding(14.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                        Column {
                            Text(exp.expenseDate?.let { ArchiveRepository.formatDate(it) } ?: "未定日期", fontWeight = FontWeight.SemiBold)
                            Text("自付 ${MoneyParser.formatYuan(exp.selfPayAmountCents)} · 医保 ${MoneyParser.formatYuan(exp.insurancePaidAmountCents)}",
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Text(MoneyParser.formatYuan(exp.totalAmountCents), fontWeight = FontWeight.SemiBold)
                    }
                }
            }
            if (list.isNotEmpty()) {
                item { Text("点击任一条费用可修改金额、报销状态或查看原发票", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
        }
    }
    editing?.let { exp -> ExpenseEditDialog(vm, exp, onDismiss = { editing = null }, onOpenDoc = onOpenDoc) }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ConditionsScreen(vm: MainViewModel, onBack: () -> Unit, onOpenEncounter: (String) -> Unit) {
    val conditions by vm.conditions.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val memberEncIds = encounters.filter { it.memberId == member?.id }.map { it.id }.toSet()

    Column(Modifier.fillMaxSize()) {
        TopAppBar(title = { Text("疾病档案") }, navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } })
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            items(conditions, key = { it.id }) { cond ->
                val linked = encounters.filter { it.id in cond.encounterIds && it.id in memberEncIds }
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(cond.name, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.titleMedium)
                        Text("关联 ${linked.size} 次看病", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        linked.take(5).forEach { enc ->
                            TextButton(onClick = { onOpenEncounter(enc.id) }, contentPadding = PaddingValues(0.dp)) {
                                Text("${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: "未知医院"}")
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(vm: MainViewModel, activity: FragmentActivity, onBack: () -> Unit) {
    val members by vm.members.collectAsStateWithLifecycle()
    val lockEnabled by vm.lockManager.lockEnabled.collectAsStateWithLifecycle()
    var backupPassword by remember { mutableStateOf("") }
    var pendingImportUri by remember { mutableStateOf<android.net.Uri?>(null) }
    var importPassword by remember { mutableStateOf("") }
    var showPlaintextConfirm by remember { mutableStateOf(false) }
    var editMember by remember { mutableStateOf<MemberEntity?>(null) }
    var deleteMemberTarget by remember { mutableStateOf<MemberEntity?>(null) }
    var deleteCounts by remember { mutableStateOf<Triple<Int, Int, Int>?>(null) }
    val scope = rememberCoroutineScope()

    val exportLauncher = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")) { uri ->
        if (uri != null) vm.exportBackup(backupPassword, uri)
    }
    val importLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) pendingImportUri = uri
    }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(title = { Text("设置与备份") }, navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } })
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item { Text("家庭成员", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            items(members, key = { it.id }) { m ->
                Card(Modifier.fillMaxWidth()) {
                    Row(Modifier.padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(m.displayName + (m.birthYear?.let { "（${it}年）" } ?: ""), fontWeight = FontWeight.SemiBold)
                            Text(
                                if (m.isDemo) "演示档案" else (m.notes?.takeIf { it.isNotBlank() } ?: "点击编辑称呼、出生年或备注"),
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                        TextButton(onClick = { editMember = m }) { Text("编辑") }
                        if (members.size > 1) {
                            TextButton(onClick = {
                                deleteCounts = null
                                deleteMemberTarget = m
                                scope.launch { deleteCounts = vm.repo.countMemberData(m.id) }
                            }) { Text("删除", color = Brand.abnormal) }
                        }
                    }
                }
            }
            item { Text("隐私保护", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            item {
                Card(Modifier.fillMaxWidth()) {
                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("指纹 / 面容 / 锁屏密码保护", fontWeight = FontWeight.SemiBold)
                            Text("开启后切出 App 自动锁定并禁止截屏", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Switch(
                            checked = lockEnabled,
                            onCheckedChange = { enable ->
                                if (enable) {
                                    if (vm.lockManager.canAuthenticate(activity)) {
                                        vm.lockManager.authenticate(activity) { ok ->
                                            if (ok) vm.lockManager.setLockEnabled(true) else vm.toast("未开启验证")
                                        }
                                    } else {
                                        vm.toast("请先在系统设置中录入指纹或锁屏密码")
                                    }
                                } else {
                                    vm.lockManager.setLockEnabled(false)
                                }
                            }
                        )
                    }
                }
            }
            item { Text("加密备份（与 iPhone / 电脑版备份包互通）", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            item {
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        OutlinedTextField(
                            value = backupPassword, onValueChange = { backupPassword = it },
                            label = { Text("备份密码（留空则不加密，建议设置）") },
                            visualTransformation = PasswordVisualTransformation(),
                            singleLine = true, modifier = Modifier.fillMaxWidth()
                        )
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Button(
                                onClick = {
                                    if (backupPassword.isEmpty()) showPlaintextConfirm = true
                                    else exportLauncher.launch("就诊档案备份.lma-backup")
                                },
                                modifier = Modifier.weight(1f)
                            ) { Text("导出备份") }
                            OutlinedButton(onClick = { importLauncher.launch(arrayOf("*/*")) }, modifier = Modifier.weight(1f)) { Text("恢复备份") }
                        }
                        Text("数据仅存本机，卸载 App 会删除档案，请定期导出备份保存到云盘或电脑。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            item {
                Text("仅作个人病历整理，不做诊断或用药建议。100% 开源、无广告统计、选图无需完整相册权限。",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }

    if (showPlaintextConfirm) {
        AlertDialog(
            onDismissRequest = { showPlaintextConfirm = false },
            title = { Text("未设置备份密码") },
            text = { Text("当前导出的备份包不加密，任何拿到该文件的人都能直接查看其中的病历原件与隐私信息。建议设置密码后再导出。") },
            confirmButton = {
                TextButton(onClick = {
                    showPlaintextConfirm = false
                    exportLauncher.launch("就诊档案备份.lma-backup")
                }) { Text("仍要导出明文备份") }
            },
            dismissButton = { TextButton(onClick = { showPlaintextConfirm = false }) { Text("返回设置密码") } }
        )
    }

    pendingImportUri?.let { uri ->
        AlertDialog(
            onDismissRequest = { pendingImportUri = null },
            title = { Text("恢复备份包") },
            text = {
                OutlinedTextField(
                    value = importPassword, onValueChange = { importPassword = it },
                    label = { Text("备份密码（未加密可留空）") },
                    visualTransformation = PasswordVisualTransformation(), singleLine = true
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    vm.importBackup(uri, importPassword)
                    importPassword = ""
                    pendingImportUri = null
                }) { Text("开始恢复") }
            },
            dismissButton = { TextButton(onClick = { pendingImportUri = null }) { Text("取消") } }
        )
    }

    editMember?.let { m -> MemberEditDialog(vm, m, onDismiss = { editMember = null }) }

    deleteMemberTarget?.let { m ->
        val counts = deleteCounts
        AlertDialog(
            onDismissRequest = { deleteMemberTarget = null },
            title = { Text("删除成员「${m.displayName}」？") },
            text = {
                Text(
                    if (counts == null) "正在统计该成员的数据…"
                    else "将永久删除：\n· ${counts.first} 份单据（含原件照片）\n· ${counts.second} 次看病记录\n· ${counts.third} 条指标记录\n\n此操作不可撤销！建议先「导出备份」保存一份再删除。"
                )
            },
            confirmButton = {
                TextButton(
                    enabled = counts != null,
                    onClick = {
                        deleteMemberTarget = null
                        vm.deleteMember(m)
                    }
                ) { Text("永久删除", color = Brand.abnormal) }
            },
            dismissButton = { TextButton(onClick = { deleteMemberTarget = null }) { Text("取消") } }
        )
    }
}
