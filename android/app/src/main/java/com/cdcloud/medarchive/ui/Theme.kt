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
    val NormalLight = Color(0xFF1B5E20)
    val NormalDark = Color(0xFF81C784)

    val abnormal: Color
        @Composable get() = if (isSystemInDarkTheme()) AbnormalDark else AbnormalLight

    val normal: Color
        @Composable get() = if (isSystemInDarkTheme()) NormalDark else NormalLight

    val primarySoft: Color
        @Composable get() = if (isSystemInDarkTheme()) PrimarySoftDark else PrimarySoftLight
}

private val LightColors = lightColorScheme(
    primary = Brand.PrimaryLight,
    onPrimary = Brand.OnPrimaryLight,
    primaryContainer = Color(0xFFD5F0E9),
    onPrimaryContainer = Color(0xFF0B3D34),
    secondary = Color(0xFF3F615A),
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFD9EFEA),
    onSecondaryContainer = Color(0xFF113B33),
    tertiary = Color(0xFF4D6157),
    onTertiary = Color.White,
    tertiaryContainer = Color(0xFFD9EBE0),
    onTertiaryContainer = Color(0xFF122C20),
    background = Color(0xFFF6F7F8),
    onBackground = Color(0xFF181D1C),
    surface = Color.White,
    onSurface = Color(0xFF181D1C),
    surfaceVariant = Color(0xFFE6EEEC),
    onSurfaceVariant = Color(0xFF4B5754),
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceContainerLow = Color(0xFFFAFBFB),
    surfaceContainer = Color(0xFFF1F4F3),
    surfaceContainerHigh = Color(0xFFEBF0EE),
    surfaceContainerHighest = Color(0xFFE4EAE8),
    outline = Color(0xFF7D8A87),
    outlineVariant = Color(0xFFD8E1DF),
    error = Brand.AbnormalLight,
    onError = Color.White,
    errorContainer = Color(0xFFFDE8E7),
    onErrorContainer = Color(0xFF8C1111),
    inverseSurface = Color(0xFF2D3331),
    inverseOnSurface = Color(0xFFEFF4F2),
    inversePrimary = Color(0xFF7EE4D0)
)

private val DarkColors = darkColorScheme(
    primary = Brand.PrimaryDark,
    onPrimary = Brand.OnPrimaryDark,
    primaryContainer = Color(0xFF1E4F46),
    onPrimaryContainer = Color(0xFFB9F5E8),
    secondary = Color(0xFF8ED2C4),
    onSecondary = Color(0xFF0A2E27),
    secondaryContainer = Color(0xFF22453E),
    onSecondaryContainer = Color(0xFFD2F5EC),
    tertiary = Color(0xFFB4CFC2),
    onTertiary = Color(0xFF1D352B),
    tertiaryContainer = Color(0xFF314B40),
    onTertiaryContainer = Color(0xFFD1EBDF),
    background = Color(0xFF101312),
    onBackground = Color(0xFFE3E8E6),
    surface = Color(0xFF191D1C),
    onSurface = Color(0xFFE3E8E6),
    surfaceVariant = Color(0xFF2B3331),
    onSurfaceVariant = Color(0xFFBCC7C3),
    surfaceContainerLowest = Color(0xFF0D100F),
    surfaceContainerLow = Color(0xFF151918),
    surfaceContainer = Color(0xFF1B201F),
    surfaceContainerHigh = Color(0xFF222827),
    surfaceContainerHighest = Color(0xFF2B3230),
    outline = Color(0xFF879590),
    outlineVariant = Color(0xFF2D3634),
    error = Brand.AbnormalDark,
    onError = Color(0xFF680B08),
    errorContainer = Color(0xFF5A1512),
    onErrorContainer = Color(0xFFFFDAD6),
    inverseSurface = Color(0xFFE1E8E5),
    inverseOnSurface = Color(0xFF1B211F),
    inversePrimary = Color(0xFF1B7F6E)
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
