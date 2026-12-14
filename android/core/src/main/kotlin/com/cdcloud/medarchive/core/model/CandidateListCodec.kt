package com.cdcloud.medarchive.core.model

import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/**
 * 容错候选解码（对齐 iOS DecodedCandidates）：
 * 桌面旧备份中的 action_item 或未来新增未知候选类型不会导致整包候选丢失；
 * 跳过已下线条目时同步重映射 confirmedIndices / rejectedIndices，完整保留人工核对状态。
 */
object CandidateListCodec {
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }

    data class Decoded(
        val candidates: List<ParsedCandidate>,
        val confirmedIndices: List<Int>,
        val rejectedIndices: List<Int>
    )

    fun decode(rawJson: String?, confirmed: List<Int>, rejected: List<Int>): Decoded {
        if (rawJson.isNullOrBlank()) return Decoded(emptyList(), confirmed, rejected)
        val rawList = runCatching { json.decodeFromString<List<ParsedCandidate>>(rawJson) }.getOrElse {
            return Decoded(emptyList(), confirmed, rejected)
        }
        return filterAndRemap(rawList, confirmed, rejected)
    }

    fun filterAndRemap(list: List<ParsedCandidate>, confirmed: List<Int>, rejected: List<Int>): Decoded {
        val kept = ArrayList<ParsedCandidate>()
        val indexMap = HashMap<Int, Int>()
        for ((oldIdx, cand) in list.withIndex()) {
            if (cand.kind == CandidateKind.UNKNOWN || cand.kind == CandidateKind.ACTION_ITEM) continue
            indexMap[oldIdx] = kept.size
            kept.add(cand)
        }
        return Decoded(
            candidates = kept,
            confirmedIndices = confirmed.mapNotNull { indexMap[it] }.distinct().sorted(),
            rejectedIndices = rejected.mapNotNull { indexMap[it] }.distinct().sorted()
        )
    }

    fun encode(list: List<ParsedCandidate>): String = json.encodeToString(list)

    /** 仅当全部候选都已确认或忽略时才算核对完成；只处理了一部分时仍应保留「核对」入口 */
    fun isReviewComplete(candidateCount: Int, confirmed: List<Int>, rejected: List<Int>): Boolean {
        if (candidateCount <= 0) return true
        val handled = (confirmed.toSet() + rejected.toSet()).count { it in 0 until candidateCount }
        return handled >= candidateCount
    }
}
