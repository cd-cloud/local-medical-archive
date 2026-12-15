package com.cdcloud.medarchive.core.backup

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException

/**
 * 日历日期（报告日、就诊日、费用日、用药开始日等仅精确到 YYYY-MM-DD 的字段）统一约定：
 * - 存储：该日历日期的 **UTC 零点毫秒**（与设备时区无关，跨时区不漂移）；
 * - 读取/展示/搜索/备份导出：一律按 **UTC** 还原为 `LocalDate`；
 * - 具体时刻字段（检测时间 observedAt、保存时间 createdAt）仍使用真实 Unix 毫秒与设备时区。
 */
object CalendarDates {
    fun parseIsoToUtcMillis(raw: String?): Long? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.length < 10) return null
        return try {
            LocalDate.parse(trimmed.take(10)).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
        } catch (_: DateTimeParseException) {
            null
        }
    }

    fun utcMillisToLocalDate(millis: Long): LocalDate =
        Instant.ofEpochMilli(millis).atZone(ZoneOffset.UTC).toLocalDate()

    fun formatUtcMillis(millis: Long): String =
        utcMillisToLocalDate(millis).format(DateTimeFormatter.ISO_LOCAL_DATE)

    fun todayUtcMillis(zone: ZoneId = ZoneId.systemDefault()): Long =
        LocalDate.now(zone).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()

    /** 仅知道日历日期的检测时间（如 OCR 只识别出日期）：按该日历日期在设备时区的零点保存为时刻，保证当地日期显示不偏移 */
    fun isoToLocalStartMillis(raw: String, zone: ZoneId = ZoneId.systemDefault()): Long? =
        parseIsoToUtcMillis(raw)?.let { utcMillisToLocalDate(it).atStartOfDay(zone).toInstant().toEpochMilli() }

    /**
     * v1 → v2 历史数据迁移：旧值是「创建时设备时区的当地零点毫秒」。
     * 优先使用已确认的原始日期字符串（如 OCR DATE 候选）；否则按当前设备时区还原为当地日历日期，再转为 UTC 零点毫秒。
     */
    fun migrateLegacyMillisToUtcMillis(legacyMillis: Long, zone: ZoneId, preferredIsoDate: String? = null): Long {
        parseIsoToUtcMillis(preferredIsoDate)?.let { return it }
        val localDate = Instant.ofEpochMilli(legacyMillis).atZone(zone).toLocalDate()
        return localDate.atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli()
    }
}
