package com.cdcloud.medarchive.ui.screens

import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Fill
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform

enum class VisitGlyph { CAMERA, PHOTOS, INBOX, FOLDER, HOSPITAL, LAB_TUBE, CHECKUP_SHIELD }

@Composable
fun VisitGlyphIcon(glyph: VisitGlyph, tint: Color, modifier: Modifier = Modifier) {
    Canvas(modifier = modifier) {
        withTransform({ scale(size.width / 24f, size.height / 24f, pivot = Offset.Zero) }) {
            val sw = 1.8f
            val stroke = Stroke(width = sw, cap = StrokeCap.Round, join = StrokeJoin.Round)
            when (glyph) {
                VisitGlyph.CAMERA -> {
                    drawRoundRect(
                        color = tint, topLeft = Offset(3f, 6.5f), size = Size(18f, 13.5f),
                        cornerRadius = CornerRadius(2.8f, 2.8f), style = stroke
                    )
                    val bump = Path().apply {
                        moveTo(8f, 6.6f); lineTo(9.4f, 4.2f); lineTo(14.6f, 4.2f); lineTo(16f, 6.6f)
                    }
                    drawPath(bump, tint, style = stroke)
                    drawCircle(tint, radius = 3.1f, center = Offset(12f, 13.1f), style = stroke)
                }
                VisitGlyph.PHOTOS -> {
                    drawRoundRect(
                        color = tint, topLeft = Offset(3f, 4.5f), size = Size(18f, 15f),
                        cornerRadius = CornerRadius(2.5f, 2.5f), style = stroke
                    )
                    drawCircle(tint, radius = 1.3f, center = Offset(15.6f, 8.4f))
                    val mtn = Path().apply {
                        moveTo(4.6f, 17.4f); lineTo(9.4f, 11.2f); lineTo(12.4f, 14.6f)
                        lineTo(14.6f, 12.4f); lineTo(19.4f, 17.4f)
                    }
                    drawPath(mtn, tint, style = stroke)
                }
                VisitGlyph.INBOX -> {
                    val tray = Path().apply {
                        moveTo(3f, 13f); lineTo(5.5f, 5f); lineTo(18.5f, 5f); lineTo(21f, 13f)
                        lineTo(21f, 19f); lineTo(3f, 19f); close()
                    }
                    drawPath(tray, tint, style = stroke)
                    val notch = Path().apply {
                        moveTo(3.2f, 13f); lineTo(8f, 13f); lineTo(9.8f, 15.5f)
                        lineTo(14.2f, 15.5f); lineTo(16f, 13f); lineTo(20.8f, 13f)
                    }
                    drawPath(notch, tint, style = stroke)
                }
                VisitGlyph.FOLDER -> {
                    val folder = Path().apply {
                        moveTo(3.5f, 6.5f); lineTo(9.3f, 6.5f); lineTo(11.3f, 9f)
                        lineTo(20.5f, 9f); lineTo(20.5f, 18.5f); lineTo(3.5f, 18.5f); close()
                    }
                    drawPath(folder, tint, style = stroke)
                }
                VisitGlyph.HOSPITAL -> {
                    drawRoundRect(
                        color = tint, topLeft = Offset(4f, 4f), size = Size(16f, 16f),
                        cornerRadius = CornerRadius(3.6f, 3.6f), style = stroke
                    )
                    val cross = Path().apply {
                        moveTo(10.8f, 7.6f); lineTo(13.2f, 7.6f); lineTo(13.2f, 10.8f)
                        lineTo(16.4f, 10.8f); lineTo(16.4f, 13.2f); lineTo(13.2f, 13.2f)
                        lineTo(13.2f, 16.4f); lineTo(10.8f, 16.4f); lineTo(10.8f, 13.2f)
                        lineTo(7.6f, 13.2f); lineTo(7.6f, 10.8f); lineTo(10.8f, 10.8f); close()
                    }
                    drawPath(cross, tint, style = Fill)
                }
                VisitGlyph.LAB_TUBE -> {
                    drawLine(tint, Offset(7.2f, 4f), Offset(16.8f, 4f), strokeWidth = sw, cap = StrokeCap.Round)
                    val tube = Path().apply {
                        moveTo(9f, 4f); lineTo(9f, 16.8f)
                        cubicTo(9f, 19f, 10.3f, 20.2f, 12f, 20.2f)
                        cubicTo(13.7f, 20.2f, 15f, 19f, 15f, 16.8f)
                        lineTo(15f, 4f)
                    }
                    drawPath(tube, tint, style = stroke)
                    drawLine(tint, Offset(9.1f, 11.8f), Offset(14.9f, 11.8f), strokeWidth = 1.5f, cap = StrokeCap.Round)
                    drawCircle(tint, radius = 0.75f, center = Offset(11f, 15.4f))
                }
                VisitGlyph.CHECKUP_SHIELD -> {
                    val shield = Path().apply {
                        moveTo(12f, 3.2f); lineTo(19.4f, 5.8f); lineTo(19.4f, 11.2f)
                        cubicTo(19.4f, 16f, 16.2f, 19.2f, 12f, 20.8f)
                        cubicTo(7.8f, 19.2f, 4.6f, 16f, 4.6f, 11.2f)
                        lineTo(4.6f, 5.8f); close()
                    }
                    drawPath(shield, tint, style = stroke)
                    drawLine(tint, Offset(12f, 8.4f), Offset(12f, 14.6f), strokeWidth = sw, cap = StrokeCap.Round)
                    drawLine(tint, Offset(8.9f, 11.5f), Offset(15.1f, 11.5f), strokeWidth = sw, cap = StrokeCap.Round)
                }
            }
        }
    }
}
