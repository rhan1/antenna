package io.github.rhan1.antenna.player

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import androidx.media3.common.Tracks
import androidx.media3.common.TrackGroup
import androidx.media3.common.Format
import androidx.media3.common.C
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Timeline
import androidx.media3.common.VideoSize
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import java.io.File
import java.io.IOException
import java.lang.reflect.Proxy
import okhttp3.OkHttpClient

/** Stands in for the library's engine only (it needs a device); the player, its rules and the track selector are the app's own. */
class FakeEngine(private val now: () -> Long) {
    /** Every address the player opened, in order, with the client it used. */
    val opened = mutableListOf<Pair<String, OkHttpClient>>()
    val urls get() = opened.map { it.first }
    lateinit var selector: DefaultTrackSelector
    private val listeners = mutableListOf<Player.Listener>()
    private val addresses = mutableMapOf<MediaSource, Pair<String, OkHttpClient>>()
    private var state = Player.STATE_IDLE
    var playWhenReady = false
        private set
    var volume = 1f
        private set
    var asksForSound = false
        private set
    var releases = 0
        private set
    var watchesHeadphones = false
        private set
    var scalingMode = C.VIDEO_SCALING_MODE_DEFAULT
        private set
    private var suppression = Player.PLAYBACK_SUPPRESSION_REASON_NONE
    private var wasPlaying = false
    private var since = 0L
    private var position = 0L
    private val playing get() = state == Player.STATE_READY && playWhenReady && suppression == Player.PLAYBACK_SUPPRESSION_REASON_NONE

    val parts = PlayerParts(
        engine = { selector = it; player },
        source = { client, stream -> (stub(MediaSource::class.java) as MediaSource).also { addresses[it] = stream.url to client } },
        now = now,
        io = kotlinx.coroutines.Dispatchers.Unconfined,
    )

    private val player: ExoPlayer = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(ExoPlayer::class.java)) { self, method, args ->
        when (method.name) {
            "addListener" -> { listeners += args[0] as Player.Listener; null }
            "setMediaSource" -> { opened += addresses.getValue(args[0] as MediaSource); null }
            "prepare" -> { move(Player.STATE_BUFFERING); null }
            "release" -> { releases++; null }
            "stop" -> { move(Player.STATE_IDLE); null }
            "setPlayWhenReady" -> { setPlayWhenReady(args[0] as Boolean, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST); null }
            "getPlayWhenReady" -> playWhenReady
            "getPlaybackState" -> state
            "isPlaying" -> playing
            "getPlaybackSuppressionReason" -> suppression
            "setVolume" -> { volume = args[0] as Float; null }
            "getVolume" -> volume
            "setAudioAttributes" -> { asksForSound = args[1] as Boolean; null }
            "setHandleAudioBecomingNoisy" -> { watchesHeadphones = args[0] as Boolean; null }
            "setVideoScalingMode" -> { scalingMode = args[0] as Int; null }
            "getCurrentTimeline" -> Timeline.EMPTY
            "getCurrentPosition" -> position + if (wasPlaying) now() - since else 0
            "getVideoSize" -> VideoSize.UNKNOWN
            "getCurrentTracks" -> tracks
            else -> plain(self, method.name, method.returnType, args)
        }
    } as ExoPlayer

    private fun setPlayWhenReady(value: Boolean, reason: Int) {
        if (playWhenReady == value) return
        playWhenReady = value
        listeners.toList().forEach { it.onPlayWhenReadyChanged(value, reason) }
        tellPlaying()
    }
    private fun move(next: Int) {
        if (state == next) return
        state = next
        listeners.toList().forEach { it.onPlaybackStateChanged(next) }
        tellPlaying()
    }
    private fun tellPlaying() {
        if (playing == wasPlaying) return
        if (wasPlaying) position += now() - since else since = now()
        wasPlaying = playing
        listeners.toList().forEach { it.onIsPlayingChanged(wasPlaying) }
    }

    fun pictureArrives() = move(Player.STATE_READY)
    private var tracks: Tracks = Tracks.EMPTY
    /** The first data tells what the stream holds. */
    fun dataArrives(mime: String) {
        tracks = Tracks(listOf(Tracks.Group(TrackGroup(Format.Builder().setSampleMimeType(mime).build()), false, intArrayOf(C.FORMAT_HANDLED), booleanArrayOf(true))))
        listeners.toList().forEach { it.onTracksChanged(tracks) }
    }
    fun firstFrameShows() = listeners.toList().forEach { it.onRenderedFirstFrame() }
    fun runsDry() = move(Player.STATE_BUFFERING)
    fun fails(error: PlaybackException) {
        state = Player.STATE_IDLE
        tellPlaying()
        listeners.toList().forEach { it.onPlayerError(error) }
    }
    /** What the library does on AUDIOFOCUS_LOSS, only when the app asked for the sound. */
    fun otherAppTakesTheSound() { if (asksForSound) setPlayWhenReady(false, Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS) }
    /** What the library does during a call: AUDIOFOCUS_LOSS_TRANSIENT. */
    fun call(active: Boolean) {
        if (!asksForSound) return
        suppression = if (active) Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS else Player.PLAYBACK_SUPPRESSION_REASON_NONE
        listeners.toList().forEach { it.onPlaybackSuppressionReasonChanged(suppression) }
        tellPlaying()
    }
    fun headphonesUnplugged() { if (watchesHeadphones) setPlayWhenReady(false, Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_BECOMING_NOISY) }
}

