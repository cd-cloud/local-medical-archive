package com.cdcloud.medarchive.core.parser

object ObservationAbnormality {
    private val positiveSymbol = Regex("^(?:\\([+＋]{1,4}\\)|（[+＋]{1,4}）|[+＋]{1,4}|[1-4][+＋]|[+＋][-－]|±)$")
    private val normalPhrases = listOf("未见明显异常", "未见异常", "无明显异常", "无异常", "正常", "阴性", "未检出", "未见阳性")

    fun isAbnormalText(raw: String?): Boolean {
        val t = raw?.trim().orEmpty()
        if (t.isEmpty()) return false
        for (clauseRaw in t.split('，', ',', '；', ';', '。', '\n')) {
            var clause = clauseRaw.trim()
            if (clause.isEmpty()) continue
            for (phrase in normalPhrases) clause = clause.replace(phrase, "")
            clause = clause.trim()
            if (clause.isEmpty()) continue
            if (listOf("阳性", "异常", "检出", "偏高", "偏低", "增高", "降低").any { clause.contains(it) }) return true
            if (positiveSymbol.containsMatchIn(clause)) return true
        }
        return false
    }

    fun flag(
        valueNumeric: Double?, valueText: String?,
        referenceLow: Double?, referenceHigh: Double?, explicitFlag: String? = null
    ): String? {
        if (explicitFlag == "↑" || explicitFlag == "↓") return explicitFlag
        if (valueNumeric != null) {
            if (referenceHigh != null && valueNumeric > referenceHigh) return "↑"
            if (referenceLow != null && valueNumeric < referenceLow) return "↓"
            return null
        }
        return if (isAbnormalText(valueText)) "!" else null
    }

    fun isAbnormal(
        valueNumeric: Double?, valueText: String?,
        referenceLow: Double?, referenceHigh: Double?, explicitFlag: String? = null
    ): Boolean = flag(valueNumeric, valueText, referenceLow, referenceHigh, explicitFlag) != null
}
