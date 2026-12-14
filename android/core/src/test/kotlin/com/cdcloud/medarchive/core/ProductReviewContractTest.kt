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
    private fun millis(date: String) = PortableTimeParser.parseDateToEpochMillis(date, zone)!!

    private val sampleDocs = listOf(
        SearchableDocument(
            id = "doc-cbc", title = "2026-03-18 · 检验报告", hospital = "市一医院",
            documentTypeLabel = "检验报告", originalFilename = "a.jpg", ocrText = "血常规 白细胞计数 6.3",
            documentDateEpochMillis = millis("2026-03-18"), createdAtEpochMillis = millis("2026-03-19"), memberId = "mom"
        ),
        SearchableDocument(
            id = "doc-glu", title = "2026-03-18 · 检验报告", hospital = "市一医院",
            documentTypeLabel = "检验报告", originalFilename = "b.jpg", ocrText = "葡萄糖 5.6 mmol/L",
            documentDateEpochMillis = millis("2026-03-18"), createdAtEpochMillis = millis("2026-03-20"), memberId = "mom"
        ),
        SearchableDocument(
            id = "doc-inv", title = "2026-09-12 · 发票", hospital = "市一医院",
            documentTypeLabel = "票据/发票", originalFilename = "c.pdf", ocrText = null,
            documentDateEpochMillis = millis("2026-09-12"), createdAtEpochMillis = millis("2026-09-12"), memberId = "mom"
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
    fun partialReviewDoesNotCountAsComplete() {
        val codec = com.cdcloud.medarchive.core.model.CandidateListCodec
        assertEquals(false, codec.isReviewComplete(15, confirmed = listOf(0, 1, 2), rejected = listOf(3, 4)))
        assertEquals(false, codec.isReviewComplete(15, confirmed = emptyList(), rejected = emptyList()))
        assertEquals(true, codec.isReviewComplete(3, confirmed = listOf(0, 1), rejected = listOf(2)))
        assertEquals(true, codec.isReviewComplete(0, confirmed = emptyList(), rejected = emptyList()))
    }
}
