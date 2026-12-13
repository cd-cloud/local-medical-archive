package com.cdcloud.medarchive

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Parcelable
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.lifecycle.lifecycleScope
import com.cdcloud.medarchive.data.AppDatabase
import com.cdcloud.medarchive.ocr.DocumentPipeline
import com.cdcloud.medarchive.ui.MainViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/**
 * 接收微信 / 小程序 / 相册「分享 → 就诊档案」：
 * 1. 在 URI 授权有效期内先把文件复制到私有暂存区（用户尚未建档时不会丢失，也不会落入演示档案）；
 * 2. 已建档则自动拼接连续重叠截图、入库，并用应用级协程执行后台 OCR（Activity 关闭或切后台不会取消）；
 * 3. 若进程被杀，主 App 下次启动会自动续跑未完成的识别任务。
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
            val member = members.firstOrNull { it.id == app.lockManager.selectedMemberId } ?: members.firstOrNull()

            if (member == null) {
                val staged = withContext(Dispatchers.IO) { stagePendingUris(uris) }
                if (staged > 0) {
                    Toast.makeText(this@ShareInboxActivity, "已接收 $staged 份单据，建立档案后自动导入", Toast.LENGTH_LONG).show()
                    startActivity(
                        Intent(this@ShareInboxActivity, MainActivity::class.java)
                            .putExtra(MainActivity.EXTRA_IMPORT_PENDING_SHARE, true)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                    )
                } else {
                    Toast.makeText(this@ShareInboxActivity, "无法读取分享的文件", Toast.LENGTH_SHORT).show()
                }
                finish()
                return@launch
            }

            val prepared = withContext(Dispatchers.IO) {
                val raw = uris.mapNotNull { uri ->
                    DocumentPipeline.readUriDownsampled(this@ShareInboxActivity, uri, contentResolver.getType(uri))
                }
                DocumentPipeline.stitchConsecutiveImages(raw)
            }
            val ingested = ArrayList<Pair<String, DocumentPipeline.PreparedFile>>()
            for (file in prepared) {
                val doc = app.repository.ingestBytes(file.bytes, file.name, file.mime, member.id) ?: continue
                ingested.add(doc.id to file)
            }
            val ids = ingested.map { it.first }
            // 挂在 Application 作用域：分享页 finish() 或切后台不会中断 OCR
            for ((docId, file) in ingested) {
                app.appScope.launch(Dispatchers.IO) {
                    runCatching {
                        val (text, engine) = DocumentPipeline.recognizeBytes(file.bytes, file.mime, app)
                        app.repository.saveRecognition(docId, text, engine, null)
                    }.onFailure {
                        app.repository.saveRecognition(docId, null, "failed", it.message)
                    }
                }
            }
            if (ids.isEmpty()) {
                Toast.makeText(this@ShareInboxActivity, "分享的原件已存在或无法读取", Toast.LENGTH_SHORT).show()
            } else {
                val stitched = prepared.sumOf { it.mergedCount }
                val hint = if (stitched > 0) "（$stitched 张重叠截图已自动拼为长报告）" else ""
                Toast.makeText(this@ShareInboxActivity, "已存入 ${ids.size} 份单据$hint", Toast.LENGTH_SHORT).show()
            }
            startActivity(
                Intent(this@ShareInboxActivity, MainActivity::class.java)
                    .putStringArrayListExtra(MainActivity.EXTRA_REVIEW_DOC_IDS, ArrayList(ids))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            )
            finish()
        }
    }

    private fun stagePendingUris(uris: List<Uri>): Int {
        val dir = MainViewModel.pendingShareDir(this).apply { mkdirs() }
        var count = 0
        for ((idx, uri) in uris.withIndex()) {
            runCatching {
                val mime = contentResolver.getType(uri) ?: "image/jpeg"
                val ext = if (mime == "application/pdf") "pdf" else "img"
                val file = File(dir, "${System.currentTimeMillis()}_${idx}.$ext")
                contentResolver.openInputStream(uri)?.use { input ->
                    file.outputStream().use { output -> input.copyTo(output) }
                } ?: return@runCatching
                count++
            }
        }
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
