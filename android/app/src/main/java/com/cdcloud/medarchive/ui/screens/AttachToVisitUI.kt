package com.cdcloud.medarchive.ui.screens

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.util.LruCache
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.Search
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.SecureFlagPolicy
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.cdcloud.medarchive.core.backup.CalendarDates
import com.cdcloud.medarchive.core.model.EncounterPrefill
import com.cdcloud.medarchive.data.ArchiveRepository
import com.cdcloud.medarchive.data.DocumentEntity
import com.cdcloud.medarchive.data.EncounterEntity
import com.cdcloud.medarchive.ui.Brand
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val thumbCache = LruCache<String, Bitmap>(48)

private val stringSetSaver = Saver<Set<String>, ArrayList<String>>(
    save = { ArrayList(it) },
    restore = { it.toSet() }
)

fun encounterDisplayTitle(enc: EncounterEntity): String =
    listOfNotNull(
        enc.encounterDate?.let { ArchiveRepository.formatDate(it) },
        enc.hospital?.trim()?.takeIf { it.isNotEmpty() },
        enc.department?.trim()?.takeIf { it.isNotEmpty() }
    ).joinToString(" · ").ifEmpty { "未定日期就诊" }

@Composable
private fun securePolicyFor(vm: MainViewModel): SecureFlagPolicy {
    val lockEnabled by vm.lockManager.lockEnabled.collectAsStateWithLifecycle()
    return if (lockEnabled) SecureFlagPolicy.SecureOn else SecureFlagPolicy.Inherit
}

@Composable
fun DocThumbnail(repo: ArchiveRepository, doc: DocumentEntity, size: Dp = 56.dp) {
    val cacheKey = "${doc.id}|${doc.storedFileName}|${size.value.toInt()}"
    var bmp by remember(cacheKey) { mutableStateOf(thumbCache.get(cacheKey)) }
    LaunchedEffect(cacheKey) {
        if (bmp == null) {
            val loaded = withContext(Dispatchers.IO) {
                runCatching {
                    val file = repo.originalFile(doc)
                    if (!file.exists()) return@runCatching null
                    val targetPx = (size.value * 3).toInt().coerceAtLeast(120)
                    val out = if (doc.mimeType == "application/pdf") {
                        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { pfd ->
                            PdfRenderer(pfd).use { renderer ->
                                if (renderer.pageCount <= 0) return@runCatching null
                                renderer.openPage(0).use { page ->
                                    val scale = targetPx.toFloat() / page.width.coerceAtLeast(1).toFloat()
                                    val w = (page.width * scale).toInt().coerceAtLeast(1)
                                    val h = (page.height * scale).toInt().coerceAtLeast(1)
                                    val b = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                                    b.eraseColor(android.graphics.Color.WHITE)
                                    page.render(b, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                    b
                                }
                            }
                        }
                    } else {
                        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                        BitmapFactory.decodeFile(file.absolutePath, bounds)
                        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return@runCatching null
                        var sample = 1
                        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= targetPx) sample *= 2
                        BitmapFactory.decodeFile(file.absolutePath, BitmapFactory.Options().apply { inSampleSize = sample })
                    }
                    out?.also { thumbCache.put(cacheKey, it) }
                }.getOrNull()
            }
            if (loaded != null) bmp = loaded
        }
    }
    Surface(
        modifier = Modifier.size(size),
        shape = MaterialTheme.shapes.small,
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.55f)
    ) {
        val b = bmp
        if (b != null && !b.isRecycled) {
            Image(
                bitmap = b.asImageBitmap(), contentDescription = null,
                contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize()
            )
        } else {
            Box(contentAlignment = Alignment.Center) {
                Icon(Icons.Default.Description, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(size * 0.5f))
            }
        }
    }
}

@Composable
private fun ActionMenuCard(
    glyph: VisitGlyph,
    title: String,
    subtitle: String,
    expanded: Boolean? = null,
    onClick: () -> Unit
) {
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.42f),
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 11.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Surface(
                shape = RoundedCornerShape(12.dp),
                color = Brand.primarySoft,
                modifier = Modifier.size(42.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    VisitGlyphIcon(glyph, MaterialTheme.colorScheme.primary, modifier = Modifier.size(24.dp))
                }
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurface)
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (expanded != null) {
                Icon(
                    imageVector = if (expanded) Icons.Default.KeyboardArrowUp else Icons.Default.KeyboardArrowDown,
                    contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp)
                )
            } else {
                Icon(
                    imageVector = Icons.AutoMirrored.Filled.KeyboardArrowRight,
                    contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp)
                )
            }
        }
    }
}

