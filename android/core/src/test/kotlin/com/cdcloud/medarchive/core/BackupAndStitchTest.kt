package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.backup.BackupArchiveCodec
import com.cdcloud.medarchive.core.model.MemberDTO
import com.cdcloud.medarchive.core.model.PortableBackup
import com.cdcloud.medarchive.core.stitch.OverlapMatcher
import kotlinx.serialization.json.Json
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class BackupAndStitchTest {

    @Test
    fun encryptedAndPlainBackupsRoundTripWithChecksumVerification() {
        val backup = PortableBackup(
            createdAt = "2026-12-13T10:00:00+08:00",
            members = listOf(MemberDTO(id = "m-1", displayName = "妈妈", birthYear = 1958, createdAt = "2026-12-13T10:00:00+08:00"))
        )
        val payload = Json.encodeToString(PortableBackup.serializer(), backup).toByteArray()
        val original = "demo-original-bytes".toByteArray()

        val enc = BackupArchiveCodec.encode(payload, mapOf("documents/abc.jpg" to original), "secret-pw-123", "0.2.60", backup.createdAt)
        assertTrue(BackupArchiveCodec.needsPassword(enc))
        val opened = BackupArchiveCodec.decode(enc, "secret-pw-123")
        assertEquals("lma-portable-v2", opened.manifest?.format)
        assertArrayEquals(payload, opened.payload)
        assertArrayEquals(original, opened.files["documents/abc.jpg"])

        try {
            BackupArchiveCodec.decode(enc, "wrong-password")
            fail("错误密码必须拒绝解密")
        } catch (_: BackupArchiveCodec.BackupException) {
        }

        val plain = BackupArchiveCodec.encode(payload, emptyMap(), "", "0.2.60", backup.createdAt)
        assertFalse(BackupArchiveCodec.needsPassword(plain))
        val decodedPlain = Json.decodeFromString<PortableBackup>(BackupArchiveCodec.decode(plain, "").payload.decodeToString())
        assertEquals("妈妈", decodedPlain.members.first().displayName)
    }

    @Test
    fun keyDerivationAndDecryptionMatchPythonAndIosVector() {
        val salt = ByteArray(16) { it.toByte() }
        val key = BackupArchiveCodec.deriveKey("secret-pw-123", salt)
        val hex = key.joinToString("") { "%02x".format(it) }
        assertEquals("80c4f869b508b6c25b6b39d18fa1cf24bbaaa4a813db77442f098bc05d6881ff", hex)

        // 由 Python cryptography 按 iOS BackupArchiveCodec 规范生成的 lma-portable-v2 加密备份包
        val vectorB64 = "UEsDBBQAAAAIALuTjV0SagpRdgAAAJ4AAAANAAAAY2hlY2tzdW1zLnR4dA3ByQ3CMBAAwH+qcAXIe9mbctZ7SCBIkMKH7mEGVkGfVm69pBhYsIRp8RTG6RWTKbCTeNn0mLsTUy4s3I26ZmsvO+6V1+f2uM5jC+Xoyj58gXuMEOUUE0sigJkhZUu8g+IOAihDVST/fPTB1Nrbvs/T4paHbz9QSwMEFAAAAAgAu5ONXfbpaJqrAAAA1AAAAA0AAABtYW5pZmVzdC5qc29uHY7BDoIwEET/pWdKpkVQuRGNIfGo8eCtlCUhQNuUQjTGf7eYzGnnzcx+WGf9pAIr2Tgp7qwPqhmJr5IlTHtSgdpqcyVkwYXkIrsD5V/PiCjnHuTn3prIIJVpgXglo/3bxSgrg18oYUPbRb++ni/8Vlcy36oOTR94bzrLt+VG6WFxfBUxPqsx1PTaGgEBiQw75CiwxwFHKDTQaEHoItxavUxkwnyyi4mfiu8PUEsDBBQAAAAIALuTjV0pZFf6GQIAABQCAAALAAAAcGF5bG9hZC5lbmMBFALr/QABAgMEBQYHCAkKC+MKEyvoKeAzPqNu15VNNgAczBWi2un7b8YB1hYMHL/8dILNnMs3crxFzRdlfwn0fmXjM5Jg1b0VC5S37QHVnmOTGEZxmSnlO9I19nlvmTQfSniMKMZrF9khxRfq14G8lnhNlqVemQrYEmGZ9g/3Di1WNjehN1NQVdHrqKsqIo6zOMToysCqMJbY1HsyjmFs6W/Nko5QGGyLebYP6JU5mRqN8HA0HU9YLhtcgwuzeggEnj7d5gw7xNNnvpUxIH3Jbo3idIV2CUxJ07p9Yz353yZ6GI1jIa7g/YigWWAwQy9knJ/lc6ypok2DU8PdtVx/mGHrdsEhAMdC3CCt/ebSMqDVa3g3lNiAXNSBkg6MSbp/YYZXqjjvR+Um5ad4Fn9dxZBGaReLpFdOrEsoT5ImNexsf965KtacVIqAKY2BvIJ9XjkYLqpnLGkX7Nov6wwsmfcXc+KDv7QO3HPu67Z7AaN8GfiGC/AhRAyV9NyM63x9EjS723siwcFs70iU8GJcqn1EiiRgD9fnnjJfg90mAqOvcKZ5/ouM8QpMe8Yrw7CLqNsItFzxMejTB1+wv7YJ0+u/QV8G4RzO1HE8dMQe3eCTd/LbBF3vZOmM3uIvW0pZ9S9mkyQlBeMT70a/lQkWyBcZeF1uZHSO5p+mCQZ5nKh6DMU6GK0c71na0X3UGQMxm0scaPs+SUVQSwECFAMUAAAACAC7k41dEmoKUXYAAACeAAAADQAAAAAAAAAAAAAAgAEAAAAAY2hlY2tzdW1zLnR4dFBLAQIUAxQAAAAIALuTjV326WiaqwAAANQAAAANAAAAAAAAAAAAAACAAaEAAABtYW5pZmVzdC5qc29uUEsBAhQDFAAAAAgAu5ONXSlkV/oZAgAAFAIAAAsAAAAAAAAAAAAAAIABdwEAAHBheWxvYWQuZW5jUEsFBgAAAAADAAMArwAAALkDAAAAAA=="
        val archive = java.util.Base64.getDecoder().decode(vectorB64)
        val opened = BackupArchiveCodec.decode(archive, "secret-pw-123")
        assertEquals("{\"format\":\"lma-portable-v1\",\"members\":[]}", opened.payload.decodeToString())
        assertEquals("ios-original-jpeg", opened.files["documents/a.jpg"]?.decodeToString())
    }

    @Test
    fun overlapMatcherFindsTextOverlapAndRejectsUnrelatedOrBlankPages() {
        val w = 160
        val fullH = 600
        fun renderPage(offset: Int, seed: Int): OverlapMatcher.GrayThumb {
            val h = 300
            val px = ByteArray(w * h) { 0xFF.toByte() }
            for (globalY in offset until offset + h) {
                if ((globalY + seed * 17) % 31 in 4..9) {
                    val len = 40 + ((globalY * 13 + seed * 7) % 80)
                    for (x in 12 until 12 + len) px[(globalY - offset) * w + x] = 30
                }
            }
            return OverlapMatcher.GrayThumb(w, h, px)
        }
        val a = renderPage(offset = 0, seed = 1)
        val b = renderPage(offset = 210, seed = 1)
        val hit = OverlapMatcher.findOverlap(a, b, bFullHeight = fullH)
        assertNotNull("真实重叠应命中", hit)
        assertTrue("估计重叠像素应接近 180，实际 ${hit!!.estimatedFullOverlapPx}",
            kotlin.math.abs(hit.estimatedFullOverlapPx - 180) <= 8)

        val unrelated = renderPage(offset = 0, seed = 9)
        assertNull("无关单据不得误拼", OverlapMatcher.findOverlap(a, unrelated, bFullHeight = fullH))

        val blank = OverlapMatcher.GrayThumb(w, 300, ByteArray(w * 300) { 0xFF.toByte() })
        assertNull("纯白边不得误拼", OverlapMatcher.findOverlap(blank, blank, bFullHeight = fullH))
    }

    @Test
    fun backupCapacityLimitsRejectOversizeOnEncodeAndDecode() {
        val payload = "{\"format\":\"lma-portable-v1\"}".toByteArray()
        val createdAt = "2026-12-15T00:00:00Z"
        val tiny = BackupArchiveCodec.BackupLimits(maxEntryBytes = 4096, maxTotalBytes = 5000)
        // 导出前：单个原件超过单条目上限必须拒绝
        try {
            BackupArchiveCodec.encode(payload, mapOf("originals/big.jpg" to ByteArray(4097)), "", "0.2.60", createdAt, limits = tiny)
            fail("单个原件超过上限必须在导出前拒绝")
        } catch (_: BackupArchiveCodec.BackupException) {}
        // 导出前：总量超过上限必须拒绝（即使每份都未超单条目上限）
        try {
            BackupArchiveCodec.encode(
                payload,
                mapOf("originals/a.jpg" to ByteArray(3000), "originals/b.jpg" to ByteArray(3000)),
                "", "0.2.60", createdAt, limits = tiny
            )
            fail("备份包总量超过上限必须在导出前拒绝")
        } catch (_: BackupArchiveCodec.BackupException) {}

        // 导入时：同一份合法小包在严格的单条目/总量限制下都要明确报超限而非 OOM 或读一半
        val ok = BackupArchiveCodec.encode(payload, mapOf("originals/a.jpg" to ByteArray(3000)), "", "0.2.60", createdAt)
        try {
            BackupArchiveCodec.decode(ok, "", limits = BackupArchiveCodec.BackupLimits(maxEntryBytes = 1024, maxTotalBytes = 1024 * 1024))
            fail("导入时单个条目超过上限必须拒绝")
        } catch (_: BackupArchiveCodec.BackupException) {}
        try {
            BackupArchiveCodec.decode(ok, "", limits = BackupArchiveCodec.BackupLimits(maxEntryBytes = 1024 * 1024, maxTotalBytes = 2048))
            fail("导入时累计条目字节超过上限必须拒绝")
        } catch (_: BackupArchiveCodec.BackupException) {}
        // 默认限额内的正常样本仍可编解码
        val opened = BackupArchiveCodec.decode(ok, "")
        assertArrayEquals(ByteArray(3000), opened.files["originals/a.jpg"])
    }

    @Test
    fun backupIdMappingIsDeterministicForIdempotency() {
        val uuid = "f47ac10b-58cc-4372-a567-0e02b2c3d479"
        assertEquals(uuid, com.cdcloud.medarchive.core.backup.BackupIdMapper.stableUuid(uuid))
        val a = com.cdcloud.medarchive.core.backup.BackupIdMapper.stableUuid("member-1")
        val b = com.cdcloud.medarchive.core.backup.BackupIdMapper.stableUuid("member-1")
        val c = com.cdcloud.medarchive.core.backup.BackupIdMapper.stableUuid("member-2")
        assertEquals("同一非 UUID 外部 ID 必须确定性映射，保证重复导入幂等", a, b)
        assertFalse(a == c)
    }

    @Test
    fun candidateMergerDeduplicatesOverlappingIndicatorsAndKeepsRicherReference() {
        val t = listOf(
            com.cdcloud.medarchive.core.model.ParsedCandidate(kind = com.cdcloud.medarchive.core.model.CandidateKind.DATE, dateString = "2026-11-20"),
            com.cdcloud.medarchive.core.model.ParsedCandidate(kind = com.cdcloud.medarchive.core.model.CandidateKind.OBSERVATION, name = "空腹血糖", valueNumeric = 6.8, unit = "mmol/L")
        )
        val s = listOf(
            com.cdcloud.medarchive.core.model.ParsedCandidate(kind = com.cdcloud.medarchive.core.model.CandidateKind.DATE, dateString = "2026-11-21"),
            com.cdcloud.medarchive.core.model.ParsedCandidate(kind = com.cdcloud.medarchive.core.model.CandidateKind.OBSERVATION, name = "空腹血糖", valueNumeric = 6.8, unit = "mmol/L", referenceLow = 3.9, referenceHigh = 6.1),
            com.cdcloud.medarchive.core.model.ParsedCandidate(kind = com.cdcloud.medarchive.core.model.CandidateKind.OBSERVATION, name = "肌酐", valueNumeric = 68.5, unit = "umol/L", referenceLow = 41.0, referenceHigh = 81.0)
        )
        val merged = com.cdcloud.medarchive.core.merge.CandidateMerger.merge(t, listOf(0), emptyList(), s, listOf(1, 2), emptyList())
        assertEquals(3, merged.candidates.size)
        val glu = merged.candidates.first { it.name == "空腹血糖" }
        assertEquals(3.9, glu.referenceLow)
        assertEquals(6.1, glu.referenceHigh)
        assertEquals(listOf(0, 1, 2), merged.confirmedIndices)
    }
}
