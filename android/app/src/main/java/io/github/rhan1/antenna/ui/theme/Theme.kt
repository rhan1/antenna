package io.github.rhan1.antenna.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val AntennaColors = darkColorScheme(
    primary = Color(0xFF2EB8B0),
    onPrimary = Color(0xFF00201E),
    background = Color(0xFF101417),
    surface = Color(0xFF171C1F),
    surfaceVariant = Color(0xFF1F262A),
)

@Composable
fun AntennaTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = AntennaColors, content = content)
}
