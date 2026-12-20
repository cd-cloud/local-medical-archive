package com.cdcloud.medarchive.ui

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class CancellationSafeTest {
    @Test
    fun rethrowsCancellationExceptionAndWrapsOrdinaryFailures() = runTest {
        try {
            runCancellableCatching<Unit> { throw CancellationException("cancelled") }
            fail("CancellationException 必须原样抛出，不能被当成普通失败吞掉")
        } catch (e: CancellationException) {
            assertEquals("cancelled", e.message)
        }
        val failed = runCancellableCatching<Unit> { error("磁盘已满") }
        assertTrue(failed.isFailure)
        assertEquals("磁盘已满", failed.exceptionOrNull()?.message)
        assertEquals(42, runCancellableCatching { 42 }.getOrNull())
    }

    @Test
    fun attachRequestRoundTripPreservesIdsAndRejectsMalformed() {
        val home = AttachRequest(requestId = "r1", memberId = "m1", encounterId = null, source = "home")
        assertEquals(home, AttachRequest.decode(home.encode()))
        val detail = AttachRequest(requestId = "r2", memberId = "m2", encounterId = "e2", source = "encounter")
        assertEquals(detail, AttachRequest.decode(detail.encode()))
        assertEquals(null, AttachRequest.decode("bad"))
        assertEquals(null, AttachRequest.decode("|m1||home"))
    }
    @Test
    fun inboxAddedTimeAndGroupLabelsFormatInLocalTimezone() {
        val today = java.time.LocalDate.of(2026, 12, 19)
        fun ms(day: java.time.LocalDate, hour: Int, minute: Int): Long =
            java.time.LocalDateTime.of(day, java.time.LocalTime.of(hour, minute))
                .atZone(java.time.ZoneId.systemDefault()).toInstant().toEpochMilli()

        assertEquals("今天 20:05 添加", com.cdcloud.medarchive.ui.screens.formatInboxAddedTime(ms(today, 20, 5), today))
        assertEquals("昨天 09:30 添加", com.cdcloud.medarchive.ui.screens.formatInboxAddedTime(ms(today.minusDays(1), 9, 30), today))
        assertEquals("12月5日 14:08 添加", com.cdcloud.medarchive.ui.screens.formatInboxAddedTime(ms(java.time.LocalDate.of(2026, 12, 5), 14, 8), today))
        assertEquals("2025-12-31 23:59 添加", com.cdcloud.medarchive.ui.screens.formatInboxAddedTime(ms(java.time.LocalDate.of(2025, 12, 31), 23, 59), today))

        assertEquals("今天添加 · 4 份", com.cdcloud.medarchive.ui.screens.formatInboxDayGroupTitle(ms(today, 8, 0), 4, today))
        assertEquals("昨天添加 · 2 份", com.cdcloud.medarchive.ui.screens.formatInboxDayGroupTitle(ms(today.minusDays(1), 8, 0), 2, today))
        assertEquals("12月5日添加 · 1 份", com.cdcloud.medarchive.ui.screens.formatInboxDayGroupTitle(ms(java.time.LocalDate.of(2026, 12, 5), 8, 0), 1, today))
        assertEquals("2025年12月31日添加 · 3 份", com.cdcloud.medarchive.ui.screens.formatInboxDayGroupTitle(ms(java.time.LocalDate.of(2025, 12, 31), 8, 0), 3, today))
    }
}
