package com.cdcloud.medarchive

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Parcelable
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.lifecycle.lifecycleScope
import com.cdcloud.medarchive.data.MemberEntity
import com.cdcloud.medarchive.ocr.DocumentPipeline
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 接收微信 / 小程序 / 相册「分享 → 就诊档案」，自动拼接连续重叠截图后入库识别，并打开主 App 核对 */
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
            app.repository.ensureSeedIndicators()
            val member: MemberEntity = app.repository.members.let { flow ->
                var current: MemberEntity? = null
                flow.collect { list ->
                    val selected = list.firstOrNull { it.id == app.lockManager.selectedMemberId } ?: list.firstOrNull()
                    current = selected
                    return@collect
                }
                current
            } ?: app.repository.loadDemoIfNeeded()

            val prepared = withContext(Dispatchers.IO) {
                val raw = uris.mapNotNull { uri ->
                    val mime = contentResolver.getType(uri)
                    DocumentPipeline.readUriDownsampled(this@ShareInboxActivity, uri, mime)
                }
                DocumentPipeline.stitchConsecutiveImages(raw)
            }
            val ids = ArrayList<String>()
            for (file in prepared) {
                val doc = app.repository.ingestBytes(file.bytes, file.name, file.mime, member.id) ?: continue
                ids.add(doc.id)
                launch(Dispatchers.IO) {
                    runCatching {
                        val (text, engine) = DocumentPipeline.recognizeBytes(file.bytes, file.mime, this@ShareInboxActivity)
                        app.repository.saveRecognition(doc.id, text, engine, null)
                    }.onFailure {
                        app.repository.saveRecognition(doc.id, null, "failed", it.message)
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
                    .putStringArrayListExtra(MainActivity.EXTRA_REVIEW_DOC_IDS, ids)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            )
            finish()
        }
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
