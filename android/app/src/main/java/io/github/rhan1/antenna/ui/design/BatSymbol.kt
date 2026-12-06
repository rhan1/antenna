package io.github.rhan1.antenna.ui.design

import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathOperation

/**
 * Antenna's bat symbol (original artwork), the same outline as the Mac's `BatShape`: a compact bat cut out of a
 * round disc of light. Not shown on the tablet yet; it is here so Batman mode can use the matching symbol.
 */
@Composable
internal fun BatSymbol(modifier: Modifier = Modifier, color: Color = Color.White) {
    Canvas(modifier) { drawPath(batSymbolPath(size), color) }
}

/** The symbol fitted (square, centered) in [size]. */
internal fun batSymbolPath(size: Size): Path {
    val side = minOf(size.width, size.height)
    val disc = Rect(Offset((size.width - side) / 2, (size.height - side) / 2), Size(side, side))
    val batWidth = side * 0.74f
    val batBox = Rect(Offset(disc.center.x - batWidth / 2, disc.center.y - batWidth / 2.2f / 2), Size(batWidth, batWidth / 2.2f))
    return Path().apply { op(Path().apply { addOval(disc) }, batPath(batBox), PathOperation.Difference) }
}

/** The bat alone, in a 2.2:1 box: two sharp ears, raised wrists, two scallops per wing, a round body. */
internal fun batPath(box: Rect): Path {
    fun x(v: Float) = box.left + v * box.width
    fun y(v: Float) = box.top + v * box.height
    return Path().apply {
        moveTo(x(0.5f), y(0.24f))
        lineTo(x(0.465f), y(0.24f))
        lineTo(x(0.435f), y(0f))                                                   // left ear
        lineTo(x(0.405f), y(0.30f))
        cubicTo(x(0.34f), y(0.28f), x(0.26f), y(0.08f), x(0.20f), y(0.06f))        // up to the left wrist
        lineTo(x(0f), y(0.42f))                                                    // left wing tip
        quadraticTo(x(0.13f), y(0.46f), x(0.17f), y(0.78f))                       // scallops
        quadraticTo(x(0.30f), y(0.58f), x(0.37f), y(0.86f))
        cubicTo(x(0.40f), y(0.98f), x(0.46f), y(1f), x(0.5f), y(1f))               // round body
        cubicTo(x(0.54f), y(1f), x(0.60f), y(0.98f), x(0.63f), y(0.86f))
        quadraticTo(x(0.70f), y(0.58f), x(0.83f), y(0.78f))
        quadraticTo(x(0.87f), y(0.46f), x(1f), y(0.42f))                          // right wing tip
        lineTo(x(0.80f), y(0.06f))
        cubicTo(x(0.74f), y(0.08f), x(0.66f), y(0.28f), x(0.595f), y(0.30f))
        lineTo(x(0.565f), y(0f))                                                   // right ear
        lineTo(x(0.535f), y(0.24f))
        close()
    }
}
