package com.cdcloud.medarchive.data

import com.cdcloud.medarchive.MedArchiveApp
import com.cdcloud.medarchive.core.flow.ProductFlowHelpers
import com.cdcloud.medarchive.ocr.DocumentPipeline
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

data class IngestConflictItem(
    val existingDocId: String,
    val fileName: String,
    val ownerMemberId: String,
    val ownerName: String
)

data class IngestBatchResult(
    val memberId: String,
    val memberName: String,
    val summaryText: String,
    val added: List<Pair<String, String>>,
    val existing: List<Pair<String, String>>,
    val conflicts: List<IngestConflictItem>,
    val failed: List<String>,
    val targetEncounterId: String? = null,
    val attachedDocIds: List<String> = emptyList(),
    val targetMissingCount: Int = 0
) {
    val hasIssues: Boolean get() = existing.isNotEmpty() || conflicts.isNotEmpty() || failed.isNotEmpty()
    val attachedCount: Int get() = attachedDocIds.size
    val inboxSavedCount: Int get() = (added.size - attachedDocIds.size).coerceAtLeast(0)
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
        encounterId: String? = null,
        onFileSettled: (DocumentPipeline.PreparedFile, Boolean) -> Unit = { _, _ -> }
    ): IngestBatchResult = withContext(Dispatchers.IO) {
        val added = ArrayList<Pair<String, String>>()
        val existing = ArrayList<Pair<String, String>>()
        val conflicts = ArrayList<IngestConflictItem>()
        val failed = ArrayList(preFailed)
        val attachedIds = ArrayList<String>()
        var targetMissingCount = 0

        for (file in prepared) {
            try {
                val outcome = app.repository.ingestBytesDetailed(file.bytes, file.name, file.mime, memberId, encounterId)
                when (outcome) {
                    is ArchiveRepository.IngestOutcome.Added -> {
                        added.add(outcome.doc.id to file.name)
                        if (outcome.attachedEncounterId != null) attachedIds.add(outcome.doc.id)
                        if (outcome.targetMissing) targetMissingCount++
                        app.recognizeDocumentInBackground(outcome.doc.id, file.bytes, file.mime)
                        onFileSettled(file, true)
                    }
                    is ArchiveRepository.IngestOutcome.Existing -> {
                        existing.add(outcome.doc.id to file.name)
                        onFileSettled(file, true)
                    }
                    is ArchiveRepository.IngestOutcome.CrossMemberConflict -> {
                        conflicts.add(IngestConflictItem(outcome.existingDocId, file.name, outcome.ownerMemberId, outcome.ownerName))
                        onFileSettled(file, true)
                    }
                }
            } catch (e: kotlinx.coroutines.CancellationException) {
                // 协程取消必须立即向上传播，不能当成普通写入失败继续处理剩余文件
                throw e
            } catch (e: Exception) {
                failed.add("${file.name}（${e.message ?: "写入失败"}）")
                onFileSettled(file, false)
            }
        }

        val baseSummary = if (encounterId != null && attachedIds.isNotEmpty()) {
            buildString {
                append("已添加 ${attachedIds.size} 份文件到本次就诊")
                val inboxCount = added.size - attachedIds.size
                if (inboxCount > 0) append("，另 $inboxCount 份已存到档案")
                if (existing.isNotEmpty()) append("，已有 ${existing.size} 份")
                if (failed.isNotEmpty()) append("，${failed.size} 份未读入")
            }
        } else {
            ProductFlowHelpers.formatDetailedSummary(
                memberName = memberName,
                added = added.size,
                existing = existing.size,
                conflictCount = conflicts.size,
                conflictOwnerNames = conflicts.map { it.ownerName },
                failed = failed.size,
                stitchedSourceCount = stitchedSources,
                stitchedOutputCount = stitchedOutputs
            )
        }
        val summary = if (targetMissingCount > 0) "$baseSummary（目标就诊已变动，部分文件先存到待整理）" else baseSummary
        IngestBatchResult(
            memberId, memberName, summary, added, existing, conflicts, failed,
            targetEncounterId = encounterId, attachedDocIds = attachedIds, targetMissingCount = targetMissingCount
        )
    }
}
