package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.backup.PortableTimeParser
import com.cdcloud.medarchive.core.search.DocumentSearchEngine
import com.cdcloud.medarchive.core.search.DocumentSearchEngine.SearchableDocument
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Test
import java.time.ZoneId

class ProductReviewContractTest {
    private val zone = ZoneId.of("Asia/Shanghai")
    // 日历日期按 UTC 零点存储；保存时刻按带时区偏移的具体时刻构造，保证在任何运行环境时区下含义一致
    private fun millis(date: String) = com.cdcloud.medarchive.core.backup.CalendarDates.parseIsoToUtcMillis(date)!!
    private fun instantMillis(date: String) = PortableTimeParser.parseToEpochMillis("${date}T12:00:00+08:00", zone)!!

    private val sampleDocs = listOf(
        SearchableDocument(
            id = "doc-cbc", title = "2026-03-18 · 检验报告", hospital = "市一医院",
            documentTypeLabel = "检验报告", originalFilename = "a.jpg", ocrText = "血常规 白细胞计数 6.3",
            documentDateEpochMillis = millis("2026-03-18"), createdAtEpochMillis = instantMillis("2026-03-19"), memberId = "mom"
        ),
        SearchableDocument(
            id = "doc-glu", title = "2026-03-18 · 检验报告", hospital = "市一医院",
            documentTypeLabel = "检验报告", originalFilename = "b.jpg", ocrText = "葡萄糖 5.6 mmol/L",
            documentDateEpochMillis = millis("2026-03-18"), createdAtEpochMillis = instantMillis("2026-03-20"), memberId = "mom"
        ),
        SearchableDocument(
            id = "doc-inv", title = "2026-09-12 · 发票", hospital = "市一医院",
            documentTypeLabel = "票据/发票", originalFilename = "c.pdf", ocrText = null,
            documentDateEpochMillis = millis("2026-09-12"), createdAtEpochMillis = instantMillis("2026-09-12"), memberId = "mom"
        )
    )

    private fun hitIds(query: String): List<String> =
        DocumentSearchEngine.search(sampleDocs, query, memberId = "mom").map { it.id }

    @Test
    fun multiConditionSearchMatchesAcrossHospitalMonthAndSynonyms() {
        assertEquals(listOf("doc-inv", "doc-glu", "doc-cbc"), hitIds("市一医院"))
        assertEquals(listOf("doc-cbc"), hitIds("血常规"))
        assertEquals(listOf("doc-glu"), hitIds("血糖"))
        assertEquals(listOf("doc-cbc"), hitIds("市一医院 血常规"))
        assertEquals(listOf("doc-cbc"), hitIds("3月 血常规"))
        assertEquals(listOf("doc-glu"), hitIds("2026年3月 血糖"))
        // 同日报告按保存时间倒序（后保存的 doc-glu 在前）
        assertEquals(listOf("doc-glu", "doc-cbc"), hitIds("2026-03"))
        assertEquals(listOf("doc-inv"), hitIds("发票"))
        assertEquals(listOf("doc-inv"), hitIds("9月 发票"))
        assertEquals(emptyList<String>(), hitIds("市一医院 血常规 9月"))
    }

    @Test
    fun blankQueryListsRecentFirstAndRespectsFiltersAndMemberIsolation() {
        val recent = DocumentSearchEngine.search(sampleDocs, "", memberId = "mom")
        assertEquals(listOf("doc-inv", "doc-glu", "doc-cbc"), recent.map { it.id })
        val marchOnly = DocumentSearchEngine.search(sampleDocs, "", memberId = "mom", filter = DocumentSearchEngine.Filter(year = 2026, month = 3))
        assertEquals(listOf("doc-glu", "doc-cbc"), marchOnly.map { it.id })
        assertEquals(emptyList<String>(), DocumentSearchEngine.search(sampleDocs, "血常规", memberId = "dad").map { it.id })
        assertNotNull(DocumentSearchEngine.snippet(sampleDocs[1], "市一医院 血糖"))
    }

