package com.cdcloud.medarchive.ui.screens

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.compose.foundation.Image
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.launch
import com.cdcloud.medarchive.core.model.DocumentKind
import com.cdcloud.medarchive.core.parser.MoneyParser
import com.cdcloud.medarchive.core.parser.ObservationAbnormality
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EncounterDetailScreen(vm: MainViewModel, encounterId: String?, onBack: () -> Unit, onOpenDoc: (String) -> Unit, onOpenIndicator: (String) -> Unit) {
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val docs by vm.documents.collectAsStateWithLifecycle()
    val observations by vm.observations.collectAsStateWithLifecycle()
    val medications by vm.medications.collectAsStateWithLifecycle()
    val expenses by vm.expenses.collectAsStateWithLifecycle()
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    var showAddObs by remember { mutableStateOf(false) }

    val enc = encounters.firstOrNull { it.id == encounterId }
    if (enc == null) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Text("该看病记录已删除") }
        return
    }
    val encDocs = docs.filter { it.encounterId == enc.id }
    val encObs = observations.filter { it.encounterId == enc.id }
    val encMeds = medications.filter { it.encounterId == enc.id }
    val encExps = expenses.filter { it.encounterId == enc.id }
    val indById = indicators.associateBy { it.id }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text(listOfNotNull(encounterKindLabel(enc.encounterType), enc.department?.takeIf { it.isNotBlank() }).distinct().joinToString(" · ")) },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } },
            actions = { TextButton(onClick = { showAddObs = true }) { Text("记指标") } }
        )
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            item {
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(listOfNotNull(enc.encounterDate?.let { ArchiveRepository.formatDate(it) }, enc.hospital).joinToString(" · "),
                            style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (!enc.diagnosisText.isNullOrBlank()) {
                            Text(enc.diagnosisText.replace(";", " · ").replace("；", " · "), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        }
                        if (!enc.summaryText.isNullOrBlank()) {
                            Text(enc.summaryText, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            if (encObs.isNotEmpty()) {
                item { Text("检验指标(${encObs.size})", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold) }
                items(encObs, key = { it.id }) { obs ->
                    val ind = indById[obs.indicatorId]
                    val flag = ObservationAbnormality.flag(obs.valueNumeric, obs.valueText, obs.referenceLow, obs.referenceHigh)
                    val v = obs.valueText ?: obs.valueNumeric?.toString().orEmpty()
                    Card(onClick = { ind?.let { onOpenIndicator(it.id) } }, modifier = Modifier.fillMaxWidth()) {
                        Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                            Text(ind?.canonicalName ?: "指标", color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                            Text("$v ${obs.unit.orEmpty()}${flag?.let { " $it" } ?: ""}", fontWeight = FontWeight.SemiBold, color = if (flag != null) Brand.abnormal else MaterialTheme.colorScheme.onSurface)
                        }
                    }
                }
            }
            if (encMeds.isNotEmpty()) {
                item { Text("用药(${encMeds.size})", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold) }
                items(encMeds, key = { it.id }) { med ->
                    Card(Modifier.fillMaxWidth()) {
                        Column(Modifier.padding(12.dp)) {
                            Text(med.drugName, fontWeight = FontWeight.SemiBold)
                            Text(listOfNotNull(med.dosage, med.frequency, med.durationText).joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            if (encExps.isNotEmpty()) {
                item { Text("费用(${encExps.size})", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold) }
                items(encExps, key = { it.id }) { exp ->
                    Card(Modifier.fillMaxWidth()) {
                        Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                            Text("总额 ${MoneyParser.formatYuan(exp.totalAmountCents)}", fontWeight = FontWeight.SemiBold)
                            Text("自付 ${MoneyParser.formatYuan(exp.selfPayAmountCents)}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
            item { Text("原始单据(${encDocs.size})", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold) }
            items(encDocs, key = { it.id }) { doc ->
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(12.dp)) {
                        TextButton(onClick = { onOpenDoc(doc.id) }, contentPadding = PaddingValues(0.dp)) {
                            Text(doc.title, fontWeight = FontWeight.SemiBold)
                            Spacer(Modifier.width(8.dp))
                            Text("查看原图 ›", style = MaterialTheme.typography.bodySmall)
                        }
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            DocumentKindBadge(doc = doc, onPick = { vm.setDocumentKind(doc.id, it) })
                            if (doc.documentType == null) {
                                Spacer(Modifier.width(6.dp))
                                Text("点标签选类型", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }
                    }
                }
            }
        }
    }
    if (showAddObs) ManualObservationDialog(vm = vm, encounterId = enc.id, onDismiss = { showAddObs = false })
}

@Composable
fun DocumentKindBadge(doc: DocumentEntity, onPick: (DocumentKind) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    val kind = DocumentKind.fromRaw(doc.documentType)
    val tint = if (kind == null) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.primary
    Box {
        FilterChip(
            selected = kind != null,
            onClick = { expanded = true },
            label = { Text(kind?.label ?: "未分类", style = MaterialTheme.typography.labelMedium) },
            trailingIcon = { Icon(Icons.Default.ArrowDropDown, contentDescription = null, modifier = Modifier.size(16.dp)) },
            colors = FilterChipDefaults.filterChipColors(
                containerColor = tint.copy(alpha = 0.10f),
                selectedContainerColor = tint.copy(alpha = 0.14f),
                labelColor = tint,
                selectedLabelColor = tint
            ),
            modifier = Modifier.height(30.dp)
        )
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            DocumentKind.entries.forEach { k ->
                DropdownMenuItem(
                    text = { Text(k.label + if (k == kind) " ✓" else "") },
                    onClick = { expanded = false; onPick(k) }
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun InboxScreen(vm: MainViewModel, onBack: () -> Unit) {
    val member by vm.currentMember.collectAsStateWithLifecycle()
    val docs by vm.documents.collectAsStateWithLifecycle()
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val inbox = docs.filter { it.memberId == member?.id && it.encounterId == null }
    var organizing by remember { mutableStateOf<DocumentEntity?>(null) }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(title = { Text("待整理单据") }, navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } })
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (inbox.isEmpty()) {
                item { Text("所有单据都已整理完", color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            items(inbox, key = { it.id }) { doc ->
                Card(Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(doc.title, fontWeight = FontWeight.SemiBold)
                        Text(
                            doc.recognitionError ?: (if (doc.isReady) "待核对" else "识别中…"),
                            style = MaterialTheme.typography.bodySmall,
                            color = if (doc.isReady) Color(0xFF2E7D32.toInt()) else Color(0xFFE65100.toInt())
                        )
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            DocumentKindBadge(doc = doc, onPick = { vm.setDocumentKind(doc.id, it) })
                            Spacer(Modifier.weight(1f))
                            Button(onClick = { vm.enqueueReview(listOf(doc.id)) }) { Text("去核对") }
                            OutlinedButton(onClick = { organizing = doc }) { Text("归档") }
                        }
                    }
                }
            }
        }
    }
    organizing?.let { doc ->
        val memberEncounters = encounters.filter { it.memberId == member?.id }
        AlertDialog(
            onDismissRequest = { organizing = null },
            title = { Text("放到哪次看病？") },
            text = {
                LazyColumn {
                    item {
                        TextButton(onClick = {
                            organizing = null
                            vm.enqueueReview(listOf(doc.id))
                        }) { Text("+ 核对并记为一次新看病") }
                    }
                    items(memberEncounters, key = { it.id }) { enc ->
                        TextButton(onClick = {
                            vm.viewModelScope.launch {
                                vm.repo.organizeDocuments(listOf(doc.id), enc.memberId, enc.encounterDate, enc.hospital, null, enc.id)
                                vm.toast("已并入看病记录")
                            }
                            organizing = null
                        }) {
                            Text("${enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定"} · ${enc.hospital ?: "未知医院"}")
                        }
                    }
                }
            },
            confirmButton = { TextButton(onClick = { organizing = null }) { Text("取消") } }
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DocumentViewerScreen(vm: MainViewModel, docId: String?, onBack: () -> Unit) {
    val docs by vm.documents.collectAsStateWithLifecycle()
    val doc = docs.firstOrNull { it.id == docId }
    var bitmap by remember(docId) { mutableStateOf<Bitmap?>(null) }
    var pageCount by remember(docId) { mutableStateOf(0) }
    var pageIdx by remember(docId) { mutableStateOf(0) }
    var pdfFile by remember(docId) { mutableStateOf<File?>(null) }
    var scale by remember { mutableFloatStateOf(1f) }
    var offsetX by remember { mutableFloatStateOf(0f) }
    var offsetY by remember { mutableFloatStateOf(0f) }

    LaunchedEffect(docId, pageIdx) {
        val d = doc ?: return@LaunchedEffect
        val file = vm.repo.originalFile(d)
        if (!file.exists()) return@LaunchedEffect
        withContext(Dispatchers.IO) {
            if (d.mimeType == "application/pdf") {
                pdfFile = file
                runCatching {
                    ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { pfd ->
                        PdfRenderer(pfd).use { r ->
                            pageCount = r.pageCount
                            r.openPage(pageIdx.coerceIn(0, (r.pageCount - 1).coerceAtLeast(0))).use { page ->
                                val bmp = Bitmap.createBitmap(page.width * 2, page.height * 2, Bitmap.Config.ARGB_8888)
                                bmp.eraseColor(android.graphics.Color.WHITE)
                                page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                bitmap = bmp
                            }
                        }
                    }
                }
            } else {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeFile(file.absolutePath, bounds)
                var sample = 1
                while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= 2200) sample *= 2
                bitmap = BitmapFactory.decodeFile(file.absolutePath, BitmapFactory.Options().apply { inSampleSize = sample })
            }
        }
    }

    Column(Modifier.fillMaxSize()) {
        TopAppBar(
            title = { Text(doc?.title ?: "查看原件") },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回") } }
        )
        Box(
            modifier = Modifier.fillMaxWidth().weight(1f).pointerInput(Unit) {
                detectTransformGestures { _, pan, zoom, _ ->
                    scale = (scale * zoom).coerceIn(1f, 5f)
                    offsetX += pan.x
                    offsetY += pan.y
                }
            },
            contentAlignment = Alignment.Center
        ) {
            bitmap?.let { bmp ->
                Image(
                    bitmap = bmp.asImageBitmap(), contentDescription = null,
                    contentScale = ContentScale.Fit,
                    modifier = Modifier.fillMaxSize().graphicsLayer(
                        scaleX = scale, scaleY = scale, translationX = offsetX, translationY = offsetY
                    )
                )
            } ?: CircularProgressIndicator()
        }
        if (pageCount > 1) {
            Row(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = { if (pageIdx > 0) pageIdx-- }, enabled = pageIdx > 0) { Text("上一页") }
                Text("${pageIdx + 1} / $pageCount 页")
                TextButton(onClick = { if (pageIdx < pageCount - 1) pageIdx++ }, enabled = pageIdx < pageCount - 1) { Text("下一页") }
            }
        }
    }
}

@Composable
fun ManualVisitDialog(onDismiss: () -> Unit, onSave: (Long?, String, String, String, String, String) -> Unit) {
    var hospital by remember { mutableStateOf("") }
    var dept by remember { mutableStateOf("") }
    var diagnosis by remember { mutableStateOf("") }
    var summary by remember { mutableStateOf("") }
    var type by remember { mutableStateOf("outpatient") }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("记一次看病") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    listOf("outpatient" to "门诊", "emergency" to "急诊", "inpatient" to "住院", "checkup" to "体检").forEach { (raw, label) ->
                        FilterChip(selected = type == raw, onClick = { type = raw }, label = { Text(label) })
                    }
                }
                OutlinedTextField(value = hospital, onValueChange = { hospital = it }, label = { Text("医院（可选）") }, singleLine = true)
                OutlinedTextField(value = dept, onValueChange = { dept = it }, label = { Text("科室（可选）") }, singleLine = true)
                OutlinedTextField(value = diagnosis, onValueChange = { diagnosis = it }, label = { Text("诊断（可选）") })
                OutlinedTextField(value = summary, onValueChange = { summary = it }, label = { Text("摘要 / 医嘱（可选）") })
            }
        },
        confirmButton = {
            TextButton(onClick = { onSave(System.currentTimeMillis(), hospital, dept, diagnosis, summary, type) }) { Text("保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
    )
}

@Composable
fun ManualObservationDialog(vm: MainViewModel, encounterId: String?, preselectedIndicator: IndicatorEntity? = null, onDismiss: () -> Unit) {
    val indicators by vm.indicators.collectAsStateWithLifecycle()
    var query by remember { mutableStateOf(preselectedIndicator?.canonicalName ?: "") }
    var value by remember { mutableStateOf("") }
    var unit by remember { mutableStateOf(preselectedIndicator?.commonUnits?.firstOrNull() ?: "") }
    var low by remember { mutableStateOf("") }
    var high by remember { mutableStateOf("") }
    val suggestions = remember(query, indicators) {
        if (query.isBlank()) indicators.take(8)
        else indicators.filter { it.canonicalName.contains(query, true) || it.aliases.any { a -> a.contains(query, true) } }.take(6)
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("录入指标") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(value = query, onValueChange = { query = it }, label = { Text("指标名称（可搜索或新建）") }, singleLine = true)
                if (preselectedIndicator == null && query.isNotBlank()) {
                    LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        items(suggestions, key = { it.id }) { ind ->
                            AssistChip(onClick = { query = ind.canonicalName; if (unit.isBlank()) unit = ind.commonUnits.firstOrNull().orEmpty() }, label = { Text(ind.canonicalName) })
                        }
                    }
                }
                OutlinedTextField(value = value, onValueChange = { value = it }, label = { Text("数值或结果（如 7.2 / 阴性）") }, singleLine = true)
                OutlinedTextField(value = unit, onValueChange = { unit = it }, label = { Text("单位") }, singleLine = true)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(value = low, onValueChange = { low = it }, label = { Text("参考下限") }, modifier = Modifier.weight(1f), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true)
                    OutlinedTextField(value = high, onValueChange = { high = it }, label = { Text("参考上限") }, modifier = Modifier.weight(1f), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), singleLine = true)
                }
            }
        },
        confirmButton = {
            TextButton(onClick = {
                if (query.isNotBlank() && value.isNotBlank()) {
                    vm.addManualObservation(query.trim(), value, unit, low, high, System.currentTimeMillis(), encounterId)
                    onDismiss()
                }
            }) { Text("保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
    )
}
