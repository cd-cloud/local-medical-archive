package com.cdcloud.medarchive

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Parcelable
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.lifecycle.lifecycleScope
import com.cdcloud.medarchive.data.AppDatabase
import com.cdcloud.medarchive.data.IngestCoordinator
import com.cdcloud.medarchive.ocr.DocumentPipeline
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

/**
 * 接收微信 / 小程序 / 相册「分享 → 就诊档案」：
 * 1. 归属明确（已选定正式成员或仅有唯一正式成员）时，走统一的逐份入库流程，每份落盘即启动后台 OCR，单份异常不中断整批；
 * 2. 未建档或多位家人未选定时，按独立批次复制到私有暂存区，绝不落入演示档案，主界面会提示选择归属；
 * 3. 若进程被杀，主 App 下次启动会自动续跑未完成的识别任务与未分配批次。
 */
class ShareInboxActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val app = application as MedArchiveApp
        val uris = extractUris(intent)
        if (uris.isEmpty()) {
            finish()
            return
        }
        lifecycleScope.launch {
            val members = withContext(Dispatchers.IO) { AppDatabase.get(this@ShareInboxActivity).memberDao().all() }
            val realMembers = members.filter { !it.isDemo }
            val member = realMembers.firstOrNull { it.id == app.lockManager.selectedMemberId } ?: realMembers.singleOrNull()

            if (member == null) {
                val batchId = "${System.currentTimeMillis()}_${UUID.randomUUID().toString().take(8)}"
                val staged = withContext(Dispatchers.IO) { stagePendingUris(uris, batchId) }
                if (staged > 0) {
                    val hint = if (realMembers.isEmpty()) "已接收 $staged 份单据，建立档案后自动导入"
                    else "已接收 $staged 份单据，请选择要保存到的家人档案"
                    Toast.makeText(this@ShareInboxActivity, hint, Toast.LENGTH_LONG).show()
                    startActivity(
                        Intent(this@ShareInboxActivity, MainActivity::class.java)
                            .putExtra(MainActivity.EXTRA_IMPORT_PENDING_SHARE, true)
                            .putExtra(MainActivity.EXTRA_PENDING_BATCH_ID, batchId)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                    )
                } else {
                    Toast.makeText(this@ShareInboxActivity, "无法读取分享的文件", Toast.LENGTH_SHORT).show()
                }
                finish()
                return@launch
            }

            val failedNames = ArrayList<String>()
            val prepared = withContext(Dispatchers.IO) {
                val raw = uris.mapIndexedNotNull { idx, uri ->
                    val pf = runCatching {
                        DocumentPipeline.readUriDownsampled(this@ShareInboxActivity, uri, contentResolver.getType(uri))
                    }.getOrNull()
                    if (pf == null) {
                        val name = DocumentPipeline.queryDisplayName(this@ShareInboxActivity, uri) ?: "第 ${idx + 1} 份文件"
                        failedNames.add("$name（无法读取）")
                    }
                    pf
                }
                DocumentPipeline.stitchConsecutiveImages(raw)
            }
            val result = IngestCoordinator.ingestPreparedFiles(
                app = app, prepared = prepared, memberId = member.id, memberName = member.displayName,
                preFailed = failedNames,
                stitchedSources = prepared.filter { it.mergedCount > 0 }.sumOf { it.mergedCount },
                stitchedOutputs = prepared.count { it.mergedCount > 0 }
            )
            app.enqueueIngestResult(result)
            Toast.makeText(this@ShareInboxActivity, result.summaryText, Toast.LENGTH_LONG).show()
            startActivity(
                Intent(this@ShareInboxActivity, MainActivity::class.java)
                    .putExtra(MainActivity.EXTRA_SHOW_INGEST_RESULT, true)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            )
            finish()
        }
    }

    private fun stagePendingUris(uris: List<Uri>, batchId: String): Int {
        val dir = File(MainViewModel.pendingShareDir(this), batchId).apply { mkdirs() }
        var count = 0
        for ((idx, uri) in uris.withIndex()) {
            val mime = contentResolver.getType(uri) ?: "image/jpeg"
            val ext = if (mime == "application/pdf") "pdf" else "img"
            val finalFile = File(dir, "${idx + 1}.$ext")
            val tmpFile = File(dir, "${idx + 1}.$ext.tmp")
            // 先写 .tmp，完整关闭后再原子改名发布；任何中断都清理半成品，绝不把截断 PDF 当成完整原件
            val ok = runCatching {
                contentResolver.openInputStream(uri)?.use { input ->
                    tmpFile.outputStream().use { output ->
                        input.copyTo(output)
                        output.flush()
                    }
                } ?: return@runCatching false
                if (!tmpFile.renameTo(finalFile)) return@runCatching false
                true
            }.getOrDefault(false)
            if (ok) count++ else tmpFile.delete()
        }
        if (count == 0) dir.deleteRecursively()
        return count
    }

    private fun extractUris(intent: Intent?): List<Uri> {
        if (intent == null) return emptyList()
        val out = ArrayList<Uri>()
        if (intent.action == Intent.ACTION_SEND) {
            @Suppress("DEPRECATION")
            (intent.getParcelableExtra<Parcelable>(Intent.EXTRA_STREAM) as? Uri)?.let { out.add(it) }
        } else if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            @Suppress("DEPRECATION")
            intent.getParcelableArrayListExtra<Parcelable>(Intent.EXTRA_STREAM)?.forEach { p ->
                (p as? Uri)?.let { out.add(it) }
            }
        }
        intent.data?.let { out.add(it) }
        return out
    }
}