    @Test
    fun importSummaryAndBatchGroupingReflectEveryFileDestination() {
        assertEquals(
            "妈妈 · 已保存 2 份，已有 1 份，1 份未读入",
            com.cdcloud.medarchive.core.flow.ProductFlowHelpers.formatImportSummary("妈妈", added = 2, existing = 1, failed = 1)
        )
        assertEquals(
            "妈妈 · 已保存 1 份（3 张重叠截图合为 1 份长报告）",
            com.cdcloud.medarchive.core.flow.ProductFlowHelpers.formatImportSummary("妈妈", added = 1, existing = 0, failed = 0, stitchedSourceCount = 3, stitchedOutputCount = 1)
        )
        assertEquals(2, com.cdcloud.medarchive.core.flow.ProductFlowHelpers.distinctContextGroups(listOf("2026-03-18" to "市一医院", "2026-09-12" to null)))
        assertEquals(1, com.cdcloud.medarchive.core.flow.ProductFlowHelpers.distinctContextGroups(listOf("2026-03-18" to "市一医院", "2026-03-18" to "市一医院")))
        assertEquals(0, com.cdcloud.medarchive.core.flow.ProductFlowHelpers.distinctContextGroups(listOf(null to null, "" to "")))
    }

    @Test
    fun hospitalAliasesPanelSynonymsAndExactDaySearchWorkTogether() {
        val bj3Docs = listOf(
            sampleDocs[0].copy(id = "bj-cbc-18", hospital = "北京大学第三医院", ocrText = "血细胞分析 白细胞 6.3"),
            sampleDocs[0].copy(id = "bj-cbc-19", hospital = "北京大学第三医院", ocrText = "血常规 白细胞 6.8", documentDateEpochMillis = millis("2026-03-19")),
            sampleDocs[2].copy(id = "bj-inv", hospital = "北京大学第三医院")
        )
        fun hits(q: String) = DocumentSearchEngine.search(bj3Docs, q, memberId = "mom").map { it.id }
        assertEquals(listOf("bj-cbc-19", "bj-cbc-18"), hits("北医三院 血常规"))
        assertEquals(listOf("bj-cbc-19", "bj-cbc-18"), hits("北京大学第三医院 血常规"))
        assertEquals(listOf("bj-cbc-19", "bj-cbc-18"), hits("北医三院 血细胞分析"))
        assertEquals(listOf("bj-cbc-18"), DocumentSearchEngine.search(listOf(bj3Docs[0], bj3Docs[2]), "北医三院 血常规", "mom").map { it.id })
        assertEquals(listOf("bj-cbc-19", "bj-cbc-18"), hits("3月 北医三院 血常规"))
        // 指定 18 日时只命中 18 日，排除 19 日的报告
        assertEquals(listOf("bj-cbc-18"), hits("3月18日 血常规"))
        assertEquals(listOf("bj-cbc-18"), hits("2026年3月18日 北医三院"))

        // 无报告日期、2026-09-20 保存的文件：输入「2026」与点「2026年」筛选结果一致，并标注是按保存时间召回
        val undated = listOf(sampleDocs[2].copy(id = "undated", title = "日期待补 · 票据/发票", documentDateEpochMillis = null, createdAtEpochMillis = instantMillis("2026-09-20")))
        val undatedHits = DocumentSearchEngine.search(undated, "2026", memberId = "mom")
        assertEquals(listOf("undated"), undatedHits.map { it.id })
        assertEquals(true, DocumentSearchEngine.matchedBySavedDateOnly(undatedHits.first(), "2026"))
        assertEquals(false, DocumentSearchEngine.matchedBySavedDateOnly(sampleDocs[0], "3月 血常规"))
    }

    @Test
    fun partialReviewDoesNotCountAsComplete() {
        val codec = com.cdcloud.medarchive.core.model.CandidateListCodec
        assertEquals(false, codec.isReviewComplete(15, confirmed = listOf(0, 1, 2), rejected = listOf(3, 4)))
        assertEquals(false, codec.isReviewComplete(15, confirmed = emptyList(), rejected = emptyList()))
        assertEquals(true, codec.isReviewComplete(3, confirmed = listOf(0, 1), rejected = listOf(2)))
        assertEquals(true, codec.isReviewComplete(0, confirmed = emptyList(), rejected = emptyList()))
    }

