package com.cdcloud.medarchive.ui

import java.util.UUID

/**
 * 一次未完成的选择器导入请求：只保存 ID 与来源，跨旋转/重建恢复，不保存位图或 URI。
 * 每次最多存在一个未结束请求；选择器回调、取消或启动失败时立即清除。
 */
data class AttachRequest(
    val requestId: String = UUID.randomUUID().toString(),
    val memberId: String,
    val encounterId: String? = null,
    val source: String = "home"
) {
    fun encode(): String = listOf(requestId, memberId, encounterId.orEmpty(), source)
        .joinToString("|") { it.replace("|", "") }

    companion object {
        fun decode(raw: String): AttachRequest? {
            val parts = raw.split('|')
            if (parts.size != 4 || parts[0].isBlank() || parts[1].isBlank()) return null
            return AttachRequest(parts[0], parts[1], parts[2].ifEmpty { null }, parts[3].ifEmpty { "home" })
        }
    }
}

sealed interface AttachUiEvent {
    data class Snackbar(
        val message: String,
        val actionLabel: String? = null,
        val undoToken: com.cdcloud.medarchive.data.ArchiveRepository.AttachToken? = null,
        val groupUndoReceipt: com.cdcloud.medarchive.data.ArchiveRepository.GroupAttachReceipt? = null,
        val preferRootHost: Boolean = false
    ) : AttachUiEvent
}
