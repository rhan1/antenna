package io.github.rhan1.antenna.core

import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/** Which square a channel logo needs behind it. The Mac's LogoContrast.swift is the same rule; keep them alike. */
object LogoContrast {
    const val LIGHT_SQUARE = 0xEDEDED
    const val DARK_SQUARE = 0x1C1C1E

    /**
     * True when almost nothing of the logo stands out from `square`: less than 5 % of what is painted
     * reaches a contrast of 1.5 to 1 against it. `pixels` are 0xAARRGGBB, color not premultiplied.
     */
    fun isLost(pixels: IntArray, square: Int): Boolean {
        val back = luminance((square shr 16 and 0xFF).toDouble(), (square shr 8 and 0xFF).toDouble(), (square and 0xFF).toDouble())
        var painted = 0.0
        var seen = 0.0
        for (pixel in pixels) {
            val alpha = (pixel ushr 24 and 0xFF) / 255.0
            if (alpha == 0.0) continue
            fun mix(shift: Int) = (pixel ushr shift and 0xFF) * alpha + (square ushr shift and 0xFF) * (1 - alpha)
            val front = luminance(mix(16), mix(8), mix(0))
            painted += alpha
            if ((max(front, back) + 0.05) / (min(front, back) + 0.05) >= 1.5) seen += alpha
        }
        return painted > 0 && seen < painted * 0.05
    }

    private fun luminance(red: Double, green: Double, blue: Double): Double {
        fun linear(value: Double): Double {
            val c = value / 255
            return if (c <= 0.04045) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
