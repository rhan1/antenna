package io.github.rhan1.antenna.ui.mac

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * Design options for the tablet review round. `--es design A|B|C` selects one; anything else keeps today's look.
 * A = the Mac guide copied as literally as Android allows (Mac points × 1.0 dp, platform sans for SF).
 * B = A's look, touch-first (48 dp targets, type + 2 sp, scrolling filter row, bottom-sheet country picker, swipe hint).
 * C = A's look sized for a TV across the room (× 1.5, fewer grid columns, teal focus rings).
 * D = the same layout in Apple's design language (HIG): system dark colors, SF-style type scale, 44 dp targets,
 *     rounded-rectangle bordered buttons, translucent "material" bars, grouped inset lists.
 */
enum class Design {
    Default, A, B, C, D;

    companion object {
        fun parse(value: String?): Design = when (value?.trim()?.uppercase()) {
            "A" -> A
            "B" -> B
            "C" -> C
            "D" -> D
            else -> Default
        }
    }
}

enum class PickerStyle { Popover, BottomSheet, Panel }

/** Every size an option changes. Values are in Mac points; [d] and [t] convert them for the option. */
data class MacSpec(
    val design: Design,
    /** Geometry multiplier applied to every Mac point value. */
    val scale: Float,
    /** Added to every Mac font size, in sp. */
    val typeDelta: Float,
    /** Smallest touch target, in dp (0 = none, as on the Mac). */
    val minTarget: Dp,
    val pictureWidth: Dp,
    val pictureHeight: Dp,
    val rowHeight: Dp,
    val channelColumnWidth: Dp,
    val slotWidth: Dp,
    val axisHeight: Dp,
    val logoSize: Dp,
    val filterRowScrolls: Boolean,
    val picker: PickerStyle,
    val swipeHint: Boolean,
    val focusRings: Boolean,
    /** Hover-bar multiplier in full screen (the Mac uses 1.5 there). */
    val fullScreenBarScale: Float,
    /** Apple design language (option D): swaps colors, shapes and type, keeps the Mac layout. */
    val apple: Boolean = false,
) {
    fun d(points: Float): Dp = (points * scale).dp
    fun t(points: Float): TextUnit = (points * scale + typeDelta).sp

    companion object {
        fun of(design: Design): MacSpec = when (design) {
            Design.B -> MacSpec(design, scale = 1f, typeDelta = 2f, minTarget = 48.dp,
                pictureWidth = 480.dp, pictureHeight = 270.dp, rowHeight = 64.dp, channelColumnWidth = 290.dp,
                slotWidth = 180.dp, axisHeight = 36.dp, logoSize = 40.dp, filterRowScrolls = true,
                picker = PickerStyle.BottomSheet, swipeHint = true, focusRings = false, fullScreenBarScale = 2f)
            Design.C -> MacSpec(design, scale = 1.5f, typeDelta = 0f, minTarget = 48.dp,
                pictureWidth = 720.dp, pictureHeight = 405.dp, rowHeight = 78.dp, channelColumnWidth = 375.dp,
                slotWidth = 250.dp, axisHeight = 45.dp, logoSize = 48.dp, filterRowScrolls = true,
                picker = PickerStyle.Panel, swipeHint = false, focusRings = true, fullScreenBarScale = 2.25f)
            Design.D -> MacSpec(design, scale = 1f, typeDelta = 3f, minTarget = 44.dp,
                pictureWidth = 512.dp, pictureHeight = 288.dp, rowHeight = 64.dp, channelColumnWidth = 300.dp,
                slotWidth = 190.dp, axisHeight = 36.dp, logoSize = 40.dp, filterRowScrolls = true,
                picker = PickerStyle.Panel, swipeHint = false, focusRings = false, fullScreenBarScale = 1.6f, apple = true)
            else -> MacSpec(Design.A, scale = 1f, typeDelta = 0f, minTarget = 0.dp,
                pictureWidth = 480.dp, pictureHeight = 270.dp, rowHeight = 52.dp, channelColumnWidth = 250.dp,
                slotWidth = 165.dp, axisHeight = 30.dp, logoSize = 32.dp, filterRowScrolls = false,
                picker = PickerStyle.Popover, swipeHint = false, focusRings = false, fullScreenBarScale = 1.5f)
        }
    }
}

