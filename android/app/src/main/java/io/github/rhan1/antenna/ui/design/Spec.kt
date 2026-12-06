package io.github.rhan1.antenna.ui.design

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** Shared tablet geometry in Mac points, with larger type and touch targets. */
internal class Spec {
    val minTarget = 48.dp
    val pictureWidth = 512.dp
    val pictureHeight = 288.dp
    val rowHeight = 64.dp
    val channelColumnWidth = 300.dp
    val slotWidth = 190.dp
    val axisHeight = 36.dp
    val logoSize = 40.dp
    fun d(points: Float) = points.dp
    fun t(points: Float) = (points + 3f).sp
    fun buttonText(active: Boolean) = if (active) Color.Black else Color.White
    val windowColor = AntennaColors.background
    val stripColor = AntennaColors.secondaryBackground
    val panelColor = AntennaColors.secondaryBackground
    val popoverColor = AntennaColors.secondaryBackground
    val gridColor = AntennaColors.background
    val columnColor = AntennaColors.background
    val axisColor = AntennaColors.secondaryBackground
    val cellColor = AntennaColors.tertiaryBackground
    val separatorColor = AntennaColors.separator
    val nowColor = AntennaColors.red
    val secondaryText = AntennaColors.secondaryLabel
    val cellRadius = 10f
    /** Button labels: as written, or `[ LABEL ]` in the terminal look. */
    fun label(text: String) = if (Terminal.on) "[ ${text.uppercase()} ]" else text
}

/** Review option (`--es theme terminal`): a phosphor-terminal look for an exploration render; off = today's look. */
internal object Terminal {
    var on = false
    val green = Color(0xFF33FF66)
    val dimGreen = Color(0xFF1E8F3A)
    val amber = Color(0xFFFFB000)
}

/** Corners: rounded in the Apple look, square in the terminal look. */
internal fun cornerShape(radius: androidx.compose.ui.unit.Dp): androidx.compose.ui.graphics.Shape =
    if (Terminal.on) androidx.compose.ui.graphics.RectangleShape else RoundedCornerShape(radius)

/** Apple dark appearance with the shared Antenna accent (terminal colors when `Terminal.on`). */
internal object AntennaColors {
    private fun pick(apple: Color, terminal: Color) = if (Terminal.on) terminal else apple
    val white get() = pick(Color.White, Terminal.green)
    val background get() = Color(0xFF000000)
    val secondaryBackground get() = pick(Color(0xFF1C1C1E), Color(0xFF000000))
    val tertiaryBackground get() = pick(Color(0xFF2C2C2E), Color(0xFF000000))
    val separator get() = pick(Color(0xFF38383A), Terminal.dimGreen)
    val secondaryLabel get() = pick(Color(0xFFEBEBF5).copy(alpha = .60f), Terminal.dimGreen)
    val tertiaryLabel get() = pick(Color(0xFFEBEBF5).copy(alpha = .30f), Terminal.dimGreen.copy(alpha = .8f))
    val fill get() = pick(Color(0xFF767680).copy(alpha = .24f), Color.Transparent)
    val fillStrong get() = pick(Color(0xFF787880).copy(alpha = .32f), Color.Transparent)
    val teal get() = pick(Color(0xFF2EB8B0), Terminal.amber)
    val red get() = pick(Color(0xFFFF453A), Terminal.amber)
    val material get() = secondaryBackground.copy(alpha = .70f)
    val hairline get() = pick(Color.White.copy(alpha = .22f), Terminal.green)
    val glassStroke get() = pick(Color.White.copy(alpha = .25f), Terminal.green)
}

/** Native rounded button surface. The caller supplies a separate 48 dp hit area. */
internal fun androidx.compose.ui.Modifier.nativeSurface(active: Boolean = false, strong: Boolean = false): androidx.compose.ui.Modifier {
    val shape = cornerShape(8.dp)
    return this.clip(shape)
        .background(if (active) AntennaColors.teal else if (strong) AntennaColors.fillStrong else AntennaColors.fill)
        .then(if (active) androidx.compose.ui.Modifier else androidx.compose.ui.Modifier.border(if (Terminal.on) 1.dp else .5.dp, AntennaColors.hairline, shape))
}
