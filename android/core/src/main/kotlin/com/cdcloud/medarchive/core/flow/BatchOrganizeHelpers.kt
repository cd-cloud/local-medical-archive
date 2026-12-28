package com.cdcloud.medarchive.core.flow

object ShareExportPlanner {
    data class Item(val title: String, val dateLabel: String?, val extension: String)

    /** 外发文件名「日期 + 文件标题」，清洗非法字符，同名自动加序号 (2)/(3)，绝不带时间戳 */
    fun buildExportNames(items: List<Item>): List<String> {
        val used = HashSet<String>()
        return items.map { item ->
            val cleanTitle = sanitizePart(item.title).replace(Regex("(?i)\\.(pdf|jpe?g|png)$"), "").trim(' ', '.').ifBlank { "单据" }.take(60)
            val datePart = item.dateLabel?.trim()?.takeIf { it.isNotEmpty() }
            val ext = item.extension.lowercase().removePrefix(".").ifBlank { "jpg" }
            val base = when {
                datePart == null -> cleanTitle
                cleanTitle.startsWith(datePart) && (cleanTitle.length == datePart.length || !cleanTitle[datePart.length].isDigit()) -> cleanTitle
                else -> "$datePart $cleanTitle"
            }
            var candidate = "$base.$ext"
            var seq = 2
            while (!used.add(candidate)) {
                candidate = "$base ($seq).$ext"
                seq++
            }
            candidate
        }
    }

    private fun sanitizePart(raw: String): String =
        raw.replace(Regex("[\\\\/:*?\"<>|\\u0000-\\u001F]"), " ")
            .replace(Regex("\\s+"), " ")
            .trim(' ', '.')
}

object ReviewCompletionPolicy {
    data class LateReviewable(
        val lateIds: List<String>,
        val skippedCount: Int,
        val newlyReadyIds: List<String>
    ) {
        val newlyReadyCount: Int get() = newlyReadyIds.size
    }

    /** 仅「纯单份批次」（本轮核对初始数与原始勾选批次候选数均 ≤1）的最后一步为确认时才直接关闭；其余进入完成页 */
    fun shouldCloseOnFinish(initialCount: Int, batchCount: Int, lastStepConfirmed: Boolean): Boolean =
        lastStepConfirmed && initialCount <= 1 && batchCount <= 1

    /**
     * 结束页可追加核对列表：范围为调用方给定的存活且未改放的 scopeIds（待整理来源传原始勾选批次，就诊来源传本次就诊现有文件）；
     * 剔除未就绪与已核对完成项；拆出其中不在本轮最初核对队列 initialIds 里的项作为「刚识别完成」新增项。
     */
    fun computeLateReviewable(
        scopeIds: List<String>,
        initialIds: List<String>,
        isReady: (String) -> Boolean,
        isReviewComplete: (String) -> Boolean
    ): LateReviewable {
        val distinctScope = scopeIds.distinct()
        val initialSet = initialIds.toSet()
        val late = distinctScope.filter { id -> isReady(id) && !isReviewComplete(id) }
        val newly = late.filter { it !in initialSet }
        val skipped = late.count { it in initialSet }
        return LateReviewable(lateIds = late, skippedCount = skipped, newlyReadyIds = newly)
    }

    enum class AfterDeleteAction { ADVANCE_NEXT, SHOW_SUMMARY, CLOSE_SESSION }

    fun decideAfterDelete(
        remainingQueueIds: List<String>,
        survivingUnfiledIds: List<String>,
        originEncounterId: String?,
        hasLateReviewable: Boolean = false
    ): AfterDeleteAction = when {
        remainingQueueIds.isNotEmpty() -> AfterDeleteAction.ADVANCE_NEXT
        originEncounterId != null -> if (hasLateReviewable) AfterDeleteAction.SHOW_SUMMARY else AfterDeleteAction.CLOSE_SESSION
        survivingUnfiledIds.isNotEmpty() || hasLateReviewable -> AfterDeleteAction.SHOW_SUMMARY
        else -> AfterDeleteAction.CLOSE_SESSION
    }

    fun survivingBatchUnfiledIds(
        attachCandidateIds: List<String>,
        initialIds: List<String>,
        aliveUnfiledIds: List<String>,
        deletedIds: List<String>
    ): List<String> {
        val base = attachCandidateIds.ifEmpty { initialIds }.distinct()
        val alive = aliveUnfiledIds.toSet()
        val deleted = deletedIds.toSet()
        return base.filter { it in alive && it !in deleted }
    }
}

object InboxQueryHelper {
    /**
     * 待整理搜索：空格分词 AND 匹配标题/医院/识别正文/文件名/类型标签；
     * 单独输入「N月」或「MM月」时也能匹配报告日 `-MM-`，普通关键词如「内分泌」匹配类型或正文。
     */
    fun matches(
        query: String,
        title: String,
        hospital: String?,
        ocrText: String?,
        originalFilename: String?,
        typeLabel: String?,
        reportDateIso: String?
    ): Boolean {
        val tokens = query.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (tokens.isEmpty()) return true
        val haystacks = listOfNotNull(title, hospital, ocrText, originalFilename, typeLabel, reportDateIso)
        return tokens.all { token ->
            val monthMatch = Regex("^(\\d{1,2})月$").matchEntire(token)
            val monthHaystackMatch = monthMatch?.let { m ->
                val mo = m.groupValues[1].toInt()
                if (mo !in 1..12) false else {
                    val mm = "%02d".format(mo)
                    reportDateIso?.contains("-$mm-") == true || haystacks.any { it.contains("${mo}月") || it.contains("-$mm-") }
                }
            } ?: false
            monthHaystackMatch || haystacks.any { it.contains(token, ignoreCase = true) }
        }
    }
}