/** Colors copied from the Mac (GuideGridView / GuideWindow / PlayerWindow). */
object MacColors {
    val teal = Color(0xFF2EB8B0)
    val red = Color(0xFFFF5050)
    /** Window and header background, NSColor(white: 0.11). */
    val window = Color(0xFF1C1C1C)
    /** Filter strip and UP NEXT panel, NSColor(white: 0.16). */
    val filterStrip = Color(0xFF292929)
    /** Time axis, NSColor(white: 0.19). */
    val axis = Color(0xFF303030)
    /** Program area, NSColor(white: 0.08). */
    val grid = Color(0xFF141414)
    /** Every other program row, NSColor(white: 0.095). */
    val alternate = Color(0xFF181818)
    /** Channel column, NSColor(white: 0.11). */
    val column = Color(0xFF1C1C1C)
    val cellFill = Color.White.copy(alpha = .07f)
    val separator = Color.White.copy(alpha = .07f)
    val hairline = Color.White.copy(alpha = .15f)
    val pillFill = Color.White.copy(alpha = .10f)
    val searchFill = Color.White.copy(alpha = .08f)
    /** System popover / settings window surface (approximation of the dark vibrancy material). */
    val popover = Color(0xFF2C2C2E)
    val bar = Color.Black.copy(alpha = .55f)
}

/** Apple system colors, dark appearance (HIG Color: system backgrounds, fills, labels, separators). */
object AppleColors {
    val background = Color(0xFF000000)
    val secondaryBackground = Color(0xFF1C1C1E)
    val tertiaryBackground = Color(0xFF2C2C2E)
    /** tertiarySystemFill, #767680 at 24 %. */
    val fill = Color(0x3D767680)
    /** secondarySystemFill, #787880 at 32 %. */
    val fillStrong = Color(0x52787880)
    val separator = Color(0xFF38383A)
    val secondaryLabel = Color(0x99EBEBF5)
    val tertiaryLabel = Color(0x4DEBEBF5)
    val red = Color(0xFFFF453A)
    /** Translucent "regular material" over the blurred backdrop. */
    val material = Color(0xB31C1C1E)
    val glassFill = Color.White.copy(alpha = .12f)
    val glassStroke = Color.White.copy(alpha = .25f)
}

/** Shared looks so A/B/C keep Mac capsules and D gets Apple's rounded-rectangle bordered buttons. */
internal fun MacSpec.buttonShape(): androidx.compose.ui.graphics.Shape =
    if (apple) androidx.compose.foundation.shape.RoundedCornerShape(d(8f)) else androidx.compose.foundation.shape.CircleShape
internal fun MacSpec.buttonFill(active: Boolean): Color = when {
    active -> MacColors.teal
    apple -> AppleColors.fill
    else -> MacColors.pillFill
}
internal fun MacSpec.buttonText(active: Boolean): Color = if (active && !apple) Color.Black else Color.White
internal val MacSpec.windowColor: Color get() = if (apple) AppleColors.background else MacColors.window
internal val MacSpec.stripColor: Color get() = if (apple) AppleColors.material else MacColors.filterStrip
internal val MacSpec.panelColor: Color get() = if (apple) AppleColors.secondaryBackground else MacColors.filterStrip
internal val MacSpec.popoverColor: Color get() = if (apple) AppleColors.secondaryBackground else MacColors.popover
internal val MacSpec.gridColor: Color get() = if (apple) AppleColors.background else MacColors.grid
internal val MacSpec.alternateColor: Color get() = if (apple) AppleColors.background else MacColors.alternate
internal val MacSpec.columnColor: Color get() = if (apple) AppleColors.background else MacColors.column
internal val MacSpec.axisColor: Color get() = if (apple) AppleColors.material else MacColors.axis
internal val MacSpec.cellColor: Color get() = if (apple) AppleColors.tertiaryBackground else MacColors.cellFill
internal val MacSpec.separatorColor: Color get() = if (apple) AppleColors.separator else MacColors.separator
internal val MacSpec.nowColor: Color get() = if (apple) AppleColors.red else MacColors.red
internal val MacSpec.secondaryText: Color get() = if (apple) AppleColors.secondaryLabel else Color.White.copy(alpha = .6f)
internal val MacSpec.cellRadius: Float get() = if (apple) 10f else 6f
