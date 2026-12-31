package com.cdcloud.medarchive.ui.screens

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.CompareArrows
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import com.cdcloud.medarchive.ui.AppAlertDialog as AlertDialog
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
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

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun OnboardingScreen(onCreate: (String) -> Unit, onDemo: () -> Unit, onRestoreBackup: () -> Unit = {}) {
    var name by remember { mutableStateOf("") }
    Column(
        modifier = Modifier.fillMaxSize().statusBarsPadding().imePadding().verticalScroll(rememberScrollState()).padding(24.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Icon(Icons.Default.MedicalServices, contentDescription = null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(48.dp))
        Spacer(Modifier.height(12.dp))
        Text("就诊档案", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(8.dp))
        Text("化验单、病历、发票先存好原件\n指标核对和归档都可以稍后再做", textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.height(22.dp))
        Text("先给谁建一份健康档案？", style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(10.dp))
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
            verticalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier.fillMaxWidth()
        ) {
            listOf("老伴", "本人", "妈妈", "爸爸", "孩子").forEach { preset ->
                FilterChip(selected = name == preset, onClick = { name = preset }, label = { Text(preset) })
            }
        }
        Spacer(Modifier.height(10.dp))
        OutlinedTextField(value = name, onValueChange = { name = it }, label = { Text("称呼（如 老伴、本人）") }, singleLine = true, modifier = Modifier.fillMaxWidth())
        Spacer(Modifier.height(18.dp))
        Button(
            onClick = { if (name.isNotBlank()) onCreate(name.trim()) },
            enabled = name.isNotBlank(),
            modifier = Modifier.fillMaxWidth().height(50.dp),
            shape = MaterialTheme.shapes.large
        ) {
            Text(if (name.isBlank()) "建立档案" else "建立「${name.trim()}」的档案", maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Spacer(Modifier.height(10.dp))
        OutlinedButton(onClick = onRestoreBackup, modifier = Modifier.fillMaxWidth().height(48.dp)) {
            Text("从备份恢复旧档案")
        }
        TextButton(onClick = onDemo) { Text("先看看演示效果（虚构数据）") }
        Spacer(Modifier.height(10.dp))
        Text("100% 开源 · 零数据收集 · 默认仅存本机", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MoreScreen(vm: MainViewModel, onOpenCheckup: () -> Unit, onOpenExpenses: () -> Unit, onOpenConditions: () -> Unit, onOpenSettings: () -> Unit) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    var showWechatGuide by remember { mutableStateOf(false) }

    LazyColumn(Modifier.fillMaxSize().statusBarsPadding(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        item {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("我的", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
                MemberSwitcherMenu(vm = vm, current = member)
            }
        }
        item {
            Card(onClick = { showWechatGuide = true }, modifier = Modifier.fillMaxWidth()) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.Share, contentDescription = null, tint = MaterialTheme.colorScheme.primary)
                    Spacer(Modifier.width(12.dp))
                    Text("微信导入指引", fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                    Icon(Icons.Default.ChevronRight, contentDescription = null)
                }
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

    if (showWechatGuide) {
        WechatImportGuideDialog(onDismiss = { showWechatGuide = false })
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CheckupComparisonScreen(vm: MainViewModel, onBack: () -> Unit) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val observations by vm.observations.collectAsStateWithLifecycle()
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    val checkups = encounters.filter { it.memberId == member?.id && it.encounterType == "checkup" }
        .sortedBy { it.encounterDate ?: 0L }
    var prevIdx by remember(checkups.size) { mutableIntStateOf((checkups.size - 2).coerceAtLeast(0)) }
    var currIdx by remember(checkups.size) { mutableIntStateOf((checkups.size - 1).coerceAtLeast(0)) }
    val indById = indicators.associateBy { it.id }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(title = { Text("体检对比") }, navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } })
        LazyColumn(Modifier.weight(1f).fillMaxWidth().navigationBarsPadding(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (!initialDataLoaded) {
                items(count = 4, key = { "checkup_skeleton_$it" }) {
                    ListRowSkeleton(showThumbnail = false, trailingSlot = true, itemHeight = 88.dp)
                }
            } else if (checkups.size < 2) {
                item {
                    Text(
                        "至少需要两次「体检」类型的就诊才能对比。\n可在「记一次就诊」选「体检中心」，或在就诊详情点「编辑」把类型改为体检。",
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
                            "共有 ${sharedIds.size} 项可比指标",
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
                        pAbn && !cAbn -> "恢复至参考范围" to Brand.normal
                        !pAbn && cAbn -> "新超出参考范围" to Brand.abnormal
                        cAbn -> "持续超出范围" to Brand.abnormal
                        else -> "均在参考范围" to Brand.normal
                    }
                    Card(Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                            Row(horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                Text(indById[iid]?.canonicalName ?: "指标", fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                                if (cAbn) {
                                    Surface(shape = MaterialTheme.shapes.small, color = status.second.copy(alpha = 0.14f)) {
                                        Text(status.first, style = MaterialTheme.typography.labelSmall, color = status.second, modifier = Modifier.padding(horizontal = 6.dp, vertical = 3.dp))
                                    }
                                } else {
                                    Text(status.first, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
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
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    val list = expenses.filter { it.memberId == member?.id }
    var editing by remember { mutableStateOf<ExpenseEntity?>(null) }
    val total = list.sumOf { it.totalAmountCents ?: 0L }
    val selfPay = list.sumOf { it.selfPayAmountCents ?: 0L }
    val insurance = list.sumOf { it.insurancePaidAmountCents ?: 0L }
    val reimbursed = list.sumOf { it.reimbursedAmountCents ?: 0L }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(title = { Text("费用与报销 · ${member?.displayName ?: "当前家人"}", maxLines = 1, overflow = TextOverflow.Ellipsis) }, navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } })
        LazyColumn(Modifier.weight(1f).fillMaxWidth().navigationBarsPadding(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            item {
                Box(Modifier.fillMaxWidth().heightIn(min = 96.dp)) {
                    if (!initialDataLoaded) {
                        Card(Modifier.fillMaxWidth().height(96.dp), colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant)) {}
                    } else {
                        Card(Modifier.fillMaxWidth(), colors = CardDefaults.cardColors(containerColor = Brand.primarySoft)) {
                            Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text("累计总费用 ${MoneyParser.formatYuan(total)}", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text("自付 ${MoneyParser.formatYuan(selfPay)} · 医保 ${MoneyParser.formatYuan(insurance)} · 已报销 ${MoneyParser.formatYuan(reimbursed)}",
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                    }
                }
            }
            if (!initialDataLoaded) {
                items(count = 4, key = { "exp_skeleton_$it" }) {
                    ListRowSkeleton(showThumbnail = false, trailingSlot = false, itemHeight = 70.dp, contentPadding = PaddingValues(14.dp))
                }
            } else {
                if (list.isEmpty()) {
                    item { Text("还没有费用记录。导入发票或费用清单并在核对时确认金额后，会出现在这里。", color = MaterialTheme.colorScheme.onSurfaceVariant) }
                }
                items(list, key = { it.id }) { exp ->
                    Card(onClick = { editing = exp }, modifier = Modifier.fillMaxWidth()) {
                        Row(Modifier.fillMaxWidth().padding(14.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                            Column(Modifier.weight(1f)) {
                                Text(exp.expenseDate?.let { ArchiveRepository.formatDate(it) } ?: "未定日期", fontWeight = FontWeight.SemiBold)
                                Text("自付 ${MoneyParser.formatYuan(exp.selfPayAmountCents)} · 医保 ${MoneyParser.formatYuan(exp.insurancePaidAmountCents)}",
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            Text(MoneyParser.formatYuan(exp.totalAmountCents), fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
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
        LazyColumn(Modifier.weight(1f).fillMaxWidth().navigationBarsPadding(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            items(conditions, key = { it.id }) { cond ->
                val linked = encounters.filter { it.id in cond.encounterIds && it.id in memberEncIds }
                if (linked.isNotEmpty()) {
                    Card(Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(cond.name, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.titleMedium)
                            Text("关联 ${linked.size} 次就诊", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            linked.take(5).forEach { enc ->
                                Row(
                                    Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable { onOpenEncounter(enc.id) },
                                    verticalAlignment = Alignment.CenterVertically
                                ) {
                                    Text("${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: "未知医院"}", modifier = Modifier.weight(1f))
                                    Icon(Icons.Default.ChevronRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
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
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    val lockEnabled by vm.lockManager.lockEnabled.collectAsStateWithLifecycle()
    var backupPassword by rememberSaveable { mutableStateOf("") }
    var backupConfirmPassword by rememberSaveable { mutableStateOf("") }
    var pendingImportUri by remember { mutableStateOf<android.net.Uri?>(null) }
    var showPlaintextConfirm by remember { mutableStateOf(false) }
    var editMember by remember { mutableStateOf<MemberEntity?>(null) }
    var deleteMemberTarget by remember { mutableStateOf<MemberEntity?>(null) }
    var deleteCounts by remember { mutableStateOf<List<Int>?>(null) }
    val scope = rememberCoroutineScope()

    val exportLauncher = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")) { uri ->
        if (uri != null) vm.exportBackup(backupPassword, uri)
    }
    val importLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) pendingImportUri = uri
    }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(title = { Text("设置与备份") }, navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } })
        LazyColumn(Modifier.weight(1f).fillMaxWidth().navigationBarsPadding(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item { Text("家庭成员", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            if (!initialDataLoaded) {
                items(count = 2, key = { "member_skeleton_$it" }) {
                    ListRowSkeleton(showThumbnail = false, trailingSlot = true, itemHeight = 68.dp, contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp))
                }
            } else items(members, key = { it.id }) { m ->
                val canDelete = members.size > 1 && !m.isDemo
                Card(onClick = { editMember = m }, modifier = Modifier.fillMaxWidth()) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(m.displayName + (m.birthYear?.let { "（${it}年）" } ?: ""), fontWeight = FontWeight.SemiBold)
                            when {
                                m.isDemo -> Text("演示档案", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                !m.notes.isNullOrBlank() -> Text(m.notes.orEmpty(), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                        }
                        if (canDelete) {
                            TextButton(onClick = {
                                deleteCounts = null
                                deleteMemberTarget = m
                                scope.launch {
                                    val c = vm.repo.countMemberData(m.id)
                                    val medsN = vm.medications.value.count { it.memberId == m.id }
                                    val expsN = vm.expenses.value.count { it.memberId == m.id }
                                    deleteCounts = listOf(c.first, c.second, c.third, medsN, expsN)
                                }
                            }) { Text("删除", color = Brand.abnormal) }
                        } else {
                            Icon(Icons.Default.ChevronRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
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
                            Text("切出 App 稍久自动锁定并禁止截屏", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
            item {
                var showPrivacyNote by rememberSaveable { mutableStateOf(false) }
                Card(onClick = { showPrivacyNote = !showPrivacyNote }, modifier = Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Text("隐私与数据说明", fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                            Text(if (showPrivacyNote) "收起" else "展开", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.primary)
                        }
                        if (showPrivacyNote) {
                            Text("· 病历原件、指标、就诊和费用只保存在本机，不自动上传或同步。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text("· 相机权限只用于拍单据；选照片和选文件走系统选择器，不需要相册完整权限。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text("· 中文识别模型已内置，断网也能识别。App 不会把病历内容发到网络。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text("· 卸载 App 会删除本机档案，请先用下方「导出备份」保存到别处。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            item { Text("备份与恢复", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            item {
                OutlinedButton(onClick = { importLauncher.launch(arrayOf("*/*")) }, modifier = Modifier.fillMaxWidth().height(48.dp)) {
                    Text("恢复备份（从备份包合并）")
                }
            }
            item {
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text("导出备份", fontWeight = FontWeight.SemiBold)
                        PasswordTextField(
                            label = "备份密码（留空则不加密）",
                            value = backupPassword, onValueChange = { backupPassword = it }
                        )
                        if (backupPassword.isNotEmpty()) {
                            PasswordTextField(
                                label = "确认备份密码",
                                value = backupConfirmPassword, onValueChange = { backupConfirmPassword = it }
                            )
                            if (backupConfirmPassword.isNotEmpty() && backupConfirmPassword != backupPassword) {
                                Text("两次输入的密码不一致", style = MaterialTheme.typography.bodySmall, color = Brand.abnormal)
                            } else {
                                Text("密码无法找回，请务必记牢", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                        Button(
                            onClick = {
                                if (backupPassword.isEmpty()) showPlaintextConfirm = true
                                else if (backupPassword == backupConfirmPassword) exportLauncher.launch("就诊档案备份.lma-backup")
                            },
                            enabled = backupPassword.isEmpty() || backupPassword == backupConfirmPassword,
                            modifier = Modifier.fillMaxWidth().height(48.dp)
                        ) { Text("导出备份") }
                        Text(
                            "与 iPhone / 电脑版备份包互通。App 内病历只保存在本机；卸载 App 会删除档案，请定期导出备份保存到电脑或云盘。\n导出的备份文件不受 App 指纹锁保护，密码是唯一防线，请妥善保管。",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            }
        }
    }

    if (showPlaintextConfirm) {
        AlertDialog(
            onDismissRequest = { showPlaintextConfirm = false },
            title = { Text("备份文件还没加密码") },
            text = { Text("不设密码也能导出，但拿到这个备份文件的人都能直接看到里面的病历和检查照片。建议只保存在自己的手机或电脑里。") },
            confirmButton = {
                Button(onClick = { showPlaintextConfirm = false }) { Text("返回设置密码（推荐）") }
            },
            dismissButton = {
                TextButton(onClick = {
                    showPlaintextConfirm = false
                    exportLauncher.launch("就诊档案备份.lma-backup")
                }) { Text("不设密码，直接导出") }
            }
        )
    }

    pendingImportUri?.let { uri ->
        key(uri) {
            var importPassword by remember { mutableStateOf("") }
            var importSaving by remember { mutableStateOf(false) }
            var importError by remember { mutableStateOf<String?>(null) }
            AlertDialog(
                onDismissRequest = { if (!importSaving) pendingImportUri = null },
                modifier = Modifier.imePadding(),
                title = { Text("恢复备份包") },
                text = {
                    Column(Modifier.heightIn(max = 320.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Text("安全合并：不会删除或覆盖本机已有的病历、原件和修改；同一备份重复恢复也不会重复添加。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        PasswordTextField(
                            label = "备份密码（未加密码可留空）",
                            value = importPassword, onValueChange = { importPassword = it }, enabled = !importSaving
                        )
                        importError?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = Brand.abnormal) }
                    }
                },
                confirmButton = {
                    Button(
                        enabled = !importSaving,
                        modifier = Modifier.widthIn(min = 136.dp),
                        onClick = {
                            if (importSaving) return@Button
                            importSaving = true
                            importError = null
                            scope.launch {
                                val r = vm.importBackupAwait(uri, importPassword)
                                importSaving = false
                                r.onSuccess { msg ->
                                    pendingImportUri = null
                                    vm.toast(msg)
                                }.onFailure {
                                    importError = it.message ?: "恢复失败，请检查密码或文件"
                                }
                            }
                        }
                    ) { Text(if (importSaving) "正在恢复…" else "开始恢复", maxLines = 1, overflow = TextOverflow.Ellipsis) }
                },
                dismissButton = { TextButton(onClick = { pendingImportUri = null }, enabled = !importSaving) { Text("取消") } }
            )
        }
    }

    editMember?.let { m -> MemberEditDialog(vm, m, onDismiss = { editMember = null }) }

    deleteMemberTarget?.let { m ->
        val counts = deleteCounts
        AlertDialog(
            onDismissRequest = { deleteMemberTarget = null },
            title = { Text("删除成员「${m.displayName}」？") },
            text = {
                Box(Modifier.fillMaxWidth().height(190.dp).verticalScroll(rememberScrollState())) {
                    Text(
                        if (counts == null || counts.size < 5) "正在统计该成员的数据…"
                        else buildString {
                            append("将永久删除：\n· ${counts[0]} 份单据（含原件照片）\n· ${counts[1]} 次就诊记录\n· ${counts[2]} 条指标记录")
                            if (counts[3] > 0) append("\n· ${counts[3]} 条用药记录")
                            if (counts[4] > 0) append("\n· ${counts[4]} 条费用记录")
                            append("\n\n此操作不可撤销！建议先「导出备份」保存一份再删除。")
                        },
                        modifier = Modifier.fillMaxWidth()
                    )
                }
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

@Composable
fun WechatImportGuideDialog(onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("微信导入指引") },
        text = {
            Column(Modifier.heightIn(max = 380.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("方式一：微信 PDF / 文件（推荐）", fontWeight = FontWeight.SemiBold)
                Text("1. 在微信聊天里长按文件（或打开后点右上角「…」）\n2. 选「用其他应用打开」\n3. 在列表里选「就诊档案」，确认保存给哪位家人即可", style = MaterialTheme.typography.bodyMedium)
                HorizontalDivider()
                Text("方式二：微信聊天图片", fontWeight = FontWeight.SemiBold)
                Text("长按图片选「保存图片」，回到本 App 点底部「录入 → 从相册选图」一次勾选。", style = MaterialTheme.typography.bodyMedium)
                HorizontalDivider()
                Text("小提示：微信一次最多分享 10 个文件，超过请分两批；在文件管理器里找不到微信 PDF 时，回微信里直接打开最省事。", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        },
        confirmButton = { Button(onClick = onDismiss) { Text("知道了") } }
    )
}
