package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.backup.CalendarDates
import com.cdcloud.medarchive.core.flow.InboxQueryHelper
import com.cdcloud.medarchive.core.flow.ShareExportPlanner
import com.cdcloud.medarchive.core.search.DocumentSearchEngine
import com.cdcloud.medarchive.core.search.DocumentSearchEngine.SearchableDocument
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId

class SearchAndBatchHelpersTest {
    private fun utcDayMillis(iso: String): Long = CalendarDates.parseIsoToUtcMillis(iso)!!
    private fun localNoonMillis(y: Int, m: Int, d: Int): Long =
        LocalDateTime.of(y, m, d, 12, 0).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()

    private val momSample = SearchableDocument(
        id = "target", title = "复查报告", hospital = "市一医院",
        documentTypeLabel = "检验报告", originalFilename = "回访原单.pdf",
        ocrText = "血细胞分析 葡萄糖 5.6",
        documentDateEpochMillis = utcDayMillis("2026-04-18"),
        createdAtEpochMillis = localNoonMillis(2026, 5, 1), memberId = "mom",
        encounterHospital = "市一医院", encounterDiagnosis = "糖尿病随访",
        encounterDateEpochMillis = utcDayMillis("2026-03-31"), encounterDepartment = "内分泌科"
    )

    private val dadTwin = momSample.copy(id = "dad-doc", memberId = "dad")

    @Test
    fun reportSixAcceptanceQueriesAllDirectlyHitRightFileWithReason() {
        val docs = listOf(momSample, dadTwin)
        fun hits(q: String) = DocumentSearchEngine.search(docs, q, memberId = "mom").map { it.id }

        assertEquals(listOf("target"), hits("4月 血常规"))
        assertEquals(DocumentSearchEngine.DateMatchSource.REPORT_DATE, DocumentSearchEngine.dateMatchSource(momSample, "4月 血常规"))

        assertEquals("4月血常规 无空格粘连输入也应自动分开命中", listOf("target"), hits("4月血常规"))
        assertEquals(listOf("4月", "血常规"), DocumentSearchEngine.tokenize("4月血常规"))
        assertEquals(listOf("3月", "血常规"), DocumentSearchEngine.tokenize("3月血常规"))

        assertEquals(listOf("target"), hits("3月 血常规"))
        assertEquals(DocumentSearchEngine.DateMatchSource.ENCOUNTER_DATE, DocumentSearchEngine.dateMatchSource(momSample, "3月 血常规"))
        assertTrue(DocumentSearchEngine.dateMatchSource(momSample, "3月 血常规") != DocumentSearchEngine.DateMatchSource.SAVED_DATE)

        assertEquals(listOf("target"), hits("5月 血常规"))
        assertEquals(DocumentSearchEngine.DateMatchSource.SAVED_DATE, DocumentSearchEngine.dateMatchSource(momSample, "5月 血常规"))

        assertEquals(listOf("target"), hits("内分泌科 血常规"))
        assertEquals(listOf("target"), hits("回访原单"))
        assertEquals(listOf("target"), hits("复查报告"))

        // 另一位家人有同名报告时不混入
        assertEquals(emptyList<String>(), DocumentSearchEngine.search(docs, "回访原单", memberId = "dad").filter { it.memberId == "mom" }.map { it.id })
        assertEquals(listOf("dad-doc"), DocumentSearchEngine.search(docs, "回访原单", memberId = "dad").map { it.id })
    }

    @Test
    fun reportDateHitsRankBeforeEncounterDateThenSavedDate() {
        val byReport = momSample.copy(
            id = "by-report", documentDateEpochMillis = utcDayMillis("2026-03-05"),
            encounterDateEpochMillis = utcDayMillis("2026-03-05"), createdAtEpochMillis = localNoonMillis(2026, 5, 1)
        )
        val byEnc = momSample.copy(
            id = "by-enc", documentDateEpochMillis = utcDayMillis("2026-04-18"),
            encounterDateEpochMillis = utcDayMillis("2026-03-12"), createdAtEpochMillis = localNoonMillis(2026, 5, 1)
        )
        val bySaved = momSample.copy(
            id = "by-saved", documentDateEpochMillis = null,
            encounterDateEpochMillis = utcDayMillis("2026-02-11"), createdAtEpochMillis = localNoonMillis(2026, 3, 20)
        )
        // by-saved 正文中不要出现 3月 文字以避免正文日期优先
        val cleanSaved = bySaved.copy(title = "化验单", ocrText = "血细胞分析 白细胞")
        val ordered = DocumentSearchEngine.search(listOf(bySaved, byEnc, byReport), "3月 血常规", "mom")
        assertEquals(listOf("by-report", "by-enc", "by-saved"), ordered.map { it.id })
        assertEquals(DocumentSearchEngine.DateMatchSource.REPORT_DATE, DocumentSearchEngine.dateMatchSource(byReport, "3月"))
        assertEquals(DocumentSearchEngine.DateMatchSource.ENCOUNTER_DATE, DocumentSearchEngine.dateMatchSource(byEnc, "3月"))
        assertEquals(DocumentSearchEngine.DateMatchSource.SAVED_DATE, DocumentSearchEngine.dateMatchSource(cleanSaved, "3月"))
    }

