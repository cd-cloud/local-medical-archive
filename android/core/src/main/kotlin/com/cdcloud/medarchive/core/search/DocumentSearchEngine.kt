package com.cdcloud.medarchive.core.search

import com.cdcloud.medarchive.core.parser.SharedResources
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/**
 * 面向「只记得一点线索」的多条件组合搜索：
 * - 空格/逗号分词后跨字段做 AND 匹配（如「3月 北医三院 血常规」「3月18日 血常规」），并自动拆开粘连的「4月血常规」「4月份血常规」「血常规4月」「内分泌科血常规」；
 * - 单个词内部做共享医疗/检查同义词 OR 扩展（如「血糖」命中「葡萄糖」、「血常规」命中「血细胞分析」）；
 * - 医院与科室支持共享词典中的全称与简称互查（如「北医三院」命中「北京大学第三医院」）；纯科室或「内科/外科」前缀不拆；
 * - 时间词优先匹配报告日期，同时补充匹配所属就诊日期与保存日期；精确到日也召回就诊日，按报告日 > 就诊日 > 保存日排序并标注来源；显式年份/月份筛选器仍严格按报告日过滤。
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
        val pageCount: Int? = null,
        val encounterDateEpochMillis: Long? = null,
        val encounterDepartment: String? = null
    )

    enum class DateMatchSource { REPORT_DATE, ENCOUNTER_DATE, SAVED_DATE }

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
    private val yearMonthRegex = Regex("^(\\d{4})[-/年.](\\d{1,2})(?:月(?:份)?)?$")
    private val monthDayRegex = Regex("^(\\d{1,2})月(\\d{1,2})[日号]$")
    private val monthDaySlashRegex = Regex("^(\\d{1,2})/(\\d{1,2})$")
    private val yearOnlyRegex = Regex("^(\\d{4})年?$")
    private val monthOnlyRegex = Regex("^(\\d{1,2})月(份)?$")
    private val maxDaysInMonth = intArrayOf(31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)
    // 粘连日期前缀（长模式放前面优先匹配）：4月血常规 / 4月份血常规 / 3月18日血常规 / 2026年3月血糖 / 2026-03-18血常规
    private val stuckDatePrefixRegex = Regex(
        "^(\\d{4}年\\d{1,2}月\\d{1,2}[日号]|\\d{4}[-/]\\d{1,2}[-/]\\d{1,2}|\\d{4}年\\d{1,2}月份?|\\d{1,2}月\\d{1,2}[日号]|\\d{1,2}月份|\\d{1,2}月)(?=\\S)"
    )
    // 粘连日期后缀：血常规4月 / 血常规4月份 / 血常规3月18日 / 血常规2026-04-18
    private val stuckDateSuffixRegex = Regex(
        "(\\d{4}年\\d{1,2}月\\d{1,2}[日号]|\\d{4}[-/]\\d{1,2}[-/]\\d{1,2}|\\d{4}年\\d{1,2}月份?|\\d{1,2}月\\d{1,2}[日号]|\\d{1,2}月份?)$"
    )
    private val examSuffixRegex = Regex("(常规|功能|蛋白|抗体|抗原|激素|彩超|B超|CT|核磁|磁共振|心电图|脑电图|造影|四项|三项|五项|全套)$")

    private val departmentSplitPrefixes: List<String> by lazy {
        SharedResources.medicalSuggestions.departments
            .flatMap { listOf(it.name) + it.aliases }
            .map { it.trim() }
            .filter { it.length >= 3 && (it.endsWith("科") || it.endsWith("门诊") || it.endsWith("中心")) && it != "内科" && it != "外科" }
            .distinct()
            .sortedByDescending { it.length }
    }

    private val hospitalSplitPrefixes: List<String> by lazy {
        SharedResources.medicalSuggestions.hospitals
            .flatMap { listOf(it.name) + it.aliases }
            .map { it.trim() }
            .filter { it.length >= 4 }
            .distinct()
            .sortedByDescending { it.length }
    }

    private val genericHospitalPrefixRegex = Regex("^(.{1,16}?(?:卫生服务中心|卫生院|医院|门诊部|诊所))(?=\\S)")

    private fun isValidSlashMonthDay(month: Int, day: Int): Boolean =
        month in 1..12 && day in 1..maxDaysInMonth[month - 1]

    private fun isDateToken(raw: String): Boolean = parseDateMatcher(raw) != null

    private fun isMedicalOrExamTerm(token: String): Boolean {
        if (token.length < 2 || token.length > 16 || token.any { it.isWhitespace() } || isDateToken(token)) return false
        if (expandTerms(token).size > 1) return true
        if (SharedResources.indicators.any { ind -> ind.canonical == token || token in ind.aliases }) return true
        return examSuffixRegex.containsMatchIn(token)
    }

    private fun isCleanTermAfterHospital(rest: String, restParts: List<String>): Boolean {
        if (restParts.size > 1) return true
        if (expandTerms(rest).size > 1 || departmentSearchTerms(rest).isNotEmpty()) return true
        if (SharedResources.indicators.any { ind -> ind.canonical == rest || rest in ind.aliases }) return true
        return rest.length in 2..4 && examSuffixRegex.containsMatchIn(rest)
    }

    private fun splitCompoundToken(raw: String): List<String> {
        if (raw.isEmpty() || isDateToken(raw)) return if (raw.isEmpty()) emptyList() else listOf(raw)
        val mPrefix = stuckDatePrefixRegex.find(raw)
        if (mPrefix != null) {
            val prefix = mPrefix.value
            val rest = raw.substring(prefix.length)
            if (rest.isNotEmpty() && isDateToken(prefix)) return listOf(prefix) + splitCompoundToken(rest)
        }
        val mSuffix = stuckDateSuffixRegex.find(raw)
        if (mSuffix != null) {
            val suffix = mSuffix.value
            val head = raw.substring(0, raw.length - suffix.length)
            if (head.isNotEmpty() && head.any { !it.isDigit() } && !isDateToken(head)) {
                return splitCompoundToken(head) + listOf(suffix)
            }
        }
        val hospCandidates = buildList {
            genericHospitalPrefixRegex.find(raw)?.groupValues?.get(1)?.let { add(it) }
            hospitalSplitPrefixes.filterTo(this) { p -> raw.startsWith(p) && raw.length > p.length }
        }.distinct().sortedByDescending { it.length }
        for (h in hospCandidates) {
            val rest = raw.substring(h.length)
            val restParts = splitCompoundToken(rest)
            if (isCleanTermAfterHospital(rest, restParts)) {
                return listOf(h) + restParts
            }
        }
        val dept = departmentSplitPrefixes.firstOrNull { p -> raw.startsWith(p) && raw.length > p.length }
        if (dept != null) {
            val rest = raw.removePrefix(dept)
            if (isMedicalOrExamTerm(rest)) return listOf(dept) + splitCompoundToken(rest)
        }
        return listOf(raw)
    }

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

    private fun departmentSearchTerms(token: String): List<String> {
        val q = token.trim()
        if (q.length < 2) return emptyList()
        val terms = LinkedHashSet<String>()
        for (d in SharedResources.medicalSuggestions.departments) {
            val names = listOf(d.name) + d.aliases
            if (names.any { it.equals(q, ignoreCase = true) }) terms.addAll(names)
        }
        return terms.toList()
    }

    fun tokenize(query: String): List<String> =
        query.trim().split(Regex("[\\s,，、]+"))
            .filter { it.isNotBlank() }
            .flatMap { splitCompoundToken(it) }

    private sealed interface TokenMatcher {
        val literalTerms: List<String>
        fun matches(doc: SearchableDocument, reportDate: LocalDate?, encDate: LocalDate?, savedDate: LocalDate): Boolean
    }

    private class TextMatcher(val raw: String) : TokenMatcher {
        override val literalTerms: List<String> = expandTerms(raw)
        private val hospitalTerms: List<String> = hospitalSearchTerms(raw)
        private val deptTerms: List<String> = departmentSearchTerms(raw)

        override fun matches(doc: SearchableDocument, reportDate: LocalDate?, encDate: LocalDate?, savedDate: LocalDate): Boolean {
            if (hospitalTerms.isNotEmpty()) {
                val hospFields = listOfNotNull(doc.hospital, doc.encounterHospital)
                if (hospitalTerms.any { ht -> hospFields.any { it.contains(ht, ignoreCase = true) } }) return true
            }
            if (deptTerms.isNotEmpty() && deptTerms.any { dt -> doc.encounterDepartment?.contains(dt, ignoreCase = true) == true }) {
                return true
            }
            val haystacks = listOfNotNull(
                doc.title, doc.hospital, doc.documentTypeLabel, doc.originalFilename,
                doc.ocrText, doc.encounterHospital, doc.encounterDiagnosis, doc.encounterDepartment
            )
            return literalTerms.any { term -> term.isNotEmpty() && haystacks.any { it.contains(term, ignoreCase = true) } }
        }
    }

    private class DateMatcher(
        val raw: String, val year: Int?, val month: Int?, val day: Int?
    ) : TokenMatcher {
        override val literalTerms: List<String> = listOf(raw)

        fun matchesDate(d: LocalDate): Boolean {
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

        fun matchSource(doc: SearchableDocument, reportDate: LocalDate?, encDate: LocalDate?, savedDate: LocalDate): DateMatchSource? {
            // 精确到「日」：报告日准确匹配仍排第一，未命中报告日时再按 UTC 日历就诊日召回（不受时区漂移影响）；
            // 保存日回退只在报告日缺失时启用，避免已知报告日的单据因保存时刻跨时区偏移污染「某日」断言。
            if (day != null) {
                if (reportDate != null && matchesDate(reportDate)) return DateMatchSource.REPORT_DATE
                if (reportDate == null && matchesLiteralText(doc)) return DateMatchSource.REPORT_DATE
                if (encDate != null && matchesDate(encDate)) return DateMatchSource.ENCOUNTER_DATE
                if (reportDate == null && matchesDate(savedDate)) return DateMatchSource.SAVED_DATE
                return null
            }
            // 月份 / 年月 / 年份级线索：优先报告日，同时召回就诊日与保存日
            return when {
                reportDate != null && matchesDate(reportDate) -> DateMatchSource.REPORT_DATE
                encDate != null && matchesDate(encDate) -> DateMatchSource.ENCOUNTER_DATE
                matchesDate(savedDate) -> DateMatchSource.SAVED_DATE
                reportDate == null && matchesLiteralText(doc) -> DateMatchSource.REPORT_DATE
                else -> null
            }
        }

        override fun matches(doc: SearchableDocument, reportDate: LocalDate?, encDate: LocalDate?, savedDate: LocalDate): Boolean =
            matchSource(doc, reportDate, encDate, savedDate) != null
    }

    fun isDateQueryToken(token: String): Boolean = parseDateMatcher(token) != null

    /** 斜杠月日（如 4/18）在单据组合搜索里按日期处理，但在用药剂量比值（1/2片）等非单据文本里保持原匹配语义 */
    fun isSlashMonthDayToken(token: String): Boolean = monthDaySlashRegex.matches(token)

    fun dateTokenMatchesDate(token: String, date: LocalDate?): Boolean {
        if (date == null) return false
        val dm = buildMatcher(token) as? DateMatcher ?: return false
        return dm.matchesDate(date)
    }

    private fun parseDateMatcher(token: String): DateMatcher? {
        fullDateRegex.matchEntire(token)?.let { m ->
            val (y, mo, d) = Triple(m.groupValues[1].toInt(), m.groupValues[2].toInt(), m.groupValues[3].toInt())
            if (y in 1900..2100 && mo in 1..12 && d in 1..31) return DateMatcher(token, y, mo, d)
        }
        monthDayRegex.matchEntire(token)?.let { m ->
            val (mo, d) = m.groupValues[1].toInt() to m.groupValues[2].toInt()
            if (mo in 1..12 && d in 1..31) return DateMatcher(token, null, mo, d)
        }
        monthDaySlashRegex.matchEntire(token)?.let { m ->
            val (mo, d) = m.groupValues[1].toInt() to m.groupValues[2].toInt()
            if (isValidSlashMonthDay(mo, d)) return DateMatcher(token, null, mo, d)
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
        return null
    }

    private fun buildMatcher(token: String): TokenMatcher = parseDateMatcher(token) ?: TextMatcher(token)

    private fun docReportDate(doc: SearchableDocument): LocalDate? =
        doc.documentDateEpochMillis?.let { com.cdcloud.medarchive.core.backup.CalendarDates.utcMillisToLocalDate(it) }

    private fun docEncDate(doc: SearchableDocument): LocalDate? =
        doc.encounterDateEpochMillis?.let { com.cdcloud.medarchive.core.backup.CalendarDates.utcMillisToLocalDate(it) }

    private fun docSavedDate(doc: SearchableDocument, zone: ZoneId): LocalDate =
        Instant.ofEpochMilli(doc.createdAtEpochMillis).atZone(zone).toLocalDate()

    private fun sourceRank(source: DateMatchSource?): Int = when (source) {
        DateMatchSource.REPORT_DATE -> 0
        DateMatchSource.ENCOUNTER_DATE -> 1
        DateMatchSource.SAVED_DATE -> 2
        null -> 0
    }

    fun search(
        documents: List<SearchableDocument>,
        query: String,
        memberId: String?,
        filter: Filter = Filter(),
        zone: ZoneId = ZoneId.systemDefault()
    ): List<SearchableDocument> {
        val tokens = tokenize(query)
        val matchers = tokens.map { buildMatcher(it) }
        val dateMatchers = matchers.filterIsInstance<DateMatcher>()
        return documents.asSequence()
            .filter { memberId == null || it.memberId == memberId }
            .filter { doc ->
                // 报告日期与就诊日期是日历日期（UTC 零点存储，按 UTC 还原，换时区不漂移）；保存时间按设备时区还原
                val reportDate = docReportDate(doc)
                val encDate = docEncDate(doc)
                val savedDate = docSavedDate(doc, zone)
                val filterDate = reportDate ?: savedDate
                if (filter.year != null && filterDate.year != filter.year) return@filter false
                if (filter.month != null && filterDate.monthValue != filter.month) return@filter false
                if (!filter.hospital.isNullOrBlank()) {
                    val h = filter.hospital!!
                    if (doc.hospital?.contains(h, ignoreCase = true) != true &&
                        doc.encounterHospital?.contains(h, ignoreCase = true) != true) return@filter false
                }
                if (!filter.documentTypeRaw.isNullOrBlank() && doc.documentTypeRaw != filter.documentTypeRaw) return@filter false
                matchers.all { it.matches(doc, reportDate, encDate, savedDate) }
            }
            .sortedWith(
                if (matchers.isEmpty()) {
                    compareByDescending<SearchableDocument> { it.createdAtEpochMillis }
                } else {
                    val base = if (dateMatchers.isEmpty()) compareBy<SearchableDocument> { 0 }
                    else compareBy<SearchableDocument> { doc ->
                        // 报告日命中（0）优先于就诊日命中（1）与保存日命中（2）
                        val reportDate = docReportDate(doc)
                        val encDate = docEncDate(doc)
                        val savedDate = docSavedDate(doc, zone)
                        dateMatchers.minOf { dm -> sourceRank(dm.matchSource(doc, reportDate, encDate, savedDate)) }
                    }
                    base
                        .thenByDescending { it.documentDateEpochMillis ?: it.createdAtEpochMillis }
                        .thenByDescending { it.createdAtEpochMillis }
                }
            )
            .toList()
    }

    /**
     * 给出文件因日期词命中的来源：报告日命中返回 REPORT_DATE（界面默认显示报告日即可），
     * 就诊日命中返回 ENCOUNTER_DATE，保存日命中返回 SAVED_DATE；无日期词或匹配不到日期时返回 null。
     */
    fun dateMatchSource(doc: SearchableDocument, query: String, zone: ZoneId = ZoneId.systemDefault()): DateMatchSource? {
        val dateMatchers = tokenize(query).map { buildMatcher(it) }.filterIsInstance<DateMatcher>()
        if (dateMatchers.isEmpty()) return null
        val reportDate = docReportDate(doc)
        val encDate = docEncDate(doc)
        val savedDate = docSavedDate(doc, zone)
        val sources = dateMatchers.map { it.matchSource(doc, reportDate, encDate, savedDate) }
        if (sources.any { it == null }) return null
        return sources.minByOrNull { sourceRank(it) }
    }

    /**
     * 就诊日/保存日召回时的直观来源标签：月份级如「按 3 月就诊找到」「按 5 月保存找到」；
     * 精确到就诊日如「3 月 31 日就诊 · 4 月 18 日报告」；报告日命中或普通文本命中返回 null。
     */
    fun matchSourceLabel(doc: SearchableDocument, query: String, zone: ZoneId = ZoneId.systemDefault()): String? {
        val source = dateMatchSource(doc, query, zone) ?: return null
        if (source == DateMatchSource.REPORT_DATE) return null
        val dateMatchers = tokenize(query).map { buildMatcher(it) }.filterIsInstance<DateMatcher>()
        val reportDate = docReportDate(doc)
        val encDate = docEncDate(doc)
        val savedDate = docSavedDate(doc, zone)
        val matchedDm = dateMatchers.firstOrNull { dm -> dm.matchSource(doc, reportDate, encDate, savedDate) == source } ?: dateMatchers.first()
        val fallbackMonth = Regex("(\\d{1,2})月").find(query)?.groupValues?.get(1)?.toIntOrNull()
        return when (source) {
            DateMatchSource.REPORT_DATE -> null
            DateMatchSource.ENCOUNTER_DATE -> {
                val ed = encDate ?: return "按所属就诊日期找到"
                if (matchedDm.day != null) {
                    val repPart = reportDate?.let { "${it.monthValue} 月 ${it.dayOfMonth} 日报告" } ?: "报告日期待补"
                    "${ed.monthValue} 月 ${ed.dayOfMonth} 日就诊 · $repPart"
                } else {
                    val m = matchedDm.month ?: fallbackMonth
                    if (m != null) "按 $m 月就诊找到" else "按所属就诊日期找到"
                }
            }
            DateMatchSource.SAVED_DATE -> {
                if (matchedDm.day != null) "按 ${savedDate.monthValue} 月 ${savedDate.dayOfMonth} 日保存找到"
                else {
                    val m = matchedDm.month ?: fallbackMonth
                    if (m != null) "按 $m 月保存找到" else "按保存日期匹配"
                }
            }
        }
    }

    /** 报告日期待补、且本次命中依赖保存时间（而非正文中的日期文字）时返回 true，供界面标注「按保存时间匹配」 */
    fun matchedBySavedDateOnly(doc: SearchableDocument, query: String, zone: ZoneId = ZoneId.systemDefault()): Boolean {
        if (doc.documentDateEpochMillis != null) return false
        val dateMatchers = tokenize(query).map { buildMatcher(it) }.filterIsInstance<DateMatcher>()
        if (dateMatchers.isEmpty()) return false
        if (dateMatchers.any { it.matchesLiteralText(doc) }) return false
        val savedDate = docSavedDate(doc, zone)
        return dateMatchers.all { it.matchesDate(savedDate) }
    }

    fun snippet(doc: SearchableDocument, query: String): String? {
        val text = doc.ocrText ?: return null
        val rawTerms = tokenize(query).filter { buildMatcher(it) is TextMatcher }
        val expandedTerms = rawTerms.flatMap { expandTerms(it) }
        for (term in rawTerms + expandedTerms) {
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

    /** 区分同日同院同类型报告：优先取能说明检查内容的正文短行（排除姓名/性别/年龄表头行），其次取原文件名 */
    fun distinguishingLabel(doc: SearchableDocument): String? {
        val text = doc.ocrText
        if (!text.isNullOrBlank()) {
            val generic = listOfNotNull(doc.hospital, doc.documentTypeLabel, "检验报告", "检查报告", "报告单", "日期待补")
            val headerLine = Regex("^(姓名|性别|年龄|患者|门诊号|住院号|病历号|就诊号|卡号|科室|送检医师|申请医师|报告医师)\\s*[:：]")
            val dateLabelLine = Regex("^(?:.*日期|.*时间|date|time)\\s*[:：]?\\s*[\\d\\-/:年月日\\.\\s]+$", RegexOption.IGNORE_CASE)
            val line = text.lineSequence()
                .map { it.trim() }
                .firstOrNull { line ->
                    line.length in 2..36 && generic.none { g -> g.isNotEmpty() && line.contains(g, ignoreCase = true) } &&
                        !headerLine.containsMatchIn(line) && !dateLabelLine.matches(line) &&
                        !line.matches(Regex("^[\\d\\-/:年月日\\s]+$"))
                }
            if (line != null) return line.take(28)
        }
        return doc.originalFilename?.takeIf { it.isNotBlank() && !it.startsWith("扫描单据") && !it.startsWith("分享") }?.take(28)
    }

    /** 仅当同一成员存在多份同日同院同类型的报告时，才提示补充保存时间以区分 */
    fun hasSimilarSibling(doc: SearchableDocument, siblings: List<SearchableDocument>): Boolean =
        doc.documentDateEpochMillis != null && siblings.any { other ->
            other.id != doc.id && other.memberId == doc.memberId &&
                other.documentDateEpochMillis == doc.documentDateEpochMillis &&
                other.hospital == doc.hospital && other.documentTypeLabel == doc.documentTypeLabel
        }
}