internal fun plain(self: Any, name: String, type: Class<*>, args: Array<Any?>?): Any? = when {
    name == "hashCode" -> System.identityHashCode(self)
    name == "equals" -> self === args!![0]
    name == "toString" -> "stub"
    type == Boolean::class.javaPrimitiveType -> false
    type == Int::class.javaPrimitiveType -> 0
    type == Long::class.javaPrimitiveType -> 0L
    type == Float::class.javaPrimitiveType -> 0f
    else -> null
}
internal fun stub(type: Class<*>): Any = Proxy.newProxyInstance(type.classLoader, arrayOf(type)) { self, method, args -> plain(self, method.name, method.returnType, args) }

/** The server answered with [status]. */
internal fun httpError(status: Int): PlaybackException {
    val cause = HttpDataSource.InvalidResponseCodeException::class.java
        .getConstructor(Int::class.java, String::class.java, IOException::class.java, Map::class.java, DataSpec::class.java, ByteArray::class.java)
        .newInstance(status, null, null, emptyMap<String, List<String>>(), null, ByteArray(0))
    return PlaybackException("http $status", cause, PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS)
}
/** No answer at all. */
internal fun connectionError() = PlaybackException("no connection", IOException("refused"), PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED)
internal fun behindLive() = PlaybackException("behind live", null, PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW)

/** An app context with its own folder and settings in memory. */
class TestApplication(private val dir: File) : Application() {
    private val prefs = mutableMapOf<String, Any?>()
    override fun getApplicationContext(): Context = this
    override fun getFilesDir(): File = File(dir, "files").apply { mkdirs() }
    override fun getCacheDir(): File = File(dir, "cache").apply { mkdirs() }
    override fun getSystemService(name: String): Any? = null
    override fun getSharedPreferences(name: String?, mode: Int): SharedPreferences {
        lateinit var editor: SharedPreferences.Editor
        editor = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(SharedPreferences.Editor::class.java)) { self, method, args ->
            when {
                method.name.startsWith("put") -> { prefs[args[0] as String] = args[1]; self }
                method.name == "remove" -> { prefs.remove(args[0]); self }
                else -> plain(self, method.name, method.returnType, args)
            }
        } as SharedPreferences.Editor
        return Proxy.newProxyInstance(javaClass.classLoader, arrayOf(SharedPreferences::class.java)) { self, method, args ->
            when {
                method.name == "edit" -> editor
                method.name.startsWith("get") && args?.size == 2 -> prefs[args[0]] ?: args[1]
                else -> plain(self, method.name, method.returnType, args)
            }
        } as SharedPreferences
    }
}
