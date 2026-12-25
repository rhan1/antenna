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
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import io.github.rhan1.antenna.AntennaLog
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamAvailability
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.routing.ProxyConfig
import io.github.rhan1.antenna.routing.Route
import io.github.rhan1.antenna.routing.StreamRouter
import kotlinx.coroutines.CoroutineDispatcher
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

data class PlayerState(val channel: Channel? = null, val status: PlaybackStatus = PlaybackStatus.Idle, val height: Int? = null, val codec: String? = null, val muted: Boolean = false, val routedVia: String? = null, val isPlaying: Boolean = false,
    /** Another app has the sound (a video, a call): Antenna waits and never takes it back by itself. */
    val pausedByOther: Boolean = false)

/** What a unit test replaces: the library engine, its media source, the clock and the thread for proxy lookups. */
@androidx.annotation.OptIn(UnstableApi::class)
class PlayerParts(
    val engine: ((DefaultTrackSelector) -> ExoPlayer)? = null,
    val source: (OkHttpClient, StreamSource) -> MediaSource = { client, stream ->
        val factory = OkHttpDataSource.Factory(client).setDefaultRequestProperties(stream.httpHeaders)
        DefaultMediaSourceFactory(factory).createMediaSource(MediaItem.fromUri(stream.url))
    },
    val now: () -> Long = SystemClock::elapsedRealtime,
    val io: CoroutineDispatcher = Dispatchers.IO,
)

