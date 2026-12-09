package io.github.rhan1.antenna.player

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sin

class TileTranscriberHelpersTest {
    private fun shortsToBuffer(vararg samples: Short): ByteBuffer {
        val buf = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        for (s in samples) buf.putShort(s)
        buf.flip()
        return buf
    }

    private fun bytesToShorts(bytes: ByteArray): ShortArray {
        val buf = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        return ShortArray(bytes.size / 2) { buf.short }
    }

    @Test
    fun unconfiguredAndUnsupportedEncodingsReturnEmpty() {
        val converter = Pcm16kMonoConverter()
        assertEquals(0, converter.convert(shortsToBuffer(100, 200)).size)

        converter.configure(48_000, 2, 99)
        assertEquals(0, converter.convert(shortsToBuffer(100, 200)).size)
    }

    @Test
    fun passthrough16kMonoPreservesSamplesAndInputPosition() {
        val converter = Pcm16kMonoConverter()
        converter.configure(16_000, 1, Pcm16kMonoConverter.ENCODING_PCM_16BIT)
        val input = shortsToBuffer(0, 1000, -1000, Short.MAX_VALUE, Short.MIN_VALUE)
        val posBefore = input.position()
        val out = converter.convert(input)
        assertEquals(posBefore, input.position())
        assertArrayEquals(
            shortArrayOf(0, 1000, -1000, Short.MAX_VALUE, Short.MIN_VALUE),
            bytesToShorts(out)
        )
    }

    @Test
    fun downmixesStereoToMonoAt16k() {
        val converter = Pcm16kMonoConverter()
        converter.configure(16_000, 2, Pcm16kMonoConverter.ENCODING_PCM_16BIT)
        val input = shortsToBuffer(1000, 3000, -2000, 2000, 4000, 4000)
        val out = bytesToShorts(converter.convert(input))
        assertArrayEquals(shortArrayOf(2000, 0, 4000), out)
    }

    @Test
    fun downsamples48kStereoTo16kMonoAndPreserves440HzTone() {
        val converter = Pcm16kMonoConverter()
        converter.configure(48_000, 2, Pcm16kMonoConverter.ENCODING_PCM_16BIT)
        val totalFrames = 4800 // 100 ms at 48 kHz -> 1600 samples at 16 kHz
        val input = ByteBuffer.allocate(totalFrames * 4).order(ByteOrder.LITTLE_ENDIAN)
        for (i in 0 until totalFrames) {
            val v = (sin(2.0 * PI * 440.0 * i / 48_000.0) * 16_000.0).roundToInt().toShort()
            input.putShort(v)
            input.putShort(v)
        }
        input.flip()

        val out = bytesToShorts(converter.convert(input))
        assertEquals(1600, out.size)
        for (i in 0 until 100) {
            val expected = (sin(2.0 * PI * 440.0 * i / 16_000.0) * 16_000.0).roundToInt()
            assertTrue("sample $i diff too large: actual=${out[i]} expected=$expected", abs(out[i] - expected) <= 2)
        }
    }

    @Test
    fun resamples44100HzAcrossChunksWithoutDrift() {
        val converter = Pcm16kMonoConverter()
        converter.configure(44_100, 1, Pcm16kMonoConverter.ENCODING_PCM_16BIT)
        // Feed 1 second of 44.1 kHz audio in 100 chunks of 441 samples each.
        var totalOutSamples = 0
        for (chunk in 0 until 100) {
            val samples = ShortArray(441) { 12_345 }
            val out = bytesToShorts(converter.convert(shortsToBuffer(*samples)))
            totalOutSamples += out.size
            for (s in out) assertEquals(12_345.toShort(), s)
        }
        // Expect 16,000 samples (within 1 sample due to last-sample carry).
        assertTrue("unexpected totalOutSamples=$totalOutSamples", abs(totalOutSamples - 16_000) <= 1)
    }

