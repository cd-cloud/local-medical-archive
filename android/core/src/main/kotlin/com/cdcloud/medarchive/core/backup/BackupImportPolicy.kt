package com.cdcloud.medarchive.core.backup

/**
 * 备份恢复时的归属冲突与补全策略：
 * - 跨成员的同哈希原件：中止导入，绝不串档；
 * - 同一成员「一边已归入看病、一边还在待整理」：保留本机已归档状态，或在本地未归档时补全关联，绝不误判为冲突而整包中止；
 * - 指标、用药、费用引用的看病/单据必须属于同一成员，否则中止回滚。
 */
object BackupImportPolicy {
    enum class ExistingDocAction { REUSE_AS_IS, CLAIM_MEMBER, LINK_ENCOUNTER, CLAIM_AND_LINK }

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
