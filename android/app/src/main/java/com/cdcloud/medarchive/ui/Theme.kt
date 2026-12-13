package com.cdcloud.medarchive.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp

object Brand {
    val PrimaryLight = Color(0xFF1B7F6E)
    val PrimarySoftLight = Color(0xFFF0FDFA)
    val PrimaryDark = Color(0xFF56D8C0)
    val PrimarySoftDark = Color(0xFF143B35)
    val OnPrimaryLight = Color.White
    val OnPrimaryDark = Color(0xFF06241F)
    val AbnormalLight = Color(0xFFC72828)
    val AbnormalDark = Color(0xFFFF7568)

    val abnormal: Color
        @Composable get() = if (isSystemInDarkTheme()) AbnormalDark else AbnormalLight

    val primarySoft: Color
        @Composable get() = if (isSystemInDarkTheme()) PrimarySoftDark else PrimarySoftLight
}

private val LightColors = lightColorScheme(
    primary = Brand.PrimaryLight,
    onPrimary = Brand.OnPrimaryLight,
    primaryContainer = Brand.PrimarySoftLight,
    onPrimaryContainer = Brand.PrimaryLight,
    background = Color(0xFFF6F7F8),
    surface = Color.White,
    surfaceVariant = Color(0xFFF2F4F5),
    onSurfaceVariant = Color(0xFF5B6563),
    error = Brand.AbnormalLight
)

private val DarkColors = darkColorScheme(
    primary = Brand.PrimaryDark,
    onPrimary = Brand.OnPrimaryDark,
    primaryContainer = Brand.PrimarySoftDark,
    onPrimaryContainer = Brand.PrimaryDark,
    background = Color(0xFF101312),
    surface = Color(0xFF191D1C),
    surfaceVariant = Color(0xFF232826),
    onSurfaceVariant = Color(0xFFB0BAB6),
    error = Brand.AbnormalDark
)

@Composable
fun MedArchiveTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = if (isSystemInDarkTheme()) DarkColors else LightColors,
        shapes = Shapes(
            small = RoundedCornerShape(8.dp),
            medium = RoundedCornerShape(14.dp),
            large = RoundedCornerShape(18.dp)
        ),
        content = content
    )
}
