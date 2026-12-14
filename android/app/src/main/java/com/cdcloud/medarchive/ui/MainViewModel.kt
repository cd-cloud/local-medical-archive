package com.cdcloud.medarchive.ui

import android.app.Application
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.cdcloud.medarchive.MedArchiveApp
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.ocr.DocumentPipeline
import com.cdcloud.medarchive.security.AppLockManager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

class MainViewModel(app: Application) : AndroidViewModel(app) {
    private val application = app as MedArchiveApp
    val repo: ArchiveRepository = application.repository
    val lockManager: AppLockManager = application.lockManager

    val members: StateFlow<List<MemberEntity>> = repo.members.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())
    val encounters: StateFlow<List<EncounterEntity>> = repo.encounters.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())
    val documents: StateFlow<List<DocumentEntity>> = repo.documents.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())
    val indicators: StateFlow<List<IndicatorEntity>> = repo.indicators.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())
    val observations: StateFlow<List<ObservationEntity>> = repo.observations.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())
    val expenses: StateFlow<List<ExpenseEntity>> = repo.expenses.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())
    val medications: StateFlow<List<MedicationEntity>> = repo.medications.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())
    val conditions: StateFlow<List<ConditionEntity>> = repo.conditions.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())

    val selectedMemberId = MutableStateFlow(lockManager.selectedMemberId)
    val toastMessage = MutableStateFlow<String?>(null)
    val reviewDocIds = MutableStateFlow<List<String>>(emptyList())
    val seedReady = MutableStateFlow(false)
    val documentsLoaded = MutableStateFlow(false)
    val pendingShareNeedsMember = MutableStateFlow(false)
    private var drainedPendingShare = false

    // 搜索页状态放在 ViewModel：从原件/就诊返回时保留关键词、筛选与列表位置
    val searchQuery = MutableStateFlow("")
    val searchYear = MutableStateFlow<Int?>(null)
    val searchHospital = MutableStateFlow<String?>(null)
    val searchKindRaw = MutableStateFlow<String?>(null)
    val searchUnrecognizedOnly = MutableStateFlow(false)
    var searchScrollIndex = 0
    var searchScrollOffset = 0
    var lastSearchMemberId: String? = null

    data class ImportBatchReport(
        val memberName: String,
        val summaryText: String,
        val addedIds: List<String>,
        val existing: List<Pair<String, String>>,
        val failed: List<String>
    )
    val lastImportReport = MutableStateFlow<ImportBatchReport?>(null)

    val currentMember: StateFlow<MemberEntity?> = combine(members, selectedMemberId) { list, id ->
        list.firstOrNull { it.id == id } ?: list.firstOrNull()
    }.stateIn(viewModelScope, SharingStarted.Eagerly, null)

    init {
        viewModelScope.launch {
            withContext(Dispatchers.IO) { repo.ensureSeedIndicators() }
            seedReady.value = true
        }
        viewModelScope.launch {
            repo.documents.first()
            documentsLoaded.value = true
        }
        viewModelScope.launch {
            members.collect { list ->
                if (list.isNotEmpty() && list.none { it.id == selectedMemberId.value }) {
                    selectMember(list.first().id)
                }
                if (!drainedPendingShare && hasPendingShareFiles()) {
                    val realMembers = list.filter { !it.isDemo }
                    val target = realMembers.firstOrNull { it.id == selectedMemberId.value } ?: realMembers.singleOrNull()
                    when {
                        target != null -> {
                            drainedPendingShare = true
                            pendingShareNeedsMember.value = false
                            drainPendingShareInto(target.id)
                        }
                        realMembers.size > 1 -> pendingShareNeedsMember.value = true
                    }
                }
            }
        }
        resumePendingRecognition()
    }

    fun hasPendingShareFiles(): Boolean = pendingShareDir(getApplication()).listFiles()?.isNotEmpty() == true

    /** 多位正式成员且当前停留在演示档时，由用户明确选择分享单据归入哪位家人 */
    fun resolvePendingShareTarget(memberId: String) {
        val target = members.value.firstOrNull { it.id == memberId && !it.isDemo } ?: return
        pendingShareNeedsMember.value = false
        if (!drainedPendingShare) {
            drainedPendingShare = true
            drainPendingShareInto(target.id)
        }
    }

    /** 进程重启后自动续跑中断的识别任务 */
    fun resumePendingRecognition() {
        application.appScope.launch(Dispatchers.IO) {
            val pending = AppDatabase.get(getApplication()).documentDao().all()
                .filter { !it.isReady && it.recognitionError == null }
            for (doc in pending) {
                val file = repo.originalFile(doc)
                if (!file.exists()) continue
                val bytes = runCatching { file.readBytes() }.getOrNull() ?: continue
                application.recognizeDocumentInBackground(doc.id, bytes, doc.mimeType)
            }
        }
    }

    /** 从微信分享暂存的单据：归入明确的正式成员；仅删除确认入库（或原件已存在）的暂存文件，读取失败的保留待重试 */
    private fun drainPendingShareInto(memberId: String) {
        val dir = pendingShareDir(getApplication())
        val files = dir.listFiles()?.sortedBy { it.name }.orEmpty()
        if (files.isEmpty()) return
        application.appScope.launch {
            var failedCount = 0
            val prepared = withContext(Dispatchers.IO) {
                val raw = files.mapNotNull { f ->
                    val mime = if (f.extension == "pdf") "application/pdf" else "image/jpeg"
                    val name = if (mime == "application/pdf") "分享报告.pdf" else "分享照片.jpg"
                    val pf = DocumentPipeline.readStagedFileDownsampled(f, name, mime)
                    if (pf == null) failedCount++
                    pf
                }
                DocumentPipeline.stitchConsecutiveImages(raw)
            }
            val ids = ArrayList<String>()
            for (p in prepared) {
                val saved = runCatching { repo.ingestBytesDetailed(p.bytes, p.name, p.mime, memberId) }
                saved.onSuccess { outcome ->
                    p.sourcePaths.forEach { File(it).delete() }
                    if (outcome is ArchiveRepository.IngestOutcome.Added) {
                        ids.add(outcome.doc.id)
                        application.recognizeDocumentInBackground(outcome.doc.id, p.bytes, p.mime)
                    }
                }.onFailure {
                    failedCount += p.sourcePaths.size.coerceAtLeast(1)
                }
            }
            if (dir.listFiles().isNullOrEmpty()) dir.deleteRecursively()
            val msg = buildString {
                if (ids.isNotEmpty()) append("已导入 ${ids.size} 份分享的单据")
                if (failedCount > 0) {
                    if (isNotEmpty()) append("；")
                    append("有 $failedCount 份文件暂无法读取，已保留待重试")
                }
            }
            if (msg.isNotEmpty()) toast(msg)
            if (ids.isNotEmpty()) enqueueReview(ids)
        }
    }

    fun toast(msg: String) { toastMessage.value = msg }
    fun consumeToast() { toastMessage.value = null }

    fun selectMember(id: String) {
        selectedMemberId.value = id
        lockManager.selectedMemberId = id
    }

    fun createMember(name: String, exitDemo: Boolean = false, migrateDemoDocs: Boolean = true) {
        if (name.isBlank()) return
        viewModelScope.launch {
            if (exitDemo) {
                val (m, migrated) = repo.clearDemoAndCreateOwn(name, migrateDemoDocs)
                selectMember(m.id)
                val suffix = if (migrated > 0) "，演示中导入的 $migrated 份单据已保留到待整理" else ""
                toast("已建立「${m.displayName}」的档案$suffix")
            } else {
                val m = repo.createMember(name)
                selectMember(m.id)
                toast("已建立「${m.displayName}」的档案")
            }
        }
    }

    fun deleteMember(member: MemberEntity) {
        viewModelScope.launch {
            repo.deleteMember(member)
            toast("已删除成员「${member.displayName}」")
        }
    }

    fun loadDemo() {
        viewModelScope.launch {
            val m = repo.loadDemoIfNeeded()
            selectMember(m.id)
            toast("已载入虚构演示档案")
        }
    }

    fun enqueueReview(ids: List<String>) {
        if (ids.isNotEmpty()) reviewDocIds.value = ids
    }

    fun dismissReview() { reviewDocIds.value = emptyList() }

    fun unlockPdf(docId: String, password: String) {
        viewModelScope.launch {
            val doc = documents.value.firstOrNull { it.id == docId } ?: return@launch
            runCatching {
                val bytes = withContext(Dispatchers.IO) { repo.originalFile(doc).readBytes() }
                val (plain, result) = DocumentPipeline.unlockPdfBytes(bytes, password, getApplication())
                repo.replaceOriginalBytes(docId, plain)
                repo.saveRecognition(docId, result.first, result.second, null)
                toast("PDF 已解锁并完成识别")
            }.onFailure {
                toast("密码不正确或无法解锁该 PDF")
            }
        }
    }

    private suspend fun ingestPreparedFiles(prepared: List<DocumentPipeline.PreparedFile>, memberId: String, memberName: String, failedNames: MutableList<String>, stitchedSources: Int = 0, stitchedOutputs: Int = 0): List<String> {
        val addedIds = ArrayList<String>()
        val existing = ArrayList<Pair<String, String>>()
        for (f in prepared) {
            runCatching { repo.ingestBytesDetailed(f.bytes, f.name, f.mime, memberId) }
                .onSuccess { outcome ->
                    when (outcome) {
                        is ArchiveRepository.IngestOutcome.Added -> {
                            addedIds.add(outcome.doc.id)
                            application.recognizeDocumentInBackground(outcome.doc.id, f.bytes, f.mime)
                        }
                        is ArchiveRepository.IngestOutcome.Existing -> existing.add(outcome.doc.id to f.name)
                    }
                }
                .onFailure { failedNames.add(it.message ?: f.name) }
        }
        val summary = com.cdcloud.medarchive.core.flow.ProductFlowHelpers.formatImportSummary(
            memberName, addedIds.size, existing.size, failedNames.size, stitchedSources, stitchedOutputs
        )
        toast(summary)
        if (existing.isNotEmpty() || failedNames.isNotEmpty()) {
            // 有重复/失败件时先展示明细，不在背后叠加全屏核对页，由用户选择「打开已有原件 / 去核对新增 / 完成」
            lastImportReport.value = ImportBatchReport(memberName, summary, addedIds.toList(), existing, failedNames.toList())
        } else if (addedIds.isNotEmpty()) {
            enqueueReview(addedIds)
        }
        return addedIds
    }

    fun importUris(uris: List<Uri>) {
        val member = currentMember.value ?: return
        if (uris.isEmpty()) return
        viewModelScope.launch {
            val failedNames = ArrayList<String>()
            val prepared = withContext(Dispatchers.IO) {
                val raw = uris.mapNotNull { uri ->
                    val pf = runCatching {
                        DocumentPipeline.readUriDownsampled(getApplication(), uri, getApplication<Application>().contentResolver.getType(uri))
                    }.getOrNull()
                    if (pf == null) failedNames.add("1 份文件（无法读取或格式不支持）")
                    pf
                }
                DocumentPipeline.stitchConsecutiveImages(raw)
            }
            val stitchedSources = prepared.filter { it.mergedCount > 0 }.sumOf { it.mergedCount }
            val stitchedOutputs = prepared.count { it.mergedCount > 0 }
            ingestPreparedFiles(prepared, member.id, member.displayName, failedNames, stitchedSources, stitchedOutputs)
        }
    }

    fun importScannedPages(paths: List<String>) {
        val member = currentMember.value ?: return
        if (paths.isEmpty()) return
        viewModelScope.launch {
            val failedNames = ArrayList<String>()
            val prepared = withContext(Dispatchers.IO) {
                paths.mapIndexedNotNull { idx, path ->
                    val file = File(path)
                    val pf = runCatching {
                        val bmp = DocumentPipeline.decodeDownsampled(file.readBytes(), 2800) ?: return@runCatching null
                        DocumentPipeline.PreparedFile(DocumentPipeline.toJpeg(bmp, 86), "扫描单据-${idx + 1}.jpg", "image/jpeg")
                    }.getOrNull()
                    if (pf == null) failedNames.add("第 ${idx + 1} 张扫描件")
                    pf
                }
            }
            ingestPreparedFiles(prepared, member.id, member.displayName, failedNames)
        }
    }

    fun retryRecognition(docId: String) {
        val doc = documents.value.firstOrNull { it.id == docId } ?: return
        viewModelScope.launch(Dispatchers.IO) {
            runCatching {
                val bytes = repo.originalFile(doc).readBytes()
                repo.markRecognitionPending(docId)
                application.recognizeDocumentInBackground(docId, bytes, doc.mimeType)
                toast("已重新提交识别，原件已保留")
            }.onFailure { toast("无法读取原件：${it.message}") }
        }
    }

    fun setDocumentKind(docId: String, kind: com.cdcloud.medarchive.core.model.DocumentKind) {
        viewModelScope.launch {
            repo.updateDocumentKind(docId, kind)
            toast("已设为「${kind.label}」")
        }
    }

    fun saveManualEncounter(dateMillis: Long?, hospital: String, department: String, diagnosis: String, summary: String, type: String) {
        val mid = currentMember.value?.id ?: return
        viewModelScope.launch {
            runCatching {
                repo.createManualEncounter(mid, dateMillis, hospital, department, type, diagnosis, summary)
                toast("已记为一次看病")
            }.onFailure { toast("保存失败：${it.message}") }
        }
    }

    fun addManualObservation(indicatorName: String, value: String, unit: String, low: String, high: String, dateMillis: Long, encounterId: String?) {
        val mid = currentMember.value?.id ?: return
        viewModelScope.launch {
            runCatching {
                val ind = repo.addManualObservation(mid, indicatorName, value, unit, low, high, dateMillis, encounterId)
                toast("已记录「${ind.canonicalName}」")
            }.onFailure { toast(it.message ?: "请检查输入") }
        }
    }

    fun exportBackup(password: String, target: Uri) {
        viewModelScope.launch {
            runCatching {
                val bytes = repo.exportBackup(password)
                val written = withContext(Dispatchers.IO) {
                    val stream = getApplication<Application>().contentResolver.openOutputStream(target, "wt")
                        ?: return@withContext false
                    runCatching {
                        stream.use {
                            it.write(bytes)
                            it.flush()
                        }
                    }.isSuccess
                }
                if (!written) error("无法写入目标位置，请检查存储空间或重新选择保存位置")
                toast(if (password.isNotEmpty()) "加密备份已导出，请妥善保管" else "明文备份已导出（未设置密码）")
            }.onFailure { toast("导出失败：${it.message}") }
        }
    }

    fun importBackup(source: Uri, password: String) {
        viewModelScope.launch {
            runCatching {
                val bytes = withContext(Dispatchers.IO) {
                    getApplication<Application>().contentResolver.openInputStream(source)?.use { it.readBytes() }
                } ?: error("无法读取备份文件")
                val summary = repo.importBackup(bytes, password)
                val msg = buildString {
                    append("备份恢复完成，新增 ${summary.importedDocs} 份单据")
                    if (summary.warnings.isNotEmpty()) {
                        append("。注意：")
                        append(summary.warnings.take(2).joinToString("；"))
                        if (summary.warnings.size > 2) append(" 等 ${summary.warnings.size} 处版本差异")
                    }
                }
                toast(msg)
            }.onFailure { toast(it.message ?: "备份恢复失败") }
        }
    }

    companion object {
        fun pendingShareDir(context: android.content.Context): java.io.File =
            java.io.File(context.filesDir, "pending_share")
    }
}
