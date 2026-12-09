package com.kasinath.bsync.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

object BSyncColors {
    val Background = Color(0xFF000000)
    val Surface = Color(0xFF08080A)
    val CardBorder = Color(0xFF1C1C1E)
    val ElevatedBorder = Color(0xFF2C2C2E)
    val PrimaryText = Color(0xFFFFFFFF)
    val SecondaryText = Color(0xFF8E8E93)
    val TrackOff = Color(0xFF1C1C1E)
}

private val BSyncDarkColorScheme = darkColorScheme(
    primary = BSyncColors.PrimaryText,
    onPrimary = BSyncColors.Background,
    secondary = BSyncColors.SecondaryText,
    onSecondary = BSyncColors.Background,
    background = BSyncColors.Background,
    onBackground = BSyncColors.PrimaryText,
    surface = BSyncColors.Background,
    onSurface = BSyncColors.PrimaryText,
    surfaceVariant = BSyncColors.Surface,
    onSurfaceVariant = BSyncColors.SecondaryText,
    outline = BSyncColors.CardBorder
)

@Composable
fun BSyncTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = BSyncDarkColorScheme,
        content = content
    )
}
