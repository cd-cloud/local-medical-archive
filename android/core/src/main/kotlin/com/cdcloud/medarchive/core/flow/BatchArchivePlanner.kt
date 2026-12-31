package com.cdcloud.medarchive.core.flow

import com.cdcloud.medarchive.core.backup.CalendarDates

/**
 * 混合批次归档建议纯函数（与 iOS ReviewArchivePlanner 规则对齐，不依赖 Room/Android，可独立单测）：
 * - 只处理传入本批所选 ID 中属于该成员的文件；其它批次或 40 份背景旧件绝不混入。
 * - 仅当「合法报告日期 + 明确医院」且同成员同日同院恰好唯一一次就诊时自动归入已有就诊。
 * - 同日同院多就诊/多科室或仅有日期但当天已有就诊候选时判为歧义，暂留待选（不靠多数票或今天补齐）。
 * - 其余有合法日期的按「日期 + 规范化医院」分簇新建（同簇同 key 只建一次就诊；组内科室不一致不混填科室）。
 * - 无日期或目标失效默认暂留 Inbox；explicitChoices 记录用户手调，OCR 晚到重算时手调项绝不覆盖。
 */
object BatchArchivePlanner {

    data class FileClue(
        val id: String,
        val memberId: String?,
        val encounterId: String? = null,
        val dateIso: String?,
        val hospital: String?,
        val department: String? = null
    )

    data class EncounterOption(
        val id: String,
        val memberId: String,
        val dateIso: String?,
        val hospital: String?,
        val department: String? = null
    )

    sealed interface TargetSpec {
        data class Existing(val encounterId: String) : TargetSpec

        data class NewGroup(
            val key: String,
            val dateIso: String?,
            val hospital: String?,
            val department: String? = null,
            val encounterType: String = "outpatient"
        ) : TargetSpec

        data object Inbox : TargetSpec
    }

    enum class InboxReason { NONE, AMBIGUOUS, NO_CLUE, USER_CHOICE, TARGET_INVALID }

    data class PlannedGroup(
        val target: TargetSpec,
        val docIds: List<String>,
        val reasonsById: Map<String, InboxReason> = emptyMap()
    ) {
        val count: Int get() = docIds.size
    }

    data class Plan(
        val memberId: String,
        val orderedBatchIds: List<String>,
        val groups: List<PlannedGroup>,
        val explicitChoices: Map<String, TargetSpec> = emptyMap()
    ) {
        val archiveDocIds: List<String>
            get() = groups.filter { it.target != TargetSpec.Inbox }.flatMap { it.docIds }
        val inboxDocIds: List<String>
            get() = groups.firstOrNull { it.target == TargetSpec.Inbox }?.docIds.orEmpty()
        val archiveGroupCount: Int get() = groups.count { it.target != TargetSpec.Inbox }
        val archiveCount: Int get() = archiveDocIds.size
        val inboxCount: Int get() = inboxDocIds.size
        val isEmptySelection: Boolean get() = orderedBatchIds.isEmpty()
    }

    fun targetKey(target: TargetSpec): String = when (target) {
        is TargetSpec.Existing -> "exist:${target.encounterId}"
        is TargetSpec.NewGroup -> "new:${target.key}"
        TargetSpec.Inbox -> "inbox"
    }

    private val placeholderHospitals = setOf(
        "不详", "未知", "未知医院", "医院未知", "医院待补", "信息待补", "结果",
        "未填写", "未填", "无", "本院", "该院", "报告日期待补", "医院待补充"
    )

    fun isPlaceholderHospital(raw: String?): Boolean {
        val t = (raw ?: "").trim()
        if (t.length < 2) return true
        return t in placeholderHospitals || t.startsWith("未知医院")
    }

    fun cleanHospitalDisplay(raw: String?): String? {
        if (isPlaceholderHospital(raw)) return null
        return raw?.trim()?.takeIf { it.isNotEmpty() }
    }

    private fun normHospitalKey(hospital: String?): String =
        (cleanHospitalDisplay(hospital) ?: "").replace(" ", "").lowercase()

