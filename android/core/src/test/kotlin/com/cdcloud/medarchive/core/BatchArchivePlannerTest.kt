package com.cdcloud.medarchive.core

import com.cdcloud.medarchive.core.flow.BatchArchivePlanner
import com.cdcloud.medarchive.core.flow.BatchArchivePlanner.EncounterOption
import com.cdcloud.medarchive.core.flow.BatchArchivePlanner.FileClue
import com.cdcloud.medarchive.core.flow.BatchArchivePlanner.TargetSpec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream

class BatchArchivePlannerTest {

    private data class M20Row(
        val id: String,
        val tag: String,
        val dateIso: String?,
        val hospital: String?,
        val department: String?,
        val member: String
    )

    private fun loadM20Rows(): List<M20Row> {
        val bytes = javaClass.getResourceAsStream("/fixtures/M20-expected.csv")!!.use {
            val bos = ByteArrayOutputStream()
            it.copyTo(bos)
            bos.toByteArray()
        }
        val text = String(bytes, Charsets.UTF_8).removePrefix("\uFEFF")
        return text.lineSequence().drop(1).filter { it.isNotBlank() }.map { line ->
            val cols = line.split(",")
            M20Row(
                id = cols[0].removeSuffix(".pdf"),
                tag = cols[1],
                dateIso = cols[2].takeIf { BatchArchivePlanner.normalizeIsoDate(it) != null },
                hospital = BatchArchivePlanner.cleanHospitalDisplay(cols[3]),
                department = cols[4],
                member = cols[5]
            )
        }.toList()
    }

    private val jia = "member-jia"
    private val yi = "member-yi"

    private fun eyeEncounter() = EncounterOption("enc-eye", jia, "2026-03-18", "示例医院", "眼科")

    private fun m20Clues(rows: List<M20Row>) = rows.map {
        FileClue(id = it.id, memberId = if (it.member == "甲") jia else yi, encounterId = null, dateIso = it.dateIso, hospital = it.hospital, department = it.department)
    }

    private fun ids(range: IntRange) = range.map { "M20-%02d".format(it) }

    @Test
    fun m20DefaultPlanProduces8Existing7New5InboxInStableOrder() {
        val rows = loadM20Rows()
        assertEquals(20, rows.size)
        val plan = BatchArchivePlanner.buildDefaultPlan(
            batchIds = ids(1..20),
            memberId = jia,
            clues = m20Clues(rows),
            encounters = listOf(eyeEncounter())
        )
        assertEquals(20, plan.orderedBatchIds.size)
        assertEquals(15, plan.archiveCount)
        assertEquals(5, plan.inboxCount)
        assertEquals(2, plan.archiveGroupCount)
        assertEquals(3, plan.groups.size)

        val g0 = plan.groups[0]
        assertEquals(TargetSpec.Existing("enc-eye"), g0.target)
        assertEquals(ids(1..8), g0.docIds)

        val g1 = plan.groups[1]
        val newG = g1.target as TargetSpec.NewGroup
        assertEquals("2026-04-22", newG.dateIso)
        assertEquals("云杉示例医院", newG.hospital)
        assertEquals("复查门诊", newG.department)
        assertEquals(ids(9..15), g1.docIds)

        val g2 = plan.groups[2]
        assertEquals(TargetSpec.Inbox, g2.target)
        assertEquals(ids(16..20), g2.docIds)
        assertTrue(g2.reasonsById.values.all { it == BatchArchivePlanner.InboxReason.NO_CLUE })

        // 每个文件至多出现在一组，归档集合无重复
        val allIds = plan.groups.flatMap { it.docIds }
        assertEquals(allIds.size, allIds.toSet().size)
        assertTrue(plan.archiveDocIds.toSet().intersect(plan.inboxDocIds.toSet()).isEmpty())
    }

    @Test
    fun fortyBackgroundDocsAndOtherMemberDocsNeverLeakIntoBatch() {
        val rows = loadM20Rows()
        val background = (1..40).map { i ->
            FileClue("old-$i", jia, null, "2026-03-18", "示例医院", "眼科")
        }
        // 另混入一条其他成员的同日期文件 ID 进 batchIds，必须被过滤
        val batchWithForeign = ids(1..20) + listOf("foreign-yi")
        val foreignClue = FileClue("foreign-yi", yi, null, "2026-03-18", "示例医院", "眼科")
        val plan = BatchArchivePlanner.buildDefaultPlan(
            batchIds = batchWithForeign, memberId = jia,
            clues = m20Clues(rows) + background + foreignClue,
            encounters = listOf(eyeEncounter(), EncounterOption("enc-other-m", yi, "2026-04-22", "云杉示例医院", "复查门诊"))
        )
        assertEquals(20, plan.orderedBatchIds.size)
        assertFalse(plan.groups.flatMap { it.docIds }.any { it.startsWith("old-") || it == "foreign-yi" })
        assertEquals(15, plan.archiveCount)
    }