    @Test
    fun shareExportNamesReadableUniqueWithoutTimestamp() {
        val items = listOf(
            ShareExportPlanner.Item("血常规: 复查/1", "2026-04-18", "jpg"),
            ShareExportPlanner.Item("血常规: 复查/1", "2026-04-18", "jpg"),
            ShareExportPlanner.Item("体检发票", "2026-04-19", "pdf")
        )
        val names = ShareExportPlanner.buildExportNames(items)
        assertEquals("2026-04-18 血常规 复查 1.jpg", names[0])
        assertEquals("2026-04-18 血常规 复查 1 (2).jpg", names[1])
        assertEquals("2026-04-19 体检发票.pdf", names[2])
        assertFalse(names.any { it.contains("17") && it.matches(Regex(".*\\d{10,}.*")) })
    }

    @Test
    fun shareExportNamesDoNotDuplicateIsoDateOrPrefixMissingDate() {
        val names = ShareExportPlanner.buildExportNames(
            listOf(
                ShareExportPlanner.Item("2026-03-31 · 门诊病历", "2026-03-31", "pdf"),
                ShareExportPlanner.Item("爸爸的化验单", null, "jpg")
            )
        )
        assertEquals("2026-03-31 · 门诊病历.pdf", names[0])
        assertEquals("爸爸的化验单.jpg", names[1])
    }

    @Test
    fun inboxQuerySplitsTokensAndSupportsMonth() {
        assertTrue(InboxQueryHelper.matches("仁和 血常规", "2026-12-18 · 检验报告", "仁和医院", "血常规 白细胞 6.2", "a.jpg", "检验报告", "2026-12-18"))
        assertFalse(InboxQueryHelper.matches("仁和 10月", "2026-12-18 · 检验报告", "仁和医院", "血常规 白细胞 6.2", "a.jpg", "检验报告", "2026-12-18"))
        assertTrue(InboxQueryHelper.matches("12月", "化验单", "仁和医院", null, "a.jpg", null, "2026-12-18"))
        assertTrue(InboxQueryHelper.matches("检验", "化验单", null, null, "a.jpg", "检验报告", null))
    }

    @Test
    fun exactDayEncounterDateMatchesWithExplicitLabelAndReportDateRanksFirst() {
        val reportOnMar31 = momSample.copy(
            id = "report-331", documentDateEpochMillis = utcDayMillis("2026-03-31"),
            encounterDateEpochMillis = utcDayMillis("2026-03-01"), createdAtEpochMillis = localNoonMillis(2026, 4, 2)
        )
        val docs = listOf(momSample, reportOnMar31, dadTwin)
        fun hits(q: String) = DocumentSearchEngine.search(docs, q, memberId = "mom").map { it.id }

        // 报告日 4/18 未命中 3/31，就诊日 3/31 命中并带清晰来源标签
        assertEquals(listOf("report-331", "target"), hits("3月31日 血常规"))
        assertEquals(DocumentSearchEngine.DateMatchSource.REPORT_DATE, DocumentSearchEngine.dateMatchSource(reportOnMar31, "3月31日 血常规"))
        assertEquals(DocumentSearchEngine.DateMatchSource.ENCOUNTER_DATE, DocumentSearchEngine.dateMatchSource(momSample, "3月31日 血常规"))
        assertEquals("3 月 31 日就诊 · 4 月 18 日报告", DocumentSearchEngine.matchSourceLabel(momSample, "3月31日 血常规"))

        assertEquals(listOf("report-331", "target"), hits("3月31日血常规"))
        assertEquals(listOf("report-331", "target"), hits("2026-03-31"))
        assertEquals("3 月 31 日就诊 · 4 月 18 日报告", DocumentSearchEngine.matchSourceLabel(momSample, "2026-03-31"))

        assertEquals(listOf("target"), hits("4月18日 血常规"))
        assertEquals(DocumentSearchEngine.DateMatchSource.REPORT_DATE, DocumentSearchEngine.dateMatchSource(momSample, "4月18日 血常规"))
        assertEquals(null, DocumentSearchEngine.matchSourceLabel(momSample, "4月18日 血常规"))

        // 显式年份/月份筛选器仍严格按报告日过滤（保留严格报告日筛选）
        val marchFilter = DocumentSearchEngine.Filter(year = 2026, month = 3)
        val strictIds = DocumentSearchEngine.search(docs, "", memberId = "mom", filter = marchFilter).map { it.id }
        assertTrue("report-331" in strictIds)
        assertFalse("target" in strictIds)
    }

