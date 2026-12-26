package io.github.rhan1.antenna.batman

import io.github.rhan1.antenna.core.BandwidthGovernor
import org.junit.Assert.assertEquals
import org.junit.Test

class BandwidthGovernorTest {
    @Test fun stepsDownOnStallsAndStepsUpAfter60SecondsWithoutStalls() {
        val start = 1_000_000L
        val governor = BandwidthGovernor(tileCount = 4)
        governor.noteFocus(0, atMs = start)
        governor.noteFocus(1, atMs = start + 1_000L)

        assertEquals(listOf(3), governor.noteStall(3, atMs = start))
        assertEquals(emptyList<Int>(), governor.noteStall(0, atMs = start + 1_000L))
        assertEquals(emptyList<Int>(), governor.noteStall(0, atMs = start + 2_000L))
        assertEquals(listOf(0, 0, 0, 1), governor.levels)
        assertEquals(listOf(2, 0, 0, 1), governor.stalls)
        assertEquals(3_000_000L, governor.cap(3))

        governor.exempt = 3
        assertEquals(0L, governor.cap(3))

        assertEquals(listOf(2), governor.noteStall(0, atMs = start + 4_000L))
        assertEquals(listOf(2), governor.noteStall(0, atMs = start + 8_000L))
        assertEquals(listOf(2), governor.noteStall(0, atMs = start + 12_000L))
        assertEquals(listOf(2), governor.noteStall(0, atMs = start + 16_000L))
        assertEquals(listOf(0), governor.noteStall(0, atMs = start + 20_000L))
        assertEquals(listOf(1, 0, 4, 0), governor.levels)
        assertEquals(600_000L, governor.cap(2))
        assertEquals(3_000_000L, governor.cap(0))

        assertEquals(emptyList<Int>(), governor.tick(nowMs = start + 79_000L))
        assertEquals(listOf(0, 2), governor.tick(nowMs = start + 80_000L))
        assertEquals(listOf(0, 0, 3, 0), governor.levels)
        assertEquals(1_000_000L, governor.cap(2))
        assertEquals(0L, governor.cap(0))
        assertEquals(emptyList<Int>(), governor.tick(nowMs = start + 81_000L))

        assertEquals(emptyList<Int>(), governor.noteStall(-1, atMs = start))
        governor.noteFocus(100, atMs = start)
        assertEquals(0L, governor.cap(100))

        governor.resize(tileCount = 6)
        assertEquals(listOf(0, 0, 3, 0, 0, 0), governor.levels)
        governor.resize(tileCount = 2)
        assertEquals(listOf(0, 0), governor.levels)
    }

    @Test fun recoveryRepeatsEvery60SecondsAndResetsOnNewStall() {
        val start = 500_000L
        val governor = BandwidthGovernor(tileCount = 2)
        governor.noteFocus(0, atMs = start)

        assertEquals(listOf(1), governor.noteStall(1, atMs = start))
        assertEquals(listOf(1), governor.noteStall(1, atMs = start + 4_000L))
        assertEquals(listOf(0, 2), governor.levels)
        assertEquals(1_800_000L, governor.cap(1))

        // First quiet 60 s window after last stall (at start + 4 s) steps up once at start + 64 s.
        assertEquals(emptyList<Int>(), governor.tick(nowMs = start + 63_999L))
        assertEquals(listOf(1), governor.tick(nowMs = start + 64_000L))
        assertEquals(listOf(0, 1), governor.levels)
        assertEquals(3_000_000L, governor.cap(1))

        // Another stall resets the 60 s recovery clock.
        assertEquals(listOf(1), governor.noteStall(1, atMs = start + 90_000L))
        assertEquals(listOf(0, 2), governor.levels)
        assertEquals(emptyList<Int>(), governor.tick(nowMs = start + 149_999L))

        // Two consecutive quiet 60 s windows recover back to level 0 (uncapped).
        assertEquals(listOf(1), governor.tick(nowMs = start + 150_000L))
        assertEquals(listOf(0, 1), governor.levels)
        assertEquals(emptyList<Int>(), governor.tick(nowMs = start + 209_999L))
        assertEquals(listOf(1), governor.tick(nowMs = start + 210_000L))
        assertEquals(listOf(0, 0), governor.levels)
        assertEquals(0L, governor.cap(1))
        assertEquals(emptyList<Int>(), governor.tick(nowMs = start + 270_000L))
    }

    @Test fun isolatedStallsNeverLowerAnotherTile() {
        val governor = BandwidthGovernor(tileCount = 20)
        repeat(4) { assertEquals(listOf(2), governor.noteStall(2, atMs = it * 4_000L)) }
        assertEquals(emptyList<Int>(), governor.noteStall(2, atMs = 16_000L))
        assertEquals(600_000L, governor.cap(2))
        assertEquals(1, governor.levels.count { it > 0 })
        assertEquals(listOf(19), governor.noteStall(5, atMs = 20_000L))
        assertEquals(listOf(5), governor.noteStall(5, atMs = 76_000L))
        governor.resize(tileCount = 4)
        governor.resize(tileCount = 20)
        assertEquals(listOf(1), governor.noteStall(1, atMs = 80_000L))
        governor.exempt = 1
        assertEquals(emptyList<Int>(), governor.noteStall(1, atMs = 84_000L))
        assertEquals(0L, governor.cap(1))
    }

    @Test fun mostRecentFocusIsNeverCappedEvenWhenOtherTilesExhaustLadder() {
        val start = 10_000L
        val governor = BandwidthGovernor(tileCount = 2)
        governor.noteFocus(0, atMs = start)

        assertEquals(emptyList<Int>(), governor.noteStall(0, atMs = start))
        assertEquals(listOf(0, 0), governor.levels)
        repeat(4) { step ->
            assertEquals(listOf(1), governor.noteStall(1, atMs = start + step * 4_000L))
        }
        assertEquals(listOf(0, 4), governor.levels)
        assertEquals(emptyList<Int>(), governor.noteStall(0, atMs = start + 16_000L))
        assertEquals(listOf(0, 4), governor.levels)
        assertEquals(0L, governor.cap(0))
        assertEquals(600_000L, governor.cap(1))
    }
}