    @Test
    fun crossMemberConflictSummaryKeepsSavedFilesClear() {
        val msg = com.cdcloud.medarchive.core.flow.ProductFlowHelpers.formatDetailedSummary(
            memberName = "妈妈", added = 2, existing = 0, conflictCount = 1, conflictOwnerNames = listOf("爸爸"), failed = 0
        )
        assertEquals("妈妈 · 已保存 2 份；另 1 份已在「爸爸」的档案中，未保存到妈妈", msg)
    }

    @Test
    fun calendarDateSearchIsStableAcrossDeviceTimezones() {
        val docs = listOf(
            sampleDocs[0].copy(id = "bj-cbc-18", hospital = "北京大学第三医院", documentDateEpochMillis = millis("2026-03-18")),
            sampleDocs[0].copy(id = "bj-cbc-19", hospital = "北京大学第三医院", documentDateEpochMillis = millis("2026-03-19"))
        )
        for (tz in listOf("Asia/Shanghai", "UTC", "America/Los_Angeles")) {
            val z = ZoneId.of(tz)
            val hits = DocumentSearchEngine.search(docs, "3月18日 血常规", "mom", zone = z).map { it.id }
            assertEquals("在 $tz 下搜 3月18日 必须只命中 18 日", listOf("bj-cbc-18"), hits)
            assertEquals("2026-03-18", com.cdcloud.medarchive.core.backup.CalendarDates.formatUtcMillis(docs[0].documentDateEpochMillis!!))
        }
        // 历史 v1「上海当地零点」毫秒迁移后应保持日历日期 2026-03-18（无论当前设备时区）
        val legacyShanghaiMidnight = java.time.LocalDate.of(2026, 3, 18).atStartOfDay(zone).toInstant().toEpochMilli()
        val migrated = com.cdcloud.medarchive.core.backup.CalendarDates.migrateLegacyMillisToUtcMillis(legacyShanghaiMidnight, zone)
        assertEquals("2026-03-18", com.cdcloud.medarchive.core.backup.CalendarDates.formatUtcMillis(migrated))
        // 若原始候选日期与本地时区还原不同，优先使用原始候选日期
        val migratedWithExplicit = com.cdcloud.medarchive.core.backup.CalendarDates.migrateLegacyMillisToUtcMillis(legacyShanghaiMidnight, ZoneId.of("America/Los_Angeles"), "2026-03-18")
        assertEquals("2026-03-18", com.cdcloud.medarchive.core.backup.CalendarDates.formatUtcMillis(migratedWithExplicit))
    }

    @Test
    fun corruptedPendingBatchAutoRetriesOnlyOnceAndFilesSortNaturally() {
        val gate = com.cdcloud.medarchive.core.flow.ProductFlowHelpers.PendingBatchAutoRetry()
        assertEquals(true, gate.shouldAutoImport("batch-1", hasSoleRealMember = true))
        // 损坏件留在目录后，连续多次刷新都不得再次自动重试
        repeat(5) { assertEquals(false, gate.shouldAutoImport("batch-1", hasSoleRealMember = true)) }
        // 多成员不自动导入；用户点「重试」后允许再试一次
        assertEquals(false, gate.shouldAutoImport("batch-2", hasSoleRealMember = false))
        gate.reset("batch-1")
        assertEquals(true, gate.shouldAutoImport("batch-1", hasSoleRealMember = true))

        val names = listOf("10.img", "2.img", "1.pdf", "12.img", "3.img.tmp")
        val complete = names.filter { com.cdcloud.medarchive.core.flow.ProductFlowHelpers.isCompleteStagedFile(it) }
            .sortedWith(com.cdcloud.medarchive.core.flow.ProductFlowHelpers.naturalFileComparator())
        assertEquals(listOf("1.pdf", "2.img", "10.img", "12.img"), complete)
    }
}
