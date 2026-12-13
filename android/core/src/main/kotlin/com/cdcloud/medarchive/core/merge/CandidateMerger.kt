package com.cdcloud.medarchive.core.merge

import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.ParsedCandidate

/**
 * 多页/重叠截图合并时的候选归并规则（与 iOS ArchiveRepository.mergeDocument 一致）：
 * - 日期、医院、单据类型属于单值字段，以第一张有效候选为准；
 * - 同一指标（同名 + 同结果 + 同单位）只保留一条，并补齐另一侧更完整的参考范围/异常标记；
 * - 完整继承两张单据的人工确认 / 忽略状态并重映射下标。
 */
object CandidateMerger {
    data class Merged(
        val candidates: List<ParsedCandidate>,
        val confirmedIndices: List<Int>,
        val rejectedIndices: List<Int>
    )

    fun merge(
        target: List<ParsedCandidate>, targetConfirmed: List<Int>, targetRejected: List<Int>,
        source: List<ParsedCandidate>, sourceConfirmed: List<Int>, sourceRejected: List<Int>
    ): Merged {
        val merged = target.toMutableList()
        val confirmed = targetConfirmed.filter { it in target.indices }.toMutableList()
        val rejected = targetRejected.filter { it in target.indices }.toMutableList()
        val singletonKinds = setOf(CandidateKind.DATE, CandidateKind.HOSPITAL, CandidateKind.DOCUMENT_TYPE)
        val activeSingletons = HashSet<CandidateKind>()
        val obsIndex = HashMap<String, Int>()

        for ((i, cand) in merged.withIndex()) {
            if (i !in rejected && cand.kind in singletonKinds) activeSingletons.add(cand.kind)
            cand.observationDedupKey?.let { key -> if (!obsIndex.containsKey(key)) obsIndex[key] = i }
        }

        for ((idx, cand) in source.withIndex()) {
            val isConf = idx in sourceConfirmed
            val isRej = idx in sourceRejected
            val obsKey = cand.observationDedupKey
            val existingIdx = obsKey?.let { obsIndex[it] }
            if (existingIdx != null) {
                val old = merged[existingIdx]
                merged[existingIdx] = old.copy(
                    referenceLow = old.referenceLow ?: cand.referenceLow,
                    referenceHigh = old.referenceHigh ?: cand.referenceHigh,
                    referenceText = old.referenceText ?: cand.referenceText,
                    flag = old.flag ?: cand.flag,
                    loinc = old.loinc ?: cand.loinc
                )
                if (isConf && existingIdx !in rejected && existingIdx !in confirmed) confirmed.add(existingIdx)
                if (isRej && existingIdx !in confirmed && existingIdx !in rejected) rejected.add(existingIdx)
                continue
            }
            if (cand.kind in singletonKinds && cand.kind in activeSingletons && !isRej) continue

            val newIdx = merged.size
            merged.add(cand)
            if (obsKey != null) obsIndex[obsKey] = newIdx
            if (cand.kind in singletonKinds && !isRej) activeSingletons.add(cand.kind)
            if (isConf) confirmed.add(newIdx) else if (isRej) rejected.add(newIdx)
        }
        return Merged(merged, confirmed.distinct().sorted(), rejected.distinct().sorted())
    }
}
