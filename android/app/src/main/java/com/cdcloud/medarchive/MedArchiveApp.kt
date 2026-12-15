package com.cdcloud.medarchive

import android.app.Application
import com.cdcloud.medarchive.data.ArchiveRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

class MedArchiveApp : Application() {
    val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val repository: ArchiveRepository by lazy { ArchiveRepository(this) }
    val lockManager: com.cdcloud.medarchive.security.AppLockManager by lazy {
        com.cdcloud.medarchive.security.AppLockManager(this)
    }
    private val ocrInFlight = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    val lastIngestResult = kotlinx.coroutines.flow.MutableStateFlow<com.cdcloud.medarchive.data.IngestBatchResult?>(null)

    override fun onCreate() {
        super.onCreate()
        appScope.launch(Dispatchers.IO) { repository.ensureSeedIndicators() }
    }

    /** 应用级后台 OCR：同一份单据正在识别时自动去重，避免分享拉起主界面与启动续跑重复识别 */
    fun recognizeDocumentInBackground(docId: String, bytes: ByteArray, mime: String) {
        if (!ocrInFlight.add(docId)) return
        appScope.launch(Dispatchers.IO) {
            try {
                runCatching {
                    val (text, engine) = com.cdcloud.medarchive.ocr.DocumentPipeline.recognizeBytes(bytes, mime, this@MedArchiveApp)
                    repository.saveRecognition(docId, text, engine, null)
                }.onFailure {
                    repository.saveRecognition(docId, null, "failed", it.message)
                }
            } finally {
                ocrInFlight.remove(docId)
            }
        }
    }
}
