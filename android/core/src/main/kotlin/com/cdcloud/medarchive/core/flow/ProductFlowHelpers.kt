package com.cdcloud.medarchive.core.flow

/** 导入结果反馈与批次分组提示的纯逻辑（供 UI 展示，便于契约测试） */
object ProductFlowHelpers {
    fun formatImportSummary(
        memberName: String,
        added: Int,
        existing: Int,
        failed: Int,
        stitchedSourceCount: Int = 0,
        stitchedOutputCount: Int = 0
    ): String {
        val who = memberName.ifBlank { "当前成员" }
        val parts = ArrayList<String>()
        if (added > 0) parts.add("已保存 $added 份")
        if (existing > 0) parts.add("已有 $existing 份")
        if (failed > 0) parts.add("$failed 份未读入")
        val base = "$who · " + (if (parts.isEmpty()) "未选择文件" else parts.joinToString("，"))
        return if (stitchedSourceCount > 0 && stitchedOutputCount > 0) {
            "$base（$stitchedSourceCount 张重叠截图合为 $stitchedOutputCount 份长报告）"
        } else base
    }

    fun formatDetailedSummary(
        memberName: String,
        added: Int,
        existing: Int,
        conflictCount: Int,
        conflictOwnerNames: List<String>,
        failed: Int,
        stitchedSourceCount: Int = 0,
        stitchedOutputCount: Int = 0
    ): String {
        val who = memberName.ifBlank { "当前成员" }
        val parts = ArrayList<String>()
        if (added > 0) parts.add("已保存 $added 份")
        if (existing > 0) parts.add("已有 $existing 份")
        if (failed > 0) parts.add("$failed 份未读入")
        var base = "$who · " + (if (parts.isEmpty()) "没有新增文件" else parts.joinToString("，"))
        if (stitchedSourceCount > 0 && stitchedOutputCount > 0) {
            base += "（$stitchedSourceCount 张重叠截图合为 $stitchedOutputCount 份长报告）"
        }
        if (conflictCount > 0) {
            val owners = conflictOwnerNames.distinct().filter { it.isNotBlank() }.joinToString("、")
            val where = if (owners.isNotEmpty()) "「$owners」的档案中" else "其他家人的档案中"
            base += "；另 $conflictCount 份已在$where，未保存到$who"
        }
        return base
    }

    /** 统计一批单据中非空的 (日期, 医院) 组合数：大于 1 说明可能不是同一次看病，提示逐份处理 */
    fun distinctContextGroups(dateAndHospital: List<Pair<String?, String?>>): Int =
        dateAndHospital.map { (d, h) ->
            val date = d?.trim().orEmpty()
            val hosp = h?.trim().orEmpty()
            if (date.isEmpty() && hosp.isEmpty()) null else date to hosp
        }.filterNotNull().distinct().size
}
