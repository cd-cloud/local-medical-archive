package com.cdcloud.medarchive.core.flow

import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.ParsedCandidate

/** 仅生成对照清单。换 ID 的指标须名称和单位唯一匹配，并由用户明确选择。 */
class ReviewConflictPlan(
    baseline: List<ParsedCandidate>,
    local: List<ParsedCandidate>,
    val latest: List<ParsedCandidate>,
    val confirmed: Set<Int>,
    val rejected: Set<Int>
) {
    data class Edit(val local: ParsedCandidate, val target: Int?, val locked: Boolean)

    private val originals = baseline.associateBy { it.id }
    private val latestIndices = latest.indices.associateBy { latest[it].id }
    private val locked = confirmed + rejected
    private fun ParsedCandidate.key() = when (kind) {
        CandidateKind.OBSERVATION -> name?.trim()?.takeIf { it.isNotEmpty() }?.let { it to unit.orEmpty().trim() }
        else -> null
    }
    private val newByKey = latest.indices.groupBy { latest[it].key() }
    private val oldByKey = baseline.groupBy { it.key() }
    val edits = local.filter { it != originals[it.id] }.map { item ->
        val index = latestIndices[item.id] ?: item.key()?.let { key ->
            if (oldByKey[key]?.singleOrNull()?.id == item.id) {
                newByKey[key]?.singleOrNull()?.takeIf { latest[it].id !in originals }
            } else null
        }
        Edit(item, index, index != null && index in locked)
    }
    val changed = latest.filterIndexed { i, item -> originals[item.id] != item || i in locked }
    val removed = baseline.filter { it.id !in latestIndices }

    fun resolve(keep: Set<String>): List<ParsedCandidate> {
        val result = latest.toMutableList()
        for ((item, index, protected) in edits) {
            if (protected || item.id !in keep) continue
            if (index == null) {
                result.add(item.copy(provider = "manual_add"))
            } else {
                result[index] = item.copy(id = latest[index].id)
            }
        }
        return result
    }
}
