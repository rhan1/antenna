package io.github.rhan1.antenna.core

import io.github.rhan1.antenna.core.BatmanTileWatchdog.Decision.Replace
import io.github.rhan1.antenna.core.BatmanTileWatchdog.Decision.Wait
import org.junit.Assert.assertEquals
import org.junit.Test

class BatmanTileWatchdogTest {
    @Test fun firstStartWaitsThirtySeconds() {
        assertEquals(Wait, BatmanTileWatchdog.decide(false, false, false, 0))
        assertEquals(Wait, BatmanTileWatchdog.decide(false, false, false, 20_000))
        assertEquals(Wait, BatmanTileWatchdog.decide(false, false, false, 29_999))
        assertEquals(Replace, BatmanTileWatchdog.decide(false, false, false, 30_000))
        assertEquals(Replace, BatmanTileWatchdog.decide(false, false, false, 31_000))
    }

    @Test fun previouslyPlayingTileHasTwentySecondStallLimit() {
        assertEquals(Wait, BatmanTileWatchdog.decide(true, false, false, 0))
        assertEquals(Wait, BatmanTileWatchdog.decide(true, false, false, 19_999))
        assertEquals(Replace, BatmanTileWatchdog.decide(true, false, false, 20_000))
        assertEquals(Replace, BatmanTileWatchdog.decide(true, false, false, 30_000))
    }

    @Test fun actualPlaybackAlwaysWaitsEvenAfterTheDeadline() {
        assertEquals(Wait, BatmanTileWatchdog.decide(false, true, false, 60_000))
        assertEquals(Wait, BatmanTileWatchdog.decide(true, true, false, 60_000))
    }

    @Test fun unavailableReplacesImmediatelyBeforeOrAfterFirstPlayback() {
        assertEquals(Replace, BatmanTileWatchdog.decide(false, false, true, 0))
        assertEquals(Replace, BatmanTileWatchdog.decide(true, false, true, 0))
        assertEquals(Replace, BatmanTileWatchdog.decide(true, true, true, 0))
    }
}