    @Test
    fun selectOnlyThreeAndEmptySelectionNeverFallBackToWholeBatch() {
        val rows = loadM20Rows()
        val three = BatchArchivePlanner.buildDefaultPlan(
            listOf("M20-02", "M20-10", "M20-17"), jia, m20Clues(rows), listOf(eyeEncounter())
        )
        assertEquals(3, three.orderedBatchIds.size)
        assertEquals(listOf("M20-02", "M20-10", "M20-17"), three.orderedBatchIds)
        assertEquals(2, three.archiveCount)
        assertEquals(1, three.inboxCount)

        val none = BatchArchivePlanner.buildDefaultPlan(emptyList(), jia, m20Clues(rows), listOf(eyeEncounter()))
        assertTrue(none.isEmptySelection)
        assertEquals(0, none.archiveCount)
        assertTrue(none.groups.isEmpty())
    }

    @Test
    fun sameDaySameHospitalMultipleDepartmentsIsAmbiguousNotMerged() {
        val rows = loadM20Rows()
        val encs = listOf(
            eyeEncounter(),
            EncounterOption("enc-neuro", jia, "2026-03-18", "示例医院", "神经内科")
        )
        val plan = BatchArchivePlanner.buildDefaultPlan(ids(1..8), jia, m20Clues(rows), encs)
        assertEquals(0, plan.archiveCount)
        assertEquals(8, plan.inboxCount)
        assertTrue(plan.groups.single().reasonsById.values.all { it == BatchArchivePlanner.InboxReason.AMBIGUOUS })

        // 用户手选眼科后只归眼科；晚到 OCR 不覆盖手调
        val chosen = BatchArchivePlanner.applyExplicitTarget(
            plan, m20Clues(rows), encs, ids(1..8), TargetSpec.Existing("enc-eye")
        )
        assertEquals(TargetSpec.Existing("enc-eye"), chosen.groups.first { it.target != TargetSpec.Inbox }.target)
        assertEquals(ids(1..8), chosen.archiveDocIds)
    }

    @Test
    fun dateOnlyWithSameDayCandidatesStaysInboxAndInvalidDateNeverUsesToday() {
        val rows = loadM20Rows()
        val onlyDateClues = listOf(
            FileClue("d1", jia, null, "2026-03-18", null, null),
            FileClue("d2", jia, null, "2026-02-30", "某医院", null),
            FileClue("d3", jia, null, "2026-03", "某医院", null)
        )
        val plan = BatchArchivePlanner.buildDefaultPlan(listOf("d1", "d2", "d3"), jia, onlyDateClues, listOf(eyeEncounter()))
        assertEquals(0, plan.archiveCount)
        assertEquals(listOf("d1", "d2", "d3"), plan.inboxDocIds)
        assertEquals(BatchArchivePlanner.InboxReason.AMBIGUOUS, plan.groups.single().reasonsById["d1"])
        assertEquals(BatchArchivePlanner.InboxReason.NO_CLUE, plan.groups.single().reasonsById["d2"])
        assertEquals(BatchArchivePlanner.InboxReason.NO_CLUE, plan.groups.single().reasonsById["d3"])
    }

