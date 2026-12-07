package io.github.rhan1.antenna.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BatmanCaptionPolicyTest {
    @Test
    fun trueWhenAllConditionsMetAtAndAfterGrace() {
        assertTrue(
            BatmanCaptionPolicy.shouldTranscribe(
                captionsOn = true,
                audibleIndex = 3,
                tileIndex = 3,
                hasBroadcastCaptions = false,
                msSinceCaptionsEnabled = BatmanCaptionPolicy.BROADCAST_GRACE_MS,
                onDeviceAvailable = true,
            )
        )
        assertTrue(
            BatmanCaptionPolicy.shouldTranscribe(
                captionsOn = true,
                audibleIndex = 0,
                tileIndex = 0,
                hasBroadcastCaptions = false,
                msSinceCaptionsEnabled = 15_000L,
                onDeviceAvailable = true,
            )
        )
    }

    @Test
    fun falseWhenCaptionsOff() {
        assertFalse(
            BatmanCaptionPolicy.shouldTranscribe(
                captionsOn = false,
                audibleIndex = 0,
                tileIndex = 0,
                hasBroadcastCaptions = false,
                msSinceCaptionsEnabled = 10_000L,
                onDeviceAvailable = true,
            )
        )
    }

    @Test
    fun falseWhenNoAudibleTile() {
        assertFalse(
            BatmanCaptionPolicy.shouldTranscribe(
                captionsOn = true,
                audibleIndex = null,
                tileIndex = 0,
                hasBroadcastCaptions = false,
                msSinceCaptionsEnabled = 10_000L,
                onDeviceAvailable = true,
            )
        )
    }

    @Test
    fun falseWhenDifferentTileIsAudible() {
        assertFalse(
            BatmanCaptionPolicy.shouldTranscribe(
                captionsOn = true,
                audibleIndex = 2,
                tileIndex = 1,
                hasBroadcastCaptions = false,
                msSinceCaptionsEnabled = 10_000L,
                onDeviceAvailable = true,
            )
        )
    }

    @Test
    fun falseWhenTileIndexNegative() {
        assertFalse(
            BatmanCaptionPolicy.shouldTranscribe(
                captionsOn = true,
                audibleIndex = -1,
                tileIndex = -1,
                hasBroadcastCaptions = false,
                msSinceCaptionsEnabled = 10_000L,
                onDeviceAvailable = true,
            )
        )
    }

    @Test
    fun falseWhenBroadcastCaptionsPresent() {
        assertFalse(
            BatmanCaptionPolicy.shouldTranscribe(
                captionsOn = true,
                audibleIndex = 1,
                tileIndex = 1,
                hasBroadcastCaptions = true,
                msSinceCaptionsEnabled = 10_000L,
                onDeviceAvailable = true,
            )
        )
    }

    @Test
    fun falseDuringGracePeriod() {
        for (elapsed in listOf(-100L, 0L, 4_000L, 7_999L)) {
            assertFalse(
                "expected false at elapsed=$elapsed",
                BatmanCaptionPolicy.shouldTranscribe(
                    captionsOn = true,
                    audibleIndex = 0,
                    tileIndex = 0,
                    hasBroadcastCaptions = false,
                    msSinceCaptionsEnabled = elapsed,
                    onDeviceAvailable = true,
                )
            )
        }
    }

    @Test
    fun falseWhenOnDeviceUnavailable() {
        assertFalse(
            BatmanCaptionPolicy.shouldTranscribe(
                captionsOn = true,
                audibleIndex = 0,
                tileIndex = 0,
                hasBroadcastCaptions = false,
                msSinceCaptionsEnabled = 10_000L,
                onDeviceAvailable = false,
            )
        )
    }

    @Test
    fun remainingGraceMsClampsAtZero() {
        assertEquals(8_000L, BatmanCaptionPolicy.remainingGraceMs(0L))
        assertEquals(2_500L, BatmanCaptionPolicy.remainingGraceMs(5_500L))
        assertEquals(0L, BatmanCaptionPolicy.remainingGraceMs(8_000L))
        assertEquals(0L, BatmanCaptionPolicy.remainingGraceMs(12_000L))
    }

    @Test
    fun captionRollingBufferKeepsLatestWindowCleanly() {
        val buffer = CaptionRollingBuffer(maxChars = 30, maxSegments = 2)
        assertEquals("Good evening", buffer.onPartial("  Good   evening "))
        assertEquals("Good evening from London.", buffer.onFinal("Good evening from London."))
        assertEquals(
            "from London. Markets rally",
            buffer.onPartial("Markets rally")
        )
        assertEquals(
            "rally across Europe today.",
            buffer.onFinal("Markets rally across Europe today.")
        )
        buffer.clear()
        assertEquals("Fresh", buffer.onPartial("Fresh"))
    }
}
