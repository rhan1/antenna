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
}

/** Apple dark appearance with the shared Antenna accent. */
internal object AntennaColors {
    val background = Color(0xFF000000)
    val secondaryBackground = Color(0xFF1C1C1E)
    val tertiaryBackground = Color(0xFF2C2C2E)
    val separator = Color(0xFF38383A)
    val secondaryLabel = Color(0xFFEBEBF5).copy(alpha = .60f)
    val tertiaryLabel = Color(0xFFEBEBF5).copy(alpha = .30f)
    val fill = Color(0xFF767680).copy(alpha = .24f)
    val fillStrong = Color(0xFF787880).copy(alpha = .32f)
    val teal = Color(0xFF2EB8B0)
    val red = Color(0xFFFF453A)
    val material = secondaryBackground.copy(alpha = .70f)
    val hairline = Color.White.copy(alpha = .22f)
    val glassStroke = Color.White.copy(alpha = .25f)
}

/** Native rounded button surface. The caller supplies a separate 48 dp hit area. */
internal fun androidx.compose.ui.Modifier.nativeSurface(active: Boolean = false, strong: Boolean = false): androidx.compose.ui.Modifier {
    val shape = RoundedCornerShape(8.dp)
    return this.clip(shape)
        .background(if (active) AntennaColors.teal else if (strong) AntennaColors.fillStrong else AntennaColors.fill)
        .then(if (active) androidx.compose.ui.Modifier else androidx.compose.ui.Modifier.border(.5.dp, AntennaColors.hairline, shape))
}
