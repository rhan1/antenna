// Decision: elapsed playback time is measured with a monotonic clock while Media3 reports isPlaying.
package io.github.rhan1.antenna.player

import android.content.Context
import android.os.SystemClock
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import io.github.rhan1.antenna.AntennaLog
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamAvailability
import io.github.rhan1.antenna.routing.ProxyConfig
import io.github.rhan1.antenna.routing.Route
import io.github.rhan1.antenna.routing.StreamRouter
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit

sealed interface PlaybackStatus {
    data object Idle : PlaybackStatus
    data object Loading : PlaybackStatus
    data class Connecting(val countryName: String) : PlaybackStatus
    data object Playing : PlaybackStatus
    data class Unavailable(val message: String) : PlaybackStatus
}

data class PlayerState(val channel: Channel? = null, val status: PlaybackStatus = PlaybackStatus.Idle, val height: Int? = null, val codec: String? = null, val muted: Boolean = false, val routedVia: String? = null, val isPlaying: Boolean = false)

@androidx.annotation.OptIn(UnstableApi::class)
class AntennaPlayer(context: Context, private val router: StreamRouter, private val availability: (Channel) -> List<StreamAvailability>, private val onPlaybackResult: (channelId: String, succeeded: Boolean, httpStatus: Int?) -> Unit, private val scope: CoroutineScope, private val tile: Boolean = false, val audioTap: TileAudioTap? = null) {
    private val selector = DefaultTrackSelector(context)
    private val engine = ExoPlayer.Builder(context, (if (tile && audioTap != null) audioTap.renderersFactory(context) else DefaultRenderersFactory(context)).setEnableDecoderFallback(true)).setTrackSelector(selector).build()
    val exoPlayer: Player = engine
    private val mutableState = MutableStateFlow(PlayerState())
    val state: StateFlow<PlayerState> = mutableState.asStateFlow()
    private val directClient = OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS).build()
    private var index = 0
    private var routedAttempts = 0
    private var country: String? = null
    private var proxy: ProxyConfig? = null
    private var directStatus: Int? = null
    private var reportedPlaying = false
    private var routeLogged = false
    private var routeJob: Job? = null
    private var logJob: Job? = null
    private var generation = 0
    private var elapsedMs = 0L
    private var playingSince: Long? = null
    private var capHeight: Int? = null
    var onStall: (() -> Unit)? = null
    private var tileWidth = 0
    private var tileHeight = 0
    private var peakBitrate = 0L
    private var captions = false

    init {
        resetQuality()
        engine.setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(), !tile)
        if (tile) setMuted(true)
        engine.addListener(object : Player.Listener {
            override fun onIsPlayingChanged(isPlaying: Boolean) {
                updateClock(isPlaying)
                mutableState.value = state.value.copy(isPlaying = isPlaying)
            }
            override fun onPlaybackStateChanged(playbackState: Int) {
                if (tile && playbackState == Player.STATE_BUFFERING && state.value.status == PlaybackStatus.Playing) onStall?.invoke()
                if (playbackState == Player.STATE_READY) {
                    val channel = state.value.channel ?: return
                    val format = engine.videoFormat
                    mutableState.value = state.value.copy(status = PlaybackStatus.Playing, height = format?.height?.takeIf { it > 0 }, codec = format?.sampleMimeType, routedVia = country)
                    if (country != null && proxy != null && !routeLogged) {
                        AntennaLog.route(country!!, proxy!!.host, directStatus)
                        routeLogged = true
                    }
                    if (!reportedPlaying) { reportedPlaying = true; onPlaybackResult(channel.id, true, null) }
                }
            }
            override fun onPlayerError(error: PlaybackException) { handleError(error) }
            override fun onVideoSizeChanged(videoSize: androidx.media3.common.VideoSize) { updateFormat() }
        })
    }

    fun play(channel: Channel) {
        generation++
        routeJob?.cancel(); logJob?.cancel(); engine.stop(); updateClock(false)
        elapsedMs = 0; index = 0; routedAttempts = 0; country = null; proxy = null; directStatus = null; reportedPlaying = false; routeLogged = false
        resetQuality()
        mutableState.value = PlayerState(channel = channel, status = PlaybackStatus.Loading, muted = state.value.muted)
        logJob = scope.launch {
            while (true) {
                delay(5000)
                if (state.value.status == PlaybackStatus.Playing) {
                    updateFormat()
                    AntennaLog.play(channel.id, state.value.height, state.value.codec, elapsedNow() / 1000)
                }
            }
        }
        if (channel.streams.isEmpty()) { unavailable(PlaybackPolicy.STREAM, null); return }
        applyAction(PlaybackPolicy.decide(router.decide(channel, availability(channel), null).route, null, FailureKind.NONE, index, channel.streams.size, 0))
    }

    private fun resetQuality() {
        capHeight = null
        selector.setParameters(selector.buildUponParameters().setForceHighestSupportedBitrate(!tile).clearViewportSizeConstraints().clearVideoSizeConstraints().setExceedVideoConstraintsIfNecessary(true).setTrackTypeDisabled(C.TRACK_TYPE_TEXT, !captions))
        if (tile && tileWidth > 0 && tileHeight > 0) setTileCap(tileWidth, tileHeight)
        if (tile) setPeakBitrate(peakBitrate)
    }
    fun setTileCap(widthPx: Int, heightPx: Int) {
        tileWidth = widthPx; tileHeight = heightPx
        selector.setParameters(selector.buildUponParameters().setForceHighestSupportedBitrate(false)
            .setMaxVideoSize(widthPx, heightPx).setViewportSize(widthPx, heightPx, true).setExceedVideoConstraintsIfNecessary(true))
    }
    fun setPeakBitrate(bps: Long) {
        peakBitrate = bps
        selector.setParameters(selector.buildUponParameters().setMaxVideoBitrate(if (bps <= 0) Int.MAX_VALUE else bps.coerceAtMost(Int.MAX_VALUE.toLong()).toInt()))
    }
    fun clearCaps() {
        selector.setParameters(selector.buildUponParameters().clearVideoSizeConstraints().clearViewportSizeConstraints()
            .setMaxVideoBitrate(Int.MAX_VALUE).setForceHighestSupportedBitrate(true))
    }
    fun setCaptions(on: Boolean) {
        captions = on
        selector.setParameters(selector.buildUponParameters().setTrackTypeDisabled(C.TRACK_TYPE_TEXT, !on)
            .setPreferredTextLanguage(null).setSelectUndeterminedTextLanguage(on))
    }
    private fun startStream(client: OkHttpClient) {
        val channel = state.value.channel ?: return
        val source = channel.streams.getOrNull(index) ?: return
        val factory = OkHttpDataSource.Factory(client).setDefaultRequestProperties(source.httpHeaders)
        engine.setMediaSource(DefaultMediaSourceFactory(factory).createMediaSource(MediaItem.fromUri(source.url)))
        engine.prepare()
        engine.playWhenReady = true
    }
    private fun route(cc: String) {
        country = cc; proxy = null; routedAttempts++
        mutableState.value = state.value.copy(status = PlaybackStatus.Connecting(countryDisplayName(cc)), routedVia = null)
        val requestGeneration = generation
        routeJob?.cancel()
        routeJob = scope.launch {
            val found = try { withContext(Dispatchers.IO) { router.proxyFor(cc) } } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { null }
            if (requestGeneration != generation) return@launch
            if (found == null) { unavailable(PlaybackPolicy.REGION, directStatus); return@launch }
            proxy = found
            try { startStream(router.httpClientFor(found)) } catch (_: Exception) { routedFailure() }
        }
    }
    private fun routedFailure() {
        val cc = country ?: return
        router.invalidate(cc)
        val channel = state.value.channel ?: return
        applyAction(PlaybackPolicy.decide(Route.Direct, directStatus, FailureKind.ROUTED, index, channel.streams.size, routedAttempts))
    }
    private fun handleError(error: PlaybackException) {
        val channel = state.value.channel ?: return
        val height = engine.videoFormat?.height?.takeIf { it > 1 }
        val decoderFailure = error.errorCode in setOf(PlaybackException.ERROR_CODE_DECODER_INIT_FAILED, PlaybackException.ERROR_CODE_DECODING_FAILED, PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES, PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED)
        if (decoderFailure && height != null && (capHeight == null || height <= capHeight!!)) {
            capHeight = height - 1
            AntennaLog.event("rendition fallback from=$height reason=${error.errorCodeName}")
            selector.setParameters(selector.buildUponParameters().setMaxVideoSize(Int.MAX_VALUE, height - 1))
            engine.prepare(); engine.playWhenReady = true
            return
        }
        if (country != null) { routedFailure(); return }
        val status = generateSequence(error as Throwable?) { it.cause }.filterIsInstance<HttpDataSource.InvalidResponseCodeException>().firstOrNull()?.responseCode
        if (status in setOf(401, 403, 451)) directStatus = status
        val decision = if (status in setOf(401, 403, 451)) router.decide(channel, availability(channel), status).route else Route.Direct
        applyAction(PlaybackPolicy.decide(decision, status, if (status != null) FailureKind.HTTP else FailureKind.OTHER, index, channel.streams.size, routedAttempts), status)
    }
    private fun applyAction(action: PlaybackAction, status: Int? = directStatus) {
        when (action) {
            is PlaybackAction.PlayDirect -> { index = action.index; country = null; mutableState.value = state.value.copy(status = PlaybackStatus.Loading, routedVia = null); startStream(directClient) }
            is PlaybackAction.RouteThrough -> route(action.country)
            PlaybackAction.NextStream -> { index++; mutableState.value = state.value.copy(status = PlaybackStatus.Loading); startStream(directClient) }
            PlaybackAction.RetryRouted -> route(country ?: return)
            is PlaybackAction.Unavailable -> unavailable(action.message, status)
        }
    }
    private fun unavailable(message: String, status: Int?) {
        engine.stop(); updateClock(false)
        mutableState.value = state.value.copy(status = PlaybackStatus.Unavailable(message), routedVia = null)
        state.value.channel?.let { onPlaybackResult(it.id, false, status) }
    }
    private fun updateFormat() { val f = engine.videoFormat; mutableState.value = state.value.copy(height = f?.height?.takeIf { it > 0 }, codec = f?.sampleMimeType) }
    private fun updateClock(playing: Boolean) { val now = SystemClock.elapsedRealtime(); playingSince?.let { elapsedMs += now - it }; playingSince = if (playing) now else null }
    private fun elapsedNow(): Long = elapsedMs + (playingSince?.let { SystemClock.elapsedRealtime() - it } ?: 0)
    fun setMuted(muted: Boolean) { engine.volume = if (muted) 0f else 1f; mutableState.value = state.value.copy(muted = muted) }
    fun stop() { generation++; routeJob?.cancel(); logJob?.cancel(); engine.stop(); updateClock(false); mutableState.value = PlayerState(muted = state.value.muted) }
    fun release() { stop(); engine.release() }
}
