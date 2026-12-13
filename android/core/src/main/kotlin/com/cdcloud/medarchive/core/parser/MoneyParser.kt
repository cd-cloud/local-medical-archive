package com.cdcloud.medarchive.core.parser

import java.math.BigDecimal
import java.math.RoundingMode

object MoneyParser {
    private val grouped = Regex("^\\d{1,3}(?:,\\d{3})+(?:\\.\\d{1,4})?$")
    private val plain = Regex("^\\d+(?:\\.\\d{1,4})?$")

    fun toCents(raw: String?): Long? {
        val trimmed = raw?.replace("¥", "")?.replace("￥", "")?.replace("元", "")?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        val normalized = if (trimmed.contains(",")) {
            if (!grouped.matches(trimmed)) return null
            trimmed.replace(",", "")
        } else trimmed
        if (!plain.matches(normalized)) return null
        val dec = normalized.toBigDecimalOrNull() ?: return null
        if (dec < BigDecimal.ZERO || dec > BigDecimal(1_000_000_000L)) return null
        return dec.multiply(BigDecimal(100)).setScale(0, RoundingMode.HALF_UP).toLong()
    }

    fun formatYuan(cents: Long?): String {
        if (cents == null) return "—"
        return "¥" + BigDecimal(cents).divide(BigDecimal(100), 2, RoundingMode.HALF_UP).toPlainString()
    }
}