    @Test
    fun lateOcrUpdatesOnlyUnmodifiedItemsAndNeverResetsManualChoices() {
        val rows = loadM20Rows()
        val clues = m20Clues(rows)
        val initial = BatchArchivePlanner.buildDefaultPlan(ids(1..20), jia, clues, listOf(eyeEncounter()))

        // 手调：把 M20-10 移到眼科已有就诊，把 M20-16（原暂留）手调到暂留（锁定决定）
        var plan = BatchArchivePlanner.applyExplicitTarget(
            initial, clues, listOf(eyeEncounter()), listOf("M20-10"), TargetSpec.Existing("enc-eye")
        )
        plan = BatchArchivePlanner.applyExplicitTarget(
            plan, clues, listOf(eyeEncounter()), listOf("M20-16"), TargetSpec.Inbox
        )
        assertTrue("M20-10" in plan.archiveDocIds)
        assertEquals(BatchArchivePlanner.InboxReason.USER_CHOICE, plan.groups.last().reasonsById["M20-16"])

        // OCR 晚到：M20-09 和 M20-16 都来了新线索（改成全新日期/医院），未手调的 M20-11 医院变成未知
        val lateClues = clues.map { c ->
            when (c.id) {
                "M20-09", "M20-16" -> c.copy(dateIso = "2026-05-05", hospital = "晚到识别医院")
                "M20-11" -> c.copy(hospital = null)
                else -> c
            }
        }
        val refreshed = BatchArchivePlanner.refreshClues(plan, lateClues, listOf(eyeEncounter()))

        // 手调的 M20-10 仍在眼科、手调暂留的 M20-16 仍在暂留（不被 OCR 拉到新医院）
        assertTrue("M20-10" in refreshed.archiveDocIds)
        assertEquals(TargetSpec.Existing("enc-eye"), refreshed.groups.first { it.docIds.contains("M20-10") }.target)
        assertTrue("M20-16" in refreshed.inboxDocIds)
        assertFalse("M20-09" in refreshed.inboxDocIds)
        // 未手调的 M20-09 进入新建议（新建 2026-05-05 晚到识别医院组），M20-11 失去医院但仍有日期 4-22 → 聚到 newClusterKey(4-22, null)
        val newMayGroup = refreshed.groups.first { it.target is TargetSpec.NewGroup && (it.target as TargetSpec.NewGroup).dateIso == "2026-05-05" }
        assertEquals(listOf("M20-09"), newMayGroup.docIds)
    }

    @Test
    fun invalidExplicitTargetOrDeletedEncounterFallsBackToInboxWithoutRedirecting() {
        val rows = loadM20Rows()
        val base = BatchArchivePlanner.buildDefaultPlan(ids(1..8), jia, m20Clues(rows), listOf(eyeEncounter()))
        val stale = BatchArchivePlanner.applyExplicitTarget(
            base, m20Clues(rows), listOf(eyeEncounter()), listOf("M20-01", "M20-02"), TargetSpec.Existing("enc-ghost")
        )
        assertTrue("M20-01" in stale.inboxDocIds)
        assertTrue("M20-02" in stale.inboxDocIds)
        val inboxGroup = stale.groups.first { it.target == TargetSpec.Inbox }
        assertEquals(BatchArchivePlanner.InboxReason.TARGET_INVALID, inboxGroup.reasonsById["M20-01"])
        // 剩余 6 份不受影响仍在原已有就诊组
        assertEquals(ids(3..8), stale.groups.first { it.target is TargetSpec.Existing }.docIds)
        assertEquals(null, BatchArchivePlanner.matchExistingEncounter("2026-03-18", "示例医院", emptyList(), jia))
    }

    @Test
    fun sameNewClusterKeyMergesExplicitAndAutoIntoSingleNewGroup() {
        val clues = listOf(
            FileClue("a1", jia, null, "2026-04-22", "云杉示例医院", "复查门诊"),
            FileClue("a2", jia, null, "2026-04-23", "云杉示例医院", "复查门诊"),
            FileClue("a3", jia, null, "2026-04-24", "云杉示例医院", null)
        )
        val base = BatchArchivePlanner.buildDefaultPlan(listOf("a1", "a2", "a3"), jia, clues, emptyList())
        val key = BatchArchivePlanner.newClusterKey("2026-04-22", "云杉示例医院")
        val merged = BatchArchivePlanner.applyExplicitTarget(
            base, clues, emptyList(), listOf("a2"),
            TargetSpec.NewGroup(key = "2026-04-22|云杉示例医院", dateIso = "2026-04-22", hospital = "云杉示例医院")
        )
        val newGroups = merged.groups.filter { it.target is TargetSpec.NewGroup }
        assertEquals(listOf("a1", "a2"), newGroups[0].docIds)
        assertEquals(key, (newGroups[0].target as TargetSpec.NewGroup).key)
        assertEquals(2, newGroups.size)
        assertEquals(listOf("a3"), newGroups[1].docIds)
        assertTrue(merged.inboxDocIds.isEmpty())
        assertEquals(0, merged.inboxCount)
    }
}
