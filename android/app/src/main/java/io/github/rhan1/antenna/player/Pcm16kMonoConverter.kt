package io.github.rhan1.antenna.player

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * Converts decoded interleaved PCM frames into 16 kHz mono 16-bit signed little-endian PCM
 * suitable for Android's on-device SpeechRecognizer audio source pipe.
 */
internal class Pcm16kMonoConverter {
    companion object {
        const val TARGET_SAMPLE_RATE = 16_000
        const val TARGET_CHANNEL_COUNT = 1

        // Matches android.media.AudioFormat / androidx.media3.common.C encoding constants.
        const val ENCODING_PCM_16BIT = 2
        const val ENCODING_PCM_FLOAT = 4
    }

    private var sampleRateHz = 0
    private var channelCount = 0
    private var encoding = 0
    private var phase = 0.0
    private var prevSample = 0f

    @Synchronized
    fun configure(sampleRateHz: Int, channelCount: Int, encoding: Int) {
        this.sampleRateHz = sampleRateHz
        this.channelCount = channelCount
        this.encoding = encoding
        this.phase = 0.0
        this.prevSample = 0f
    }

    @Synchronized
    fun resetPhase() {
        phase = 0.0
        prevSample = 0f
    }

    /**
     * Converts [buffer] without mutating its position or byte order.
     * Returns an empty array if the stream format is not yet configured or unsupported.
     */
    @Synchronized
    fun convert(buffer: ByteBuffer): ByteArray {
        val sr = sampleRateHz
        val ch = channelCount
        val enc = encoding
        if (sr <= 0 || ch <= 0) return ByteArray(0)
        val bytesPerSample = when (enc) {
            ENCODING_PCM_16BIT -> 2
            ENCODING_PCM_FLOAT -> 4
            else -> return ByteArray(0)
        }
        val view = buffer.duplicate().order(ByteOrder.LITTLE_ENDIAN)
        val remaining = view.remaining()
        val frameBytes = bytesPerSample * ch
        val frameCount = remaining / frameBytes
        if (frameCount <= 0) return ByteArray(0)

        // Fast path: already 16 kHz mono 16-bit little-endian PCM.
        if (sr == TARGET_SAMPLE_RATE && ch == TARGET_CHANNEL_COUNT && enc == ENCODING_PCM_16BIT) {
            val out = ByteArray(frameCount * 2)
            view.get(out)
            return out
        }

        // Step 1: downmix interleaved channels to mono float samples in [-32768, 32767].
        val mono = FloatArray(frameCount)
        val invCh = 1f / ch
        if (enc == ENCODING_PCM_16BIT) {
            for (i in 0 until frameCount) {
                var sum = 0f
                for (c in 0 until ch) sum += view.short.toFloat()
                mono[i] = sum * invCh
            }
        } else {
            for (i in 0 until frameCount) {
                var sum = 0f
                for (c in 0 until ch) sum += view.float.coerceIn(-1f, 1f)
                mono[i] = sum * invCh * 32767f
            }
        }

        // Step 2: if sample rate already matches 16 kHz, serialize directly.
        if (sr == TARGET_SAMPLE_RATE) {
            val out = ByteArray(frameCount * 2)
            for (i in 0 until frameCount) writeSampleLe(out, i * 2, mono[i])
            prevSample = mono[frameCount - 1]
            phase = 0.0
            return out
        }

        // Step 3: streaming linear resampling to 16 kHz carrying fractional phase across buffers.
        val step = sr.toDouble() / TARGET_SAMPLE_RATE.toDouble()
        val maxSamples = ((frameCount - phase) / step).toInt().coerceAtLeast(0) + 2
        val scratch = ByteArray(maxSamples * 2)
        var outCount = 0
        var p = phase
        val limit = (frameCount - 1).toDouble()
        while (p < limit) {
            val idx = floor(p).toInt()
            val frac = (p - idx).toFloat()
            val s0 = if (idx < 0) prevSample else mono[idx]
            val s1 = mono[idx + 1]
            val interpolated = s0 + frac * (s1 - s0)
            writeSampleLe(scratch, outCount * 2, interpolated)
            outCount++
            p += step
        }
        prevSample = mono[frameCount - 1]
        phase = p - frameCount

        val outBytes = outCount * 2
        return if (outBytes == scratch.size) scratch else scratch.copyOf(outBytes)
    }

    private fun writeSampleLe(dst: ByteArray, offset: Int, sample: Float) {
        val clamped = sample.roundToInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
        dst[offset] = (clamped and 0xFF).toByte()
        dst[offset + 1] = ((clamped ushr 8) and 0xFF).toByte()
    }
}
