package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.flow.ShareSelectionVerifier
import com.cdcloud.medarchive.core.flow.ShareSelectionVerifier.Candidate
import org.junit.Assert.*
import org.junit.Test

class ShareSelectionVerifierTest {

    @Test
    fun searchAtoBtoADoesNotIncludeOrReviveHiddenSelections() {
        val memberOf = mapOf("a1" to "m1", "a2" to "m1", "b1" to "m1", "b2" to "m1", "otherM" to "m2")
        // A 结果勾 a1
        val selA = listOf("a1")
        val inA = ShareSelectionVerifier.orderedVisibleSelection(listOf("a1", "a2"), selA, "m1", memberOf)
        assertEquals(listOf("a1"), inA)

        // 切到不相交的 B，关键词变化剔除隐藏项
        val (keptAfterB, removed) = ShareSelectionVerifier.pruneHiddenSelection(listOf("b1", "b2"), listOf("a1"))
        assertEquals(1, removed)
        assertTrue(keptAfterB.isEmpty())

        // B 勾 b1（即使调用方仍残留旧列表，orderedVisibleSelection 也只取 B 的交集）
        val withStale = ShareSelectionVerifier.orderedVisibleSelection(listOf("b1", "b2"), listOf("a1", "b1", "otherM"), "m1", memberOf)
        assertEquals(listOf("b1"), withStale)

        // 切回 A：已被剔除的 a1 不会自动选回
        val backToA = ShareSelectionVerifier.orderedVisibleSelection(listOf("a1", "a2"), keptAfterB + "b1", "m1", memberOf)
        assertTrue("a1" !in backToA)
        assertFalse("b1" in backToA)
    }

    @Test
    fun reverseCheckOrderFollowsListDisplayOrder() {
        val memberOf = mapOf("d1" to "m1", "d2" to "m1", "d3" to "m1")
        // 用户先勾 d3，再勾 d1
        val selectedInClickOrder = listOf("d3", "d1")
        val ordered = ShareSelectionVerifier.orderedVisibleSelection(listOf("d1", "d2", "d3"), selectedInClickOrder, "m1", memberOf)
        assertEquals(listOf("d1", "d3"), ordered)
    }

    @Test
    fun verifyBeforeSendBlocksDeletedMovedUnreadableDuplicateOrEmpty() {
        val live = mapOf(
            "1" to Candidate("1", "m1", "报告A.pdf"),
            "2" to Candidate("2", "m1", "报告B.pdf")
        )
        val ok = ShareSelectionVerifier.verifyBeforeSend(listOf("2", "1"), "m1", live) { true }
        assertTrue(ok.isSuccess)
        assertEquals(listOf("2", "1"), ok.getOrThrow())

        val deleted = ShareSelectionVerifier.verifyBeforeSend(listOf("1", "3"), "m1", live) { true }
        assertTrue(deleted.isFailure)
        assertTrue(deleted.exceptionOrNull()!!.message!!.contains("本次未发送任何文件"))

        val moved = ShareSelectionVerifier.verifyBeforeSend(
            listOf("1"), "m1", mapOf("1" to Candidate("1", "m2", "报告A.pdf"))
        ) { true }
        assertTrue(moved.isFailure)
        assertTrue(moved.exceptionOrNull()!!.message!!.contains("报告A.pdf"))

        val unreadable = ShareSelectionVerifier.verifyBeforeSend(listOf("2"), "m1", live) { false }
        assertTrue(unreadable.isFailure)
        assertTrue(unreadable.exceptionOrNull()!!.message!!.contains("报告B.pdf"))

        assertTrue(ShareSelectionVerifier.verifyBeforeSend(emptyList(), "m1", live) { true }.isFailure)
        assertTrue(ShareSelectionVerifier.verifyBeforeSend(listOf("1", "1"), "m1", live) { true }.isFailure)
    }
}
