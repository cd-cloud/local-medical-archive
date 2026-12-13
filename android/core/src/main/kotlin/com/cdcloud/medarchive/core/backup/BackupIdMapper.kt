package com.cdcloud.medarchive.core.backup

import java.nio.charset.StandardCharsets
import java.util.UUID

/**
 * 跨端备份恢复的确定性 ID 映射：
 * - 保留备份原 UUID；非 UUID 字符串 ID（如桌面端 "member-1"）用 nameUUID 确定性映射。
 * - 同一备份包重复导入时映射结果完全一致，从而可以按 ID 与业务唯一键判重，保证幂等不翻倍。
 */
object BackupIdMapper {
    fun stableUuid(raw: String): String =
        runCatching { UUID.fromString(raw).toString() }.getOrElse {
            UUID.nameUUIDFromBytes("lma-backup:$raw".toByteArray(StandardCharsets.UTF_8)).toString()
        }

    fun isUsablePdfNativeText(text: String): Boolean {
        val trimmed = text.trim()
        if (trimmed.length < 120 || trimmed.lines().count { it.isNotBlank() } < 3) return false
        var total = 0
        var readable = 0
        var garbled = 0
        for (ch in trimmed) {
            if (ch.isWhitespace()) continue
            total++
            val cp = ch.code
            if (cp == 0xFFFD || cp in 0xE000..0xF8FF || (cp < 0x20 && cp != 0x09)) {
                garbled++
            } else if (cp in 0x4E00..0x9FFF || cp in 0x30..0x39 || cp in 0x41..0x5A || cp in 0x61..0x7A ||
                cp in 0x21..0x7E || cp in 0x3000..0x303F || cp in 0xFF00..0xFFEF
            ) {
                readable++
            }
        }
        if (total == 0) return false
        return garbled.toDouble() / total < 0.05 && readable.toDouble() / total >= 0.65
    }
}
