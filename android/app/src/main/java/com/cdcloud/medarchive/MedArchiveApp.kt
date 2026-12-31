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
    private val ingestResultQueue = java.util.concurrent.ConcurrentLinkedQueue<com.cdcloud.medarchive.data.IngestBatchResult>()
    val ingestResults = kotlinx.coroutines.flow.MutableStateFlow<List<com.cdcloud.medarchive.data.IngestBatchResult>>(emptyList())

    /** 多个批次同时完成时排队展示，避免后一批覆盖前一批尚未阅读的失败/冲突明细 */
    fun enqueueIngestResult(result: com.cdcloud.medarchive.data.IngestBatchResult) {
        ingestResultQueue.add(result)
        ingestResults.value = ingestResultQueue.toList()
    }

    fun dismissFirstIngestResult() {
        ingestResultQueue.poll()
        ingestResults.value = ingestResultQueue.toList()
    }

    fun dismissSpecificIngestResult(target: com.cdcloud.medarchive.data.IngestBatchResult) {
        ingestResultQueue.remove(target)
        ingestResults.value = ingestResultQueue.toList()
    }

    override fun onCreate() {
        super.onCreate()
        var startedActivities = 0
        registerActivityLifecycleCallbacks(object : android.app.Application.ActivityLifecycleCallbacks {
            override fun onActivityCreated(activity: android.app.Activity, savedInstanceState: android.os.Bundle?) = Unit
            override fun onActivitySaveInstanceState(activity: android.app.Activity, outState: android.os.Bundle) = Unit
            override fun onActivityDestroyed(activity: android.app.Activity) = Unit
            override fun onActivityStarted(activity: android.app.Activity) {
                val wasZero = startedActivities == 0
                startedActivities++
                if (wasZero) lockManager.onForeground()
            }
            override fun onActivityResumed(activity: android.app.Activity) = Unit
            override fun onActivityPaused(activity: android.app.Activity) = Unit
            override fun onActivityStopped(activity: android.app.Activity) {
                startedActivities = (startedActivities - 1).coerceAtLeast(0)
                if (startedActivities == 0) lockManager.onBackground()
            }
        })
        appScope.launch(Dispatchers.IO) { repository.ensureSeedIndicators() }
    }

    /** 测试专用：摄入合法真实 PDF 但不测 OCR 回写的单测置 true，避免后台 ML Kit 原生线程跨测试类驻留（默认 false 生产与普通单测不变） */
    @Volatile
    internal var suppressBackgroundOcrForTest: Boolean = false

    /** 应用级后台 OCR：同一份单据正在识别时自动去重，避免分享拉起主界面与启动续跑重复识别 */
    fun recognizeDocumentInBackground(docId: String, bytes: ByteArray, mime: String) {
        if (suppressBackgroundOcrForTest) return
        if (!ocrInFlight.add(docId)) return
        appScope.launch(Dispatchers.IO) {
            try {
                try {
                    val (text, engine) = com.cdcloud.medarchive.ocr.DocumentPipeline.recognizeBytes(bytes, mime, this@MedArchiveApp)
                    repository.saveRecognition(docId, text, engine, null)
                } catch (e: kotlinx.coroutines.CancellationException) {
                    throw e
                } catch (e: Exception) {
                    repository.saveRecognition(docId, null, "failed", e.message)
                }
            } finally {
                ocrInFlight.remove(docId)
            }
        }
    }
}
