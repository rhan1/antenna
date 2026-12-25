package io.github.rhan1.antenna.core

import org.junit.Assert.*
import org.junit.Test

class BandwidthGovernorTest {
    @Test fun isolatedStallsNeverLowerAnotherTile() {
        val governor = BandwidthGovernor(20)
        repeat(4) { assertEquals(listOf(2), governor.noteStall(2, it * 4_000L)) }
        assertEquals(emptyList<Int>(), governor.noteStall(2, 16_000))
        assertEquals(600_000L, governor.cap(2))
        assertEquals(1, governor.levels.count { it > 0 })
        assertEquals(listOf(19), governor.noteStall(5, 20_000))
        assertEquals(listOf(5), governor.noteStall(5, 76_000))
        governor.resize(4)
        governor.resize(20)
        assertEquals(listOf(1), governor.noteStall(1, 80_000))
        governor.exempt = 1
        assertEquals(emptyList<Int>(), governor.noteStall(1, 84_000))
        assertEquals(0L, governor.cap(1))
    }

    @Test fun governor() {
        val start = 1_000_000L; val governor = BandwidthGovernor(4)
        governor.noteFocus(0, start); governor.noteFocus(1, start + 1_000)
        assertEquals(listOf(3), governor.noteStall(3, start))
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
