package io.github.rhan1.antenna.core

import org.junit.Assert.*
import org.junit.Test

class BandwidthGovernorTest {
    @Test fun governor() {
        val start = 1_000_000L; val governor = BandwidthGovernor(4)
        governor.noteFocus(0, start); governor.noteFocus(1, start + 1_000)
        assertEquals(listOf(3), governor.noteStall(0, start))
        assertEquals(emptyList<Int>(), governor.noteStall(0, start + 1_000)); assertEquals(emptyList<Int>(), governor.noteStall(0, start + 2_000))
        assertEquals(listOf(0, 0, 0, 1), governor.levels)
        governor.exempt = 3; assertEquals(0L, governor.cap(3))
        for (seconds in listOf(4, 8, 12, 16)) assertEquals(listOf(2), governor.noteStall(0, start + seconds * 1_000L))
        assertEquals(listOf(0), governor.noteStall(0, start + 20_000)); assertEquals(listOf(1, 0, 4, 0), governor.levels)
        assertEquals(emptyList<Int>(), governor.tick(start + 79_000)); assertEquals(listOf(0, 2), governor.tick(start + 80_000))
        assertEquals(listOf(0, 0, 3, 0), governor.levels); assertEquals(emptyList<Int>(), governor.tick(start + 81_000))
        assertEquals(emptyList<Int>(), governor.noteStall(-1, start)); governor.noteFocus(100, start); assertEquals(0L, governor.cap(100))
        governor.resize(6); assertEquals(listOf(0, 0, 3, 0, 0, 0), governor.levels)
        governor.resize(2); assertEquals(listOf(0, 0), governor.levels)
    }
}