    @Test
    fun convertsFloatPcmTo16BitMonoWithClamping() {
        val converter = Pcm16kMonoConverter()
        converter.configure(16_000, 2, Pcm16kMonoConverter.ENCODING_PCM_FLOAT)
        val buf = ByteBuffer.allocate(2 * 2 * 4).order(ByteOrder.LITTLE_ENDIAN)
        buf.putFloat(1.5f).putFloat(1.5f)   // clamps to +1.0 -> 32767
        buf.putFloat(-0.5f).putFloat(0.5f)  // averages to 0.0 -> 0
        buf.flip()

        val out = bytesToShorts(converter.convert(buf))
        assertArrayEquals(shortArrayOf(32_767, 0), out)
    }

    @Test
    fun errorPolicyClassifiesSilenceRecoverableAndFatalErrors() {
        assertEquals(TranscriberErrorAction.SILENCE_RESTART, TranscriberErrorPolicy.classify(TranscriberErrorPolicy.ERROR_NO_MATCH))
        assertEquals(TranscriberErrorAction.SILENCE_RESTART, TranscriberErrorPolicy.classify(TranscriberErrorPolicy.ERROR_SPEECH_TIMEOUT))

        assertEquals(TranscriberErrorAction.RECOVERABLE_RESTART, TranscriberErrorPolicy.classify(TranscriberErrorPolicy.ERROR_AUDIO))
        assertEquals(TranscriberErrorAction.RECOVERABLE_RESTART, TranscriberErrorPolicy.classify(TranscriberErrorPolicy.ERROR_RECOGNIZER_BUSY))
        assertEquals(TranscriberErrorAction.RECOVERABLE_RESTART, TranscriberErrorPolicy.classify(TranscriberErrorPolicy.ERROR_SERVER_DISCONNECTED))
        assertEquals(TranscriberErrorAction.RECOVERABLE_RESTART, TranscriberErrorPolicy.classify(TranscriberErrorPolicy.ERROR_CLIENT))

        assertEquals(TranscriberErrorAction.STOP, TranscriberErrorPolicy.classify(TranscriberErrorPolicy.ERROR_NETWORK))
        assertEquals(TranscriberErrorAction.STOP, TranscriberErrorPolicy.classify(TranscriberErrorPolicy.ERROR_NETWORK_TIMEOUT))
        assertEquals(TranscriberErrorAction.STOP, TranscriberErrorPolicy.classify(TranscriberErrorPolicy.ERROR_LANGUAGE_NOT_SUPPORTED))
        assertEquals(TranscriberErrorAction.STOP, TranscriberErrorPolicy.classify(TranscriberErrorPolicy.ERROR_LANGUAGE_UNAVAILABLE))
        assertEquals(TranscriberErrorAction.STOP, TranscriberErrorPolicy.classify(TranscriberErrorPolicy.ERROR_INSUFFICIENT_PERMISSIONS))
    }

    @Test
    fun languageResolutionUsesSlotLanguageOrDeviceDefault() {
        assertEquals("en-US", TranscriberErrorPolicy.resolveLanguage("en", Locale.FRANCE))
        assertEquals("ar-EG", TranscriberErrorPolicy.resolveLanguage(" ar ", Locale.US))
        assertEquals("en-US", TranscriberErrorPolicy.resolveLanguage("en_US", Locale.FRANCE))
        assertEquals("fr-FR", TranscriberErrorPolicy.resolveLanguage("", Locale.FRANCE))
        assertEquals("en-US", TranscriberErrorPolicy.resolveLanguage(null, Locale.US))
    }

    @Test
    fun picksInstalledModelForTheLanguage() {
        val installed = listOf("de-DE", "en-GB", "en-US", "iw-IL")
        assertEquals("en-US", TranscriberErrorPolicy.pickInstalled("en-US", installed))
        assertEquals("en-GB", TranscriberErrorPolicy.pickInstalled("en-AU", installed))
        assertEquals("iw-IL", TranscriberErrorPolicy.pickInstalled("he-IL", installed))
        assertEquals(null, TranscriberErrorPolicy.pickInstalled("ar-EG", installed))
        assertEquals(null, TranscriberErrorPolicy.pickInstalled("en-US", emptyList()))
        // Every language in the lineup resolves to a tag with a region.
        for (language in io.github.rhan1.antenna.core.BatmanLineup.defaultEntries.map { it.language }.toSet())
            assertEquals(language, true, '-' in TranscriberErrorPolicy.resolveLanguage(language, Locale.US))
    }
}
