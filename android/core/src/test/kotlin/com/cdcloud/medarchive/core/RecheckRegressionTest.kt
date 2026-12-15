package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.backup.BackupImportPolicy
import com.cdcloud.medarchive.core.backup.BackupImportPolicy.BackupMemberInfo
import com.cdcloud.medarchive.core.backup.BackupImportPolicy.LocalMemberInfo
import com.cdcloud.medarchive.core.backup.PortableTimeParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneId

class RecheckRegressionTest {

    @Test
    fun r2_existingSameNameSameYearDoesNotMergeMultipleDistinctBackupMembers() {
        val local = listOf(LocalMemberInfo(id = "local-mom", displayName = "妈妈", birthYear = 1980, sharedHashes = emptySet()))
        val backup = listOf(
            BackupMemberInfo(rawId = "b-mom-1", stableId = "b-mom-1", displayName = "妈妈", birthYear = 1980, sharedHashes = setOf("h1")),
            BackupMemberInfo(rawId = "b-mom-2", stableId = "b-mom-2", displayName = "妈妈", birthYear = 1980, sharedHashes = setOf("h2"))
        )
        val mapped = BackupImportPolicy.pairMembersOneToOne(local, backup)
        // 本地“妈妈” + 两个不同 ID 的备份“妈妈” => 三个独立成员
        assertEquals(3, (local.map { it.id } + mapped.values).toSet().size)

        // 第二次恢复同一批数据时，本地已有 local-mom、b-mom-1、b-mom-2：精确 UUID 命中，仍为三人
        val afterFirstImport = local + listOf(
            LocalMemberInfo("b-mom-1", "妈妈", 1980, setOf("h1")),
            LocalMemberInfo("b-mom-2", "妈妈", 1980, setOf("h2"))
        )
        val remapped = BackupImportPolicy.pairMembersOneToOne(afterFirstImport, backup)
        assertEquals(3, (afterFirstImport.map { it.id } + remapped.values).toSet().size)
        assertEquals("b-mom-1", remapped["b-mom-1"])
        assertEquals("b-mom-2", remapped["b-mom-2"])
    }

    @Test
    fun r7_memberPairingIsOrderIndependentWhenExactIdAndSharedHashCompete() {
        val local = listOf(LocalMemberInfo(id = "uuid-a", displayName = "张三", birthYear = null, sharedHashes = setOf("hash-shared")))
        val a = BackupMemberInfo(rawId = "uuid-a", stableId = "uuid-a", displayName = "张三", birthYear = null, sharedHashes = emptySet())
        val b = BackupMemberInfo(rawId = "uuid-b", stableId = "uuid-b", displayName = "张三", birthYear = null, sharedHashes = setOf("hash-shared"))

        val ab = BackupImportPolicy.pairMembersOneToOne(local, listOf(a, b))
        val ba = BackupImportPolicy.pairMembersOneToOne(local, listOf(b, a))
        assertEquals(ab, ba)
        assertEquals("uuid-a", ab["uuid-a"])
        assertEquals("uuid-b", ab["uuid-b"])

        // 只有 B（没有同 UUID 的 A 竞争）且同名、出生年不冲突、共享原件 SHA 时，才 1:1 配对到本地 A；每位本地成员最多配一次
        val onlyB = BackupImportPolicy.pairMembersOneToOne(local, listOf(b))
        assertEquals("uuid-a", onlyB["uuid-b"])
        val bAndC = BackupImportPolicy.pairMembersOneToOne(local, listOf(b, b.copy(rawId = "uuid-c", stableId = "uuid-c")))
        assertEquals("uuid-a", bAndC["uuid-b"])
        assertEquals("uuid-c", bAndC["uuid-c"])
    }

