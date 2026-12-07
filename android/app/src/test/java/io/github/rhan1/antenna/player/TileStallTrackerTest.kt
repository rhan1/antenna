package io.github.rhan1.antenna.player

import io.github.rhan1.antenna.core.BandwidthGovernor
import org.junit.Assert.*
import org.junit.Test

class TileStallTrackerTest {
    @Test fun initialBufferingAndReadyWithoutPlaybackAreNotStalls() {
        val tracker = TileStallTracker()
        assertFalse(tracker.onBuffering(true))
        tracker.onPlayingChanged(false)
        assertFalse(tracker.onBuffering(true))
    }

    @Test fun bufferingReportsOnceUntilActualPlaybackResumes() {
        val tracker = TileStallTracker()
        tracker.onPlayingChanged(true)
        tracker.onPlayingChanged(false)
        assertTrue(tracker.onBuffering(true))
        assertFalse(tracker.onBuffering(true))
        tracker.onPlayingChanged(false)
        assertFalse(tracker.onBuffering(true))
        tracker.onPlayingChanged(true)
        assertTrue(tracker.onBuffering(true))
    }

    @Test fun pauseStopAndNewStreamsDoNotReportStalls() {
        val tracker = TileStallTracker()
        tracker.onPlayingChanged(true)
        tracker.onPlayingChanged(false)
        assertFalse(tracker.onBuffering(false))
        assertFalse(tracker.onBuffering(true))
        tracker.onPlayingChanged(true)
        tracker.reset()
        assertFalse(tracker.onBuffering(true))
    }

    @Test fun governorTickReturnsTheCapsToApplyAfterSixtySeconds() {
        val tracker = TileStallTracker()
        val governor = BandwidthGovernor(2)
        val caps = LongArray(2)
        tracker.onPlayingChanged(true)
        assertTrue(tracker.onBuffering(true))
        governor.noteStall(0, 1_000).forEach { caps[it] = governor.cap(it) }
        assertEquals(3_000_000L, caps[1])
        assertTrue(governor.tick(60_999).isEmpty())
        assertEquals(3_000_000L, caps[1])
        val recovered = governor.tick(61_000)
        assertEquals(listOf(1), recovered)
        recovered.forEach { caps[it] = governor.cap(it) }
        assertEquals(0L, caps[1])
    }
}
