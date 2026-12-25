package io.github.rhan1.antenna.core

import org.junit.Assert.assertEquals
import org.junit.Test

/** The same cases as the Mac's LogoContrastTests. */
class LogoContrastTest {
    /** A logo: mostly transparent, with `painted` pixels of the given colors. */
    private fun logo(vararg painted: Pair<Long, Int>): IntArray =
        (List(100) { 0 } + painted.flatMap { (color, count) -> List(count) { color.toInt() } }).toIntArray()

    private fun lost(pixels: IntArray) =
        listOf(LogoContrast.LIGHT_SQUARE, LogoContrast.DARK_SQUARE).map { LogoContrast.isLost(pixels, it) }

    @Test fun whiteIsLostOnLightAndBlackOnDark() {
        assertEquals(listOf(true, false), lost(logo(0xFFFFFFFF to 50)))
        assertEquals(listOf(false, true), lost(logo(0xFF000000 to 50)))
        assertEquals(listOf(false, false), lost(logo(0xFF007AFF to 50)))
    }

    @Test fun aSmallReadablePartKeepsTheSquare() {
        assertEquals(listOf(false, false), lost(logo(0xFFFFFFFF to 90, 0xFF000000 to 10)))
        assertEquals(listOf(true, false), lost(logo(0xFFFFFFFF to 99, 0xFF000000 to 1)))
    }

    @Test fun transparencyCounts() {
        assertEquals("a faint shadow shows on neither", listOf(true, true), lost(logo(0x10000000L to 50)))
        assertEquals("an empty picture changes nothing", listOf(false, false), lost(logo()))
    }
}
