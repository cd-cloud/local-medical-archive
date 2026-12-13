package com.cdcloud.medarchive.ui.screens

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.cdcloud.medarchive.core.parser.ObservationAbnormality
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel

private val termGroups = listOf(
    listOf("血糖", "糖化血红蛋白", "葡萄糖", "hba1c", "糖耐量", "糖尿病"),
    listOf("血压", "高血压", "收缩压", "舒张压"),
    listOf("血脂", "总胆固醇", "甘油三酯",低密度脂蛋白名称(), "高密度脂蛋白"),
    listOf("转氨酶", "丙氨酸氨基转移酶", "天门冬氨酸氨基转移酶", "肝功能"),
    listOf("肌酐", "尿素氮", "肾功能"),
    listOf("甲状腺", "甲功", "tsh", "ft3", "ft4")
)

private fun 低密度脂蛋白名称() = "低密度脂蛋白胆固醇"

private fun expandTerms(query: String): List<String> {
    val q = query.trim().lowercase()
    val group = termGroups.firstOrNull { g -> g.any { it.lowercase() == q } } ?: return listOf(query.trim())
    return group
}

private fun lineSnippet(text: String, term: String): String? {
    val line = text.lines().firstOrNull { it.contains(term, ignoreCase = true) } ?: return null
    val trimmed = line.trim()
    return if (trimmed.length <= 90) trimmed else {
        val idx = trimmed.indexOf(term, ignoreCase = true).coerceAtLeast(0)
        val start = (idx - 24).coerceAtLeast(0)
        val end = (start + 90).coerceAtMost(trimmed.length)
        (if (start > 0) "…" else "") + trimmed.substring(start, end) + (if (end < trimmed.length) "…" else "")
    }
}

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

    var query by remember { mutableStateOf("") }
    val terms = remember(query) { if (query.isBlank()) emptyList() else expandTerms(query) }
    fun String?.hit(): Boolean = this != null && terms.any { contains(it, ignoreCase = true) }

    val mEnc = remember(query, encounters, member) {
        if (terms.isEmpty()) emptyList() else encounters.filter { e ->
            e.memberId == member?.id && (e.hospital.hit() || e.department.hit() || e.diagnosisText.hit() || e.summaryText.hit())
        }
    }
    val mDocs = remember(query, documents, member) {
        if (terms.isEmpty()) emptyList() else documents.filter { d ->
            d.memberId == member?.id && (d.title.hit() || d.hospital.hit() || d.ocrText.hit())
        }
    }
    val mObs = remember(query, observations, indById, member) {
        if (terms.isEmpty()) emptyList() else observations.filter { o ->
            val ind = indById[o.indicatorId]
            o.memberId == member?.id && (ind?.canonicalName.hit() || ind?.aliases?.any { it.hit() } == true || o.valueText.hit())
        }.sortedByDescending { it.observedAt }
    }
    val mMeds = remember(query, medications, member) {
        if (terms.isEmpty()) emptyList() else medications.filter { it.memberId == member?.id && (it.drugName.hit() || it.frequency.hit()) }
    }
    val mExps = remember(query, expenses, member) {
        if (terms.isEmpty()) emptyList() else expenses.filter { it.memberId == member?.id && it.notes.hit() }
    }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = {
                OutlinedTextField(
                    value = query, onValueChange = { query = it },
                    placeholder = { Text("搜医院、指标、药名、单据原文") },
                    singleLine = true,
                    leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                    trailingIcon = {
                        if (query.isNotEmpty()) IconButton(onClick = { query = "" }) { Icon(Icons.Default.Close, contentDescription = "清空") }
                    },
                    modifier = Modifier.fillMaxWidth()
                )
            },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } }
        )
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (query.isBlank()) {
                item { Text("可搜「血糖」「北医三院」「阿莫西林」等", color = MaterialTheme.colorScheme.onSurfaceVariant) }
            } else if (mEnc.isEmpty() && mDocs.isEmpty() && mObs.isEmpty() && mMeds.isEmpty() && mExps.isEmpty()) {
                item { Text("没有找到「$query」相关记录", color = MaterialTheme.colorScheme.onSurfaceVariant) }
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
                    Card(onClick = { ind?.let { onOpenIndicator(it.id) } }, modifier = Modifier.fillMaxWidth()) {
                        Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                            Column {
                                Text(ind?.canonicalName ?: "指标", fontWeight = FontWeight.SemiBold, color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                                Text(ArchiveRepository.formatDate(obs.observedAt), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            Text("${obs.valueText ?: obs.valueNumeric ?: ""} ${obs.unit.orEmpty()}${flag?.let { " $it" } ?: ""}", fontWeight = FontWeight.SemiBold, color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                        }
                    }
                }
            }
            if (mDocs.isNotEmpty()) {
                item { Text("单据全文(${mDocs.size})", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary) }
                items(mDocs, key = { it.id }) { doc ->
                    Card(onClick = { onOpenDoc(doc.id) }, modifier = Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(12.dp)) {
                            Text(doc.title, fontWeight = FontWeight.SemiBold)
                            doc.ocrText?.let { text ->
                                terms.firstNotNullOfOrNull { lineSnippet(text, it) }?.let { snip ->
                                    Text(snip, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 4.dp))
                                }
                            }
                        }
                    }
                }
            }
            if (mMeds.isNotEmpty()) {
                item { Text("用药记录(${mMeds.size})", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary) }
                items(mMeds, key = { it.id }) { med ->
                    Card(onClick = { med.encounterId?.let(onOpenEncounter) }, modifier = Modifier.fillMaxWidth()) {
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
                    Card(onClick = { exp.encounterId?.let(onOpenEncounter) }, modifier = Modifier.fillMaxWidth()) {
                        Text("${exp.expenseDate?.let { ArchiveRepository.formatDate(it) } ?: ""} · ${exp.notes.orEmpty()}", modifier = Modifier.padding(12.dp))
                    }
                }
            }
        }
    }
}
