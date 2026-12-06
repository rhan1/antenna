package io.github.rhan1.antenna.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import io.github.rhan1.antenna.ui.design.AntennaColors

private val AntennaColorScheme = darkColorScheme(
    primary = AntennaColors.teal,
    onPrimary = Color.Black,
    background = AntennaColors.background,
    surface = AntennaColors.secondaryBackground,
    surfaceVariant = AntennaColors.tertiaryBackground,
    onSurfaceVariant = AntennaColors.secondaryLabel,
    outline = AntennaColors.separator,
    error = AntennaColors.red,
)

@Composable
fun AntennaTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = AntennaColorScheme, content = content)
}