    fun normalizeIsoDate(raw: String?): String? {
        val s = raw?.trim() ?: return null
        if (!Regex("^\\d{4}-\\d{2}-\\d{2}$").matches(s)) return null
        return CalendarDates.parseIsoToUtcMillis(s)?.let { CalendarDates.formatUtcMillis(it) }
    }

    fun newClusterKey(dateIso: String, hospital: String?): String =
        "$dateIso|${normHospitalKey(hospital)}"

    private fun hospitalMatches(a: String, b: String): Boolean {
        if (a.isEmpty() || b.isEmpty()) return false
        if (a == b) return true
        val shorter = minOf(a.length, b.length)
        return shorter >= 3 && (a.contains(b) || b.contains(a))
    }

    fun hospitalDateMatches(
        dateIso: String?,
        hospital: String?,
        encounters: List<EncounterOption>,
        memberId: String
    ): List<EncounterOption> {
        val date = normalizeIsoDate(dateIso) ?: return emptyList()
        val targetH = normHospitalKey(hospital)
        if (targetH.isEmpty()) return emptyList()
        return encounters.filter { enc ->
            if (enc.memberId != memberId) return@filter false
            if (normalizeIsoDate(enc.dateIso) != date) return@filter false
            val eh = normHospitalKey(enc.hospital)
            eh.isNotEmpty() && (eh == targetH || hospitalMatches(eh, targetH))
        }.sortedWith(compareBy({ it.dateIso ?: "" }, { it.id }))
    }

    /** 手动挑选候选：有日期+医院给同日同院候选；只有日期给当天全部候选（只给候选不自动归入） */
    fun candidateEncounters(
        dateIso: String?,
        hospital: String?,
        encounters: List<EncounterOption>,
        memberId: String
    ): List<EncounterOption> {
        val date = normalizeIsoDate(dateIso) ?: return emptyList()
        return if (cleanHospitalDisplay(hospital) != null) {
            hospitalDateMatches(date, hospital, encounters, memberId)
        } else {
            encounters.filter { it.memberId == memberId && normalizeIsoDate(it.dateIso) == date }
                .sortedWith(compareBy({ it.dateIso ?: "" }, { it.id }))
        }
    }

    fun matchExistingEncounter(
        dateIso: String?,
        hospital: String?,
        encounters: List<EncounterOption>,
        memberId: String
    ): String? {
        val matches = hospitalDateMatches(dateIso, hospital, encounters, memberId)
        return matches.singleOrNull()?.id
    }