    @Test
    fun compoundQueriesWithoutSpacesSplitCleanlyWithSafetyGuards() {
        assertEquals(listOf("内分泌科", "血常规"), DocumentSearchEngine.tokenize("内分泌科血常规"))
        assertEquals(listOf("血常规", "4月"), DocumentSearchEngine.tokenize("血常规4月"))
        assertEquals(listOf("4月份", "血常规"), DocumentSearchEngine.tokenize("4月份血常规"))

        assertEquals(listOf("target"), DocumentSearchEngine.search(listOf(momSample, dadTwin), "内分泌科血常规", "mom").map { it.id })
        assertEquals(listOf("target"), DocumentSearchEngine.search(listOf(momSample, dadTwin), "血常规4月", "mom").map { it.id })
        assertEquals(listOf("target"), DocumentSearchEngine.search(listOf(momSample, dadTwin), "4月份血常规", "mom").map { it.id })

        // 纯科室、内科/外科前缀、纯日期不拆
        assertEquals(listOf("内分泌科"), DocumentSearchEngine.tokenize("内分泌科"))
        assertEquals(listOf("内科"), DocumentSearchEngine.tokenize("内科"))
        assertEquals(listOf("外科"), DocumentSearchEngine.tokenize("外科"))
        assertEquals(listOf("内科血常规"), DocumentSearchEngine.tokenize("内科血常规"))
        assertEquals(listOf("外科病理"), DocumentSearchEngine.tokenize("外科病理"))
        assertEquals(listOf("3月18日"), DocumentSearchEngine.tokenize("3月18日"))
        assertEquals(listOf("2026-03-31"), DocumentSearchEngine.tokenize("2026-03-31"))
        assertEquals(listOf("4月份"), DocumentSearchEngine.tokenize("4月份"))
    }

    @Test
    fun reviewCompletionPolicyCoversOneReadyOfNineAndNewlyReadyAfterStart() {
        // 9 选 1 就绪：确认这 1 份后不能直接关闭（原始勾选批次 9 份），末张跳过也不直接关闭
        assertTrue(com.cdcloud.medarchive.core.flow.ReviewCompletionPolicy.shouldCloseOnFinish(1, 1, true))
        assertFalse(com.cdcloud.medarchive.core.flow.ReviewCompletionPolicy.shouldCloseOnFinish(1, 9, true))
        assertFalse(com.cdcloud.medarchive.core.flow.ReviewCompletionPolicy.shouldCloseOnFinish(5, 9, false))

        // 原批次 9 份：初始 5 就绪，本轮确认 4 跳过 1，第 6 份中途识别完成；另有已删除项不在存活 scope 内
        val initial = listOf("r1", "r2", "r3", "r4", "r5")
        val scopeAliveUnfiled = listOf("r1", "r2", "r3", "r4", "r5", "n6", "ing2", "fail1") // ing3 已删除或已改放，不进 scope
        val ready = mapOf(
            "r1" to true, "r2" to true, "r3" to true, "r4" to true, "r5" to true,
            "n6" to true, "ing2" to false, "fail1" to false
        )
        val complete = mapOf(
            "r1" to true, "r2" to false, "r3" to true, "r4" to true, "r5" to true,
            "n6" to false, "ing2" to false, "fail1" to false
        )
        val res = com.cdcloud.medarchive.core.flow.ReviewCompletionPolicy.computeLateReviewable(
            scopeIds = scopeAliveUnfiled, initialIds = initial,
            isReady = { ready[it] == true }, isReviewComplete = { complete[it] == true }
        )
        assertEquals(listOf("r2", "n6"), res.lateIds)
        assertEquals(1, res.skippedCount)
        assertEquals(listOf("n6"), res.newlyReadyIds)
        assertEquals(1, res.newlyReadyCount)
    }
}
