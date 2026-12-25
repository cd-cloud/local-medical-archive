package com.cdcloud.medarchive.core.model

import java.time.LocalDate
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.ResolverStyle

data class EncounterPrefillInput(
    val documentDateISO: String?,
    val hospitalField: String?,
    val kindRaw: String?,
    val ocrText: String?,
    val candidateDatesISO: List<String>,
    val candidateHospitals: List<String>,
    val candidateKindRaws: List<String>
)

/**
 * 新建就诊表单的高把握预填结果：任一字段不确定即为 null（日期兜底今天与否由表单 UI 决定，预填本身绝不猜值）。
 * 与 iOS `EncounterPrefill` 规则保持一致，保证双端同一批单据得到相同建议。
 */
data class EncounterPrefill(
    val dateUtcMillis: Long? = null,
    val hospital: String? = null,
    val kindRaw: String? = null
) {
    val hasConfidentDate: Boolean get() = dateUtcMillis != null
    val isEmpty: Boolean get() = dateUtcMillis == null && hospital == null && kindRaw == null

    companion object {
        private val strictDateFormat: DateTimeFormatter =
            DateTimeFormatter.ISO_LOCAL_DATE.withResolverStyle(ResolverStyle.STRICT)
        private val isoPattern = Regex("""^\d{4}-\d{2}-\d{2}$""")
        private val whitespacePattern = Regex("\\s+")
        private val genericHospitals = setOf(
            "医院", "未知医院", "未填写医院", "医院名称", "医疗机构", "机构名称",
            "不详", "未知", "无", "其他", "其它", "none", "null"
        )
        private val hospitalSuffixPattern = Regex(
            "医院|卫生院|诊所|门诊部|体检|健康管理中心|保健院|医学检验|检验中心|检验实验室|检测中心|卫生服务中心|医疗中心|医学中心|Hospital|Clinic|Laboratory|美年|爱康|慈铭|瑞慈|美兆",
            RegexOption.IGNORE_CASE
        )
        private val checkupOrgPattern = Regex("美年|爱康|慈铭|瑞慈|美兆")

        fun make(inputs: List<EncounterPrefillInput>, referenceDate: LocalDate = LocalDate.now()): EncounterPrefill {
            val dateIso = confidentDateIso(inputs, referenceDate)
            return EncounterPrefill(
                dateUtcMillis = dateIso?.let { iso ->
                    strictLocalDate(iso)?.atStartOfDay(ZoneOffset.UTC)?.toInstant()?.toEpochMilli()
                },
                hospital = confidentHospital(inputs),
                kindRaw = confidentKindRaw(inputs)
            )
        }

        private fun confidentDateIso(inputs: List<EncounterPrefillInput>, referenceDate: LocalDate): String? {
            val perDocDates = ArrayList<String>()
            for (input in inputs) {
                val confirmed = normalizedIso(input.documentDateISO)
                val candidates: List<String> = if (confirmed != null) {
                    listOf(confirmed)
                } else {
                    input.candidateDatesISO.mapNotNull { normalizedIso(it) }.distinct().sorted().let { u ->
                        if (u.size == 1) u else emptyList()
                    }
                }
                val first = candidates.firstOrNull()
                if (first != null && isPlausibleDate(first, referenceDate)) perDocDates.add(first)
            }
            if (perDocDates.isEmpty() || perDocDates.size != inputs.size || perDocDates.toSet().size != 1) return null
            return perDocDates[0]
        }

        private fun normalizedIso(raw: String?): String? {
            val trimmed = raw?.trim().orEmpty()
            return if (isoPattern.matches(trimmed)) trimmed else null
        }

        private fun strictLocalDate(iso: String): LocalDate? =
            runCatching { LocalDate.parse(iso, strictDateFormat) }.getOrNull()

        private fun isPlausibleDate(iso: String, referenceDate: LocalDate): Boolean {
            val date = strictLocalDate(iso) ?: return false
            if (date.year < 1990) return false
            return !date.isAfter(referenceDate.plusDays(2))
        }

        private fun cleanHospitalName(raw: String): String = raw.replace(whitespacePattern, " ").trim()

        private fun normalizeHospitalKey(name: String): String =
            name.replace("（", "(").replace("）", ")").lowercase()

        private fun isNonPlaceholderHospital(name: String, minLength: Int): Boolean {
            if (name.length < minLength || name.length > 32) return false
            return name.lowercase() !in genericHospitals
        }

        private fun isPlausibleOcrHospitalName(name: String): Boolean {
            if (!isNonPlaceholderHospital(name, 3)) return false
            return hospitalSuffixPattern.containsMatchIn(name)
        }

        private fun confidentHospital(inputs: List<EncounterPrefillInput>): String? {
            val perDocNames = ArrayList<String>()
            for (input in inputs) {
                val field = input.hospitalField?.let { cleanHospitalName(it) }
                if (field != null && isNonPlaceholderHospital(field, 2)) {
                    perDocNames.add(field)
                    continue
                }
                val plausible = input.candidateHospitals
                    .map { cleanHospitalName(it) }
                    .filter { isPlausibleOcrHospitalName(it) }
                val distinct = plausible.map { normalizeHospitalKey(it) }.toSet()
                if (distinct.size == 1 && plausible.isNotEmpty()) {
                    perDocNames.add(plausible.first())
                }
            }
            if (perDocNames.isEmpty() || perDocNames.size != inputs.size) return null
            val keys = perDocNames.map { normalizeHospitalKey(it) }.toSet()
            if (keys.size != 1) return null
            return perDocNames[0]
        }

        private fun confidentKindRaw(inputs: List<EncounterPrefillInput>): String? {
            val hints = ArrayList<String>()
            for (input in inputs) {
                val hospitalText = listOfNotNull(input.hospitalField) + input.candidateHospitals
                val ocrHead = input.ocrText.orEmpty().take(300)
                val looksCheckup = hospitalText.any { h -> h.contains("体检") || checkupOrgPattern.containsMatchIn(h) } ||
                    ocrHead.contains("体检报告") || ocrHead.contains("健康体检") ||
                    ocrHead.contains("健康检查报告") || ocrHead.contains("总检结论")
                if (looksCheckup) {
                    hints.add("checkup")
                    continue
                }
                val rawKind = input.kindRaw?.takeIf { it.isNotEmpty() } ?: input.candidateKindRaws.toSet().let { u ->
                    if (u.size == 1) u.first() else null
                }
                when (rawKind) {
                    "lab_report", "imaging_report", "pathology_report" -> hints.add("exam")
                    "discharge_summary" -> hints.add("inpatient")
                    "emergency_record" -> hints.add("emergency")
                    "outpatient_record", "prescription" -> hints.add("outpatient")
                    else -> Unit
                }
            }
            if (hints.isEmpty()) return null
            if (hints.toSet().size == 1) return hints[0]
            if (hints.all { it == "checkup" || it == "exam" }) return "checkup"
            val visitHints = hints.filter { it != "exam" && it != "checkup" }
            if (visitHints.isNotEmpty()) {
                if (visitHints.toSet().size == 1) return visitHints[0]
                if (visitHints.contains("outpatient")) return "outpatient"
            }
            return null
        }
    }
}
