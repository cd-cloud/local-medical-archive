package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.backup.BackupArchiveCodec
import com.cdcloud.medarchive.core.backup.OriginalPathResolver
import com.cdcloud.medarchive.core.model.CandidateListCodec
import com.cdcloud.medarchive.core.stitch.VerticalStitchPlanner
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class ReviewRegressionTest {

    @Test
    fun originalPathsFollowSpecAndReadLegacyAndroidPackages() {
        assertEquals("originals/abc.jpg", OriginalPathResolver.canonicalExportPath("abc.jpg"))
        val bytes = "pdf-bytes".toByteArray()
        val sha = BackupArchiveCodec.sha256Hex(bytes)

        // 标准 originals/ 路径
        assertArrayEquals(bytes, OriginalPathResolver.verifyOriginalBytes("报告", "originals/abc.jpg", sha, mapOf("originals/abc.jpg" to bytes)))
        // 旧 Android 包 archiveFile=documents/abc.jpg（ZIP 内也是 documents/abc.jpg）可直接迁移
        assertArrayEquals(bytes, OriginalPathResolver.verifyOriginalBytes("报告", "documents/abc.jpg", sha, mapOf("documents/abc.jpg" to bytes)))
        // 旧裸文件名
        assertArrayEquals(bytes, OriginalPathResolver.verifyOriginalBytes("报告", "abc.jpg", sha, mapOf("originals/abc.jpg" to bytes)))

        // 缺件必须中止
        try {
            OriginalPathResolver.verifyOriginalBytes("报告", "documents/abc.jpg", sha, emptyMap())
            fail("缺少原件必须报错")
        } catch (_: BackupArchiveCodec.BackupException) {}

        // 哈希不符必须中止
        try {
            OriginalPathResolver.verifyOriginalBytes("报告", "originals/abc.jpg", sha, mapOf("originals/abc.jpg" to "tampered".toByteArray()))
            fail("哈希不符必须报错")
        } catch (_: BackupArchiveCodec.BackupException) {}

        // 多路径内容冲突必须中止
        try {
            OriginalPathResolver.verifyOriginalBytes("报告", "originals/abc.jpg", sha, mapOf("originals/abc.jpg" to bytes, "documents/abc.jpg" to "other".toByteArray()))
            fail("多路径内容冲突必须报错")
        } catch (_: BackupArchiveCodec.BackupException) {}
    }

    @Test
    fun desktopActionItemCandidateIsToleratedAndReviewIndicesRemapped() {
        val raw = """
        [
          {"kind":"action_item","provider":"desktop","name":"3个月后复查"},
          {"kind":"observation","provider":"rules","name":"肌酐","valueNumeric":68.5,"unit":"umol/L"},
          {"kind":"future_unknown_kind","provider":"x","name":"未来类型"},
          {"kind":"date","provider":"rules","dateString":"2026-11-20"}
        ]
        """.trimIndent()
        val decoded = CandidateListCodec.decode(raw, confirmed = listOf(0, 1, 3), rejected = listOf(2))
        assertEquals(2, decoded.candidates.size)
        assertEquals("肌酐", decoded.candidates[0].name)
        assertEquals("2026-11-20", decoded.candidates[1].dateString)
        assertEquals(listOf(0, 1), decoded.confirmedIndices)
        assertTrue(decoded.rejectedIndices.isEmpty())
    }

    @Test
    fun verticalStitchProducesExactSequentialRowsWithoutOverwriteOrTrailingBlank() {
        // 两张各高 1000 行、重叠 200 行的逐行编号图：上图 0..999，下图 800..1799
        val top = IntArray(1000) { it }
        val bottom = IntArray(1000) { 800 + it }
        val (out, outH) = VerticalStitchPlanner.stitchArgb(top, 1, 1000, bottom, 1, 1000, overlapPx = 200)
        assertEquals(1800, outH)
        val expected = IntArray(1800) { it }
        assertArrayEquals("拼接结果必须逐行是 0..1799，接缝不重复、前 800 行不被覆盖、末尾无空白", expected, out)

        // 不同宽度取交集宽度也不会错位
        val topWide = IntArray(2000) { it / 2 }
        val bottomNarrow = IntArray(1000) { 800 + it }
        val (out2, h2) = VerticalStitchPlanner.stitchArgb(topWide, 2, 1000, bottomNarrow, 1, 1000, overlapPx = 200)
        assertEquals(1800, h2)
        assertArrayEquals(expected, out2)
    }

    @Test
    fun reimportAfterFilingIntoEncounterDoesNotAbortButCrossMemberStillAborts() {
        val policy = com.cdcloud.medarchive.core.backup.BackupImportPolicy
        // 本机已归入 E1，备份里同一张单据还在待整理（null）：幂等复用，不报错
        assertEquals(
            com.cdcloud.medarchive.core.backup.BackupImportPolicy.ExistingDocAction.REUSE_AS_IS,
            policy.resolveExistingDocument("mom", "enc-1", "mom", null, null, "化验单")
        )
        // 本机还在待整理，备份里已归入 E1：补全看病关联
        assertEquals(
            com.cdcloud.medarchive.core.backup.BackupImportPolicy.ExistingDocAction.LINK_ENCOUNTER,
            policy.resolveExistingDocument("mom", null, "mom", "enc-1", "mom", "化验单")
        )
        // 同一成员在两端归入了不同看病：保留本机归档，不整包中止
        assertEquals(
            com.cdcloud.medarchive.core.backup.BackupImportPolicy.ExistingDocAction.REUSE_AS_IS,
            policy.resolveExistingDocument("mom", "enc-1", "mom", "enc-2", "mom", "化验单")
        )
        // 跨成员同哈希原件：必须中止
        try {
            policy.resolveExistingDocument("mom", "enc-1", "dad", "enc-9", "dad", "化验单")
            fail("跨成员同哈希原件必须中止导入")
        } catch (_: BackupArchiveCodec.BackupException) {}

        // 指标/用药/费用引用的看病或单据属于其他成员时必须中止
        try {
            policy.requireConsistentOwnership("指标", "mom", encounterOwnerId = "dad", documentOwnerId = "mom")
            fail("跨成员看病引用必须中止")
        } catch (_: BackupArchiveCodec.BackupException) {}
        policy.requireConsistentOwnership("指标", "mom", encounterOwnerId = "mom", documentOwnerId = "mom")
    }
}