/**
 * 就诊详情内的统一添加菜单：拍照扫描 / 从相册或文件选择（内联展开相册、文件）/ 从已存文件选择。
 * 菜单内不出现新建就诊或核对指标。
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AttachToVisitMenuDialog(
    vm: MainViewModel,
    encounter: EncounterEntity,
    memberName: String,
    onDismiss: () -> Unit,
    onLaunchSource: (source: String, memberId: String, encounterId: String) -> Unit,
    onAttached: (ArchiveRepository.AttachResult) -> Unit
) {
    var mode by rememberSaveable { mutableStateOf("menu") }
    var libraryExpanded by rememberSaveable { mutableStateOf(false) }

    if (mode == "unfiled") {
        UnfiledDocumentPicker(
            vm = vm, encounter = encounter,
            onDismiss = onDismiss,
            onBack = { mode = "menu" },
            onAttached = onAttached
        )
        return
    }

    val targetSummary = listOfNotNull(
        memberName,
        encounter.encounterDate?.let { ArchiveRepository.formatDate(it) },
        encounter.hospital?.trim()?.takeIf { it.isNotEmpty() },
        encounter.department?.trim()?.takeIf { it.isNotEmpty() }
    ).joinToString(" · ")

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("添加到本次就诊", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = Brand.primarySoft,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        targetSummary,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp)
                    )
                }
                ActionMenuCard(
                    glyph = VisitGlyph.CAMERA, title = "拍照扫描",
                    subtitle = "连拍多张纸质单据"
                ) { onLaunchSource("scan", encounter.memberId, encounter.id) }

                ActionMenuCard(
                    glyph = VisitGlyph.PHOTOS, title = "从相册或文件选择",
                    subtitle = if (libraryExpanded) "请选择相册或文件" else "截图、照片或 PDF",
                    expanded = libraryExpanded
                ) { libraryExpanded = !libraryExpanded }
                AnimatedVisibility(visible = libraryExpanded) {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 2.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        OutlinedButton(
                            onClick = { onLaunchSource("photos", encounter.memberId, encounter.id) },
                            modifier = Modifier.weight(1f).height(46.dp), shape = RoundedCornerShape(12.dp)
                        ) { Text("相册", style = MaterialTheme.typography.titleSmall) }
                        OutlinedButton(
                            onClick = { onLaunchSource("files", encounter.memberId, encounter.id) },
                            modifier = Modifier.weight(1f).height(46.dp), shape = RoundedCornerShape(12.dp)
                        ) { Text("文件 / PDF", style = MaterialTheme.typography.titleSmall) }
                    }
                }

                ActionMenuCard(
                    glyph = VisitGlyph.INBOX, title = "从已存文件选择",
                    subtitle = "勾选待整理的原文件"
                ) { mode = "unfiled" }

                TextButton(onClick = onDismiss, modifier = Modifier.fillMaxWidth()) {
                    Text("取消", style = MaterialTheme.typography.titleSmall)
                }
            }
        },
        confirmButton = {}
    )
}

/** 未归档文件多选器：只列当前就诊成员且 encounterId 为空的单据，按保存时间倒序 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun UnfiledDocumentPicker(
    vm: MainViewModel,
    encounter: EncounterEntity,
    onDismiss: () -> Unit,
    onBack: (() -> Unit)? = null,
    onAttached: (ArchiveRepository.AttachResult) -> Unit
) {
    val docs by vm.documents.collectAsStateWithLifecycle()
    val members by vm.members.collectAsStateWithLifecycle()
    val ownerName = members.firstOrNull { it.id == encounter.memberId }?.displayName ?: "当前成员"
    val scope = rememberCoroutineScope()
    val unfiled = remember(docs, encounter.memberId) {
        docs.filter { it.memberId == encounter.memberId && it.encounterId == null }.sortedByDescending { it.createdAt }
    }
    var selectedIds by rememberSaveable(encounter.id, stateSaver = stringSetSaver) { mutableStateOf(setOf<String>()) }
    var previewDocId by remember { mutableStateOf<String?>(null) }
    var submitting by remember { mutableStateOf(false) }
    val effectiveSelected = selectedIds.filter { id -> unfiled.any { it.id == id } }.toSet()

    Dialog(
        onDismissRequest = { if (!submitting) onDismiss() },
        properties = DialogProperties(usePlatformDefaultWidth = false, securePolicy = securePolicyFor(vm))
    ) {
        BackHandler(onBack = { onBack?.invoke() ?: onDismiss() })
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text("从已存文件选择") },
                    navigationIcon = {
                        IconButton(onClick = { onBack?.invoke() ?: onDismiss() }, enabled = !submitting) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                        }
                    },
                    actions = {
                        if (unfiled.isNotEmpty()) {
                            TextButton(
                                onClick = {
                                    selectedIds = if (effectiveSelected.size == unfiled.size) emptySet() else unfiled.map { it.id }.toSet()
                                },
                                enabled = !submitting
                            ) { Text(if (effectiveSelected.size == unfiled.size) "全不选" else "全选") }
                        }
                    }
                )
            },
            bottomBar = {
                Surface(tonalElevation = 4.dp) {
                    Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(16.dp)) {
                        Button(
                            onClick = {
                                if (effectiveSelected.isEmpty() || submitting) return@Button
                                submitting = true
                                scope.launch {
                                    try {
                                        val res = vm.attachDocuments(encounter.memberId, encounter.id, effectiveSelected.toList())
                                        if (res.status != ArchiveRepository.AttachStatus.FAILED) {
                                            onAttached(res)
                                            onDismiss()
                                        }
                                    } finally {
                                        submitting = false
                                    }
                                }
                            },
                            enabled = effectiveSelected.isNotEmpty() && !submitting,
                            modifier = Modifier.fillMaxWidth().height(50.dp)
                        ) {
                            Text(
                                when {
                                    submitting -> "正在添加…"
                                    effectiveSelected.isEmpty() -> "请先勾选文件"
                                    else -> "添加 ${effectiveSelected.size} 份到本次就诊"
                                }
                            )
                        }
                    }
                }
            }
        ) { padding ->
            Column(Modifier.fillMaxSize().padding(padding)) {
                Text(
                    "仅显示「$ownerName」尚未关联就诊的文件",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp)
                )
                if (unfiled.isEmpty()) {
                    Column(
                        Modifier.fillMaxSize().padding(24.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically)
                    ) {
                        Text("没有待添加的文件", style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        OutlinedButton(onClick = { onBack?.invoke() ?: onDismiss() }) { Text("返回") }
                    }
                } else {
                    LazyColumn(
                        modifier = Modifier.fillMaxSize(),
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        items(unfiled, key = { it.id }) { doc ->
                            val checked = doc.id in effectiveSelected
                            Card(
                                modifier = Modifier.fillMaxWidth(),
                                colors = CardDefaults.cardColors(
                                    containerColor = if (checked) Brand.primarySoft else MaterialTheme.colorScheme.surface
                                )
                            ) {
                                Row(
                                    Modifier.fillMaxWidth().clickable(enabled = !submitting) {
                                        selectedIds = if (checked) selectedIds - doc.id else selectedIds + doc.id
                                    }.padding(10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    Checkbox(checked = checked, onCheckedChange = {
                                        selectedIds = if (checked) selectedIds - doc.id else selectedIds + doc.id
                                    }, enabled = !submitting)
                                    DocThumbnail(vm.repo, doc, size = 52.dp)
                                    Column(Modifier.weight(1f)) {
                                        Text(doc.title, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        val meta = listOfNotNull(
                                            doc.documentDate?.let { ArchiveRepository.formatDate(it) },
                                            doc.hospital?.takeIf { h -> h.isNotBlank() },
                                            when {
                                                !doc.isReady && doc.recognitionError == null -> "识别中"
                                                !doc.isReady -> "未识别文字"
                                                else -> null
                                            }
                                        ).joinToString(" · ")
                                        if (meta.isNotEmpty()) {
                                            Text(meta, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2)
                                        }
                                    }
                                    TextButton(onClick = { previewDocId = doc.id }, enabled = !submitting) { Text("预览") }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    previewDocId?.let { id ->
        DocumentViewerDialog(vm = vm, docId = id, onClose = { previewDocId = null }, showActions = false)
    }
}

/** 就诊选择器：只列指定成员的就诊，日期倒序，支持日期/医院/科室/类型搜索；次级「新建就诊」点提交才落库 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EncounterPickerSheet(
    vm: MainViewModel,
    memberId: String,
    docIds: List<String>,
    onDismiss: () -> Unit,
    onAttached: (ArchiveRepository.AttachResult) -> Unit,
    prefillProvider: (() -> EncounterPrefill)? = null
) {
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()
    val memberEncs = remember(encounters, memberId) {
        encounters.filter { it.memberId == memberId }
            .sortedWith(compareByDescending<EncounterEntity> { it.encounterDate ?: Long.MIN_VALUE }.thenByDescending { it.createdAt })
    }
    var query by remember { mutableStateOf("") }
    var submitting by remember { mutableStateOf(false) }
    var showNewVisit by remember { mutableStateOf(false) }
    var newVisitPrefill by remember { mutableStateOf<EncounterPrefill?>(null) }

    val openNewVisit = {
        newVisitPrefill = prefillProvider?.invoke()
        showNewVisit = true
    }

    val filtered = remember(memberEncs, query) {
        val tokens = query.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (tokens.isEmpty()) memberEncs
        else memberEncs.filter { enc ->
            val extraDate = enc.encounterDate?.let {
                val d = CalendarDates.utcMillisToLocalDate(it)
                "${d.monthValue}月${d.dayOfMonth}日 ${d.year}年${d.monthValue}月${d.dayOfMonth}日"
            }.orEmpty()
            val hay = listOfNotNull(
                enc.encounterDate?.let { ArchiveRepository.formatDate(it) }, extraDate,
                enc.hospital, enc.department, encounterKindLabel(enc.encounterType), enc.encounterType, enc.diagnosisText
            ).joinToString(" ").lowercase()
            tokens.all { hay.contains(it.lowercase()) }
        }
    }

    Dialog(
        onDismissRequest = { if (!submitting && !showNewVisit) onDismiss() },
        properties = DialogProperties(usePlatformDefaultWidth = false, securePolicy = securePolicyFor(vm))
    ) {
        BackHandler(enabled = !showNewVisit) { onDismiss() }
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text("添加到就诊") },
                    navigationIcon = {
                        IconButton(onClick = onDismiss, enabled = !submitting) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                        }
                    }
                )
            },
            bottomBar = {
                Surface(tonalElevation = 2.dp) {
                    Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 16.dp, vertical = 10.dp)) {
                        if (memberEncs.isEmpty()) {
                            Button(onClick = openNewVisit, enabled = !submitting, modifier = Modifier.fillMaxWidth().height(50.dp), shape = RoundedCornerShape(14.dp)) {
                                Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(20.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("新建就诊", style = MaterialTheme.typography.titleSmall)
                            }
                        } else {
                            OutlinedButton(onClick = openNewVisit, enabled = !submitting, modifier = Modifier.fillMaxWidth().height(48.dp), shape = RoundedCornerShape(14.dp)) {
                                Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("新建就诊", style = MaterialTheme.typography.titleSmall)
                            }
                        }
                    }
                }
            }
        ) { padding ->
            Column(Modifier.fillMaxSize().padding(padding).padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    "选择要添加到哪次就诊（共 ${docIds.distinct().size} 份文件）",
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                if (memberEncs.isNotEmpty()) {
                    OutlinedTextField(
                        value = query, onValueChange = { query = it },
                        placeholder = { Text("搜日期、医院、科室或类型") },
                        leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                        trailingIcon = {
                            if (query.isNotEmpty()) IconButton(onClick = { query = "" }) {
                                Icon(Icons.Default.Close, contentDescription = "清除搜索")
                            }
                        },
                        singleLine = true, modifier = Modifier.fillMaxWidth()
                    )
                }
                if (filtered.isEmpty()) {
                    Column(Modifier.fillMaxWidth().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(if (memberEncs.isEmpty()) "这位家人还没有就诊记录" else "没有匹配的就诊记录", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                } else {
                    LazyColumn(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(bottom = 16.dp)) {
                        items(filtered, key = { it.id }) { enc ->
                            Card(
                                onClick = {
                                    if (submitting) return@Card
                                    submitting = true
                                    scope.launch {
                                        try {
                                            val res = vm.attachDocuments(memberId, enc.id, docIds)
                                            if (res.status != ArchiveRepository.AttachStatus.FAILED) {
                                                onAttached(res)
                                                onDismiss()
                                            } else {
                                                android.widget.Toast.makeText(context, res.message, android.widget.Toast.LENGTH_LONG).show()
                                            }
                                        } finally {
                                            submitting = false
                                        }
                                    }
                                },
                                enabled = !submitting,
                                modifier = Modifier.fillMaxWidth()
                            ) {
                                Row(Modifier.padding(horizontal = 14.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                            Text(
                                                enc.encounterDate?.let { ArchiveRepository.formatDate(it) } ?: "未定日期",
                                                fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.titleSmall
                                            )
                                            Surface(
                                                shape = RoundedCornerShape(6.dp),
                                                color = Brand.primarySoft
                                            ) {
                                                Text(
                                                    encounterKindLabel(enc.encounterType),
                                                    style = MaterialTheme.typography.labelSmall,
                                                    color = MaterialTheme.colorScheme.primary,
                                                    modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                                                )
                                            }
                                        }
                                        val placeLine = listOfNotNull(
                                            enc.hospital?.takeIf { h -> h.isNotBlank() },
                                            enc.department?.takeIf { d -> d.isNotBlank() }
                                        ).joinToString(" · ").ifEmpty { "未填医院 / 科室" }
                                        Text(
                                            placeLine, style = MaterialTheme.typography.bodyMedium,
                                            color = if (!enc.department.isNullOrBlank()) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                        if (!enc.diagnosisText.isNullOrBlank()) {
                                            Text(enc.diagnosisText.replace(";", " · ").replace("；", " · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        }
                                    }
                                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(20.dp))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if (showNewVisit) {
        ManualVisitDialog(
            onDismiss = { if (!submitting) showNewVisit = false },
            title = "新建就诊并添加",
            confirmLabel = if (submitting) "正在添加…" else "新建并添加",
            prefill = newVisitPrefill,
            onSave = { d, h, dep, diag, sum, type ->
                if (!submitting) {
                    submitting = true
                    scope.launch {
                        try {
                            val res = vm.createEncounterAndAttach(memberId, docIds, d, h, dep, type, diag, sum)
                            if (res.isSuccess) {
                                showNewVisit = false
                                onAttached(res)
                                onDismiss()
                            } else {
                                android.widget.Toast.makeText(context, res.message, android.widget.Toast.LENGTH_LONG).show()
                            }
                        } finally {
                            submitting = false
                        }
                    }
                }
            }
        )
    }
}

/** 首页多份保存后进入「添加到就诊」前的勾选页：已知日期或医院不一致的文件默认不勾选 */
@Composable
fun BatchAttachConfirmDialog(
    vm: MainViewModel,
    candidates: List<DocumentEntity>,
    onDismiss: () -> Unit,
    onConfirm: (List<String>) -> Unit
) {
    val unfiled = candidates.filter { it.encounterId == null }
    fun defaultCheckedSet(): Set<String> {
        if (unfiled.isEmpty()) return emptySet()
        val ref = unfiled.firstOrNull { it.documentDate != null || !it.hospital.isNullOrBlank() } ?: unfiled.first()
        return unfiled.filter { d ->
            val dateOk = ref.documentDate == null || d.documentDate == null || ref.documentDate == d.documentDate
            val hospOk = ref.hospital.isNullOrBlank() || d.hospital.isNullOrBlank() || ref.hospital.trim() == d.hospital.trim()
            d.id == ref.id || (dateOk && hospOk)
        }.map { it.id }.toSet()
    }
    var checkedIds by rememberSaveable(unfiled.map { it.id }.joinToString(","), stateSaver = stringSetSaver) { mutableStateOf(defaultCheckedSet()) }
    val defaultSet = remember(unfiled.map { it.id }) { defaultCheckedSet() }
    val hasMismatch = defaultSet.size < unfiled.size

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("选择要一起添加的文件（${checkedIds.size}/${unfiled.size}）") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (hasMismatch) {
                    Text("可能来自不同就诊，请勾选要一起添加的文件", style = MaterialTheme.typography.bodySmall, color = Brand.abnormal)
                }
                if (unfiled.isEmpty()) {
                    Text("本批文件均已关联就诊", color = MaterialTheme.colorScheme.onSurfaceVariant)
                } else {
                    LazyColumn(Modifier.heightIn(max = 360.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        items(unfiled, key = { it.id }) { doc ->
                            val checked = doc.id in checkedIds
                            Row(
                                Modifier.fillMaxWidth().clickable { checkedIds = if (checked) checkedIds - doc.id else checkedIds + doc.id }.padding(vertical = 4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Checkbox(checked = checked, onCheckedChange = { checkedIds = if (checked) checkedIds - doc.id else checkedIds + doc.id })
                                DocThumbnail(vm.repo, doc = doc, size = 44.dp)
                                Column(Modifier.weight(1f)) {
                                    Text(doc.title, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    val meta = listOfNotNull(
                                        doc.documentDate?.let { ArchiveRepository.formatDate(it) },
                                        doc.hospital?.takeIf { it.isNotBlank() }
                                    ).joinToString(" · ")
                                    if (meta.isNotEmpty()) Text(meta, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = { onConfirm(checkedIds.toList()) },
                enabled = checkedIds.isNotEmpty()
            ) { Text("下一步：选择就诊（${checkedIds.size}）") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
    )
}

/** 原件页统一归属与操作条：未归档可添加（识别中/失败/加密 PDF 均可），已关联可点进所属就诊；支持核对指标 */
@Composable
fun DocumentOwnershipActions(
    vm: MainViewModel,
    doc: DocumentEntity?,
    onOpenEncounter: (String) -> Unit,
    showReviewButton: Boolean = true
) {
    if (doc == null) return
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    var showPicker by rememberSaveable(doc.id) { mutableStateOf(false) }
    val enc = doc.encounterId?.let { eid -> encounters.firstOrNull { it.id == eid && it.memberId == doc.memberId } }

    Surface(tonalElevation = 3.dp, modifier = Modifier.fillMaxWidth()) {
        Column(
            Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 14.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            when {
                doc.encounterId == null -> {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Button(
                            onClick = { showPicker = true },
                            enabled = doc.memberId != null,
                            modifier = Modifier.weight(1f).height(46.dp)
                        ) { Text("添加到就诊") }
                        if (showReviewButton) {
                            OutlinedButton(
                                onClick = { vm.enqueueReview(listOf(doc.id)) },
                                modifier = Modifier.weight(1f).height(46.dp)
                            ) { Text("核对指标") }
                        }
                    }
                }
                enc != null -> {
                    OutlinedButton(
                        onClick = { onOpenEncounter(enc.id) },
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text("所属就诊 · ${encounterDisplayTitle(enc)} ›", maxLines = 2)
                    }
                    if (showReviewButton) {
                        OutlinedButton(
                            onClick = { vm.enqueueReview(listOf(doc.id)) },
                            modifier = Modifier.fillMaxWidth().height(44.dp)
                        ) { Text("核对指标") }
                    }
                }
                encounters.isEmpty() -> {
                    // 就诊流尚未首次发出时不闪「添加到就诊」假入口
                    OutlinedButton(onClick = {}, enabled = false, modifier = Modifier.fillMaxWidth()) {
                        Text("正在加载所属就诊…")
                    }
                }
                else -> {
                    // encounterId 非空但对应就诊行已不存在：允许重新选择就诊关联（repo 内 CAS 事务修复）
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Button(
                            onClick = { showPicker = true },
                            enabled = doc.memberId != null,
                            modifier = Modifier.weight(1f).height(46.dp)
                        ) { Text("添加到就诊") }
                        if (showReviewButton) {
                            OutlinedButton(
                                onClick = { vm.enqueueReview(listOf(doc.id)) },
                                modifier = Modifier.weight(1f).height(46.dp)
                            ) { Text("核对指标") }
                        }
                    }
                }
            }
        }
    }

    if (showPicker && doc.memberId != null) {
        EncounterPickerSheet(
            vm = vm, memberId = doc.memberId, docIds = listOf(doc.id),
            onDismiss = { showPicker = false },
            onAttached = { res ->
                showPicker = false
                if (res.status != ArchiveRepository.AttachStatus.FAILED && res.encounterId.isNotEmpty()) {
                    onOpenEncounter(res.encounterId)
                }
            }
        )
    }
}
