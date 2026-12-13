package com.cdcloud.medarchive.core.stitch

/**
 * 纯像素级垂直截图拼接规划（与平台 Bitmap/Canvas 无关，便于 JVM 逐行像素验证）：
 * 输出高度 = topHeight + (bottomHeight - overlapPx)；
 * 上半部分完整保留 top [0, topHeight)，下半部分从 topHeight 开始写入 bottom 跳过顶部 overlapPx 后的内容。
 */
object VerticalStitchPlanner {
    fun outputHeight(topHeight: Int, bottomHeight: Int, overlapPx: Int): Int {
        val keepBottom = bottomHeight - overlapPx
        require(overlapPx >= 0 && keepBottom > 0 && topHeight > 0) { "非法拼接参数" }
        return topHeight + keepBottom
    }

    /** 给定输出图的某一行 y，返回它来自 top("T") 还是 bottom("B") 以及对应的源行号 */
    fun mapOutputRow(y: Int, topHeight: Int, overlapPx: Int): Pair<Char, Int> {
        require(y >= 0)
        return if (y < topHeight) 'T' to y else 'B' to (y - topHeight + overlapPx)
    }

    /** 逐行拼接两张同宽 ARGB 像素图，供 JVM 测试与 Android Bitmap 像素写入共用同一套坐标逻辑 */
    fun stitchArgb(top: IntArray, topW: Int, topH: Int, bottom: IntArray, bottomW: Int, bottomH: Int, overlapPx: Int): Pair<IntArray, Int> {
        val width = minOf(topW, bottomW)
        val outH = outputHeight(topH, bottomH, overlapPx)
        val out = IntArray(width * outH)
        for (y in 0 until outH) {
            val (which, srcY) = mapOutputRow(y, topH, overlapPx)
            if (which == 'T') {
                System.arraycopy(top, srcY * topW, out, y * width, width)
            } else {
                System.arraycopy(bottom, srcY * bottomW, out, y * width, width)
            }
        }
        return out to outH
    }
}
