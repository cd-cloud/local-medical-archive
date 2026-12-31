package com.cdcloud.medarchive.ui

import android.app.Application
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.cdcloud.medarchive.MedArchiveApp
import com.cdcloud.medarchive.data.*
import com.cdcloud.medarchive.core.parser.MoneyParser
import com.cdcloud.medarchive.core.model.ParsedCandidate
import com.cdcloud.medarchive.ocr.DocumentPipeline
import com.cdcloud.medarchive.security.AppLockManager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.withTimeoutOrNull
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
    val toastEvents = MutableSharedFlow<String>(replay = 0, extraBufferCapacity = 32)
    val reviewDocIds = MutableStateFlow<List<String>>(emptyList())
    val seedReady = MutableStateFlow(false)
    val documentsLoaded = MutableStateFlow(false)
    val initialDataLoaded = MutableStateFlow(false)

    // 搜索页状态放在 ViewModel：从原件/就诊返回时保留关键词、筛选与列表位置；搜索成员为页内局部状态不污染全局归属
    val searchMemberId = MutableStateFlow<String?>(null)
    val searchQuery = MutableStateFlow("")
    val searchYear = MutableStateFlow<Int?>(null)
    val searchHospital = MutableStateFlow<String?>(null)
    val searchKindRaw = MutableStateFlow<String?>(null)
    val searchUnrecognizedOnly = MutableStateFlow(false)
    var searchScrollIndex = 0
    var searchScrollOffset = 0
    var lastSearchMemberId: String? = null
    var searchAutoFocusDone = false

    // 入库结果（应用内导入 / 外部分享共用，排队展示）：全成功时轻提示，有重复/冲突/失败时展开明细
    val currentIngestResult: StateFlow<IngestBatchResult?> = application.ingestResults
        .map { it.firstOrNull() }
        .stateIn(viewModelScope, SharingStarted.Eagerly, application.ingestResults.value.firstOrNull())
    fun dismissIngestResult(specific: IngestBatchResult? = null) {
        if (specific != null) application.dismissSpecificIngestResult(specific) else application.dismissFirstIngestResult()
    }

    data class PendingShareBatch(val id: String, val dir: File, val fileCount: Int, val createdAtMillis: Long)
    val pendingShareBatches = MutableStateFlow<List<PendingShareBatch>>(emptyList())
    val promptShareBatchId = MutableStateFlow<String?>(null)
    private val importingBatchIds = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    private val autoRetryGate = com.cdcloud.medarchive.core.flow.ProductFlowHelpers.PendingBatchAutoRetry()
    fun wasBatchAutoAttempted(batchId: String): Boolean = autoRetryGate.wasAttempted(batchId)

    /** 损坏件自动尝试一次后即停止，仅在用户显式点击「重试」时再试一次 */
    fun retryPendingBatch(batchId: String) {
        autoRetryGate.reset(batchId)
        val sole = members.value.filter { !it.isDemo }.singleOrNull()
        val batch = pendingShareBatches.value.firstOrNull { it.id == batchId }
        if (sole != null && batch != null) importPendingBatch(batch, sole)
    }

    /** 清除某批中无法读取的残留文件，避免一直挂在待处理列表 */
    fun discardPendingBatchRemainder(batchId: String) {
        pendingShareBatches.value.firstOrNull { it.id == batchId }?.dir?.deleteRecursively()
        autoRetryGate.reset(batchId)
        refreshPendingShares()
    }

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
        viewModelScope.launch(Dispatchers.IO) {
            try {
                withTimeoutOrNull(5_000L) {
                    if (repo.members.first().isNotEmpty()) members.first { it.isNotEmpty() }
                    if (repo.encounters.first().isNotEmpty()) encounters.first { it.isNotEmpty() }
                    if (repo.documents.first().isNotEmpty()) documents.first { it.isNotEmpty() }
                    if (repo.indicators.first().isNotEmpty()) indicators.first { it.isNotEmpty() }
                    if (repo.observations.first().isNotEmpty()) observations.first { it.isNotEmpty() }
                    if (repo.expenses.first().isNotEmpty()) expenses.first { it.isNotEmpty() }
                    if (repo.medications.first().isNotEmpty()) medications.first { it.isNotEmpty() }
                    if (repo.conditions.first().isNotEmpty()) conditions.first { it.isNotEmpty() }
                }
            } catch (ce: kotlinx.coroutines.CancellationException) {
                throw ce
            } catch (_: Exception) {
                // 读取异常不无限卡在启动骨架；落入页面后由正常 StateFlow 更新
            } finally {
                initialDataLoaded.value = true
            }
        }
        viewModelScope.launch {
            members.collect { list ->
                if (list.isNotEmpty() && list.none { it.id == selectedMemberId.value }) {
                    selectMember(list.first().id)
                }
                refreshPendingShares()
            }
        }
        resumePendingRecognition()
    }

    /** 扫描私有暂存区中的待分配分享批次：在启动、回到前台、解锁及收到新分享时调用 */
    fun refreshPendingShares(promptNewest: Boolean = false, advanceFromBatchId: String? = null) {
        val root = pendingShareDir(getApplication())
        val batches = ArrayList<PendingShareBatch>()
        val flow = com.cdcloud.medarchive.core.flow.ProductFlowHelpers
        root.listFiles()?.forEach { entry ->
            if (entry.isDirectory) {
                // 清理可能因进程中断留下的 .tmp 半成品；只统计已原子发布完成的文件
                entry.listFiles()?.filter { it.isFile && !flow.isCompleteStagedFile(it.name) }?.forEach { it.delete() }
                val files = entry.listFiles()?.filter { it.isFile && flow.isCompleteStagedFile(it.name) }.orEmpty()
                if (files.isNotEmpty()) {
                    val ts = entry.name.substringBefore('_').toLongOrNull() ?: entry.lastModified()
                    batches.add(PendingShareBatch(entry.name, entry, files.size, ts))
                } else {
                    entry.deleteRecursively()
                }
            }
        }
        val loose = root.listFiles()?.filter { it.isFile && flow.isCompleteStagedFile(it.name) }.orEmpty()
        if (loose.isNotEmpty()) {
            val legacyDir = File(root, "legacy").apply { mkdirs() }
            loose.forEach { it.renameTo(File(legacyDir, it.name)) }
            val moved = legacyDir.listFiles()?.filter { it.isFile }.orEmpty()
            if (moved.isNotEmpty()) batches.add(PendingShareBatch("legacy", legacyDir, moved.size, moved.minOf { it.lastModified() }))
        }
        batches.sortWith(compareBy<PendingShareBatch> { it.createdAtMillis }.thenBy { it.id })
        pendingShareBatches.value = batches
        if (batches.isEmpty()) {
            promptShareBatchId.value = null
            return
        }
        val realMembers = members.value.filter { !it.isDemo }
        // 仅有一位正式成员时自动归入，但每批最多自动尝试一次（损坏件留待手动重试，绝不死循环）
        val soleMember = realMembers.singleOrNull()
        if (soleMember != null) {
            promptShareBatchId.value = null
            batches.forEach { batch ->
                if (autoRetryGate.shouldAutoImport(batch.id, hasSoleRealMember = true)) {
                    importPendingBatch(batch, soleMember)
                }
            }
        } else if (realMembers.size > 1) {
            val cur = promptShareBatchId.value
            promptShareBatchId.value = when {
                advanceFromBatchId != null -> batches.firstOrNull { it.id != advanceFromBatchId }?.id
                cur != null && batches.any { it.id == cur } -> cur
                promptNewest -> batches.first().id
                else -> null
            }
        } else {
            promptShareBatchId.value = null
        }
    }

    fun dismissPendingBatchPrompt() { promptShareBatchId.value = null }

    fun assignPendingBatchTo(batchId: String, memberId: String) {
        val target = members.value.firstOrNull { it.id == memberId && !it.isDemo } ?: return
        val batch = pendingShareBatches.value.firstOrNull { it.id == batchId } ?: return
        // 仅当本批来自当前提示弹窗时自动接续下一批；从批次列表（BATCH_LIST）手动分配不抢开提示弹窗
        val advanceFrom = if (promptShareBatchId.value == batch.id) batch.id else null
        promptShareBatchId.value = null
        toast("正在保存到「${target.displayName}」的档案…")
        importPendingBatch(batch, target, advanceFromBatchId = advanceFrom)
    }

    private fun importPendingBatch(batch: PendingShareBatch, target: MemberEntity, advanceFromBatchId: String? = null) {
        application.appScope.launch { importPendingBatchNow(batch, target, advanceFromBatchId) }
    }

    /** 可挂起直接等待的批次入库主体：生产由 importPendingBatch 经 appScope 调用，测试可直接 await 避免主 Looper 竞态 */
    internal suspend fun importPendingBatchNow(batch: PendingShareBatch, target: MemberEntity, advanceFromBatchId: String? = null) {
        if (!importingBatchIds.add(batch.id)) return
        autoRetryGate.shouldAutoImport(batch.id, hasSoleRealMember = true)
        run {
            try {
                val failedNames = ArrayList<String>()
                val prepared = withContext(Dispatchers.IO) {
                    val files = batch.dir.listFiles()
                        ?.filter { it.isFile && com.cdcloud.medarchive.core.flow.ProductFlowHelpers.isCompleteStagedFile(it.name) }
                        ?.sortedWith(Comparator { a, b -> com.cdcloud.medarchive.core.flow.ProductFlowHelpers.naturalFileComparator().compare(a.name, b.name) })
                        .orEmpty()
                    val raw = files.mapIndexedNotNull { idx, f ->
                        val mime = if (f.extension.equals("pdf", ignoreCase = true)) "application/pdf" else "image/jpeg"
                        val name = if (mime == "application/pdf") "分享报告-${idx + 1}.pdf" else "分享照片-${idx + 1}.jpg"
                        val pf = DocumentPipeline.readStagedFileDownsampled(application, f, name, mime)
                        if (pf == null) failedNames.add("第 ${idx + 1} 份文件（暂无法读取，已保留）")
                        pf
                    }
                    DocumentPipeline.stitchConsecutiveImages(raw)
                }
                val result = IngestCoordinator.ingestPreparedFiles(
                    app = application, prepared = prepared, memberId = target.id, memberName = target.displayName,
                    preFailed = failedNames,
                    stitchedSources = prepared.filter { it.mergedCount > 0 }.sumOf { it.mergedCount },
                    stitchedOutputs = prepared.count { it.mergedCount > 0 },
                    onFileSettled = { pf, settled ->
                        if (settled) pf.sourcePaths.forEach { File(it).delete() }
                    }
                )
                if (batch.dir.listFiles().isNullOrEmpty()) batch.dir.deleteRecursively()
                application.enqueueIngestResult(result)
            } finally {
                importingBatchIds.remove(batch.id)
                refreshPendingShares(advanceFromBatchId = advanceFromBatchId)
            }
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

    fun toast(msg: String) { toastEvents.tryEmit(msg) }

    data class ManualVisitDraft(
        val memberId: String,
        val scene: String, val visitSub: String, val hospital: String, val dept: String,
        val summary: String, val diagnosis: String, val dateMillis: Long?, val showExtras: Boolean
    )
    var manualVisitDraft: ManualVisitDraft? = null

    data class ManualObsDraft(
        val key: String, val query: String, val value: String, val unit: String,
        val low: String, val high: String, val dateMillis: Long?, val encounterId: String?
    )
    var manualObsDraft: ManualObsDraft? = null

    fun selectMember(id: String) {
        selectedMemberId.value = id
        lockManager.selectedMemberId = id
    }

    fun createMember(name: String, birthYear: Int? = null, exitDemo: Boolean = false, migrateDemoDocs: Boolean = true) {
        if (name.isBlank()) return
        viewModelScope.launch {
            if (exitDemo) {
                val (m, migrated) = repo.clearDemoAndCreateOwn(name, migrateDemoDocs)
                if (birthYear != null) repo.updateMember(m.id, m.displayName, birthYear, m.notes)
                selectMember(m.id)
                val suffix = if (migrated > 0) "，演示中导入的 $migrated 份单据已保留到待整理" else ""
                toast("已建立「${m.displayName}」的档案$suffix")
            } else {
                val m = repo.createMember(name, birthYear)
                selectMember(m.id)
                toast("已建立「${m.displayName}」的档案")
            }
        }
    }

    fun deleteMember(member: MemberEntity) {
        viewModelScope.launch {
            runCancellableCatching { repo.deleteMember(member) }
                .onSuccess { toast("已删除成员「${member.displayName}」") }
                .onFailure { toast(it.message ?: "删除成员失败，请稍后重试") }
        }
    }

    fun loadDemo() {
        viewModelScope.launch {
            val m = repo.loadDemoIfNeeded()
            selectMember(m.id)
            toast("已载入虚构演示档案")
        }
    }

    /** 进程内核对会话队列：跨屏幕旋转与锁屏卸载保留剩余进度，分母 initialIds 固定避免处理中总数变大 */
    data class ReviewQueue(
        val sessionId: String,
        val initialIds: List<String>,
        val remainingIds: List<String>,
        val originEncounterId: String? = null,
        val attachCandidateIds: List<String> = emptyList(),
        val confirmedIds: List<String> = emptyList(),
        val skippedIds: List<String> = emptyList(),
        val ignoredIds: List<String> = emptyList(),
        val deletedIds: List<String> = emptyList()
    )

    val reviewQueue = MutableStateFlow<ReviewQueue?>(null)

    /** 核对草稿与步骤协调器放在 ViewModel：跨屏幕旋转/锁屏保留本地 dirty、版本、冲突与归档后待存草稿状态，协程不随组合销毁 */
    val reviewDraftCoordinator = com.cdcloud.medarchive.core.flow.ReviewDraftCoordinator()
    val reviewDraftState = MutableStateFlow(reviewDraftCoordinator.state)
    private var reviewDraftSessionId: String? = null
    private var reviewDraftShownDocId: String? = null

    // 锁屏会卸载整个业务页面，未写入的输入和当时看到的原值必须与协调器一起保留。
    data class ReviewInput(
        val sessionId: String, val docId: String,
        val candidates: List<ParsedCandidate>, val baseline: List<ParsedCandidate>
    )
    private var pendingReviewInput: ReviewInput? = null

    fun reviewInput(sessionId: String?, docId: String?): ReviewInput? =
        pendingReviewInput?.takeIf { it.sessionId == sessionId && it.docId == docId }

    fun retainReviewInput(sessionId: String?, docId: String?, candidates: List<ParsedCandidate>, baseline: List<ParsedCandidate>) {
        if (sessionId == null || docId == null || reviewDraftSessionId != sessionId || reviewDraftShownDocId != docId) return
        if (reviewDraftCoordinator.state.dirtyLocal) pendingReviewInput = ReviewInput(sessionId, docId, candidates, baseline)
    }

    fun saveReviewOnStop() {
        val queue = reviewQueue.value ?: return
        val input = reviewInput(queue.sessionId, queue.remainingIds.firstOrNull()) ?: return
        val cmd = reviewDraftCoordinator.backgroundSave(input.docId, input.candidates) ?: return
        syncReviewDraftState()
        viewModelScope.launch {
            val result = repo.saveDrafts(cmd.docId, cmd.snapshot, input.baseline)
            // 仅处理写入结果，不执行收起、翻页或离开等界面指令。
            reviewDraftCoordinator.onSaveResult(cmd.seq, cmd.docId, result)
            syncReviewDraftState()
        }
    }

    fun syncReviewDraftState() {
        if (!reviewDraftCoordinator.state.dirtyLocal) pendingReviewInput = null
        reviewDraftState.value = reviewDraftCoordinator.state
    }

    fun onReviewSessionOrDocShown(sessionId: String?, docId: String?) {
        if (reviewDraftSessionId != sessionId || reviewDraftShownDocId != docId) {
            reviewDraftCoordinator.resetForDocumentSwitch()
            reviewDraftSessionId = sessionId
            reviewDraftShownDocId = docId
            syncReviewDraftState()
        }
    }

    // 待整理搜索词与分组偏好跨页面往返保留
    val inboxQuery = MutableStateFlow("")
    val inboxGroupByReportDate = MutableStateFlow(false)
    var inboxScrollIndex = 0
    var inboxScrollOffset = 0

    fun enqueueReview(ids: List<String>, originEncounterId: String? = null, attachCandidateIds: List<String>? = null) {
        val distinct = ids.distinct()
        if (distinct.isEmpty()) return
        val attachIds = (attachCandidateIds ?: distinct).distinct()
        // 核对页直接按单据自身 memberId 展示归属家人，不偷改全局选中家人，避免核对完回首页拍照存错人
        reviewQueue.value = ReviewQueue(
            sessionId = java.util.UUID.randomUUID().toString(),
            initialIds = distinct, remainingIds = distinct, originEncounterId = originEncounterId,
            attachCandidateIds = attachIds
        )
        reviewDocIds.value = distinct
    }

    /** 在当前弹窗内开启新一轮（如追加刚识别完成或重看跳过项），分母随新一轮明确更新，原始批次候选保持不变 */
    fun startReviewRound(ids: List<String>) {
        val distinct = ids.distinct()
        if (distinct.isEmpty()) return
        val prev = reviewQueue.value
        reviewQueue.value = ReviewQueue(
            sessionId = java.util.UUID.randomUUID().toString(),
            initialIds = distinct, remainingIds = distinct,
            originEncounterId = prev?.originEncounterId,
            attachCandidateIds = prev?.attachCandidateIds?.takeIf { it.isNotEmpty() } ?: distinct,
            confirmedIds = emptyList(),
            skippedIds = emptyList(),
            ignoredIds = emptyList()
        )
        reviewDocIds.value = distinct
    }

    fun dequeueReviewCurrent(id: String, confirmed: Boolean = true) {
        reviewQueue.update { q ->
            if (q == null) null
            else if (confirmed) q.copy(
                remainingIds = q.remainingIds.filterNot { it == id },
                confirmedIds = (q.confirmedIds + id).distinct(),
                skippedIds = q.skippedIds.filterNot { it == id },
                ignoredIds = q.ignoredIds.filterNot { it == id }
            ) else q.copy(
                remainingIds = q.remainingIds.filterNot { it == id },
                skippedIds = (q.skippedIds + id).distinct(),
                confirmedIds = q.confirmedIds.filterNot { it == id },
                ignoredIds = q.ignoredIds.filterNot { it == id }
            )
        }
    }

    /** 纯队列前进（不改确认/跳过/忽略计数）：用于已无待确认候选或零候选单据翻到下一张 */
    fun advanceReviewQueue(id: String) {
        reviewQueue.update { q ->
            if (q == null) q else q.copy(remainingIds = q.remainingIds.filterNot { it == id })
        }
    }

    /** 忽略本张识别内容（保留原件）：单独计入 ignoredIds，绝不混进「本轮确认」计数 */
    fun ignoreReviewCurrent(id: String) {
        reviewQueue.update { q ->
            if (q == null) null else q.copy(
                remainingIds = q.remainingIds.filterNot { it == id },
                ignoredIds = (q.ignoredIds + id).distinct(),
                confirmedIds = q.confirmedIds.filterNot { it == id },
                skippedIds = q.skippedIds.filterNot { it == id }
            )
        }
    }

    /** 删除当前单据原件成功后的队列簿记：只移出当前张并记录 deletedIds，绝不计入确认/跳过，也不清空原批次或关闭弹窗 */
    fun markReviewDeleted(id: String) {
        reviewQueue.update { q ->
            if (q == null) null else q.copy(
                remainingIds = q.remainingIds.filterNot { it == id },
                deletedIds = (q.deletedIds + id).distinct(),
                confirmedIds = q.confirmedIds.filterNot { it == id },
                skippedIds = q.skippedIds.filterNot { it == id },
                ignoredIds = q.ignoredIds.filterNot { it == id }
            )
        }
    }

    /** 静默剔除已删除或改放的剩余项，不改变分母与来源 */
    fun pruneReviewRemaining(remaining: List<String>) {
        reviewQueue.update { q -> if (q == null || q.remainingIds == remaining) q else q.copy(remainingIds = remaining) }
    }

    fun dismissReview() {
        reviewDocIds.value = emptyList()
        reviewQueue.value = null
        reviewDraftCoordinator.resetForDocumentSwitch()
        reviewDraftSessionId = null
        reviewDraftShownDocId = null
        syncReviewDraftState()
    }

    data class VisitSubmission(val saving: Boolean = false, val savedId: String? = null, val error: String? = null)
    private val _visitSubmission = MutableStateFlow(VisitSubmission())
    val visitSubmission = _visitSubmission.asStateFlow()

    fun submitManualVisit(
        formId: String, memberId: String?, dateMillis: Long?, hospital: String, department: String,
        diagnosis: String, summary: String, type: String
    ) {
        val previous = _visitSubmission.value
        if (previous.saving || previous.savedId != null ||
            !_visitSubmission.compareAndSet(previous, VisitSubmission(saving = true))) return
        viewModelScope.launch {
            val result = runCancellableCatching {
                requireNotNull(memberId) { "请先选择家庭成员" }
                require(AppDatabase.get(application).memberDao().byId(memberId) != null) { "目标家庭成员已不存在" }
                repo.createManualEncounter(memberId, dateMillis, hospital, department, type, diagnosis, summary, formId).id
            }
            _visitSubmission.value = result.fold(
                onSuccess = { VisitSubmission(savedId = it) },
                onFailure = { VisitSubmission(error = it.message ?: "保存失败，请重试") }
            )
        }
    }

    fun clearVisitSubmission() {
        if (!_visitSubmission.value.saving) _visitSubmission.value = VisitSubmission()
    }

    val busyMessage = MutableStateFlow<String?>(null)

    suspend fun unlockPdfAwait(docId: String, password: String): Result<Unit> = withContext(Dispatchers.IO) {
        if (busyMessage.value != null) return@withContext Result.failure(IllegalStateException("正在处理其他任务，请稍候"))
        busyMessage.value = "正在解锁并识别 PDF…"
        try {
            return@withContext runCancellableCatching<Unit> {
                val doc = documents.value.firstOrNull { it.id == docId } ?: throw IllegalArgumentException("单据不存在")
                val bytes = withContext(Dispatchers.IO) { repo.originalFile(doc).readBytes() }
                val (plain, result) = DocumentPipeline.unlockPdfBytes(bytes, password, getApplication())
                repo.replaceOriginalBytes(docId, plain)
                repo.saveRecognition(docId, result.first, result.second, null)
            }
        } finally {
            busyMessage.value = null
        }
    }

    fun unlockPdf(docId: String, password: String) {
        if (busyMessage.value != null) { toast("正在处理其他任务，请稍候"); return }
        viewModelScope.launch {
            val doc = documents.value.firstOrNull { it.id == docId } ?: return@launch
            busyMessage.value = "正在解锁并识别 PDF…"
            try {
                runCancellableCatching {
                    val bytes = withContext(Dispatchers.IO) { repo.originalFile(doc).readBytes() }
                    val (plain, result) = DocumentPipeline.unlockPdfBytes(bytes, password, getApplication())
                    repo.replaceOriginalBytes(docId, plain)
                    repo.saveRecognition(docId, result.first, result.second, null)
                    toast("PDF 已解锁并完成识别")
                }.onFailure { toast("密码不正确或无法解锁该 PDF") }
            } finally {
                busyMessage.value = null
            }
        }
    }

    private suspend fun publishIngest(
        prepared: List<DocumentPipeline.PreparedFile>, member: MemberEntity, failedNames: List<String>,
        stitchedSources: Int = 0, stitchedOutputs: Int = 0, encounterId: String? = null
    ) {
        val result = IngestCoordinator.ingestPreparedFiles(
            app = application, prepared = prepared, memberId = member.id, memberName = member.displayName,
            preFailed = failedNames, stitchedSources = stitchedSources, stitchedOutputs = stitchedOutputs,
            encounterId = encounterId
        )
        application.enqueueIngestResult(result)
    }

    private suspend fun resolveImportMember(request: AttachRequest?): MemberEntity? {
        if (request == null) {
            toast("未确认保存归属，请重新选择")
            return null
        }
        val member = withContext(Dispatchers.IO) {
            AppDatabase.get(application).memberDao().byId(request.memberId)
        }
        if (member == null) {
            toast("目标家庭成员已不存在，请重新选择归属")
            return null
        }
        return member
    }

    fun importUris(uris: List<Uri>, request: AttachRequest?) {
        if (uris.isEmpty()) return
        viewModelScope.launch {
            val member = resolveImportMember(request) ?: return@launch
            busyMessage.value = "正在读取并保存 ${uris.size} 份单据…"
            try {
                val failedNames = ArrayList<String>()
                val prepared = withContext(Dispatchers.IO) {
                    val raw = uris.mapIndexedNotNull { idx, uri ->
                        val displayName = DocumentPipeline.queryDisplayName(getApplication(), uri) ?: "第 ${idx + 1} 份文件"
                        val pf = runCatching {
                            DocumentPipeline.readUriDownsampled(getApplication(), uri, getApplication<Application>().contentResolver.getType(uri))
                        }.getOrNull()
                        if (pf == null) failedNames.add("$displayName（无法读取或格式不支持）")
                        pf
                    }
                    DocumentPipeline.stitchConsecutiveImages(raw)
                }
                val stitchedSources = prepared.filter { it.mergedCount > 0 }.sumOf { it.mergedCount }
                val stitchedOutputs = prepared.count { it.mergedCount > 0 }
                publishIngest(prepared, member, failedNames, stitchedSources, stitchedOutputs, request?.encounterId)
            } finally {
                busyMessage.value = null
            }
        }
    }

    fun importScannedPages(paths: List<String>, request: AttachRequest?) {
        if (paths.isEmpty()) return
        viewModelScope.launch {
            val member = resolveImportMember(request) ?: return@launch
            busyMessage.value = "正在保存 ${paths.size} 张扫描件…"
            try {
                val failedNames = ArrayList<String>()
                val prepared = withContext(Dispatchers.IO) {
                    paths.mapIndexedNotNull { idx, path ->
                        val file = File(path)
                        val pf = runCatching {
                            val bmp = DocumentPipeline.decodeDownsampled(file.readBytes(), 2800) ?: return@runCatching null
                            DocumentPipeline.PreparedFile(DocumentPipeline.toJpeg(bmp, 86), "扫描单据-${idx + 1}.jpg", "image/jpeg")
                        }.getOrNull()
                        if (pf != null && file.parentFile == application.cacheDir && file.name.startsWith("scan_")) {
                            runCatching { file.delete() }
                        }
                        if (pf == null) failedNames.add("第 ${idx + 1} 张扫描件（读取失败）")
                        pf
                    }
                }
                publishIngest(prepared, member, failedNames, encounterId = request?.encounterId)
            } finally {
                busyMessage.value = null
            }
        }
    }

    // 归属关联、撤销、移出统一入口：互斥防双击重复提交
    private val attachMutex = kotlinx.coroutines.sync.Mutex()
    private val _attachEvents = MutableSharedFlow<AttachUiEvent>(replay = 0, extraBufferCapacity = 64)
    val attachEvents: SharedFlow<AttachUiEvent> = _attachEvents

    private fun emitAttachSnackbar(
        message: String,
        token: ArchiveRepository.AttachToken? = null,
        groupReceipt: ArchiveRepository.GroupAttachReceipt? = null,
        preferRootHost: Boolean = false
    ) {
        _attachEvents.tryEmit(
            AttachUiEvent.Snackbar(
                message = message,
                actionLabel = if (token != null || groupReceipt != null) "撤销" else null,
                undoToken = token,
                groupUndoReceipt = groupReceipt,
                preferRootHost = preferRootHost
            )
        )
    }

    suspend fun attachDocuments(memberId: String, encounterId: String, docIds: List<String>): ArchiveRepository.AttachResult {
        if (!attachMutex.tryLock()) {
            return ArchiveRepository.AttachResult(
                ArchiveRepository.AttachStatus.FAILED, memberId, encounterId, message = "正在处理上一项操作，请稍候"
            )
        }
        return try {
            val res = runCancellableCatching { repo.attachDocuments(memberId, encounterId, docIds) }
                .getOrElse { ArchiveRepository.AttachResult(ArchiveRepository.AttachStatus.FAILED, memberId, encounterId, message = it.message ?: "添加失败，请稍后重试") }
            when (res.status) {
                ArchiveRepository.AttachStatus.ADDED -> emitAttachSnackbar(res.message, res.token)
                ArchiveRepository.AttachStatus.ALREADY_IN_TARGET -> emitAttachSnackbar(res.message, null)
                ArchiveRepository.AttachStatus.FAILED -> emitAttachSnackbar(res.message, null)
            }
            res
        } finally {
            attachMutex.unlock()
        }
    }

    suspend fun createEncounterAndAttach(
        memberId: String, docIds: List<String>, dateMillis: Long?, hospital: String,
        department: String, type: String, diagnosis: String, summary: String
    ): ArchiveRepository.AttachResult {
        if (!attachMutex.tryLock()) {
            return ArchiveRepository.AttachResult(
                ArchiveRepository.AttachStatus.FAILED, memberId, "", message = "正在处理上一项操作，请稍候"
            )
        }
        return try {
            val res = runCancellableCatching { repo.createAndAttach(memberId, docIds, dateMillis, hospital, department, type, diagnosis, summary) }
                .getOrElse { ArchiveRepository.AttachResult(ArchiveRepository.AttachStatus.FAILED, memberId, "", message = it.message ?: "新建并添加失败，请稍后重试") }
            if (res.isSuccess) emitAttachSnackbar("已新建就诊并添加 ${res.addedDocIds.size} 份文件", res.token)
            else emitAttachSnackbar(res.message, null)
            res
        } finally {
            attachMutex.unlock()
        }
    }

    // ==================== A06/A07：多组归档预览会话、一次提交与整体撤销 ====================

    data class GroupPlanSession(
        val sessionId: String = java.util.UUID.randomUUID().toString(),
        val memberId: String,
        val candidateIds: List<String>,
        val checkedIds: List<String>,
        val plan: com.cdcloud.medarchive.core.flow.BatchArchivePlanner.Plan,
        val explicitChoices: Map<String, com.cdcloud.medarchive.core.flow.BatchArchivePlanner.TargetSpec> = emptyMap(),
        val clues: List<com.cdcloud.medarchive.core.flow.BatchArchivePlanner.FileClue> = emptyList(),
        val encounterOptions: List<com.cdcloud.medarchive.core.flow.BatchArchivePlanner.EncounterOption> = emptyList(),
        val submitting: Boolean = false,
        val errorMessage: String? = null,
        val noticeMessage: String? = null,
        val viewingDocId: String? = null,
        val pickingGroupKey: String? = null,
        val showSameVisitPicker: Boolean = false
    )

    val groupPlanSession = MutableStateFlow<GroupPlanSession?>(null)

    private val completedGroupCommits = LinkedHashMap<String, ArchiveRepository.GroupAttachResult>()

    @Synchronized
    private fun cacheGroupCommit(commitId: String, result: ArchiveRepository.GroupAttachResult) {
        if (completedGroupCommits.containsKey(commitId)) return
        while (completedGroupCommits.size >= 16) {
            val firstKey = completedGroupCommits.keys.firstOrNull() ?: break
            completedGroupCommits.remove(firstKey)
        }
        completedGroupCommits[commitId] = result
    }

    @Synchronized
    private fun getCachedGroupCommit(commitId: String): ArchiveRepository.GroupAttachResult? =
        completedGroupCommits[commitId]

    private fun extractClueForDoc(doc: DocumentEntity): com.cdcloud.medarchive.core.flow.BatchArchivePlanner.FileClue {
        val candidates = runCatching { repo.decodeCandidates(doc) }.getOrDefault(emptyList())
            .filter { it.provider != "user_cleared" }
        val mainDate = doc.documentDate?.let { com.cdcloud.medarchive.core.backup.CalendarDates.formatUtcMillis(it) }
        val candDate = candidates.firstOrNull {
            it.kind == com.cdcloud.medarchive.core.model.CandidateKind.DATE &&
                com.cdcloud.medarchive.core.flow.BatchArchivePlanner.normalizeIsoDate(it.dateString) != null
        }?.dateString
        val dateIso = mainDate ?: candDate
        val hospital = com.cdcloud.medarchive.core.flow.BatchArchivePlanner.cleanHospitalDisplay(doc.hospital)
            ?: candidates.firstOrNull {
                it.kind == com.cdcloud.medarchive.core.model.CandidateKind.HOSPITAL &&
                    com.cdcloud.medarchive.core.flow.BatchArchivePlanner.cleanHospitalDisplay(it.hospital) != null
            }?.let { com.cdcloud.medarchive.core.flow.BatchArchivePlanner.cleanHospitalDisplay(it.hospital) }
        return com.cdcloud.medarchive.core.flow.BatchArchivePlanner.FileClue(
            id = doc.id,
            memberId = doc.memberId,
            encounterId = doc.encounterId,
            dateIso = dateIso,
            hospital = hospital,
            department = doc.ocrText?.lineSequence()?.map { it.trim() }?.firstNotNullOfOrNull { line ->
                Regex("""^(?:科室|就诊科室|申请科室)\s*[:：]\s*(.+)$""").find(line)
                    ?.groupValues?.get(1)?.trim()?.take(20)?.takeIf { it.isNotEmpty() }
            }
        )
    }

    private fun groupEncounterOptions(encounters: List<EncounterEntity>): List<com.cdcloud.medarchive.core.flow.BatchArchivePlanner.EncounterOption> =
        encounters.map {
            com.cdcloud.medarchive.core.flow.BatchArchivePlanner.EncounterOption(
                id = it.id,
                memberId = it.memberId,
                dateIso = it.encounterDate?.let { d -> com.cdcloud.medarchive.core.backup.CalendarDates.formatUtcMillis(d) },
                hospital = it.hospital,
                department = it.department
            )
        }

    private fun computePlanFor(
        memberId: String,
        checkedIds: List<String>,
        explicitChoices: Map<String, com.cdcloud.medarchive.core.flow.BatchArchivePlanner.TargetSpec>,
        docs: List<DocumentEntity>,
        encounters: List<EncounterEntity>
    ): Pair<com.cdcloud.medarchive.core.flow.BatchArchivePlanner.Plan, Int> {
        val clueMap = docs.associateBy { it.id }
        // 候选只限当前成员、仍存在、尚未归档有效就诊的文件；剔除数单独返回提示
        val eligible = checkedIds.filter { id ->
            val d = clueMap[id]
            d != null && d.memberId == memberId && d.encounterId == null
        }
        val removedCount = checkedIds.size - eligible.size
        val clues = docs.map { extractClueForDoc(it) }
        val opts = groupEncounterOptions(encounters)
        val plan = com.cdcloud.medarchive.core.flow.BatchArchivePlanner.buildDefaultPlan(
            batchIds = eligible,
            memberId = memberId,
            clues = clues,
            encounters = opts,
            explicitChoices = explicitChoices
        )
        return plan to removedCount
    }

    /** 打开分组预览：只读不写入；只把当前成员尚未归档的有效 ID 纳入候选（suspend 版本便于协程与测试同步调用） */
    suspend fun openGroupPlanPreview(memberId: String, docIds: List<String>) {
        val docs = withContext(Dispatchers.IO) { repo.documents.first() }
        val encounters = withContext(Dispatchers.IO) { repo.encounters.first() }
        val candidates = docIds.distinct()
        val (plan, removed) = computePlanFor(memberId, candidates, emptyMap(), docs, encounters)
        val notice = if (removed > 0) "有 $removed 份文件已不在可归档范围（已归档或状态变化），本次未纳入" else null
        groupPlanSession.value = GroupPlanSession(
            memberId = memberId,
            candidateIds = candidates.filter { id -> docs.any { it.id == id && it.memberId == memberId } },
            checkedIds = plan.orderedBatchIds,
            plan = plan,
            explicitChoices = emptyMap(),
            clues = docs.map { extractClueForDoc(it) },
            encounterOptions = groupEncounterOptions(encounters),
            noticeMessage = notice
        )
    }

    fun startGroupPlanPreview(memberId: String, docIds: List<String>) {
        viewModelScope.launch { openGroupPlanPreview(memberId, docIds) }
    }

    fun closeGroupPlanPreview() {
        val cur = groupPlanSession.value
        if (cur == null || cur.submitting) return
        groupPlanSession.value = null
    }

    /** 基于会话内线索快照同步纯内存重算手调，立即生效、零热流时序竞态 */
    private fun recomputeAndSetSession(cur: GroupPlanSession) {
        if (cur.submitting) return
        val clueById = cur.clues.associateBy { it.id }
        // 仅保留仍属于该成员且在当前会话线索中有效的勾选 ID
        val validChecked = cur.checkedIds.filter { clueById[it]?.memberId == cur.memberId }
        val nextPlan = com.cdcloud.medarchive.core.flow.BatchArchivePlanner.buildDefaultPlan(
            batchIds = validChecked,
            memberId = cur.memberId,
            clues = cur.clues,
            encounters = cur.encounterOptions,
            explicitChoices = cur.explicitChoices
        )
        val removed = cur.checkedIds.size - validChecked.size
        val notice = when {
            removed > 0 -> {
                val base = cur.noticeMessage.orEmpty()
                (if (base.isNotBlank() && !base.contains("已从本次归档移除") && base.contains("本次未纳入")) "" else base).let { b ->
                    (if (b.isNotBlank()) "$b；" else "") + "有 $removed 份已不在可归档范围，已从本次归档移除"
                }
            }
            else -> cur.noticeMessage
        }
        groupPlanSession.value = cur.copy(plan = nextPlan, noticeMessage = notice, errorMessage = null)
    }

    fun toggleGroupPlanDocChecked(docId: String) {
        val cur = groupPlanSession.value ?: return
        if (cur.submitting) return
        val nextChecked = if (docId in cur.checkedIds) cur.checkedIds.filter { it != docId } else cur.checkedIds + docId
        recomputeAndSetSession(cur.copy(checkedIds = nextChecked))
    }

    fun setGroupPlanAllChecked(checked: Boolean) {
        val cur = groupPlanSession.value ?: return
        if (cur.submitting) return
        val nextChecked = if (checked) cur.candidateIds else emptyList()
        recomputeAndSetSession(cur.copy(checkedIds = nextChecked))
    }

    /** 手调某文件归属（含改到已有就诊、新建组或暂留 Inbox），立即写入 explicitChoices */
    fun setGroupPlanDocTarget(docId: String, target: com.cdcloud.medarchive.core.flow.BatchArchivePlanner.TargetSpec) {
        val cur = groupPlanSession.value ?: return
        if (cur.submitting) return
        val nextExplicit = cur.explicitChoices.toMutableMap().apply { put(docId, target) }
        recomputeAndSetSession(cur.copy(explicitChoices = nextExplicit, pickingGroupKey = null))
    }

    /** 整组改目标 */
    fun setGroupPlanGroupTarget(groupKey: String, target: com.cdcloud.medarchive.core.flow.BatchArchivePlanner.TargetSpec) {
        val cur = groupPlanSession.value ?: return
        if (cur.submitting) return
        val ids = cur.plan.groups.firstOrNull {
            com.cdcloud.medarchive.core.flow.BatchArchivePlanner.targetKey(it.target) == groupKey
        }?.docIds.orEmpty()
        val nextExplicit = cur.explicitChoices.toMutableMap()
        for (id in ids) nextExplicit[id] = target
        recomputeAndSetSession(cur.copy(explicitChoices = nextExplicit, pickingGroupKey = null))
    }

    /** 识别线索晚到/数据刷新：重读数据库首帧线索，仅重算未手调项 */
    fun refreshGroupPlanClues() {
        viewModelScope.launch {
            val cur = groupPlanSession.value ?: return@launch
            if (cur.submitting) return@launch
            val docs = withContext(Dispatchers.IO) { repo.documents.first() }
            val encounters = withContext(Dispatchers.IO) { repo.encounters.first() }
            val (nextPlan, removed) = computePlanFor(cur.memberId, cur.checkedIds, cur.explicitChoices, docs, encounters)
            val notice = if (removed > 0) {
                (cur.noticeMessage?.takeIf { it.isNotBlank() }?.plus("；") ?: "") + "有 $removed 份已不在可归档范围，已从未勾选或目标中移除"
            } else cur.noticeMessage
            groupPlanSession.value = cur.copy(
                plan = nextPlan, noticeMessage = notice, errorMessage = null,
                clues = docs.map { extractClueForDoc(it) },
                encounterOptions = groupEncounterOptions(encounters)
            )
        }
    }

    fun toggleGroupPlanGroupPicker(groupKey: String?) {
        val cur = groupPlanSession.value ?: return
        if (cur.submitting) return
        groupPlanSession.value = cur.copy(pickingGroupKey = if (cur.pickingGroupKey == groupKey) null else groupKey)
    }

    fun setGroupPlanShowSameVisitPicker(show: Boolean) {
        val cur = groupPlanSession.value ?: return
        if (cur.submitting) return
        groupPlanSession.value = cur.copy(showSameVisitPicker = show, pickingGroupKey = null)
    }

    fun setGroupPlanViewingDoc(docId: String?) {
        val cur = groupPlanSession.value ?: return
        if (cur.submitting) return
        groupPlanSession.value = cur.copy(viewingDocId = docId, pickingGroupKey = null)
    }

    fun toggleGroupPlanDocPicker(docId: String) {
        val key = "doc:$docId"
        toggleGroupPlanGroupPicker(key)
    }

    /** 非 suspend 提交入口：协程跑在 viewModelScope，锁屏/弹窗切换不取消已校验事务 */
    fun submitGroupPlanSession() {
        viewModelScope.launch { commitGroupPlanSession() }
    }

    /**
     * 多组一次提交：共用 attachMutex 串行互斥 + sessionId 作 commitId 幂等缓存。
     * 双击/并发重复点按只执行一次；失败保留会话与全部手调可修正重试；取消异常原样传递。
     */
    suspend fun commitGroupPlanSession(): ArchiveRepository.GroupAttachResult {
        val cur = groupPlanSession.value
            ?: return ArchiveRepository.GroupAttachResult(
                ArchiveRepository.GroupAttachStatus.EMPTY, "", message = "当前没有待提交的分组预览"
            )
        if (cur.submitting) {
            return ArchiveRepository.GroupAttachResult(
                ArchiveRepository.GroupAttachStatus.IN_FLIGHT, cur.memberId, message = "正在提交归档，请勿重复点击"
            )
        }
        groupPlanSession.value = cur.copy(submitting = true, errorMessage = null)
        if (!attachMutex.tryLock()) {
            groupPlanSession.value = groupPlanSession.value?.copy(submitting = false)
            return ArchiveRepository.GroupAttachResult(
                ArchiveRepository.GroupAttachStatus.IN_FLIGHT, cur.memberId, message = "正在处理另一项归档，请稍候"
            )
        }
        try {
            val s = groupPlanSession.value ?: cur
            val commitId = s.sessionId
            getCachedGroupCommit(commitId)?.let { cached ->
                if (cached.status == ArchiveRepository.GroupAttachStatus.COMMITTED) {
                    groupPlanSession.value = null
                    return cached
                }
            }
            // 提交前实时重查库内线索与范围，冻结有序文件 ID 与目标
            val docs = repo.documents.first()
            val encounters = repo.encounters.first()
            val freshPlan = computePlanFor(s.memberId, s.checkedIds, s.explicitChoices, docs, encounters).first
            val requests = freshPlan.groups
                .filter { it.target != com.cdcloud.medarchive.core.flow.BatchArchivePlanner.TargetSpec.Inbox }
                .map { ArchiveRepository.GroupArchiveRequest(it.target, it.docIds) }
            val leftInInbox = freshPlan.inboxCount + (s.candidateIds.size - freshPlan.orderedBatchIds.size)
            val res = repo.attachGroupsAtomically(
                memberId = s.memberId,
                commitId = commitId,
                batchId = s.candidateIds.joinToString(","),
                leftInInboxCount = leftInInbox,
                requests = requests
            )
            when (res.status) {
                ArchiveRepository.GroupAttachStatus.COMMITTED -> {
                    cacheGroupCommit(commitId, res)
                    groupPlanSession.value = null
                    emitAttachSnackbar(
                        res.message,
                        token = null,
                        groupReceipt = res.receipt,
                        preferRootHost = true
                    )
                }
                ArchiveRepository.GroupAttachStatus.NO_CHANGE -> {
                    groupPlanSession.value = null
                    emitAttachSnackbar(res.message, token = null, preferRootHost = true)
                }
                ArchiveRepository.GroupAttachStatus.EMPTY -> {
                    groupPlanSession.value = groupPlanSession.value?.copy(
                        submitting = false,
                        errorMessage = "没有要归档到新就诊的文件，请勾选文件并设置目标"
                    )
                }
                ArchiveRepository.GroupAttachStatus.IN_FLIGHT -> {
                    groupPlanSession.value = groupPlanSession.value?.copy(submitting = false)
                }
                ArchiveRepository.GroupAttachStatus.FAILED -> {
                    groupPlanSession.value = groupPlanSession.value?.copy(submitting = false, errorMessage = res.message)
                }
            }
            return res
        } catch (ce: kotlinx.coroutines.CancellationException) {
            groupPlanSession.value = groupPlanSession.value?.copy(submitting = false)
            throw ce
        } catch (e: Exception) {
            groupPlanSession.value = groupPlanSession.value?.copy(submitting = false, errorMessage = e.message ?: "提交失败，可重试")
            return ArchiveRepository.GroupAttachResult(
                ArchiveRepository.GroupAttachStatus.FAILED, cur.memberId, message = e.message ?: "提交失败，可重试"
            )
        } finally {
            attachMutex.unlock()
        }
    }

    fun undoGroupAttach(receipt: ArchiveRepository.GroupAttachReceipt) {
        viewModelScope.launch {
            runCancellableCatching { repo.undoGroupAttach(receipt) }
                .onSuccess { res -> emitAttachSnackbar(res.message, null, preferRootHost = true) }
                .onFailure { emitAttachSnackbar(it.message ?: "撤销未完成，未改动任何关联，可重试", null, preferRootHost = true) }
        }
    }

    fun undoAttach(token: ArchiveRepository.AttachToken) {
        viewModelScope.launch {
            runCancellableCatching { repo.undoAttach(token) }
                .onSuccess { emitAttachSnackbar(it, null) }
                .onFailure { emitAttachSnackbar(it.message ?: "撤销未完成，请稍后重试", null) }
        }
    }

    fun moveOutFromEncounter(memberId: String, encounterId: String, docIds: List<String>) {
        viewModelScope.launch {
            runCancellableCatching { repo.moveOutFromEncounter(memberId, encounterId, docIds) }
                .onSuccess { n -> emitAttachSnackbar(if (n > 0) "已移出 $n 份文件，原件已退回待整理" else "文件已不在本次就诊", null) }
                .onFailure { emitAttachSnackbar(it.message ?: "移出未完成，请稍后重试", null) }
        }
    }

    fun retryRecognition(docId: String) {
        val doc = documents.value.firstOrNull { it.id == docId } ?: return
        viewModelScope.launch(Dispatchers.IO) {
            runCancellableCatching {
                val bytes = repo.originalFile(doc).readBytes()
                repo.markRecognitionPending(docId)
                application.recognizeDocumentInBackground(docId, bytes, doc.mimeType)
                toast("已重新提交识别，原件已保留")
            }.onFailure { toast("无法读取原件：${it.message}") }
        }
    }

    fun setDocumentKind(docId: String, kind: com.cdcloud.medarchive.core.model.DocumentKind?) {
        viewModelScope.launch {
            repo.updateDocumentKind(docId, kind)
                .onSuccess { toast("已设为「${kind?.label ?: "未分类"}」") }
                .onFailure { toast(it.message ?: "修改类型失败") }
        }
    }

    suspend fun updateDocumentMetaAwait(
        docId: String, title: String, kind: com.cdcloud.medarchive.core.model.DocumentKind?,
        dateMillis: Long?, hospital: String?
    ): Result<Unit> = withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) {
        repo.updateDocumentMeta(docId, title, kind, dateMillis, hospital)
            .onSuccess { toast("已保存单据信息") }
            .onFailure { }
    }

    suspend fun reassignDocumentMemberAwait(docId: String, targetMemberId: String): Result<String> =
        withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) {
            repo.reassignDocumentMember(docId, targetMemberId)
        }

    fun saveManualEncounter(dateMillis: Long?, hospital: String, department: String, diagnosis: String, summary: String, type: String) {
        val mid = currentMember.value?.id ?: return
        viewModelScope.launch {
            runCancellableCatching {
                repo.createManualEncounter(mid, dateMillis, hospital, department, type, diagnosis, summary)
                toast("已记为一次看病")
            }.onFailure { toast("保存失败：${it.message}") }
        }
    }

    suspend fun addManualObservationAwait(
        memberId: String, indicatorName: String, value: String, unit: String,
        low: String, high: String, dateMillis: Long, encounterId: String?
    ): Result<Unit> = withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) {
        runCancellableCatching {
            val ind = repo.addManualObservation(memberId, indicatorName, value, unit, low, high, dateMillis, encounterId)
            toast("已记录「${ind.canonicalName}」到「${members.value.firstOrNull { it.id == memberId }?.displayName.orEmpty()}」")
        }
    }

    suspend fun updateObservationAwait(id: String, value: String, unit: String, low: String, high: String, observedAtMillis: Long, encounterId: String?): Result<Unit> =
        withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) {
            runCancellableCatching { repo.updateObservation(id, value, unit, low, high, observedAtMillis, encounterId); toast("已修改指标") }
        }

    suspend fun updateExpenseAwait(id: String, totalYuan: String, selfPayYuan: String, insuranceYuan: String, reimbursedYuan: String, status: String, dateMillis: Long?): Result<Unit> =
        withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) {
            runCancellableCatching {
                val total = MoneyParser.toCents(totalYuan) ?: throw IllegalArgumentException("请填写有效总金额")
                fun optYuan(s: String): Long? = if (s.isBlank()) null else (MoneyParser.toCents(s) ?: throw IllegalArgumentException("金额请填写数字"))
                val selfPay = optYuan(selfPayYuan)
                val insurance = optYuan(insuranceYuan)
                val reimbursed = optYuan(reimbursedYuan)
                repo.updateExpense(id, total, selfPay, insurance, reimbursed, status, dateMillis)
                toast("已更新费用与报销信息")
            }
        }

    suspend fun updateMedicationAwait(id: String, name: String, dosage: String, frequency: String, duration: String, startMillis: Long?): Result<Unit> =
        withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) {
            runCancellableCatching { repo.updateMedication(id, name, dosage, frequency, duration, startMillis); toast("已修改用药记录") }
        }

    suspend fun updateMemberAwait(member: MemberEntity, name: String, birthYearText: String, notes: String): Result<Unit> =
        withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) {
            runCancellableCatching {
                val year = birthYearText.trim().toIntOrNull() ?: if (birthYearText.isBlank()) null else throw IllegalArgumentException("出生年份请填 4 位数字")
                repo.updateMember(member.id, name, year, notes)
                toast("已更新成员「${name.trim()}」")
            }
        }

    private fun runMemberAction(errorPrefix: String, action: suspend () -> Unit) {
        viewModelScope.launch {
            runCancellableCatching { action() }.onFailure { e ->
                toast(if (e.message.isNullOrBlank()) errorPrefix else e.message ?: errorPrefix)
            }
        }
    }

    fun updateMember(member: MemberEntity, name: String, birthYearText: String, notes: String) = runMemberAction("保存成员信息失败") {
        val year = birthYearText.trim().toIntOrNull() ?: if (birthYearText.isBlank()) null else throw IllegalArgumentException("出生年份请填 4 位数字")
        repo.updateMember(member.id, name, year, notes)
        toast("已更新成员「${name.trim()}」")
    }

    fun updateEncounter(id: String, dateMillis: Long?, hospital: String, department: String, type: String, diagnosis: String, summary: String) =
        runMemberAction("修改看病记录失败") {
            repo.updateEncounter(id, dateMillis, hospital, department, type, diagnosis, summary)
            toast("已更新看病记录")
        }

    fun deleteEncounterKeepingData(id: String) = runMemberAction("删除失败") {
        repo.deleteEncounterKeepingData(id)
        toast("已删除该看病分组，原单据退回待整理")
    }

    fun updateObservation(id: String, value: String, unit: String, low: String, high: String, observedAtMillis: Long, encounterId: String?) =
        runMemberAction("修改指标失败") {
            repo.updateObservation(id, value, unit, low, high, observedAtMillis, encounterId)
            toast("已修改指标")
        }

    fun deleteObservation(id: String) = runMemberAction("删除指标失败") {
        repo.deleteObservation(id)
        toast("已删除这条指标记录")
    }

    fun updateExpense(id: String, totalYuan: String, selfPayYuan: String, insuranceYuan: String, reimbursedYuan: String, status: String, dateMillis: Long?) =
        runMemberAction("修改费用失败") {
            val total = MoneyParser.toCents(totalYuan) ?: throw IllegalArgumentException("请填写有效总金额")
            repo.updateExpense(id, total, MoneyParser.toCents(selfPayYuan), MoneyParser.toCents(insuranceYuan), MoneyParser.toCents(reimbursedYuan), status, dateMillis)
            toast("已更新费用与报销信息")
        }

    fun deleteExpense(id: String) = runMemberAction("删除费用失败") {
        repo.deleteExpense(id)
        toast("已删除这条费用记录")
    }

    fun updateMedication(id: String, name: String, dosage: String, frequency: String, duration: String, startMillis: Long?) =
        runMemberAction("修改用药失败") {
            repo.updateMedication(id, name, dosage, frequency, duration, startMillis)
            toast("已修改用药记录")
        }

    fun deleteMedication(id: String) = runMemberAction("删除用药失败") {
        repo.deleteMedication(id)
        toast("已删除这条用药记录")
    }

    fun exportBackup(password: String, target: Uri) {
        if (busyMessage.value != null) { toast("正在处理其他任务，请稍候"); return }
        viewModelScope.launch {
            busyMessage.value = "正在生成备份包，请稍候…"
            try {
                runCancellableCatching {
                    val outDir = java.io.File(getApplication<Application>().cacheDir, "backup_exports").apply { mkdirs() }
                    val stagedFile = withContext(Dispatchers.IO) { repo.exportBackupToFile(password, outDir) }
                    try {
                        val expectedLen = stagedFile.length()
                        val copied = withContext(Dispatchers.IO) {
                            val stream = getApplication<Application>().contentResolver.openOutputStream(target, "wt")
                                ?: throw IllegalStateException("无法写入目标位置，请检查存储空间或重新选择保存位置")
                            var total = 0L
                            stream.use { os ->
                                stagedFile.inputStream().use { input ->
                                    val buf = ByteArray(64 * 1024)
                                    while (true) {
                                        val n = input.read(buf)
                                        if (n < 0) break
                                        if (n > 0) { os.write(buf, 0, n); total += n }
                                    }
                                }
                                os.flush()
                            }
                            total
                        }
                        if (copied != expectedLen) error("备份写入不完整（已写 $copied 字节，应为 $expectedLen 字节），未标记成功")
                    } finally {
                        stagedFile.delete()
                    }
                    toast(if (password.isNotEmpty()) "加密备份已导出，请妥善保管" else "明文备份已导出（未设置密码）")
                }.onFailure { toast("导出失败：${it.message ?: "请重试"}") }
            } finally {
                busyMessage.value = null
            }
        }
    }

    /** 统一有界导入暂存：未知长度流按累计字节检查上限，超限立即停止并清理临时文件 */
    private suspend fun stageIncomingBackupFile(source: Uri): java.io.File = withContext(Dispatchers.IO) {
        val dir = java.io.File(getApplication<Application>().cacheDir, "backup_incoming").apply { mkdirs() }
        val dest = java.io.File(dir, "in_${java.util.UUID.randomUUID()}.lma-backup")
        try {
            val declaredLen = runCatching {
                getApplication<Application>().contentResolver.openAssetFileDescriptor(source, "r")?.use { it.length }
            }.getOrNull() ?: -1L
            if (declaredLen > MAX_BACKUP_CONTAINER_BYTES) {
                throw com.cdcloud.medarchive.core.backup.BackupArchiveCodec.BackupException(
                    "备份文件过大（超过 ${MAX_BACKUP_CONTAINER_BYTES / (1024 * 1024)} MB 安全上限），未导入任何档案"
                )
            }
            val input = getApplication<Application>().contentResolver.openInputStream(source)
                ?: throw IllegalArgumentException("无法读取备份文件")
            input.use {
                com.cdcloud.medarchive.core.backup.BackupArchiveCodec.copyToFileBounded(
                    it, dest, MAX_BACKUP_CONTAINER_BYTES
                )
            }
            dest
        } catch (e: Throwable) {
            dest.delete()
            throw e
        }
    }

    private suspend fun performImportBackupToSummary(source: Uri, password: String): ArchiveRepository.ImportSummary {
        val staged = stageIncomingBackupFile(source)
        try {
            return repo.importBackupFromFile(staged, password)
        } finally {
            staged.delete()
        }
    }

    suspend fun importBackupAwait(source: Uri, password: String): Result<String> = withContext(Dispatchers.IO) {
        if (busyMessage.value != null) return@withContext Result.failure(IllegalStateException("正在处理其他任务，请稍候"))
        busyMessage.value = "正在恢复备份，请勿退出…"
        try {
            runCancellableCatching {
                val summary = performImportBackupToSummary(source, password)
                buildString {
                    append("恢复完成：新合并 ${summary.importedDocs} 份单据（已有的重复文件自动跳过，未覆盖本机数据）")
                    if (summary.warnings.isNotEmpty()) {
                        append("。另有 ${summary.warnings.size} 处版本提示，原数据已保留")
                    }
                }
            }
        } finally {
            busyMessage.value = null
        }
    }

    fun importBackup(source: Uri, password: String) {
        if (busyMessage.value != null) { toast("正在处理其他任务，请稍候"); return }
        viewModelScope.launch {
            busyMessage.value = "正在恢复备份，请勿退出…"
            try {
                runCancellableCatching {
                    val summary = performImportBackupToSummary(source, password)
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
            } finally {
                busyMessage.value = null
            }
        }
    }

    companion object {
        /** 容器文件落盘暂存上限（解压后的单条目/累计解压上限在流式解码时另行检查，内存占用与包大小解耦） */
        const val MAX_BACKUP_CONTAINER_BYTES: Long = 2L * 1024 * 1024 * 1024

        fun pendingShareDir(context: android.content.Context): java.io.File =
            java.io.File(context.filesDir, "pending_share")
    }
}