@androidx.annotation.OptIn(UnstableApi::class)
class AntennaPlayer(
    context: Context,
    private val router: StreamRouter,
    private val availability: (Channel) -> List<StreamAvailability>,
    /** A success with a status: the picture came through another country, the channel itself is blocked here. */
    private val onPlaybackResult: (channelId: String, succeeded: Boolean, httpStatus: Int?) -> Unit,
    private val scope: CoroutineScope,
    private val tile: Boolean = false,
    private val directClient: OkHttpClient = newDirectPlaybackClient(),
    val audioTap: TileAudioTap? = null,
    private val parts: PlayerParts = PlayerParts(),
) {
    private val selector = DefaultTrackSelector(context)
    private val engine = parts.engine?.invoke(selector) ?: ExoPlayer.Builder(context, (if (tile && audioTap != null) audioTap.renderersFactory(context) else DefaultRenderersFactory(context)).setEnableDecoderFallback(true))
        .setTrackSelector(selector)
        .apply {
            if (tile) setLoadControl(DefaultLoadControl.Builder()
                .setBufferDurationsMs(4_000, 12_000, 1_500, 3_000)
                .build())
        }.build()
    val exoPlayer: Player = engine
    private val mutableState = MutableStateFlow(PlayerState())
    val state: StateFlow<PlayerState> = mutableState.asStateFlow()
    private var index = 0
    /** The last address tried from here, and the refused ones that may still go through another country. */
    private var lastDirect = 0
    private val refused = ArrayDeque<Int>()
    private var routedAttempts = 0
    private var retries = 0
    /** The current address has shown a picture from here. */
    private var played = false
    /** An address failed without any answer from its server: no proof against the channel. */
    private var unanswered = false
    private var retryJob: Job? = null
    private var goodPlayJob: Job? = null
    private var startTimer: Job? = null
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
    /** The line stalled at full quality: the picture may adapt until the owner picks or reloads. */
    private var softened = false
    var onStall: (() -> Unit)? = null
    private val tileCaps = TilePlaybackCaps()
    private val stallTracker = TileStallTracker()
    private var captions = false
    private var released = false

    init {
        resetQuality()
        setMuted(tile)
        engine.addListener(object : Player.Listener {
            override fun onIsPlayingChanged(isPlaying: Boolean) {
                updateClock(isPlaying)
                stallTracker.onPlayingChanged(isPlaying)
                goodPlayJob?.cancel()
                goodPlayJob = if (isPlaying) scope.launch { delay(PlaybackPolicy.GOOD_PLAY); retries = 0; routedAttempts = minOf(routedAttempts, 1) } else null
                mutableState.value = state.value.copy(isPlaying = isPlaying)
            }
            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                // Headphones gone: the library has paused; go on without sound, never through the speaker.
                if (!playWhenReady && reason == Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_BECOMING_NOISY) { setMuted(true); engine.playWhenReady = true }
                else mutableState.value = state.value.copy(pausedByOther = !playWhenReady && reason == Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS)
            }
            override fun onPlaybackSuppressionReasonChanged(playbackSuppressionReason: Int) {
                mutableState.value = state.value.copy(pausedByOther = playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS)
            }
            override fun onPlaybackStateChanged(playbackState: Int) {
                if (playbackState == Player.STATE_BUFFERING && stallTracker.onBuffering(engine.playWhenReady)) {
                    if (tile) onStall?.invoke() else soften()
                }
                if (playbackState == Player.STATE_READY) {
                    val channel = state.value.channel ?: return
                    startTimer?.cancel(); startTimer = null
                    if (country == null) played = true
                    val format = engine.videoFormat
                    mutableState.value = state.value.copy(status = PlaybackStatus.Playing, height = format?.height?.takeIf { it > 0 }, codec = format?.sampleMimeType, routedVia = country)
                    if (country != null && proxy != null && !routeLogged) {
                        AntennaLog.route(country!!, proxy!!.host, directStatus)
                        routeLogged = true
                    }
                    if (!reportedPlaying) { reportedPlaying = true; if (!tile) onPlaybackResult(channel.id, true, if (country != null) directStatus ?: 403 else null) }
                }
            }
            override fun onPlayerError(error: PlaybackException) { handleError(error) }
            override fun onVideoSizeChanged(videoSize: androidx.media3.common.VideoSize) { updateFormat() }
        })
    }

    /** [automatic]: the app starts the same channel again by itself, so a softened picture stays soft. */
    fun play(channel: Channel, automatic: Boolean = false) {
        if (released) return
        if (!automatic) softened = false
        generation++
        stallTracker.reset()
        routeJob?.cancel(); retryJob?.cancel(); startTimer?.cancel(); startTimer = null; logJob?.cancel(); engine.stop(); updateClock(false)
        elapsedMs = 0; index = 0; lastDirect = 0; refused.clear(); retries = 0; played = false; unanswered = false; routedAttempts = 0; country = null; proxy = null; directStatus = null; reportedPlaying = false; routeLogged = false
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

    /** Starts [channel] again because the owner asked for it: not on the same region server. */
    fun reload(channel: Channel) {
        if (released) return
        if (proxy != null && state.value.channel?.id == channel.id) country?.let(router::invalidate)
        play(channel)
    }

    private fun resetQuality() {
        capHeight = null
        tileCaps.resetDecoder()
        selector.setParameters(selector.buildUponParameters().setForceHighestSupportedBitrate(!tile && !softened).clearViewportSizeConstraints().clearVideoSizeConstraints().setExceedVideoConstraintsIfNecessary(true).setTrackTypeDisabled(C.TRACK_TYPE_TEXT, !captions))
        applyTileCaps()
    }
    private fun soften() {
        if (softened) return
        softened = true
        AntennaLog.event("quality adapts after a stall")
        selector.setParameters(selector.buildUponParameters().setForceHighestSupportedBitrate(false))
    }
    private fun applyTileCaps() {
        if (!tile) return
        // Decision: keep the existing fallback for feeds without a smaller rendition, matching the Mac preferred limits.
        selector.setParameters(selector.buildUponParameters()
            .setForceHighestSupportedBitrate(tileCaps.expanded)
            .setMaxVideoSize(Int.MAX_VALUE, tileCaps.maxHeight)
            .setViewportSize(tileCaps.viewportWidth, tileCaps.viewportHeight, false)
            .setMaxVideoBitrate(tileCaps.maxBitrate)
            .setExceedVideoConstraintsIfNecessary(true))
    }
    fun setTileCap(widthPx: Int, heightPx: Int) {
        if (released) return
        tileCaps.setTileSize(widthPx, heightPx)
        if (tile) { applyTileCaps(); return }
        selector.setParameters(selector.buildUponParameters().setForceHighestSupportedBitrate(false)
            .setMaxVideoSize(widthPx, heightPx).setViewportSize(widthPx, heightPx, true).setExceedVideoConstraintsIfNecessary(true))
    }
    fun setPeakBitrate(bps: Long) {
        if (released) return
        tileCaps.setPeakBitrate(bps)
        if (tile) { applyTileCaps(); return }
        selector.setParameters(selector.buildUponParameters().setMaxVideoBitrate(if (bps <= 0) Int.MAX_VALUE else bps.coerceAtMost(Int.MAX_VALUE.toLong()).toInt()))
    }
    fun clearCaps() {
        if (released) return
        if (tile) { tileCaps.expand(); applyTileCaps(); return }
        selector.setParameters(selector.buildUponParameters().clearVideoSizeConstraints().clearViewportSizeConstraints()
            .setMaxVideoBitrate(Int.MAX_VALUE).setForceHighestSupportedBitrate(true))
    }
    fun setCaptions(on: Boolean) {
        if (released) return
        captions = on
        selector.setParameters(selector.buildUponParameters().setTrackTypeDisabled(C.TRACK_TYPE_TEXT, !on)
            .setPreferredTextLanguage(null).setSelectUndeterminedTextLanguage(on))
        applyTileCaps()
    }
    private fun startStream(client: OkHttpClient) {
        val channel = state.value.channel ?: return
        val source = channel.streams.getOrNull(index) ?: return
        stallTracker.reset()
        engine.setMediaSource(parts.source(client, source))
        engine.prepare()
        engine.playWhenReady = true
    }
    /** Every address, and every try through another country, gets this long to show a picture. */
    private fun armStartTimer() {
        startTimer?.cancel()
        startTimer = scope.launch { delay(PlaybackPolicy.START_TIMEOUT); startTimer = null; silent() }
    }
    private fun silent() {
        val channel = state.value.channel ?: return
        if (state.value.pausedByOther) return
        unanswered = true
        routeJob?.cancel(); retryJob?.cancel(); engine.stop()
        if (country != null) { routedFailure(); return }
        applyAction(PlaybackPolicy.decide(routeForRefused(channel), null, FailureKind.SILENT, lastDirect, channel.streams.size, routedAttempts, refused.isNotEmpty()))
    }
    private fun route(cc: String) {
        armStartTimer()
        country = cc; proxy = null; routedAttempts++
        mutableState.value = state.value.copy(status = PlaybackStatus.Connecting(countryDisplayName(cc)), routedVia = if (tile) cc else null)
        val requestGeneration = generation
        routeJob?.cancel()
        routeJob = scope.launch {
            var mayPass = false
            val found = try { withContext(parts.io) { router.proxyFor(cc) } } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { mayPass = e is java.io.IOException; null }
            if (requestGeneration != generation) return@launch
            if (mayPass) { delay(PlaybackPolicy.RETRY_DELAY); nextAfterRoute(); return@launch }
            if (found == null) { refused.clear(); routedAttempts = 2; nextAfterRoute(); return@launch }
            proxy = found
            try { startStream(router.httpClientFor(found)) } catch (_: Exception) { routedFailure() }
        }
    }
    private fun routedFailure() {
        val cc = country ?: return
        router.invalidate(cc)
        nextAfterRoute()
    }
    private fun nextAfterRoute() {
        val channel = state.value.channel ?: return
        // A failure on the way through another country says nothing about the channel itself.
        unanswered = true
        applyAction(PlaybackPolicy.decide(routeForRefused(channel), directStatus, FailureKind.ROUTED, lastDirect, channel.streams.size, routedAttempts, refused.isNotEmpty()))
    }
    private fun routeForRefused(channel: Channel): Route = if (refused.isEmpty()) Route.Direct else router.decide(channel, availability(channel), directStatus).route
    private fun handleError(error: PlaybackException) {
        if (released) return
        stallTracker.reset()
        // Starting again would take the sound back from the other app; Reload does that when the owner wants it.
        if (state.value.pausedByOther) return
        val channel = state.value.channel ?: return
        val height = engine.videoFormat?.height?.takeIf { it > 1 }
        val decoderFailure = error.errorCode in setOf(PlaybackException.ERROR_CODE_DECODER_INIT_FAILED, PlaybackException.ERROR_CODE_DECODING_FAILED, PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES, PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED)
        if (decoderFailure && height != null && (capHeight == null || height <= capHeight!!)) {
            capHeight = height - 1
            AntennaLog.event("rendition fallback from=$height reason=${error.errorCodeName}")
            if (tile) { tileCaps.limitDecoder(height - 1); applyTileCaps() }
            else selector.setParameters(selector.buildUponParameters().setMaxVideoSize(Int.MAX_VALUE, height - 1))
            engine.prepare(); engine.playWhenReady = true
            return
        }
        if (country != null) { routedFailure(); return }
        val status = generateSequence(error as Throwable?) { it.cause }.filterIsInstance<HttpDataSource.InvalidResponseCodeException>().firstOrNull()?.responseCode
        // An address that played from here is not blocked here: a refusal in the middle is a hiccup first.
        if (status in PlaybackPolicy.REFUSALS && !(played && retries < PlaybackPolicy.MAX_RETRIES)) { directStatus = status; refused.addLast(index) }
        if (status == null && error.errorCode < PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED && error.errorCode != PlaybackException.ERROR_CODE_IO_INVALID_HTTP_CONTENT_TYPE) unanswered = true
        // At once, as before: a wall tile that never started gives way to another channel, and so does a picture this tablet cannot decode.
        applyAction(PlaybackPolicy.decide(routeForRefused(channel), status, if (status != null) FailureKind.HTTP else FailureKind.OTHER, lastDirect, channel.streams.size, routedAttempts, refused.isNotEmpty(),
            if ((tile || decoderFailure) && !played) PlaybackPolicy.MAX_RETRIES else retries, played), directStatus ?: status)
    }
    private fun applyAction(action: PlaybackAction, status: Int? = directStatus) {
        when (action) {
            is PlaybackAction.PlayDirect -> { armStartTimer(); index = action.index; country = null; mutableState.value = state.value.copy(status = PlaybackStatus.Loading, routedVia = null); startStream(directClient) }
            is PlaybackAction.RouteThrough -> { refused.removeFirstOrNull()?.let { index = it }; routedAttempts = 0; played = false; route(action.country) }
            PlaybackAction.SameStream -> {
                retries++
                if (startTimer == null) armStartTimer()
                mutableState.value = state.value.copy(status = PlaybackStatus.Loading)
                retryJob?.cancel()
                retryJob = scope.launch { delay(PlaybackPolicy.RETRY_DELAY); startStream(directClient) }
            }
            PlaybackAction.NextStream -> { armStartTimer(); index = ++lastDirect; retries = 0; played = false; country = null; proxy = null; routeLogged = false; mutableState.value = state.value.copy(status = PlaybackStatus.Loading, routedVia = null); startStream(directClient) }
            PlaybackAction.RetryRouted -> route(country ?: return)
            is PlaybackAction.Unavailable -> unavailable(action.message, status)
        }
    }
    private fun unavailable(message: String, status: Int?) {
        routeJob?.cancel(); routeJob = null
        retryJob?.cancel(); retryJob = null
        startTimer?.cancel(); startTimer = null
        logJob?.cancel(); logJob = null
        stallTracker.reset()
        engine.stop(); updateClock(false)
        mutableState.value = state.value.copy(status = PlaybackStatus.Unavailable(message), routedVia = if (tile) country else null)
        if (!tile && (directStatus != null || !unanswered)) state.value.channel?.let { onPlaybackResult(it.id, false, status) }
    }
    private fun updateFormat() { val f = engine.videoFormat; mutableState.value = state.value.copy(height = f?.height?.takeIf { it > 0 }, codec = f?.sampleMimeType) }
    private fun updateClock(playing: Boolean) { val now = parts.now(); playingSince?.let { elapsedMs += now - it }; playingSince = if (playing) now else null }
    private fun elapsedNow(): Long = elapsedMs + (playingSince?.let { parts.now() - it } ?: 0)
    /** Position on the stream's own clock: a live window slides, so its start within the period is added back. */
    fun streamPositionMs(): Long {
        val timeline = engine.currentTimeline
        if (timeline.isEmpty) return engine.currentPosition
        return engine.currentPosition + timeline.getWindow(engine.currentMediaItemIndex, androidx.media3.common.Timeline.Window()).positionInFirstPeriodMs
    }
    fun setMuted(muted: Boolean) {
        if (released) return
        // A muted picture leaves the sound to other apps; wall tiles never ask for it.
        engine.setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(), !tile && !muted)
        engine.setHandleAudioBecomingNoisy(!muted)
        engine.volume = if (muted) 0f else 1f; mutableState.value = state.value.copy(muted = muted)
    }
    fun stop() {
        if (released) return
        generation++; stallTracker.reset()
        routeJob?.cancel(); routeJob = null
        retryJob?.cancel(); retryJob = null
        startTimer?.cancel(); startTimer = null
        logJob?.cancel(); logJob = null
        engine.stop(); engine.clearMediaItems(); updateClock(false)
        mutableState.value = PlayerState(muted = state.value.muted)
    }
    fun release() {
        if (released) return
        stop(); released = true; onStall = null
        engine.release()
    }
}

internal fun newDirectPlaybackClient(): OkHttpClient = OkHttpClient.Builder()
    .connectTimeout(15, TimeUnit.SECONDS)
    .readTimeout(15, TimeUnit.SECONDS)
    .build()
