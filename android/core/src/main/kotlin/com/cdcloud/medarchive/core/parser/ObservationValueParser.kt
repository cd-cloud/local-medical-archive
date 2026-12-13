package com.cdcloud.medarchive.core.parser

object ObservationValueParser {
    data class Parsed(val numeric: Double?, val text: String?)
    data class Validated(val numeric: Double?, val text: String?, val low: Double?, val high: Double?)

    class InputException(message: String) : IllegalArgumentException(message)

    fun parse(raw: String): Parsed {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed.length > 500) return Parsed(null, null)
        trimmed.toDoubleOrNull()?.let { return if (it.isFinite()) Parsed(it, null) else Parsed(null, null) }
        val first = trimmed.first()
        if (first in "<>≤≥") {
            val afterFirst = trimmed.drop(1)
            val numberPart = if ((first == '<' || first == '>') && afterFirst.startsWith("=")) {
                afterFirst.drop(1).trim()
            } else {
                afterFirst.trim()
            }
            if (numberPart.isEmpty() || numberPart.startsWith("=") || numberPart.any { it in "<>≤≥" }) {
                return Parsed(null, null)
            }
            val num = numberPart.toDoubleOrNull()
            return if (num != null && num.isFinite()) Parsed(num, trimmed) else Parsed(null, null)
        }
        if (first == '=' || trimmed.any { it in "<>≤≥" }) return Parsed(null, null)
        return Parsed(null, trimmed)
    }

    fun validated(value: String, low: String, high: String): Validated {
        val parsed = parse(value)
        if (parsed.numeric == null && parsed.text == null) {
            throw InputException("请填写有效结果")
        }
        fun bound(raw: String): Double? {
            val t = raw.trim()
            if (t.isEmpty()) return null
            val n = t.toDoubleOrNull()
            if (n == null || !n.isFinite()) throw InputException("参考范围请填数字")
            return n
        }
        val lo = bound(low)
        val hi = bound(high)
        if (lo != null && hi != null && lo > hi) throw InputException("参考范围反了")
        return Validated(parsed.numeric, parsed.text, lo, hi)
    }
}
