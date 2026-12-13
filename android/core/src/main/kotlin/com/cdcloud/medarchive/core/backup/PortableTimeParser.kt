package com.cdcloud.medarchive.core.backup

import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException

/**
 * 跨端备份时间解析：支持 UTC Instant、带时区偏移（桌面 +08:00）、旧版本地无时区时间戳与 YYYY-MM-DD。
 * 非法或空白字符串返回 null（调用方必须明确报错），绝不静默兜底成导入当天。
 */
object PortableTimeParser {
    private val localNaiveFormatter: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss[.SSS][.SSSSSS][.SSSSSSSSS]")

    fun parseToEpochMillis(raw: String?, zone: ZoneId = ZoneId.systemDefault()): Long? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        tryInstant(trimmed)?.let { return it }
        tryOffset(trimmed)?.let { return it }
        runCatching { LocalDateTime.parse(trimmed, localNaiveFormatter).atZone(zone).toInstant().toEpochMilli() }
            .getOrNull()?.let { return it }
        runCatching { LocalDateTime.parse(trimmed).atZone(zone).toInstant().toEpochMilli() }
            .getOrNull()?.let { return it }
        return parseDateToEpochMillis(trimmed, zone)
    }

    fun parseDateToEpochMillis(raw: String?, zone: ZoneId = ZoneId.systemDefault()): Long? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.length < 10) return null
        return try {
            LocalDate.parse(trimmed.take(10)).atStartOfDay(zone).toInstant().toEpochMilli()
        } catch (_: DateTimeParseException) {
            null
        }
    }

    private fun tryInstant(s: String): Long? = runCatching { Instant.parse(s).toEpochMilli() }.getOrNull()
    private fun tryOffset(s: String): Long? = runCatching { OffsetDateTime.parse(s).toInstant().toEpochMilli() }.getOrNull()
}
