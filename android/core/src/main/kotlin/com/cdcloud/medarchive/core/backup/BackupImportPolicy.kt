package com.cdcloud.medarchive.core.backup

import java.nio.charset.StandardCharsets
import java.util.UUID

/**
 * 备份恢复时的成员配对、内容指纹、同 ID 异版本与归属一致性策略（与 iOS BackupService、备份格式规范第 4 节对齐）。
 */
object BackupImportPolicy {
    enum class ExistingDocAction { REUSE_AS_IS, CLAIM_MEMBER, LINK_ENCOUNTER, CLAIM_AND_LINK }
    enum class SameIdDocResolution { REUSE_EXISTING, SAVE_AS_NEW_VERSION }

    data class LocalMemberInfo(
        val id: String,
        val displayName: String,
        val birthYear: Int?,
        val sharedHashes: Set<String>
    )

    data class BackupMemberInfo(
        val rawId: String,
        val stableId: String,
        val displayName: String,
        val birthYear: Int?,
        val sharedHashes: Set<String>
    )

    /**
     * 两轮 1:1 成员配对（结果不受备份数组顺序影响）：
     * 第一轮先为包内所有稳定 UUID 精确命中的本地成员占位；
     * 第二轮仅对未配对的导入前本地成员，在「去空格忽略大小写同名 + 出生年不冲突 + 共享至少一份相同 SHA-256 原件」时配对一次；
     * 其余成员一律保留独立 ID（同包内同名成员绝不互并）。
     */
    fun pairMembersOneToOne(
        initialLocalMembers: List<LocalMemberInfo>,
        backupMembers: List<BackupMemberInfo>
    ): Map<String, String> {
        val result = HashMap<String, String>()
        val pairedLocalIds = HashSet<String>()
        for (bm in backupMembers) {
            val exact = initialLocalMembers.firstOrNull { it.id == bm.stableId }
            if (exact != null && pairedLocalIds.add(exact.id)) {
                result[bm.rawId] = exact.id
            }
        }
        for (bm in backupMembers) {
            if (result.containsKey(bm.rawId)) continue
            val nameKey = normalizeName(bm.displayName)
            val hashes = bm.sharedHashes.filter { it.isNotEmpty() }.toSet()
            if (nameKey.isNotEmpty() && hashes.isNotEmpty()) {
                val cand = initialLocalMembers.firstOrNull { local ->
                    local.id !in pairedLocalIds &&
                        normalizeName(local.displayName) == nameKey &&
                        (local.birthYear == null || bm.birthYear == null || local.birthYear == bm.birthYear) &&
                        local.sharedHashes.any { it in hashes }
                }
                if (cand != null) {
                    pairedLocalIds.add(cand.id)
                    result[bm.rawId] = cand.id
                    continue
                }
            }
            result[bm.rawId] = bm.stableId
        }
        return result
    }

    private fun normalizeName(raw: String): String = raw.trim().lowercase()

    /** 与 Swift Double.cleanNumberString 一致：整数不带小数点，小数保留至多 6 位并去掉末尾 0 */
    fun cleanNumber(value: Double): String {
        if (value == value.toLong().toDouble() && kotlin.math.abs(value) < 1e15) {
            return value.toLong().toString()
        }
        return String.format(java.util.Locale.US, "%.6f", value)
            .replace(Regex("0+$"), "")
            .replace(Regex("\\.$"), "")
    }

    fun observationFingerprint(
        memberId: String?, indicatorId: String?,
        valueNumeric: Double?, valueText: String?, unit: String?,
        observedAtEpochSeconds: Long, documentId: String?, encounterId: String?
    ): String {
        val v = valueNumeric?.let { cleanNumber(it) } ?: valueText?.trim().orEmpty()
        return "${memberId.orEmpty()}|${indicatorId.orEmpty()}|$v|${unit?.trim().orEmpty()}|$observedAtEpochSeconds|${documentId.orEmpty()}|${encounterId.orEmpty()}"
    }

    fun expenseFingerprint(
        encounterId: String?, documentId: String?,
        totalCents: Long?, selfPayCents: Long?, insuranceCents: Long?, expenseDateEpochMillis: Long?
    ): String {
        val day = expenseDateEpochMillis?.let { CalendarDates.formatUtcMillis(it) }.orEmpty()
        return "${encounterId.orEmpty()}|${documentId.orEmpty()}|${totalCents ?: -1}|${selfPayCents ?: -1}|${insuranceCents ?: -1}|$day"
    }

