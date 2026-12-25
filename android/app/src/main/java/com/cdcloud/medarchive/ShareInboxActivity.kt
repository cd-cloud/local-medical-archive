package com.cdcloud.medarchive

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Parcelable
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.lifecycleScope
import com.cdcloud.medarchive.data.AppDatabase
import com.cdcloud.medarchive.data.IngestCoordinator
import com.cdcloud.medarchive.ocr.DocumentPipeline
import com.cdcloud.medarchive.ui.MainViewModel
import com.cdcloud.medarchive.ui.MedArchiveTheme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

/**
 * 接收微信 / 小程序 / 相册「分享 / 用其他应用打开 → 就诊档案」：
 * 1. 只有唯一一位正式成员时才直接入库；多位正式成员一律先暂存并由主界面弹窗请用户选择家人，避免按上次浏览成员串档；
 * 2. 绝不落入演示档案；全程显示不透明进度提示，避免透明窗口长时间无反馈被误以为没点上；
 * 3. 若进程被杀，主 App 下次启动会自动续跑未完成的识别任务与未分配批次。
 */
class ShareInboxActivity : ComponentActivity() {
    private val progressText = mutableStateOf("正在接收分享的文件…")

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MedArchiveTheme {
                Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                    Column(
                        Modifier.fillMaxSize().padding(32.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center
                    ) {
                        CircularProgressIndicator(modifier = Modifier.size(36.dp))
                        Spacer(Modifier.height(18.dp))
                        Text(progressText.value, style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center)
                        Spacer(Modifier.height(6.dp))
                        Text("文件只会保存在这台手机上", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }

        val app = application as MedArchiveApp
        val uris = extractUris(intent)
        if (uris.isEmpty()) {
            Toast.makeText(this, "没有读到可保存的文件，可回微信重试", Toast.LENGTH_LONG).show()
            finish()
            return
        }

        lifecycleScope.launch {
            val members = withContext(Dispatchers.IO) { AppDatabase.get(this@ShareInboxActivity).memberDao().all() }
            val realMembers = members.filter { !it.isDemo }
            // 仅在唯一一位正式成员时可直接归入；多成员一律先暂存由用户确认归属
            val member = if (realMembers.size == 1) realMembers.first() else null

            if (member == null) {
                progressText.value = "正在安全接收 ${uris.size} 份文件…"
                val batchId = "${System.currentTimeMillis()}_${UUID.randomUUID().toString().take(8)}"
                val staged = withContext(Dispatchers.IO) { stagePendingUris(uris, batchId) }
                if (staged > 0) {
                    val hint = if (realMembers.isEmpty()) "已接收 $staged 份单据，建立档案后即可导入"
                    else "已接收 $staged 份单据，请选择保存给哪位家人"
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

            progressText.value = "正在保存到「${member.displayName}」的档案…"
            val failedNames = ArrayList<String>()
            val prepared = withContext(Dispatchers.IO) {
                val raw = uris.mapIndexedNotNull { idx, uri ->
                    progressText.value = "正在读取第 ${idx + 1} / ${uris.size} 份文件…"
                    val pf = runCatching {
                        DocumentPipeline.readUriDownsampled(this@ShareInboxActivity, uri, contentResolver.getType(uri))
                    }.getOrNull()
                    if (pf == null) {
                        val name = DocumentPipeline.queryDisplayName(this@ShareInboxActivity, uri) ?: "第 ${idx + 1} 份文件"
                        failedNames.add("$name（无法读取）")
                    }
                    pf
                }
                progressText.value = "正在写入本机档案并检查连续截图…"
                DocumentPipeline.stitchConsecutiveImages(raw)
            }
            val result = IngestCoordinator.ingestPreparedFiles(
                app = app, prepared = prepared, memberId = member.id, memberName = member.displayName,
                preFailed = failedNames,
                stitchedSources = prepared.filter { it.mergedCount > 0 }.sumOf { it.mergedCount },
                stitchedOutputs = prepared.count { it.mergedCount > 0 }
            )
            app.enqueueIngestResult(result)
            Toast.makeText(this@ShareInboxActivity, "已保存到「${member.displayName}」的档案", Toast.LENGTH_LONG).show()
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
            progressText.value = "正在接收第 ${idx + 1} / ${uris.size} 份文件…"
            val mime = contentResolver.getType(uri) ?: ""
            val ext = if (mime == "application/pdf") "pdf" else "img"
            val finalFile = File(dir, "${idx + 1}.$ext")
            val tmpFile = File(dir, "${idx + 1}.$ext.tmp")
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
        val out = LinkedHashSet<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                (intent.getParcelableExtra<Parcelable>(Intent.EXTRA_STREAM) as? Uri)?.let { out.add(it) }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra<Parcelable>(Intent.EXTRA_STREAM)?.forEach { p ->
                    (p as? Uri)?.let { out.add(it) }
                }
            }
            Intent.ACTION_VIEW -> intent.data?.let { out.add(it) }
        }
        intent.clipData?.let { clip ->
            for (i in 0 until clip.itemCount) clip.getItemAt(i)?.uri?.let { out.add(it) }
        }
        return out.toList()
    }
}
