package io.github.rhan1.antenna.player

import android.content.Context
import androidx.media3.common.util.ThrowingRunnable
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter

/**
 * A tablet's video decoder can lock up, for every app, when all tiles of the wall empty or close their decoders at the
 * same moment. The tiles therefore take turns; each waits on its own playback thread.
 */
@UnstableApi
internal class DecoderTurns(private val inner: MediaCodecAdapter.Factory, private val turn: Any = sharedTurn) : MediaCodecAdapter.Factory {
    override fun createAdapter(configuration: MediaCodecAdapter.Configuration): MediaCodecAdapter =
        TurnTakingAdapter(inner.createAdapter(configuration), turn)

    private companion object { val sharedTurn = Any() }
}

@UnstableApi
internal class TurnTakingAdapter(private val codec: MediaCodecAdapter, private val turn: Any) : MediaCodecAdapter by codec {
    override fun flush() = synchronized(turn) { codec.flush() }
    override fun release() = synchronized(turn) { codec.release() }

    // Kotlin does not pass on an interface's default methods by itself.
    override fun <E : Exception> useBuffer(runnable: ThrowingRunnable<E>) = codec.useBuffer(runnable)
    override fun registerOnBufferAvailableListener(listener: MediaCodecAdapter.OnBufferAvailableListener): Boolean =
        codec.registerOnBufferAvailableListener(listener)
}

/** For a tile without a sound tap, on a tablet without on-device speech: it takes turns all the same. */
@UnstableApi
internal class TurnTakingRenderers(context: Context) : DefaultRenderersFactory(context) {
    public override fun getCodecAdapterFactory(): MediaCodecAdapter.Factory = DecoderTurns(super.getCodecAdapterFactory())
}
