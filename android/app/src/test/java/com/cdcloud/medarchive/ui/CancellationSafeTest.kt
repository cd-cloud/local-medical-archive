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
}
