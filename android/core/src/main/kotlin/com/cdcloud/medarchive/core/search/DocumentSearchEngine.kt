package com.cdcloud.medarchive.core.search

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/**
 * 面向「只记得一点线索」的多条件组合搜索：
 * - 空格/逗号分词后跨字段做 AND 匹配（如「市一医院 血常规」「3月 血常规」）；
 * - 单个词内部做常见医疗同义词 OR 扩展（如「血糖」命中写着「葡萄糖」的报告）；
 * - 支持「3月」「2026-03」「2026年3月」「2026」等时间线索，按单据报告日期匹配；
 * - 无关键词时按保存时间倒序列出最近文件，可配合年份、月份、医院、类型筛选。
 */
object DocumentSearchEngine {
    data class SearchableDocument(
        val id: String,
        val title: String,
        val hospital: String?,
        val documentTypeLabel: String?,
        val originalFilename: String?,
        val ocrText: String?,
        val documentDateEpochMillis: Long?,
        val createdAtEpochMillis: Long,
        val memberId: String?,
        val encounterHospital: String? = null,
        val encounterDiagnosis: String? = null,
        val documentTypeRaw: String? = null
    )

    data class Filter(
        val year: Int? = null,
        val month: Int? = null,
        val hospital: String? = null,
        val documentTypeRaw: String? = null
    ) {
        val isActive: Boolean get() = year != null || month != null || !hospital.isNullOrBlank() || !documentTypeRaw.isNullOrBlank()
    }

    private val termGroups = listOf(
        listOf("血糖", "糖化血红蛋白", "葡萄糖", "hba1c", "糖耐量", "糖尿病"),
        listOf("血压", "高血压", "收缩压", "舒张压"),
        listOf("血脂", "总胆固醇", "甘油三酯", "低密度脂蛋白胆固醇", "高密度脂蛋白"),
        listOf("转氨酶", "丙氨酸氨基转移酶", "天门冬氨酸氨基转移酶", "肝功能"),
        listOf("肌酐", "尿素氮", "肾功能"),
        listOf("甲状腺", "甲功", "tsh", "ft3", "ft4")
    )

    private val yearMonthRegex = Regex("^(\\d{4})[-/年.](\\d{1,2})月?$")
    private val yearOnlyRegex = Regex("^(\\d{4})年?$")
    private val monthOnlyRegex = Regex("^(\\d{1,2})月(份)?$")

    fun expandTerms(token: String): List<String> {
        val q = token.trim().lowercase()
        val group = termGroups.firstOrNull { g -> g.any { it.lowercase() == q } } ?: return listOf(token.trim())
        return group
    }

    fun tokenize(query: String): List<String> =
        query.trim().split(Regex("[\\s,，、]+")).filter { it.isNotBlank() }

    private sealed interface TokenMatcher {
        val literalTerms: List<String>
        fun matches(doc: SearchableDocument, docDate: LocalDate?, zone: ZoneId): Boolean
    }

    private class TextMatcher(val raw: String) : TokenMatcher {
        override val literalTerms: List<String> = expandTerms(raw)
        override fun matches(doc: SearchableDocument, docDate: LocalDate?, zone: ZoneId): Boolean {
            val haystacks = listOfNotNull(
                doc.title, doc.hospital, doc.documentTypeLabel, doc.originalFilename,
                doc.ocrText, doc.encounterHospital, doc.encounterDiagnosis
            )
            return literalTerms.any { term -> term.isNotEmpty() && haystacks.any { it.contains(term, ignoreCase = true) } }
        }
    }

    private class DateMatcher(
        val raw: String, val year: Int?, val month: Int?
    ) : TokenMatcher {
        override val literalTerms: List<String> = listOf(raw)
        override fun matches(doc: SearchableDocument, docDate: LocalDate?, zone: ZoneId): Boolean {
            if (docDate != null) {
                if (year != null && docDate.year != year) return false
                if (month != null && docDate.monthValue != month) return false
                return true
            }
            val paddedMonth = month?.toString()?.padStart(2, '0')
            val textHaystacks = listOfNotNull(doc.title, doc.originalFilename, doc.ocrText)
            val variants = buildList {
                add(raw)
                if (year != null && paddedMonth != null) {
                    add("$year-$paddedMonth"); add("$year/$paddedMonth"); add("${year}年${month}月")
                } else if (month != null) {
                    add("${month}月"); add("${paddedMonth}月")
                }
            }
            return variants.any { v -> textHaystacks.any { it.contains(v, ignoreCase = true) } }
        }
    }

    private fun buildMatcher(token: String): TokenMatcher {
        yearMonthRegex.matchEntire(token)?.let { m ->
            val y = m.groupValues[1].toInt()
            val mo = m.groupValues[2].toInt()
            if (y in 1900..2100 && mo in 1..12) return DateMatcher(token, y, mo)
        }
        monthOnlyRegex.matchEntire(token)?.let { m ->
            val mo = m.groupValues[1].toInt()
            if (mo in 1..12) return DateMatcher(token, null, mo)
        }
        yearOnlyRegex.matchEntire(token)?.let { m ->
            val y = m.groupValues[1].toInt()
            if (y in 1900..2100) return DateMatcher(token, y, null)
        }
        return TextMatcher(token)
    }

    fun search(
        documents: List<SearchableDocument>,
        query: String,
        memberId: String?,
        filter: Filter = Filter(),
        zone: ZoneId = ZoneId.systemDefault()
    ): List<SearchableDocument> {
        val matchers = tokenize(query).map { buildMatcher(it) }
        return documents.asSequence()
            .filter { memberId == null || it.memberId == memberId }
            .filter { doc ->
                val docDate = doc.documentDateEpochMillis?.let { Instant.ofEpochMilli(it).atZone(zone).toLocalDate() }
                val fallbackDate = docDate ?: Instant.ofEpochMilli(doc.createdAtEpochMillis).atZone(zone).toLocalDate()
                if (filter.year != null && fallbackDate.year != filter.year) return@filter false
                if (filter.month != null && fallbackDate.monthValue != filter.month) return@filter false
                if (!filter.hospital.isNullOrBlank()) {
                    val h = filter.hospital!!
                    if (doc.hospital?.contains(h, ignoreCase = true) != true &&
                        doc.encounterHospital?.contains(h, ignoreCase = true) != true) return@filter false
                }
                if (!filter.documentTypeRaw.isNullOrBlank() && doc.documentTypeRaw != filter.documentTypeRaw) return@filter false
                matchers.all { it.matches(doc, docDate, zone) }
            }
            .sortedWith(
                if (matchers.isEmpty()) {
                    compareByDescending<SearchableDocument> { it.createdAtEpochMillis }
                } else {
                    compareByDescending<SearchableDocument> { it.documentDateEpochMillis ?: it.createdAtEpochMillis }
                        .thenByDescending { it.createdAtEpochMillis }
                }
            )
            .toList()
    }

    fun snippet(doc: SearchableDocument, query: String): String? {
        val text = doc.ocrText ?: return null
        val terms = tokenize(query).flatMap { buildMatcher(it).literalTerms }
        for (term in terms) {
            val line = text.lines().firstOrNull { it.contains(term, ignoreCase = true) } ?: continue
            val trimmed = line.trim()
            if (trimmed.length <= 90) return trimmed
            val idx = trimmed.indexOf(term, ignoreCase = true).coerceAtLeast(0)
            val start = (idx - 24).coerceAtLeast(0)
            val end = (start + 90).coerceAtMost(trimmed.length)
            return (if (start > 0) "…" else "") + trimmed.substring(start, end) + (if (end < trimmed.length) "…" else "")
        }
        return null
    }
}
