package com.cdcloud.medarchive.core.flow

/**
 * 分享选择与发送前复查纯逻辑（A10）：
 * - 计数、全选、预览、外发共用「当前结果展示顺序 ∩ 当前勾选」的有序 ID 列表。
 * - 发送前以冻结预览顺序 ID 和所属成员为准逐项复查实时库记录与原件可读性，任何一项缺失/转走/不可读立即阻止整批发送，绝不静默少发。
 */
object ShareSelectionVerifier {

    data class Candidate(val id: String, val memberId: String?, val label: String)

    fun orderedVisibleSelection(
        visibleOrderedIds: List<String>,
        selectedIds: Collection<String>,
        expectedMemberId: String?,
        memberById: Map<String, String?>
    ): List<String> {
        val sel = selectedIds.toSet()
        return visibleOrderedIds.distinct().filter { id ->
            id in sel && (expectedMemberId == null || memberById[id] == expectedMemberId)
        }
    }

    /** 剔除不在当前结果中的隐藏选项，返回剩余勾选与被剔除数；放宽筛选不会自动选回 */
    fun pruneHiddenSelection(
        visibleOrderedIds: Collection<String>,
        selectedIds: List<String>
    ): Pair<List<String>, Int> {
        val vis = visibleOrderedIds.toSet()
        val kept = selectedIds.filter { it in vis }
        return kept to (selectedIds.size - kept.size)
    }

    fun verifyBeforeSend(
        frozenOrderedIds: List<String>,
        expectedMemberId: String,
        liveById: Map<String, Candidate>,
        isReadable: (String) -> Boolean
    ): Result<List<String>> {
        if (frozenOrderedIds.isEmpty()) {
            return Result.failure(IllegalStateException("没有选择要分享的文件，本次未发送任何文件"))
        }
        if (expectedMemberId.isBlank()) {
            return Result.failure(IllegalStateException("未确认资料所属家人，本次未发送任何文件"))
        }
        if (frozenOrderedIds.size != frozenOrderedIds.toSet().size) {
            return Result.failure(IllegalStateException("分享清单存在重复文件，本次未发送任何文件"))
        }
        for (id in frozenOrderedIds) {
            val item = liveById[id]
                ?: return Result.failure(IllegalStateException("所选文件已删除或不在档案中，预览清单已变化；本次未发送任何文件，请返回刷新清单"))
            if (item.memberId != expectedMemberId) {
                return Result.failure(IllegalStateException("「${item.label}」已不在当前家人名下，本次未发送任何文件，请返回刷新清单"))
            }
            if (!isReadable(id)) {
                return Result.failure(IllegalStateException("「${item.label}」原件暂不可读，本次未发送任何文件，请处理后重试"))
            }
        }
        return Result.success(frozenOrderedIds)
    }
}
