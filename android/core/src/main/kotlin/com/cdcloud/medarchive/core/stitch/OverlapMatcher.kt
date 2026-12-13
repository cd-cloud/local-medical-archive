package com.cdcloud.medarchive.core.stitch

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * 连续截图上下重叠匹配（与 iOS ScreenshotStitcher 同算法）：
 * 只在「任一侧有文字笔画」的像素上计算重合率（IoU），排除顶部状态栏与纯白边，避免白底稀释误差导致误拼。
 */
object OverlapMatcher {
    class GrayThumb(val width: Int, val height: Int, val pixels: ByteArray)

    data class OverlapEstimate(val thumbOverlapRows: Int, val estimatedFullOverlapPx: Int)

    fun findOverlap(a: GrayThumb, b: GrayThumb, bFullHeight: Int): OverlapEstimate? {
        if (a.width != b.width || a.width < 32) return null
        val topInset = min((b.height * 0.06).toInt(), 40)
        val usableB = b.height - topInset
        if (usableB < 36 || a.height < 36) return null
        val maxK = min(a.height, (usableB * 0.80).toInt())
        val minK = max(topInset + 36, min(a.height, usableB) / 6)
        if (maxK < minK) return null

        var bestK: Int? = null
        var bestScore = 0.0
        for (k in minK..maxK) {
            val score = thumbInkOverlapScore(a, b, k, topInset) ?: continue
            if (score > bestScore) {
                bestScore = score
                bestK = k
            }
        }
        val chosen = bestK ?: return null
        if (bestScore < 0.72) return null
        val estimated = (chosen.toDouble() / b.height * bFullHeight).roundToInt()
        return OverlapEstimate(chosen, estimated)
    }

    private fun thumbInkOverlapScore(a: GrayThumb, b: GrayThumb, k: Int, topInset: Int): Double? {
        val w = a.width
        val compareRows = k - topInset
        if (compareRows < 24) return null
        var contentRows = 0
        var eitherInk = 0
        var bothInk = 0
        var inkDiff = 0L
        val pa = a.pixels
        val pb = b.pixels
        for (row in 0 until compareRows) {
            val ay = a.height - compareRows + row
            val by = topInset + row
            if (ay < 0 || by >= b.height) return null
            var rowInk = 0
            val aOff = ay * w
            val bOff = by * w
            var x = 0
            while (x < w) {
                val av = pa[aOff + x].toInt() and 0xFF
                val bv = pb[bOff + x].toInt() and 0xFF
                val aInk = av < 215
                val bInk = bv < 215
                if (aInk || bInk) {
                    eitherInk++
                    rowInk++
                    inkDiff += abs(av - bv)
                    if (aInk && bInk) bothInk++
                }
                x += 2
            }
            if (rowInk >= 3) contentRows++
        }
        if (contentRows < 8 || eitherInk < 120) return null
        val iou = bothInk.toDouble() / eitherInk
        val inkMad = inkDiff.toDouble() / eitherInk
        if (iou < 0.68 || inkMad > 32.0) return null
        return iou - inkMad / 2550.0
    }
}
