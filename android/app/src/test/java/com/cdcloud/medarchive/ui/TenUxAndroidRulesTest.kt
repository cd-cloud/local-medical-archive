package com.cdcloud.medarchive.ui

import com.cdcloud.medarchive.RootDialogKind
import com.cdcloud.medarchive.selectRootDialog
import com.cdcloud.medarchive.core.model.CandidateKind
import com.cdcloud.medarchive.core.model.ParsedCandidate
import com.cdcloud.medarchive.ui.screens.inboxMetaText
import com.cdcloud.medarchive.ui.screens.prioritizedCandidateIndices
import com.cdcloud.medarchive.ui.screens.reviewCandidateGroup
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TenUxAndroidRulesTest {

    private fun callSelector(b: BooleanArray): RootDialogKind? = selectRootDialog(
        b[0], b[1], b[2], b[3], b[4], b[5],
        b[6], b[7], b[8], b[9], b[10], b[11]
    )

    @Test
    fun reviewCandidateOrderBaseThenAbnormalThenNaturalDetailsThenConfirmed() {
        val candidates = listOf(
            ParsedCandidate(kind = CandidateKind.OBSERVATION, name = "白细胞", valueNumeric = 5.0, referenceLow = 4.0, referenceHigh = 10.0), // 0 normal obs
            ParsedCandidate(kind = CandidateKind.EXPENSE, amountYuan = "35"), // 1 expense (confirmed)
            ParsedCandidate(kind = CandidateKind.DOCUMENT_TYPE, documentType = "lab"), // 2 type
            ParsedCandidate(kind = CandidateKind.DATE, dateString = "2026-04-18"), // 3 date
            ParsedCandidate(kind = CandidateKind.OBSERVATION, name = "血糖", valueNumeric = 12.0, referenceLow = 3.9, referenceHigh = 6.1), // 4 abnormal obs
            ParsedCandidate(kind = CandidateKind.MEDICATION, name = "二甲双胍"), // 5 med
            ParsedCandidate(kind = CandidateKind.CONDITION_LINK, name = "体癣", provider = "manual_add"), // 6 manual diagnosis
            ParsedCandidate(kind = CandidateKind.OBSERVATION, name = "血小板", valueNumeric = 200.0), // 7 rejected
            ParsedCandidate(kind = CandidateKind.HOSPITAL, hospital = "仁和医院") // 8 hospital
        )
        val result = prioritizedCandidateIndices(candidates, rejectedIndices = setOf(7), confirmedIndices = setOf(1))

        assertEquals("visible indices must be a permutation without duplicates", (candidates.indices - 7).sorted(), result.sorted())
        assertEquals("base fields first in original relative order", listOf(2, 3, 8), result.take(3))
        assertEquals("abnormal observation leads unconfirmed details", 4, result[3])
        val unconfirmedRest = result.drop(4).dropLast(1)
        assertEquals("expense must not jump ahead of normal details; natural order preserved", listOf(0, 5, 6), unconfirmedRest)
        assertEquals("confirmed items sink to bottom", 1, result.last())
    }

    @Test
    fun reviewCandidateGroupBoundaries() {
        assertEquals(0, reviewCandidateGroup(CandidateKind.DOCUMENT_TYPE, false, false))
        assertEquals(0, reviewCandidateGroup(CandidateKind.DATE, false, false))
        assertEquals(1, reviewCandidateGroup(CandidateKind.OBSERVATION, false, true))
        assertEquals(2, reviewCandidateGroup(CandidateKind.EXPENSE, false, false))
        assertEquals(3, reviewCandidateGroup(CandidateKind.OBSERVATION, true, true))
    }

    @Test
    fun inboxMetaDoesNotRepeatTypeAlreadyInTitleAndHidesRoutineReviewState() {
        assertNull(inboxMetaText("2026-04-18 · 检验报告", "检验报告", null))
        assertEquals("检验报告", inboxMetaText("妈妈复查单", "检验报告", null))
        assertEquals("识别中…可先添加", inboxMetaText("2026-04-18 · 检验报告", "检验报告", "识别中…可先添加"))
        assertNull(inboxMetaText("妈妈复查单", null, null))
    }

    @Test
    fun rootDialogArbitrationAlwaysMountsAtMostOneDialog() {
        assertNull(callSelector(BooleanArray(12)))
        assertEquals(RootDialogKind.REVIEW, callSelector(BooleanArray(12) { true }))

        // Issue report stays queued underneath rootPicker and reappears when picker closes
        val pickerAndIssue = BooleanArray(12).also { it[3] = true; it[5] = true }
        assertEquals(RootDialogKind.ROOT_PICKER, callSelector(pickerAndIssue))
        val onlyIssue = BooleanArray(12).also { it[5] = true }
        assertEquals(RootDialogKind.INGEST_ISSUE, callSelector(onlyIssue))

        val wechatAndCapture = BooleanArray(12).also { it[8] = true; it[9] = true }
        assertEquals(RootDialogKind.WECHAT_GUIDE, callSelector(wechatAndCapture))

        val restoreFirst = BooleanArray(12).also { it[4] = true; it[5] = true; it[11] = true }
        assertEquals(RootDialogKind.RESTORE, callSelector(restoreFirst))
    }

    @Test
    fun rootDialogPriorityStrictlyDecreasesAcrossAllSingleAndPairFlags() {
        val expectedOrder = listOf(
            RootDialogKind.REVIEW, RootDialogKind.GROUP_PLAN, RootDialogKind.REVIEW_SUBSET, RootDialogKind.ROOT_PICKER,
            RootDialogKind.RESTORE, RootDialogKind.INGEST_ISSUE, RootDialogKind.PROMPT_BATCH, RootDialogKind.BATCH_LIST,
            RootDialogKind.WECHAT_GUIDE, RootDialogKind.CAPTURE, RootDialogKind.MANUAL_VISIT, RootDialogKind.MANUAL_OBS
        )
        assertEquals(12, expectedOrder.size)
        for (i in 0 until 12) {
            val single = BooleanArray(12).also { it[i] = true }
            assertEquals(expectedOrder[i], callSelector(single))
            for (j in i + 1 until 12) {
                val pair = BooleanArray(12).also { it[i] = true; it[j] = true }
                assertEquals(expectedOrder[i], callSelector(pair))
            }
        }
    }

    @Test
    fun inlineCalendarGridAlwaysHas42CellsMondayFirstAndExactMonthDays() {
        // Feb 2024 (leap) starts Thursday (leadBlanks = 3)
        val feb = com.cdcloud.medarchive.ui.screens.inlineCalendarGridDays(java.time.LocalDate.of(2024, 2, 1))
        org.junit.Assert.assertEquals(42, feb.size)
        val nonNull = feb.filterNotNull()
        org.junit.Assert.assertEquals(29, nonNull.size)
        org.junit.Assert.assertEquals(java.time.LocalDate.of(2024, 2, 1), nonNull.first())
        org.junit.Assert.assertEquals(java.time.LocalDate.of(2024, 2, 29), nonNull.last())
        org.junit.Assert.assertEquals(null, feb[2])
        org.junit.Assert.assertEquals(java.time.LocalDate.of(2024, 2, 1), feb[3])
        // Last non-null sits inside first 31 cells, trailing blanks pad to 42
        val lastIdx = feb.indexOfLast { it != null }
        org.junit.Assert.assertTrue(lastIdx in 27..40)
        org.junit.Assert.assertTrue(feb.drop(lastIdx + 1).all { it == null })

        // Non-leap Feb 2023 (28 days)
        val feb23 = com.cdcloud.medarchive.ui.screens.inlineCalendarGridDays(java.time.LocalDate.of(2023, 2, 1)).filterNotNull()
        org.junit.Assert.assertEquals(28, feb23.size)
    }

    @Test
    fun localCalendarDayToUtcMillisFormatsBackSameIsoDateRegardlessOfDefaultTimezone() {
        val d = java.time.LocalDate.of(2026, 3, 8)
        val ms = com.cdcloud.medarchive.ui.screens.localCalendarDayToUtcMillis(d)
        org.junit.Assert.assertEquals("2026-03-08", com.cdcloud.medarchive.data.ArchiveRepository.formatDate(ms))
        org.junit.Assert.assertEquals(d, com.cdcloud.medarchive.core.backup.CalendarDates.utcMillisToLocalDate(ms))
    }
}
