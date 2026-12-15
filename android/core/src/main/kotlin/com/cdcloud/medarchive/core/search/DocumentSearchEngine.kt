package com.cdcloud.medarchive.core.search

import com.cdcloud.medarchive.core.parser.SharedResources
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/**
 * 面向「只记得一点线索」的多条件组合搜索：
 * - 空格/逗号分词后跨字段做 AND 匹配（如「3月 北医三院 血常规」「3月18日 血常规」）；
 * - 单个词内部做共享医疗/检查同义词 OR 扩展（如「血糖」命中「葡萄糖」、「血常规」命中「血细胞分析」）；
 * - 医院支持共享词典中的全称与简称互查（如「北医三院」命中「北京大学第三医院」）；
 * - 时间词按报告日期匹配；报告日期待补时回退到保存日期召回，并由 `matchedBySavedDateOnly` 提示界面标注原因。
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
        val documentTypeRaw: String? = null,
        val pageCount: Int? = null
    )

    data class Filter(
        val year: Int? = null,
        val month: Int? = null,
        val hospital: String? = null,
        val documentTypeRaw: String? = null
    ) {
        val isActive: Boolean get() = year != null || month != null || !hospital.isNullOrBlank() || !documentTypeRaw.isNullOrBlank()
    }

    private val fallbackGroups = listOf(
        listOf("血糖", "糖化血红蛋白", "葡萄糖", "hba1c", "糖耐量", "糖尿病"),
        listOf("血压", "高血压", "收缩压", "舒张压"),
        listOf("血脂", "总胆固醇", "甘油三酯", "低密度脂蛋白胆固醇", "高密度脂蛋白"),
        listOf("转氨酶", "丙氨酸氨基转移酶", "天门冬氨酸氨基转移酶", "肝功能"),
        listOf("肌酐", "尿素氮", "肾功能"),
        listOf("甲状腺", "甲功", "tsh", "ft3", "ft4")
    )

    private val fullDateRegex = Regex("^(\\d{4})[-/年.](\\d{1,2})[-/月.](\\d{1,2})[日号]?$")
    private val yearMonthRegex = Regex("^(\\d{4})[-/年.](\\d{1,2})月?$")
    private val monthDayRegex = Regex("^(\\d{1,2})月(\\d{1,2})[日号]$")
    private val yearOnlyRegex = Regex("^(\\d{4})年?$")
    private val monthOnlyRegex = Regex("^(\\d{1,2})月(份)?$")

    private val allSynonymGroups: List<List<String>> by lazy {
        SharedResources.searchSynonymGroups.takeIf { it.isNotEmpty() } ?: fallbackGroups
    }

    fun expandTerms(token: String): List<String> {
        val q = token.trim().lowercase()
        if (q.isEmpty()) return emptyList()
        val group = allSynonymGroups.firstOrNull { g -> g.any { it.lowercase() == q } }
            ?: return listOf(token.trim())
        return group
    }

    private fun hospitalSearchTerms(token: String): List<String> {
        val q = token.trim()
        if (q.length < 2) return emptyList()
        val exact = SharedResources.hospitalVariants(q)
        if (exact.isNotEmpty()) return exact
        val partial = ArrayList<String>()
        for (h in SharedResources.medicalSuggestions.hospitals) {
            val names = listOf(h.name) + h.aliases
            if (names.any { it.contains(q, ignoreCase = true) }) partial.addAll(names)
        }
        return partial.distinct()
    }

    fun tokenize(query: String): List<String> =
        query.trim().split(Regex("[\\s,，、]+")).filter { it.isNotBlank() }

    private sealed interface TokenMatcher {
        val literalTerms: List<String>
        fun matches(doc: SearchableDocument, docDate: LocalDate?, savedDate: LocalDate): Boolean
    }

    private class TextMatcher(val raw: String) : TokenMatcher {
        override val literalTerms: List<String> = expandTerms(raw)
        private val hospitalTerms: List<String> = hospitalSearchTerms(raw)

        override fun matches(doc: SearchableDocument, docDate: LocalDate?, savedDate: LocalDate): Boolean {
            if (hospitalTerms.isNotEmpty()) {
                val hospFields = listOfNotNull(doc.hospital, doc.encounterHospital)
                if (hospitalTerms.any { ht -> hospFields.any { it.contains(ht, ignoreCase = true) } }) return true
            }
            val haystacks = listOfNotNull(
                doc.title, doc.hospital, doc.documentTypeLabel, doc.originalFilename,
                doc.ocrText, doc.encounterHospital, doc.encounterDiagnosis
            )
            return literalTerms.any { term -> term.isNotEmpty() && haystacks.any { it.contains(term, ignoreCase = true) } }
        }
    }

    private class DateMatcher(
        val raw: String, val year: Int?, val month: Int?, val day: Int?
    ) : TokenMatcher {
        override val literalTerms: List<String> = listOf(raw)

        private fun matchesDate(d: LocalDate): Boolean {
            if (year != null && d.year != year) return false
            if (month != null && d.monthValue != month) return false
            if (day != null && d.dayOfMonth != day) return false
            return true
        }

        fun matchesLiteralText(doc: SearchableDocument): Boolean {
            val pm = month?.toString()?.padStart(2, '0')
            val pd = day?.toString()?.padStart(2, '0')
            val variants = buildList {
                add(raw)
                if (year != null && pm != null && pd != null) {
                    add("$year-$pm-$pd"); add("$year/$pm/$pd"); add("${year}年${month}月${day}日")
                } else if (year != null && pm != null) {
                    add("$year-$pm"); add("$year/$pm"); add("${year}年${month}月")
                } else if (month != null && day != null) {
                    add("${month}月${day}日"); add("$pm-$pd"); add("$pm/$pd")
                } else if (month != null) {
                    add("${month}月"); add("${pm}月")
                }
            }
            val haystacks = listOfNotNull(doc.title, doc.originalFilename, doc.ocrText)
            return variants.any { v -> haystacks.any { it.contains(v, ignoreCase = true) } }
        }

        override fun matches(doc: SearchableDocument, docDate: LocalDate?, savedDate: LocalDate): Boolean {
            if (docDate != null) return matchesDate(docDate)
            if (matchesLiteralText(doc)) return true
            // 报告日期待补时回退到保存日期召回，与「年份」筛选保持一致；调用方可用 matchedBySavedDateOnly 提示
            return matchesDate(savedDate)
        }
    }

    private fun buildMatcher(token: String): TokenMatcher {
        fullDateRegex.matchEntire(token)?.let { m ->
            val (y, mo, d) = Triple(m.groupValues[1].toInt(), m.groupValues[2].toInt(), m.groupValues[3].toInt())
            if (y in 1900..2100 && mo in 1..12 && d in 1..31) return DateMatcher(token, y, mo, d)
        }
        monthDayRegex.matchEntire(token)?.let { m ->
            val (mo, d) = m.groupValues[1].toInt() to m.groupValues[2].toInt()
            if (mo in 1..12 && d in 1..31) return DateMatcher(token, null, mo, d)
        }
        yearMonthRegex.matchEntire(token)?.let { m ->
            val (y, mo) = m.groupValues[1].toInt() to m.groupValues[2].toInt()
            if (y in 1900..2100 && mo in 1..12) return DateMatcher(token, y, mo, null)
        }
        monthOnlyRegex.matchEntire(token)?.let { m ->
            val mo = m.groupValues[1].toInt()
            if (mo in 1..12) return DateMatcher(token, null, mo, null)
        }
        yearOnlyRegex.matchEntire(token)?.let { m ->
            val y = m.groupValues[1].toInt()
            if (y in 1900..2100) return DateMatcher(token, y, null, null)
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
                // 报告日期是日历日期（UTC 零点存储，按 UTC 还原，换时区不漂移）；保存时间是具体时刻（按设备时区还原）
                val docDate = doc.documentDateEpochMillis?.let { com.cdcloud.medarchive.core.backup.CalendarDates.utcMillisToLocalDate(it) }
                val savedDate = Instant.ofEpochMilli(doc.createdAtEpochMillis).atZone(zone).toLocalDate()
                val filterDate = docDate ?: savedDate
                if (filter.year != null && filterDate.year != filter.year) return@filter false
                if (filter.month != null && filterDate.monthValue != filter.month) return@filter false
                if (!filter.hospital.isNullOrBlank()) {
                    val h = filter.hospital!!
                    if (doc.hospital?.contains(h, ignoreCase = true) != true &&
                        doc.encounterHospital?.contains(h, ignoreCase = true) != true) return@filter false
                }
                if (!filter.documentTypeRaw.isNullOrBlank() && doc.documentTypeRaw != filter.documentTypeRaw) return@filter false
                matchers.all { it.matches(doc, docDate, savedDate) }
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

    /** 报告日期待补、且本次命中依赖保存时间（而非正文中的日期文字）时返回 true，供界面标注「按保存时间匹配」 */
    fun matchedBySavedDateOnly(doc: SearchableDocument, query: String, zone: ZoneId = ZoneId.systemDefault()): Boolean {
        if (doc.documentDateEpochMillis != null) return false
        val dateMatchers = tokenize(query).map { buildMatcher(it) }.filterIsInstance<DateMatcher>()
        if (dateMatchers.isEmpty()) return false
        if (dateMatchers.any { it.matchesLiteralText(doc) }) return false
        val savedDate = Instant.ofEpochMilli(doc.createdAtEpochMillis).atZone(zone).toLocalDate()
        return dateMatchers.all { it.matches(doc, null, savedDate) }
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

    /** 区分同日同院同类型报告：优先取能说明检查内容的正文短行，其次取原文件名 */
    fun distinguishingLabel(doc: SearchableDocument): String? {
        val text = doc.ocrText
        if (!text.isNullOrBlank()) {
            val generic = listOfNotNull(doc.hospital, doc.documentTypeLabel, "检验报告", "检查报告", "报告单", "日期待补")
            val line = text.lineSequence()
                .map { it.trim() }
                .firstOrNull { line ->
                    line.length in 2..36 && generic.none { g -> g.isNotEmpty() && line.contains(g, ignoreCase = true) } &&
                        !line.matches(Regex("^[\\d\\-/:年月日\\s]+$"))
                }
            if (line != null) return line.take(28)
        }
        return doc.originalFilename?.takeIf { it.isNotBlank() && !it.startsWith("扫描单据") && !it.startsWith("分享") }?.take(28)
    }

    /** 仅当同一成员存在多份同日同院同类型的报告时，才提示补充保存时间以区分 */
    fun hasSimilarSibling(doc: SearchableDocument, siblings: List<SearchableDocument>): Boolean =
        siblings.any { other ->
            other.id != doc.id && other.memberId == doc.memberId &&
                other.documentDateEpochMillis == doc.documentDateEpochMillis &&
                other.hospital == doc.hospital && other.documentTypeLabel == doc.documentTypeLabel
        }
}
