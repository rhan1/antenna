package io.github.rhan1.antenna.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TilePlaybackCapsTest {
    @Test fun channelResetKeepsTileSizeAndGovernorBitrate() {
        val caps = TilePlaybackCaps()
        caps.setTileSize(480, 270)
        caps.setPeakBitrate(600_000)
        caps.limitDecoder(239)
        caps.resetDecoder()
        assertEquals(480, caps.viewportWidth)
        assertEquals(270, caps.viewportHeight)
        assertEquals(Int.MAX_VALUE, caps.maxHeight)
        assertEquals(600_000, caps.maxBitrate)
        assertFalse(caps.expanded)
    }

    @Test fun decoderFallbackLimitsHeightAndKeepsTheTileSize() {
        val caps = TilePlaybackCaps()
        caps.setTileSize(480, 270)
        caps.limitDecoder(719)
        assertEquals(480, caps.viewportWidth)
        assertEquals(270, caps.viewportHeight)
        assertEquals(719, caps.maxHeight)
        caps.limitDecoder(239)
        assertEquals(239, caps.maxHeight)
        assertEquals(480, caps.viewportWidth)
    }

    @Test fun enlargeAndRestoreReapplySizeAndLatestGovernorCap() {
        val caps = TilePlaybackCaps()
        caps.setTileSize(480, 270)
        caps.setPeakBitrate(1_800_000)
        caps.expand()
        caps.resetDecoder()
        assertTrue(caps.expanded)
        assertEquals(Int.MAX_VALUE, caps.viewportWidth)
        assertEquals(Int.MAX_VALUE, caps.viewportHeight)
        assertEquals(Int.MAX_VALUE, caps.maxHeight)
        assertEquals(Int.MAX_VALUE, caps.maxBitrate)
        caps.setPeakBitrate(1_000_000)
        assertEquals(Int.MAX_VALUE, caps.maxBitrate)
        caps.setTileSize(480, 270)
        assertFalse(caps.expanded)
        assertEquals(480, caps.viewportWidth)
        assertEquals(270, caps.viewportHeight)
        assertEquals(1_000_000, caps.maxBitrate)
    }

    @Test fun unlimitedAndOversizeBitratesDoNotOverflow() {
        val caps = TilePlaybackCaps()
        caps.setPeakBitrate(0)
        assertEquals(Int.MAX_VALUE, caps.maxBitrate)
        caps.setPeakBitrate(Long.MAX_VALUE)
        assertEquals(Int.MAX_VALUE, caps.maxBitrate)
    }
}
