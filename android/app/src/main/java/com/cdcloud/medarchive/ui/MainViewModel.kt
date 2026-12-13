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

    val currentMember: StateFlow<MemberEntity?> = combine(members, selectedMemberId) { list, id ->
        list.firstOrNull { it.id == id } ?: list.firstOrNull()
    }.stateIn(viewModelScope, SharingStarted.Eagerly, null)

    init {
        viewModelScope.launch {
            withContext(Dispatchers.IO) { repo.ensureSeedIndicators() }
            seedReady.value = true
        }
        viewModelScope.launch {
            members.collect { list ->
                if (list.isNotEmpty() && list.none { it.id == selectedMemberId.value }) {
                    selectMember(list.first().id)
                }
            }
        }
    }

    fun toast(msg: String) { toastMessage.value = msg }
    fun consumeToast() { toastMessage.value = null }

    fun selectMember(id: String) {
        selectedMemberId.value = id
        lockManager.selectedMemberId = id
    }

    fun createMember(name: String, exitDemo: Boolean = false) {
        if (name.isBlank()) return
        viewModelScope.launch {
            val m = if (exitDemo) repo.clearDemoAndCreateOwn(name) else repo.createMember(name)
            selectMember(m.id)
            toast("已建立「${m.displayName}」的档案")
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

    fun importUris(uris: List<Uri>) {
        val memberId = currentMember.value?.id ?: return
        if (uris.isEmpty()) return
        viewModelScope.launch {
            toast("正在读取单据…")
            val prepared = withContext(Dispatchers.IO) {
                val raw = uris.mapNotNull { uri ->
                    DocumentPipeline.readUriDownsampled(getApplication(), uri, getApplication<Application>().contentResolver.getType(uri))
                }
                DocumentPipeline.stitchConsecutiveImages(raw)
            }
            val ids = ArrayList<String>()
            val stitched = prepared.sumOf { it.mergedCount }
            for (f in prepared) {
                val doc = repo.ingestBytes(f.bytes, f.name, f.mime, memberId) ?: continue
                ids.add(doc.id)
                launch(Dispatchers.IO) {
                    runCatching {
                        val (text, engine) = DocumentPipeline.recognizeBytes(f.bytes, f.mime, getApplication())
                        repo.saveRecognition(doc.id, text, engine, null)
                    }.onFailure {
                        repo.saveRecognition(doc.id, null, "failed", it.message)
                    }
                }
            }
            if (ids.isNotEmpty()) {
                if (stitched > 0) toast("已自动拼接 $stitched 张重叠截图为长报告")
                enqueueReview(ids)
            } else {
                toast("原件已存在或无法读取")
            }
        }
    }

    fun importScannedPages(paths: List<String>) {
        val memberId = currentMember.value?.id ?: return
        if (paths.isEmpty()) return
        viewModelScope.launch {
            val ids = ArrayList<String>()
            for ((idx, path) in paths.withIndex()) {
                val file = File(path)
                if (!file.exists()) continue
                val bytes = withContext(Dispatchers.IO) {
                    val bmp = DocumentPipeline.decodeDownsampled(file.readBytes(), 2800) ?: return@withContext null
                    DocumentPipeline.toJpeg(bmp, 86)
                } ?: continue
                file.delete()
                val doc = repo.ingestBytes(bytes, "扫描单据-${idx + 1}.jpg", "image/jpeg", memberId) ?: continue
                ids.add(doc.id)
                launch(Dispatchers.IO) {
                    runCatching {
                        val (text, engine) = DocumentPipeline.recognizeBytes(bytes, "image/jpeg", getApplication())
                        repo.saveRecognition(doc.id, text, engine, null)
                    }.onFailure {
                        repo.saveRecognition(doc.id, null, "failed", it.message)
                    }
                }
            }
            if (ids.isNotEmpty()) enqueueReview(ids)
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
            repo.organizeDocuments(emptyList(), mid, dateMillis, hospital, diagnosis, null, type)
            toast("已记为一次看病")
        }
    }

    fun addManualObservation(indicatorName: String, value: String, unit: String, low: String, high: String, dateMillis: Long, encounterId: String?) {
        val mid = currentMember.value?.id ?: return
        viewModelScope.launch {
            runCatching {
                val parsed = com.cdcloud.medarchive.core.parser.ObservationValueParser.validated(value, low, high)
                val ind = repo.findOrCreateIndicator(indicatorName)
                repo.organizeDocuments(emptyList(), mid, null, null, null, encounterId)
                withContext(Dispatchers.IO) {
                    AppDatabase.get(getApplication()).observationDao().upsert(
                        ObservationEntity(
                            memberId = mid, encounterId = encounterId, indicatorId = ind.id, observedAt = dateMillis,
                            valueNumeric = parsed.numeric, valueText = parsed.text, unit = unit.ifBlank { null },
                            referenceLow = parsed.low, referenceHigh = parsed.high
                        )
                    )
                }
                toast("已记录「${ind.canonicalName}」")
            }.onFailure { toast(it.message ?: "请检查输入") }
        }
    }

    fun exportBackup(password: String, target: Uri) {
        viewModelScope.launch {
            runCatching {
                val bytes = repo.exportBackup(password)
                withContext(Dispatchers.IO) {
                    getApplication<Application>().contentResolver.openOutputStream(target)?.use { it.write(bytes) }
                }
                toast("加密备份已导出，请妥善保管")
            }.onFailure { toast("导出失败：${it.message}") }
        }
    }

    fun importBackup(source: Uri, password: String) {
        viewModelScope.launch {
            runCatching {
                val bytes = withContext(Dispatchers.IO) {
                    getApplication<Application>().contentResolver.openInputStream(source)?.use { it.readBytes() }
                } ?: error("无法读取备份文件")
                val count = repo.importBackup(bytes, password)
                toast("备份恢复完成，新增 $count 份单据")
            }.onFailure { toast(it.message ?: "备份恢复失败") }
        }
    }
}