    fun buildDefaultPlan(
        batchIds: List<String>,
        memberId: String,
        clues: Collection<FileClue>,
        encounters: List<EncounterOption>,
        explicitChoices: Map<String, TargetSpec> = emptyMap()
    ): Plan {
        val cluesById = clues.associateBy { it.id }
        val validIds = batchIds.distinct().filter { id ->
            val c = cluesById[id]
            c != null && c.memberId == memberId
        }
        val liveMemberEncIds = encounters.asSequence().filter { it.memberId == memberId }.map { it.id }.toSet()

        val resolvedTargets = LinkedHashMap<String, TargetSpec>()
        val reasons = HashMap<String, InboxReason>()
        for (id in validIds) {
            val explicit = explicitChoices[id]
            if (explicit != null) {
                when (explicit) {
                    is TargetSpec.Existing -> {
                        if (explicit.encounterId in liveMemberEncIds) {
                            resolvedTargets[id] = explicit
                            reasons[id] = InboxReason.NONE
                        } else {
                            resolvedTargets[id] = TargetSpec.Inbox
                            reasons[id] = InboxReason.TARGET_INVALID
                        }
                    }
                    is TargetSpec.NewGroup -> {
                        val dIso = normalizeIsoDate(explicit.dateIso)
                        val hName = cleanHospitalDisplay(explicit.hospital)
                        val key = if (dIso != null) newClusterKey(dIso, hName)
                                  else explicit.key.ifBlank { "manual|${hName.orEmpty()}|${explicit.department.orEmpty()}" }
                        resolvedTargets[id] = explicit.copy(key = key, dateIso = dIso, hospital = hName)
                        reasons[id] = InboxReason.USER_CHOICE
                    }
                    TargetSpec.Inbox -> {
                        resolvedTargets[id] = TargetSpec.Inbox
                        reasons[id] = InboxReason.USER_CHOICE
                    }
                }
                continue
            }

            val clue = cluesById.getValue(id)
            if (clue.encounterId != null) {
                resolvedTargets[id] = TargetSpec.Inbox
                reasons[id] = InboxReason.USER_CHOICE
                continue
            }
            val date = normalizeIsoDate(clue.dateIso)
            val hosp = cleanHospitalDisplay(clue.hospital)
            val matched = matchExistingEncounter(date, hosp, encounters, memberId)
            when {
                matched != null -> {
                    resolvedTargets[id] = TargetSpec.Existing(matched)
                    reasons[id] = InboxReason.NONE
                }
                candidateEncounters(date, hosp, encounters, memberId).isNotEmpty() -> {
                    resolvedTargets[id] = TargetSpec.Inbox
                    reasons[id] = InboxReason.AMBIGUOUS
                }
                date != null -> {
                    resolvedTargets[id] = TargetSpec.NewGroup(
                        key = newClusterKey(date, hosp),
                        dateIso = date,
                        hospital = hosp,
                        department = clue.department?.trim()?.takeIf { it.isNotEmpty() }
                    )
                    reasons[id] = InboxReason.NONE
                }
                else -> {
                    resolvedTargets[id] = TargetSpec.Inbox
                    reasons[id] = InboxReason.NO_CLUE
                }
            }
        }

        val grouped = LinkedHashMap<String, MutableList<String>>()
        val firstTarget = HashMap<String, TargetSpec>()
        val groupedReasons = HashMap<String, MutableMap<String, InboxReason>>()
        for (id in validIds) {
            val t = resolvedTargets.getValue(id)
            val k = targetKey(t)
            grouped.getOrPut(k) { ArrayList() }.add(id)
            firstTarget.putIfAbsent(k, t)
            groupedReasons.getOrPut(k) { HashMap() }[id] = reasons[id] ?: InboxReason.NONE
        }

        val inboxGroup = grouped.remove("inbox")?.let { ids ->
            PlannedGroup(TargetSpec.Inbox, ids, groupedReasons["inbox"] ?: emptyMap())
        }

        val resultGroups = ArrayList<PlannedGroup>()
        for ((k, ids) in grouped) {
            val t = firstTarget[k] ?: continue
            val finalTarget = if (t is TargetSpec.NewGroup) {
                val deptCandidates = ids.mapNotNull { cluesById[it]?.department?.trim()?.takeIf { s -> s.isNotEmpty() } }.distinct()
                val dept = when {
                    t.department != null && deptCandidates.all { it == t.department } -> t.department
                    deptCandidates.size == 1 -> deptCandidates.first()
                    else -> null
                }
                t.copy(department = dept)
            } else t
            resultGroups.add(PlannedGroup(finalTarget, ids, groupedReasons[k] ?: emptyMap()))
        }
        if (inboxGroup != null) resultGroups.add(inboxGroup)

        return Plan(
            memberId = memberId,
            orderedBatchIds = validIds,
            groups = resultGroups,
            explicitChoices = explicitChoices.filterKeys { it in validIds }
        )
    }

    /** 用户手调某份或多份文件的目标；只影响本次计划，不写库 */
    fun applyExplicitTarget(
        plan: Plan,
        clues: Collection<FileClue>,
        encounters: List<EncounterOption>,
        docIds: Collection<String>,
        target: TargetSpec
    ): Plan {
        val idSet = docIds.toSet()
        val nextExplicit = plan.explicitChoices.toMutableMap()
        for (id in plan.orderedBatchIds) {
            if (id in idSet) nextExplicit[id] = target
        }
        return buildDefaultPlan(plan.orderedBatchIds, plan.memberId, clues, encounters, nextExplicit)
    }

    /** OCR/识别晚到更新线索：保留手调，仅重算未手调文件的建议 */
    fun refreshClues(
        plan: Plan,
        newClues: Collection<FileClue>,
        encounters: List<EncounterOption>
    ): Plan {
        return buildDefaultPlan(plan.orderedBatchIds, plan.memberId, newClues, encounters, plan.explicitChoices)
    }
}
