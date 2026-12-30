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
import androidx.compose.foundation.background
import androidx.compose.foundation.verticalScroll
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
import com.cdcloud.medarchive.ui.AppAlertDialog as AlertDialog
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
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
import com.cdcloud.medarchive.ui.LocalSuppressPageDialogs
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
        modifier = Modifier.imePadding(),
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth().heightIn(max = 480.dp).verticalScroll(androidx.compose.foundation.rememberScrollState())) {
                Surface(
                    shape = RoundedCornerShape(12.dp),
                    color = MaterialTheme.colorScheme.surfaceVariant,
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
                    glyph = VisitGlyph.PHOTOS, title = "从相册选图",
                    subtitle = "截图、照片"
                ) { onLaunchSource("photos", encounter.memberId, encounter.id) }

                ActionMenuCard(
                    glyph = VisitGlyph.FOLDER, title = "导入 PDF / 文件",
                    subtitle = "PDF 或文档"
                ) { onLaunchSource("files", encounter.memberId, encounter.id) }

                ActionMenuCard(
                    glyph = VisitGlyph.INBOX, title = "从已存文件选择",
                    subtitle = "勾选待整理的原文件"
                ) { mode = "unfiled" }
            }
        },
        confirmButton = {},
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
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
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    val ownerName = members.firstOrNull { it.id == encounter.memberId }?.displayName ?: "当前成员"
    val scope = rememberCoroutineScope()
    val unfiled = remember(docs, encounter.memberId) {
        docs.filter { it.memberId == encounter.memberId && it.encounterId == null }.sortedByDescending { it.createdAt }
    }
    var selectedIds by rememberSaveable(encounter.id, stateSaver = stringSetSaver) { mutableStateOf(setOf<String>()) }
    var previewDocId by rememberSaveable(encounter.id) { mutableStateOf<String?>(null) }
    var submitting by remember { mutableStateOf(false) }
    var query by rememberSaveable(encounter.id) { mutableStateOf("") }
    val visibleUnfiled = remember(unfiled, query) {
        if (query.isBlank()) unfiled else unfiled.filter { d ->
            com.cdcloud.medarchive.core.flow.InboxQueryHelper.matches(query, d.title, d.hospital, d.ocrText, d.originalFilename, null, d.documentDate?.let { ArchiveRepository.formatDate(it) })
        }
    }
    val effectiveSelected = selectedIds.filter { id -> unfiled.any { it.id == id } }.toSet()
    val visibleIds = visibleUnfiled.map { it.id }.toSet()
    val allVisibleSelected = visibleUnfiled.isNotEmpty() && visibleIds.all { it in effectiveSelected }
    val outsideSelectedCount = effectiveSelected.count { id -> id !in visibleIds }
    val stateHolder = rememberSaveableStateHolder()

    val closeOrBack: () -> Unit = {
        when {
            previewDocId != null -> previewDocId = null
            onBack != null -> onBack()
            else -> onDismiss()
        }
    }

    if (!LocalSuppressPageDialogs.current) {
    Dialog(
        onDismissRequest = { if (!submitting) closeOrBack() },
        properties = DialogProperties(
            usePlatformDefaultWidth = false, decorFitsSystemWindows = false,
            dismissOnBackPress = false, dismissOnClickOutside = false,
            securePolicy = securePolicyFor(vm)
        )
    ) {
        com.cdcloud.medarchive.ui.DialogImeFullscreenEffect()
        BackHandler(enabled = !submitting, onBack = closeOrBack)
        val pid = previewDocId
        if (pid != null) {
            stateHolder.SaveableStateProvider("preview_$pid") {
                DocumentViewerPane(
                    vm = vm, docId = pid,
                    onClose = { previewDocId = null },
                    showActions = false, onEditMeta = null, onShare = null,
                    modifier = Modifier.fillMaxSize()
                )
            }
        } else {
            Scaffold(
                modifier = Modifier.fillMaxSize().imePadding(),
                topBar = {
                    TopAppBar(
                        title = { Text("从已存文件选择") },
                        navigationIcon = {
                            IconButton(onClick = closeOrBack, enabled = !submitting) {
                                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                            }
                        },
                        actions = {
                            Box(Modifier.widthIn(min = 96.dp), contentAlignment = Alignment.CenterEnd) {
                                if (visibleUnfiled.isNotEmpty()) {
                                    TextButton(
                                        onClick = {
                                            selectedIds = if (allVisibleSelected) (effectiveSelected - visibleIds) else (effectiveSelected + visibleIds)
                                        },
                                        enabled = !submitting
                                    ) { Text(if (allVisibleSelected) "取消全选" else "全选当前", maxLines = 1, overflow = TextOverflow.Ellipsis) }
                                }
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
                                        else -> "添加到本次就诊（${effectiveSelected.size}）"
                                    }
                                )
                            }
                        }
                    }
                }
            ) { padding ->
                Column(Modifier.fillMaxSize().padding(padding)) {
                    OutlinedTextField(
                        value = query, onValueChange = { query = it },
                        placeholder = { Text("搜文件名、医院或识别文字") },
                        singleLine = true,
                        enabled = initialDataLoaded,
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)
                    )
                    Text(
                        "仅显示「$ownerName」尚未关联就诊的文件",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp)
                    )
                    if (outsideSelectedCount > 0) {
                        Surface(shape = RoundedCornerShape(10.dp), color = Brand.primarySoft, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)) {
                            Row(Modifier.padding(start = 12.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                                Text("已选 ${effectiveSelected.size} 份，其中 $outsideSelectedCount 份不在当前筛选", style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
                                TextButton(onClick = { selectedIds = emptySet() }) { Text("清空勾选", style = MaterialTheme.typography.bodySmall) }
                            }
                        }
                    }
                    when {
                        !initialDataLoaded -> LazyColumn(
                            modifier = Modifier.weight(1f).fillMaxWidth(),
                            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            items(count = 4, key = { "unfiled_skeleton_$it" }) {
                                ListRowSkeleton(thumbnailSize = 52.dp, trailingSlot = true, itemHeight = 88.dp)
                            }
                        }
                        unfiled.isEmpty() -> {
                            Column(
                                Modifier.weight(1f).fillMaxWidth().padding(24.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically)
                            ) {
                                Text("没有待添加的文件", style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                OutlinedButton(onClick = { onBack?.invoke() ?: onDismiss() }) { Text("返回") }
                            }
                        }
                        visibleUnfiled.isEmpty() -> {
                            Text("没有匹配的文件，换个关键词试试", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(16.dp))
                        }
                        else -> {
                            LazyColumn(
                                modifier = Modifier.weight(1f).fillMaxWidth(),
                                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                                verticalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                items(visibleUnfiled, key = { it.id }) { doc ->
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
                                                Text(if (doc.title == "新保存的单据") doc.originalFilename else doc.title, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                                Text(formatInboxAddedTime(doc.createdAt), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
        }
    }
    }
}

/** 就诊选择器：只列指定成员的就诊，日期倒序，支持日期/医院/科室/类型搜索；次级「新建就诊」点提交才落库 */
@Composable
fun EncounterPickerSheet(
    vm: MainViewModel,
    memberId: String,
    docIds: List<String>,
    onDismiss: () -> Unit,
    onAttached: (ArchiveRepository.AttachResult) -> Unit,
    prefillProvider: (() -> EncounterPrefill)? = null
) {
    val suppressSheet = LocalSuppressPageDialogs.current
    val sheetHolder = rememberSaveableStateHolder()
    if (!suppressSheet) {
        Dialog(
            onDismissRequest = onDismiss,
            properties = DialogProperties(
                usePlatformDefaultWidth = false, decorFitsSystemWindows = false,
                dismissOnBackPress = false, dismissOnClickOutside = false,
                securePolicy = securePolicyFor(vm)
            )
        ) {
            com.cdcloud.medarchive.ui.DialogImeFullscreenEffect()
            sheetHolder.SaveableStateProvider("picker_body") {
                EncounterPickerPane(
                    vm = vm, memberId = memberId, docIds = docIds,
                    onClose = onDismiss, onAttached = onAttached,
                    prefillProvider = prefillProvider,
                    modifier = Modifier.fillMaxSize()
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun EncounterPickerPane(
    vm: MainViewModel,
    memberId: String,
    docIds: List<String>,
    onClose: () -> Unit,
    onAttached: (ArchiveRepository.AttachResult) -> Unit,
    prefillProvider: (() -> EncounterPrefill)? = null,
    modifier: Modifier = Modifier
) {
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val members by vm.members.collectAsStateWithLifecycle()
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()
    val memberEncs = remember(encounters, memberId) {
        encounters.filter { it.memberId == memberId }
            .sortedWith(compareByDescending<EncounterEntity> { it.encounterDate ?: Long.MIN_VALUE }.thenByDescending { it.createdAt })
    }
    var query by rememberSaveable(memberId) { mutableStateOf("") }
    var submitting by remember { mutableStateOf(false) }
    var showNewVisit by rememberSaveable(memberId) { mutableStateOf(false) }
    var newVisitPrefill by remember { mutableStateOf<EncounterPrefill?>(null) }

    val openNewVisit = {
        newVisitPrefill = prefillProvider?.invoke() ?: vm.repo.encounterPrefillFor(vm.documents.value.filter { d -> d.id in docIds })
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

    BackHandler(enabled = !submitting) {
        if (showNewVisit) showNewVisit = false else onClose()
    }

    if (showNewVisit) {
        ManualVisitInlineScaffold(
            onCancel = { if (!submitting) showNewVisit = false },
            onSave = { d, h, dep, diag, sum, type ->
                if (!submitting) {
                    submitting = true
                    scope.launch {
                        try {
                            val res = vm.createEncounterAndAttach(memberId, docIds, d, h, dep, type, diag, sum)
                            if (res.isSuccess) {
                                showNewVisit = false
                                onAttached(res)
                                onClose()
                            } else {
                                android.widget.Toast.makeText(context, res.message, android.widget.Toast.LENGTH_LONG).show()
                            }
                        } finally {
                            submitting = false
                        }
                    }
                }
            },
            memberName = members.firstOrNull { it.id == memberId }?.displayName,
            title = "新建就诊并添加",
            confirmLabel = "新建并添加",
            prefill = newVisitPrefill,
            defaultDateToToday = false,
            externalBusy = submitting,
            modifier = modifier
        )
        return
    }

    Scaffold(
        modifier = modifier.fillMaxSize().imePadding(),
        topBar = {
            TopAppBar(
                title = { Text("添加到就诊（${docIds.distinct().size} 份）") },
                navigationIcon = {
                    IconButton(onClick = onClose, enabled = !submitting) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "返回")
                    }
                }
            )
        },
        bottomBar = {
            Surface(tonalElevation = 2.dp) {
                Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 16.dp, vertical = 10.dp)) {
                    OutlinedButton(onClick = openNewVisit, enabled = !submitting, modifier = Modifier.fillMaxWidth().height(50.dp), shape = RoundedCornerShape(14.dp)) {
                        Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("新建就诊", style = MaterialTheme.typography.titleSmall)
                    }
                }
            }
        }
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            run {
                val docsForPick = vm.documents.collectAsStateWithLifecycle().value.filter { it.id in docIds }
                val dates = docsForPick.mapNotNull { it.documentDate }.distinct()
                val hosps = docsForPick.mapNotNull { it.hospital?.trim()?.takeIf { h -> h.isNotBlank() } }.distinct()
                if (dates.size > 1 || hosps.size > 1) {
                    Text("所选文件涉及多个报告日期或医院，请确认属于同一次就诊；不同次可分别添加", style = MaterialTheme.typography.bodySmall, color = Brand.abnormal)
                } else if (docsForPick.any { it.documentDate == null || it.hospital.isNullOrBlank() }) {
                    Text("部分文件日期或医院还在识别/待补，归入后不会自动改动其他文件", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            Box(Modifier.fillMaxWidth().height(60.dp), contentAlignment = Alignment.Center) {
                if (memberEncs.isNotEmpty() || !initialDataLoaded) {
                    OutlinedTextField(
                        value = query, onValueChange = { query = it },
                        placeholder = { Text("搜日期、医院、科室或类型") },
                        leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                        trailingIcon = {
                            if (query.isNotEmpty()) IconButton(onClick = { query = "" }) {
                                Icon(Icons.Default.Close, contentDescription = "清除搜索")
                            }
                        },
                        enabled = initialDataLoaded,
                        singleLine = true, modifier = Modifier.fillMaxWidth()
                    )
                }
            }
            when {
                !initialDataLoaded -> LazyColumn(Modifier.weight(1f).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(bottom = 16.dp)) {
                    items(count = 4, key = { "picker_skeleton_$it" }) {
                        ListRowSkeleton(showThumbnail = false, trailingSlot = true, itemHeight = 76.dp, contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp))
                    }
                }
                filtered.isEmpty() -> {
                    Column(Modifier.fillMaxWidth().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(if (memberEncs.isEmpty()) "这位家人还没有就诊记录" else "没有匹配的就诊记录", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                else -> {
                    LazyColumn(Modifier.weight(1f).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(bottom = 16.dp)) {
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
                                                onClose()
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
                                            Text(
                                                encounterKindLabel(enc.encounterType),
                                                style = MaterialTheme.typography.labelSmall,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant
                                            )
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
        val knownPairs = unfiled.filter { it.documentDate != null && !it.hospital.isNullOrBlank() }
            .groupingBy { it.documentDate to it.hospital!!.trim() }.eachCount()
        val ref = knownPairs.maxByOrNull { it.value }?.key ?: return emptySet()
        return unfiled.filter { d -> d.documentDate == ref.first && d.hospital?.trim() == ref.second }.map { it.id }.toSet()
    }
    var checkedIds by rememberSaveable(unfiled.map { it.id }.joinToString(","), stateSaver = stringSetSaver) { mutableStateOf(defaultCheckedSet()) }
    var userTouchedSelection by rememberSaveable(unfiled.map { it.id }.joinToString(",")) { mutableStateOf(false) }
    val defaultSet = remember(unfiled.map { Triple(it.id, it.documentDate, it.hospital) }) { defaultCheckedSet() }
    LaunchedEffect(defaultSet, userTouchedSelection) {
        if (!userTouchedSelection && checkedIds != defaultSet) checkedIds = defaultSet
    }
    val knownDates = unfiled.mapNotNull { it.documentDate }.distinct()
    val knownHospitals = unfiled.mapNotNull { it.hospital?.trim()?.takeIf { h -> h.isNotBlank() } }.distinct()
    val hasMismatch = knownDates.size > 1 || knownHospitals.size > 1
    val missingContext = unfiled.any { it.documentDate == null || it.hospital.isNullOrBlank() }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("选择要一起添加的文件（${checkedIds.size}/${unfiled.size}）") },
        text = {
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (hasMismatch) {
                    Text("这批文件已识别出不同日期或医院，请确认哪些属于同一次就诊", style = MaterialTheme.typography.bodySmall, color = Brand.abnormal)
                } else if (missingContext) {
                    Text("部分文件日期或医院还在识别/待补，暂未替你勾选", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                if (unfiled.isNotEmpty()) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(
                            onClick = { userTouchedSelection = true; checkedIds = unfiled.map { it.id }.toSet() },
                            modifier = Modifier.weight(1f)
                        ) { Text("全选本批（${unfiled.size}）") }
                        TextButton(
                            onClick = { userTouchedSelection = true; checkedIds = emptySet() },
                            enabled = checkedIds.isNotEmpty()
                        ) { Text("全不选") }
                    }
                }
                if (unfiled.isEmpty()) {
                    Text("本批文件均已关联就诊", color = MaterialTheme.colorScheme.onSurfaceVariant)
                } else {
                    LazyColumn(Modifier.heightIn(max = 320.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        items(unfiled, key = { it.id }) { doc ->
                            val checked = doc.id in checkedIds
                            Row(
                                Modifier.fillMaxWidth().clickable { userTouchedSelection = true; checkedIds = if (checked) checkedIds - doc.id else checkedIds + doc.id }.padding(vertical = 4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Checkbox(checked = checked, onCheckedChange = { userTouchedSelection = true; checkedIds = if (checked) checkedIds - doc.id else checkedIds + doc.id })
                                DocThumbnail(vm.repo, doc = doc, size = 44.dp)
                                Column(Modifier.weight(1f)) {
                                    Text(if (doc.title.isBlank() || doc.title == "新保存的单据") doc.originalFilename else doc.title, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    val meta = listOf(
                                        doc.documentDate?.let { ArchiveRepository.formatDate(it) } ?: "报告日期待补",
                                        doc.hospital?.takeIf { it.isNotBlank() } ?: "医院待补"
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
            Button(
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
    val encounters by vm.encounters.collectAsStateWithLifecycle()
    val initialDataLoaded by vm.initialDataLoaded.collectAsStateWithLifecycle()
    val memberName = vm.members.collectAsStateWithLifecycle().value.firstOrNull { it.id == doc?.memberId }?.displayName ?: "当前家人"
    var showPicker by rememberSaveable(doc?.id) { mutableStateOf(false) }
    val enc = doc?.encounterId?.let { eid -> encounters.firstOrNull { it.id == eid && it.memberId == doc.memberId } }

    val docReviewed = doc != null && doc.isReady && vm.repo.isReviewComplete(doc) && vm.repo.decodeCandidates(doc).isNotEmpty()
    val reviewBtnLabel = when {
        doc?.recognitionError == "PDF_ENCRYPTED" -> "解锁 PDF"
        docReviewed -> "查看核对结果"
        else -> "核对指标"
    }
    Surface(tonalElevation = 3.dp, modifier = Modifier.fillMaxWidth().heightIn(min = 96.dp)) {
        Column(
            Modifier.fillMaxWidth().heightIn(min = 80.dp).padding(horizontal = 14.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Box(Modifier.fillMaxWidth().heightIn(min = 28.dp), contentAlignment = Alignment.CenterStart) {
                if (doc == null || !initialDataLoaded) {
                    Box(Modifier.fillMaxWidth(0.5f).height(14.dp).background(MaterialTheme.colorScheme.surfaceVariant, RoundedCornerShape(4.dp)))
                } else if (enc != null) {
                    Row(
                        Modifier.fillMaxWidth().height(28.dp).clickable { onOpenEncounter(enc.id) },
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            "档案：$memberName · ${encounterDisplayTitle(enc)}",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.size(18.dp))
                    }
                } else {
                    Text("档案家人：$memberName", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary, maxLines = 1)
                }
            }
            Box(Modifier.fillMaxWidth().heightIn(min = 46.dp)) {
                when {
                    doc == null || !initialDataLoaded -> {
                        Box(Modifier.fillMaxWidth().height(46.dp).background(MaterialTheme.colorScheme.surfaceVariant, RoundedCornerShape(12.dp)))
                    }
                    enc != null -> {
                        if (showReviewButton) {
                            Button(
                                onClick = { vm.enqueueReview(listOf(doc.id)) },
                                modifier = Modifier.fillMaxWidth().heightIn(min = 46.dp)
                            ) { Text(reviewBtnLabel, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                        } else {
                            OutlinedButton(
                                onClick = { onOpenEncounter(enc.id) },
                                modifier = Modifier.fillMaxWidth().heightIn(min = 46.dp)
                            ) { Text("查看所属就诊", maxLines = 1, overflow = TextOverflow.Ellipsis) }
                        }
                    }
                    else -> {
                        Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                            Button(
                                onClick = { showPicker = true },
                                enabled = doc.memberId != null,
                                modifier = Modifier.weight(1f).height(46.dp)
                            ) { Text("添加到就诊", maxLines = 1, overflow = TextOverflow.Ellipsis) }
                            if (showReviewButton) {
                                OutlinedButton(
                                    onClick = { vm.enqueueReview(listOf(doc.id)) },
                                    modifier = Modifier.weight(1f).height(46.dp)
                                ) { Text(reviewBtnLabel, maxLines = 1) }
                            }
                        }
                    }
                }
            }
        }
    }

    if (showPicker && doc != null && doc.memberId != null) {
        EncounterPickerSheet(
            vm = vm, memberId = doc.memberId, docIds = listOf(doc.id),
            onDismiss = { showPicker = false },
            onAttached = { res ->
                showPicker = false
                if (res.status != ArchiveRepository.AttachStatus.FAILED && res.encounterId.isNotEmpty()) {
                    vm.toast("已添加到就诊，可继续查看原件")
                }
            }
        )
    }
}

/** 归档前的删减多选页：默认勾选传入批次的未归档文件，允许用户删减后再进入就诊选择 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PreAttachSubsetPickerDialog(
    vm: MainViewModel,
    title: String,
    candidateDocIds: List<String>,
    onDismiss: () -> Unit,
    onConfirm: (List<String>) -> Unit
) {
    val docs by vm.documents.collectAsStateWithLifecycle()
    val initialIds = remember(candidateDocIds) { candidateDocIds.distinct() }
    val candidates = remember(docs, initialIds) {
        initialIds.mapNotNull { id -> docs.firstOrNull { it.id == id && it.encounterId == null } }
    }
    var selected by rememberSaveable(initialIds.joinToString(","), stateSaver = stringSetSaver) {
        mutableStateOf(candidates.map { it.id }.toSet())
    }
    val effectiveSelected = remember(selected, candidates) {
        val avail = candidates.map { it.id }.toSet()
        selected.filter { it in avail }.toSet()
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title, style = MaterialTheme.typography.titleMedium) },
        text = {
            Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (candidates.isEmpty()) {
                    Text("这批文件都已归入就诊或已删除，没有可再调整的项目", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                } else {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("默认全选本批，可勾选删减", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f))
                        TextButton(onClick = {
                            selected = if (effectiveSelected.size == candidates.size) emptySet() else candidates.map { it.id }.toSet()
                        }) { Text(if (effectiveSelected.size == candidates.size) "全不选" else "全选") }
                    }
                    LazyColumn(Modifier.heightIn(max = 300.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        items(candidates, key = { it.id }) { doc ->
                            val checked = doc.id in effectiveSelected
                            Row(
                                Modifier.fillMaxWidth().clickable {
                                    selected = if (checked) selected - doc.id else selected + doc.id
                                }.padding(vertical = 4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Checkbox(checked = checked, onCheckedChange = {
                                    selected = if (checked) selected - doc.id else selected + doc.id
                                })
                                DocThumbnail(vm.repo, doc, size = 40.dp)
                                Column(Modifier.weight(1f)) {
                                    Text(if (doc.title.isBlank() || doc.title == "新保存的单据") doc.originalFilename else doc.title, style = MaterialTheme.typography.bodySmall, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    Text(
                                        listOf(
                                            doc.documentDate?.let { ArchiveRepository.formatDate(it) } ?: "报告日期待补",
                                            doc.hospital?.takeIf { h -> h.isNotBlank() } ?: "医院待补"
                                        ).joinToString(" · "),
                                        style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    onConfirm(candidates.filter { it.id in effectiveSelected }.map { it.id })
                },
                enabled = effectiveSelected.isNotEmpty()
            ) { Text("下一步：选择就诊（${effectiveSelected.size}）") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } }
    )
}
