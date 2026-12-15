package com.cdcloud.medarchive.data

import com.cdcloud.medarchive.MedArchiveApp
import com.cdcloud.medarchive.core.flow.ProductFlowHelpers
import com.cdcloud.medarchive.ocr.DocumentPipeline
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

data class IngestBatchResult(
    val memberId: String,
    val memberName: String,
    val summaryText: String,
    val added: List<Pair<String, String>>,
    val existing: List<Pair<String, String>>,
    val conflicts: List<Triple<String, String, String>>,
    val failed: List<String>
) {
    val hasIssues: Boolean get() = existing.isNotEmpty() || conflicts.isNotEmpty() || failed.isNotEmpty()
}

/**
 * 应用内导入、微信/小程序外部分享、暂存批次重试共用的逐份入库流程：
 * 每份文件独立保存并立即启动后台 OCR；跨成员重复、同成员已存在、读取失败均逐项记录，绝不因单份异常中断整批。
 */
object IngestCoordinator {
    suspend fun ingestPreparedFiles(
        app: MedArchiveApp,
        prepared: List<DocumentPipeline.PreparedFile>,
        memberId: String,
        memberName: String,
        preFailed: List<String> = emptyList(),
        stitchedSources: Int = 0,
        stitchedOutputs: Int = 0,
        onFileSettled: (DocumentPipeline.PreparedFile, Boolean) -> Unit = { _, _ -> }
    ): IngestBatchResult = withContext(Dispatchers.IO) {
        val added = ArrayList<Pair<String, String>>()
        val existing = ArrayList<Pair<String, String>>()
        val conflicts = ArrayList<Triple<String, String, String>>()
        val failed = ArrayList(preFailed)

        for (file in prepared) {
            runCatching { app.repository.ingestBytesDetailed(file.bytes, file.name, file.mime, memberId) }
                .onSuccess { outcome ->
                    when (outcome) {
                        is ArchiveRepository.IngestOutcome.Added -> {
                            added.add(outcome.doc.id to file.name)
                            app.recognizeDocumentInBackground(outcome.doc.id, file.bytes, file.mime)
                            onFileSettled(file, true)
                        }
                        is ArchiveRepository.IngestOutcome.Existing -> {
                            existing.add(outcome.doc.id to file.name)
                            onFileSettled(file, true)
                        }
                        is ArchiveRepository.IngestOutcome.CrossMemberConflict -> {
                            conflicts.add(Triple(outcome.existingDocId, file.name, outcome.ownerName))
                            onFileSettled(file, true)
                        }
                    }
                }
                .onFailure {
                    failed.add("${file.name}（${it.message ?: "写入失败"}）")
                    onFileSettled(file, false)
                }
        }

        val summary = ProductFlowHelpers.formatDetailedSummary(
            memberName = memberName,
            added = added.size,
            existing = existing.size,
            conflictCount = conflicts.size,
            conflictOwnerNames = conflicts.map { it.third },
            failed = failed.size,
            stitchedSourceCount = stitchedSources,
            stitchedOutputCount = stitchedOutputs
        )
        IngestBatchResult(memberId, memberName, summary, added, existing, conflicts, failed)
    }
}
