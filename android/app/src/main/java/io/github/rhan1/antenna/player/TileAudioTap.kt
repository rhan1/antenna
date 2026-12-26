package io.github.rhan1.antenna.player

import android.content.Context
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.audio.TeeAudioProcessor
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter
import java.nio.ByteBuffer
import java.util.concurrent.ArrayBlockingQueue

/**
 * Media3 audio tap inserted into a tile player's [DefaultAudioSink] via [TeeAudioProcessor].
 * Because AudioProcessors run before AudioTrack volume attenuation, the tap still receives
 * decoded 16-bit PCM even when the tile player's volume is 0.
 *
 * Audio is downmixed to mono and resampled to 16 kHz 16-bit little-endian PCM before being
 * offered into a bounded queue so ExoPlayer's playback thread is never blocked by pipe I/O.
 */
@OptIn(UnstableApi::class)
class TileAudioTap : TeeAudioProcessor.AudioBufferSink {
    private val converter = Pcm16kMonoConverter()

    @Volatile
    private var sinkQueue: ArrayBlockingQueue<ByteArray>? = null

    internal fun renderersFactory(context: Context): DefaultRenderersFactory =
        object : DefaultRenderersFactory(context) {
            override fun getCodecAdapterFactory(): MediaCodecAdapter.Factory = DecoderTurns(super.getCodecAdapterFactory())

            override fun buildAudioSink(
                context: Context,
                enableFloatOutput: Boolean,
                enableAudioTrackPlaybackParams: Boolean,
            ): AudioSink =
                DefaultAudioSink.Builder(context)
                    .setEnableFloatOutput(enableFloatOutput)
                    .setEnableAudioOutputPlaybackParameters(enableAudioTrackPlaybackParams)
                    .setAudioProcessors(arrayOf(TeeAudioProcessor(this@TileAudioTap)))
                    .build()
        }

    internal fun attach(queue: ArrayBlockingQueue<ByteArray>) {
        converter.resetPhase()
        sinkQueue = queue
    }

    internal fun detach(queue: ArrayBlockingQueue<ByteArray>) {
        if (sinkQueue === queue) sinkQueue = null
    }

    override fun flush(sampleRateHz: Int, channelCount: Int, encoding: Int) {
        converter.configure(sampleRateHz, channelCount, encoding)
    }

    override fun handleBuffer(buffer: ByteBuffer) {
        val queue = sinkQueue ?: return
        val pcm = converter.convert(buffer)
        if (pcm.isEmpty()) return
        if (!queue.offer(pcm)) {
            // Drop oldest buffered chunk rather than stalling ExoPlayer's audio thread.
            queue.poll()
            queue.offer(pcm)
        }
    }
}