    fun medicationFingerprint(
        memberId: String?, drugName: String, dosage: String?, frequency: String?,
        startDateEpochMillis: Long?, documentId: String?, encounterId: String?
    ): String {
        val day = startDateEpochMillis?.let { CalendarDates.formatUtcMillis(it) }.orEmpty()
        return "${memberId.orEmpty()}|${drugName.trim()}|${dosage.orEmpty()}|${frequency.orEmpty()}|$day|${documentId.orEmpty()}|${encounterId.orEmpty()}"
    }

    /**
     * 跨库内容一对一配对器：本地每个已有记录最多配对一条外部记录。
     * 同一备份内两条不同稳定 ID 的记录若内容指纹相同，只有一条能与本地已有记录配对，其余仍保留；
     * 精确稳定 ID 命中的记录不消耗配对名额，保证重复导入幂等。
     */
    class OneToOneMatcher(existingFingerprints: List<String>) {
        private val remaining = HashMap<String, Int>()
        init {
            for (fp in existingFingerprints) remaining[fp] = (remaining[fp] ?: 0) + 1
        }

        fun consumeIfPaired(fingerprint: String): Boolean {
            val left = remaining[fingerprint] ?: return false
            if (left <= 0) return false
            remaining[fingerprint] = left - 1
            return true
        }
    }

    fun resolveSameIdDocument(existingSha: String, incomingSha: String): SameIdDocResolution =
        if (existingSha.isEmpty() || incomingSha.isEmpty() || existingSha.equals(incomingSha, ignoreCase = true)) {
            SameIdDocResolution.REUSE_EXISTING
        } else {
            SameIdDocResolution.SAVE_AS_NEW_VERSION
        }

    /** 同 ID 不同内容时另存新版的确定性 UUID：保留本机原件，重复导入同一备份仍按 SHA/新版 UUID 幂等命中 */
    fun versionedDocumentUuid(rawId: String, sha256: String): String =
        UUID.nameUUIDFromBytes("lma-doc-version:$rawId:${sha256.lowercase()}".toByteArray(StandardCharsets.UTF_8)).toString()

    fun resolveExistingDocument(
        existingMemberId: String?, existingEncounterId: String?,
        incomingMemberId: String?, incomingEncounterId: String?,
        incomingEncounterMemberId: String?,
        docTitle: String
    ): ExistingDocAction {
        if (existingMemberId != null && incomingMemberId != null && existingMemberId != incomingMemberId) {
            throw BackupArchiveCodec.BackupException("单据「$docTitle」与本机另一位家人的原件重复，已停止导入以避免串档")
        }
        val effectiveMember = existingMemberId ?: incomingMemberId
        if (existingEncounterId != null && incomingEncounterId != null && existingEncounterId != incomingEncounterId) {
            if (incomingEncounterMemberId != null && effectiveMember != null && incomingEncounterMemberId != effectiveMember) {
                throw BackupArchiveCodec.BackupException("单据「$docTitle」关联的看病记录属于另一位家人，已停止导入")
            }
        }
        val claim = existingMemberId == null && incomingMemberId != null
        val canLink = incomingEncounterId != null &&
            (effectiveMember == null || incomingEncounterMemberId == null || incomingEncounterMemberId == effectiveMember)
        val link = existingEncounterId == null && canLink
        return when {
            claim && link -> ExistingDocAction.CLAIM_AND_LINK
            claim -> ExistingDocAction.CLAIM_MEMBER
            link -> ExistingDocAction.LINK_ENCOUNTER
            else -> ExistingDocAction.REUSE_AS_IS
        }
    }

    /**
     * P0 防线：备份包内同一实体的原始 ID 或规范化 UUID（忽略大小写）重复时，在写任何文件/数据库前直接拒绝，
     * 防止异常包中两条同 ID 单据互相覆盖字节映射、把 A 的元数据配上 B 的原件。
     */
    fun requireUniqueNormalizedIds(entityLabel: String, rawIds: List<String>) {
        val seen = HashSet<String>()
        for (raw in rawIds) {
            val key = BackupIdMapper.stableUuid(raw).lowercase()
            if (raw.isBlank() || !seen.add(key)) {
                throw BackupArchiveCodec.BackupException("备份包中${entityLabel}存在重复或无效的 ID，为避免错配已中止导入")
            }
        }
    }

    fun requireConsistentOwnership(
        recordLabel: String, memberId: String,
        encounterOwnerId: String?, documentOwnerId: String?
    ) {
        if (encounterOwnerId != null && encounterOwnerId != memberId) {
            throw BackupArchiveCodec.BackupException("$recordLabel 与关联看病的家人归属不一致，已中止导入")
        }
        if (documentOwnerId != null && documentOwnerId != memberId) {
            throw BackupArchiveCodec.BackupException("$recordLabel 与关联单据的家人归属不一致，已中止导入")
        }
    }
}