    @Test
    fun r3_sameDocumentSameValueAtDifferentTimesProducesDistinctFingerprints() {
        val zone = ZoneId.of("Asia/Shanghai")
        val t0800 = PortableTimeParser.parseToEpochMillis("2026-09-07T08:00:00+08:00", zone)!!
        val t1000 = PortableTimeParser.parseToEpochMillis("2026-09-07T10:00:00+08:00", zone)!!
        val t0800Utc = PortableTimeParser.parseToEpochMillis("2026-09-07T00:00:00Z", zone)!!
        assertEquals(t0800, t0800Utc)

        val fp1 = BackupImportPolicy.observationFingerprint("mom", "glu", 6.0, null, "mmol/L", t0800 / 1000, "doc1", "enc1")
        val fp2 = BackupImportPolicy.observationFingerprint("mom", "glu", 6.0, null, "mmol/L", t1000 / 1000, "doc1", "enc1")
        val fp1Utc = BackupImportPolicy.observationFingerprint("mom", "glu", 6.0, null, "mmol/L", t0800Utc / 1000, "doc1", "enc1")
        assertNotEquals("08:00 与 10:00 的检测必须各自保留", fp1, fp2)
        assertEquals("同一时刻不同时区表示应幂等", fp1, fp1Utc)

        // 一对一配对：本地有 1 条，备份有 2 条同指纹但不同稳定 ID => 1 条配对跳过，第 2 条保留
        val matcher = BackupImportPolicy.OneToOneMatcher(listOf(fp1))
        assertTrue(matcher.consumeIfPaired(fp1))
        assertTrue(!matcher.consumeIfPaired(fp1))
        // 本地有 2 条 => 两条都能配对（重复导入幂等）
        val matcher2 = BackupImportPolicy.OneToOneMatcher(listOf(fp1, fp1))
        assertTrue(matcher2.consumeIfPaired(fp1))
        assertTrue(matcher2.consumeIfPaired(fp1))
        assertTrue(!matcher2.consumeIfPaired(fp1))

        // 同额不同日费用、同药同剂量不同频次的用药也必须区分
        val d1 = PortableTimeParser.parseDateToEpochMillis("2026-09-07", zone)
        val d2 = PortableTimeParser.parseDateToEpochMillis("2026-09-08", zone)
        assertNotEquals(
            BackupImportPolicy.expenseFingerprint("enc1", "doc1", 12000, 3000, 9000, d1),
            BackupImportPolicy.expenseFingerprint("enc1", "doc1", 12000, 3000, 9000, d2)
        )
        assertNotEquals(
            BackupImportPolicy.medicationFingerprint("mom", "二甲双胍", "0.5g", "每日1次", d1, "doc1", "enc1"),
            BackupImportPolicy.medicationFingerprint("mom", "二甲双胍", "0.5g", "每日2次", d1, "doc1", "enc1")
        )

        // 非法或空白时间必须返回 null 以便明确报错，绝不兜底成导入当天
        assertNull(PortableTimeParser.parseToEpochMillis("", zone))
        assertNull(PortableTimeParser.parseToEpochMillis("not-a-date", zone))
        assertNull(PortableTimeParser.parseToEpochMillis("2026-13-99", zone))
        assertNotNull(PortableTimeParser.parseToEpochMillis("2026-09-07T08:00:00", zone))
        assertNotNull(PortableTimeParser.parseToEpochMillis("2026-09-07", zone))
    }

    @Test
    fun r6_sameDocumentIdWithDifferentShaSavesNewVersionDeterministically() {
        assertEquals(
            BackupImportPolicy.SameIdDocResolution.REUSE_EXISTING,
            BackupImportPolicy.resolveSameIdDocument("abc", "ABC")
        )
        assertEquals(
            BackupImportPolicy.SameIdDocResolution.SAVE_AS_NEW_VERSION,
            BackupImportPolicy.resolveSameIdDocument("sha-before-merge", "sha-after-merge")
        )
        val v1 = BackupImportPolicy.versionedDocumentUuid("doc-1", "sha-after-merge")
        val v2 = BackupImportPolicy.versionedDocumentUuid("doc-1", "sha-after-merge")
        assertEquals(v1, v2)
        assertNotEquals("doc-1", v1)
        assertTrue(v1.matches(Regex("[0-9a-f-]{36}")))
    }

    @Test
    fun duplicateOrCaseVariantEntityIdsAreRejectedBeforeAnyFileWrite() {
        val id = "123e4567-e89b-12d3-a456-426614174000"
        BackupImportPolicy.requireUniqueNormalizedIds("单据", listOf(id, "223e4567-e89b-12d3-a456-426614174001"))
        for (dup in listOf(listOf(id, id), listOf(id, id.uppercase()), listOf("doc-1", "doc-1"))) {
            try {
                BackupImportPolicy.requireUniqueNormalizedIds("单据", dup)
                org.junit.Assert.fail("重复 ID 必须在写文件前被拒绝: $dup")
            } catch (_: com.cdcloud.medarchive.core.backup.BackupArchiveCodec.BackupException) {}
        }
    }
}
