package io.github.rhan1.antenna.ui

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.common.Tracks
import io.github.rhan1.antenna.AntennaLog
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.FeedPhase
import io.github.rhan1.antenna.core.FeedRecoveryPolicy
import io.github.rhan1.antenna.core.LaunchResolver
import io.github.rhan1.antenna.core.StartScreenProgress
import io.github.rhan1.antenna.core.StartScreenProgress.Step
import io.github.rhan1.antenna.data.AntennaRepository
import io.github.rhan1.antenna.player.AntennaPlayer
import io.github.rhan1.antenna.player.NetworkMonitor
import io.github.rhan1.antenna.player.SystemNetworkMonitor
import io.github.rhan1.antenna.player.PlaybackStatus
import io.github.rhan1.antenna.player.PlayerParts
import io.github.rhan1.antenna.routing.AppStreamRouter
import io.github.rhan1.antenna.routing.RoutingSettingsStore
import io.github.rhan1.antenna.ui.design.RoutingSettingsController
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.takeWhile
import kotlinx.coroutines.launch

/** Owns one app session, including the channel that Player.stop deliberately clears. */
class AntennaViewModel @JvmOverloads constructor(application: Application, private val networkMonitor: NetworkMonitor = SystemNetworkMonitor(application),
    private val parts: PlayerParts = PlayerParts(), makeRouter: (RoutingSettingsStore) -> AppStreamRouter = { AppStreamRouter(application, it) }) : AndroidViewModel(application) {
    val repository = AntennaRepository(application, networkMonitor::isOnline)
    val prefs = repository.prefs
    val routingSettings = RoutingSettingsStore(application)
    val router = makeRouter(routingSettings)
    val player = AntennaPlayer(application, router, repository.availability::availability,
        ::notePlayback, viewModelScope, parts = parts)
    private val mutableCurrent = MutableStateFlow<Channel?>(null)
    val current = mutableCurrent.asStateFlow()
    /** What he typed in Settings, kept while the floating window replaces the screen. It holds passwords: memory only, gone when Settings closes. */
    private var openRoutingForm: RoutingSettingsController? = null
    internal fun routingForm() = openRoutingForm ?: RoutingSettingsController(router).also { openRoutingForm = it }
    internal fun closeRoutingForm() { openRoutingForm = null }
    private var configured = false
    private var forceMuted = false
    private var launchResolver: LaunchResolver? = null
    private var launchLogged = false
    private var started = false
    private var released = false
    private var wallOpen = false
    private var resumeAfterWall = false
    private val mutableStartScreen = MutableStateFlow(StartScreenProgress())
    /** The pirate, from the app's start until the first picture; ended for the rest of this session. */
    val startScreen = mutableStartScreen.asStateFlow()
    private var startStep = Step.OPENING
    private val recovery = FeedRecoveryPolicy()
    private val mutableShowReload = MutableStateFlow(false)
    val showReload = mutableShowReload.asStateFlow()
    private val mutableShowLoading = MutableStateFlow(false)
    val showLoading = mutableShowLoading.asStateFlow()
    private var recoveryJob: Job? = null
    private var pendingReload: Job? = null
    private var sampledPosition: Long? = null

    init {
        player.exoPlayer.addListener(object : Player.Listener {
            override fun onTracksChanged(tracks: Tracks) { if (!tracks.isEmpty) startReached(Step.DATA_ARRIVED) }
            override fun onRenderedFirstFrame() { startReached(Step.PICTURE) }
        })
    }

    private var startWatch: Job? = null
    private fun watchStart() {
        if (startWatch != null || mutableStartScreen.value.ended) return
        startWatch = viewModelScope.launch {
            combine(player.state, mutableCurrent, mutableShowReload) { state, _, _ -> state }.takeWhile { !mutableStartScreen.value.ended }.collect {
                if (it.status == PlaybackStatus.Loading) startReached(Step.ADDRESS_FOUND) else observeStart()
            }
        }
    }

    private fun startReached(step: Step) {
        if (mutableStartScreen.value.ended) return
        startStep = maxOf(startStep, step)
        observeStart()
    }

    private fun observeStart() {
        if (mutableStartScreen.value.ended) return
        val state = player.state.value
        // A channel with sound only never shows a picture.
        val soundOnly = state.status == PlaybackStatus.Playing && !player.exoPlayer.currentTracks.isEmpty && !player.exoPlayer.currentTracks.containsType(C.TRACK_TYPE_VIDEO)
        setStartScreen(mutableStartScreen.value.observe(mutableCurrent.value != null, startStep,
            over = state.status is PlaybackStatus.Unavailable || state.pausedByOther || soundOnly || mutableShowReload.value || wallOpen,
            // A picture that came before the pirate was drawn has nothing to wait for.
            seenLongEnough = !startShown || startSeenLongEnough))
    }

    private var startShown = false
    private var startSeenLongEnough = false
    /** The pirate is on the screen: from now on it stays its three seconds, and the channel's sound waits for it. */
    fun startScreenShown() {
        if (startShown || mutableStartScreen.value.ended) return
        startShown = true
        player.holdsSound = true
        viewModelScope.launch { delay(StartScreenProgress.SHORTEST); startSeenLongEnough = true; observeStart() }
    }

    private fun setStartScreen(next: StartScreenProgress) {
        mutableStartScreen.value = next
        if (next.ended) player.holdsSound = false
    }

    fun skipStartScreen() { setStartScreen(mutableStartScreen.value.skip()) }

    internal fun notePlayback(id: String, succeeded: Boolean, status: Int?) {
        repository.availability.recordPlayback(id, succeeded, status)
        if (succeeded && launchResolver?.shouldRecordPlaying(id) == true) {
            prefs.lastChannelId = id
            prefs.noteWatched(id)
        }
    }

    private fun startRecovery() {
        if (!started || released || wallOpen || recoveryJob != null) return
        recoveryJob = viewModelScope.launch {
            while (true) {
                observeRecovery()
                delay(1000)
            }
        }
    }

    private fun stopRecovery() {
        recoveryJob?.cancel(); recoveryJob = null
        pendingReload?.cancel(); pendingReload = null
        sampledPosition = null
        mutableShowReload.value = false
        mutableShowLoading.value = false
        recovery.observe(FeedPhase.IDLE, false, parts.now())
    }

    private fun observeRecovery() {
        val state = player.state.value
        val position = player.streamPositionMs()
        val advancing = sampledPosition?.let { position > it } == true
        sampledPosition = position
        val phase = if (state.pausedByOther) FeedPhase.PAUSED else when (state.status) {
            PlaybackStatus.Idle -> FeedPhase.IDLE
            PlaybackStatus.Loading, is PlaybackStatus.Connecting -> FeedPhase.LOADING
            PlaybackStatus.Playing -> if (state.isPlaying) FeedPhase.PLAYING else FeedPhase.STALLED
            is PlaybackStatus.Unavailable -> FeedPhase.UNAVAILABLE
        }
        val now = parts.now()
        perform(recovery.observe(phase, advancing, now))
        mutableShowReload.value = recovery.showsButton(now)
        mutableShowLoading.value = recovery.showsLoading(now)
    }

    private fun perform(actions: List<FeedRecoveryPolicy.Action>) {
        for (action in actions) {
            pendingReload?.cancel()
            pendingReload = viewModelScope.launch {
                delay(action.after)
                if (started && !released && !wallOpen && !player.state.value.pausedByOther) mutableCurrent.value?.let {
                    recovery.automaticReloadRan()
                    sampledPosition = null
                    player.play(it, automatic = true)
                    observeRecovery()
                }
            }
        }
    }

    fun reload() {
        val channel = mutableCurrent.value ?: return
        pendingReload?.cancel(); pendingReload = null
        recovery.channelStarted()
        sampledPosition = null
        mutableShowReload.value = false
        mutableShowLoading.value = false
        if (started && !released && !wallOpen) player.reload(channel)
    }

    fun configureLaunch(muted: Boolean, channelId: String?) {
        if (configured) return
        configured = true
        forceMuted = muted
        launchResolver = LaunchResolver(LaunchResolver.targetId(channelId, prefs.lastChannelId))
        player.setMuted(muted || prefs.muted)
        viewModelScope.launch {
            combine(repository.ready, repository.catalog) { ready, _ -> ready }
                .collect { resolveLaunch() }
        }
        viewModelScope.launch { repository.start() }
    }

    private fun resolveLaunch() {
        if (!started || released || wallOpen) return
        val resolver = launchResolver ?: return
        resolver.update(repository.ready.value, repository::channel)?.let { select(it.channel) }
        if (!launchLogged) resolver.resolution?.let {
            AntennaLog.event("launch target=${it.targetId} resolved=${it.resolved} provisional=${it.provisionalId ?: "none"}")
            launchLogged = true
        }
    }

    fun start() {
        if (released) return
        started = true
        var lastPath: Any? = null
        networkMonitor.start { snapshot ->
            // Android also reports a new signal strength; only another network can mean another country.
            val path = snapshot to networkMonitor.connection
            if (lastPath != null && lastPath != path) router.forgetCountry()
            lastPath = path
            if (started && !released && !wallOpen) perform(recovery.pathChanged(snapshot, parts.now()))
        }
        val previous = mutableCurrent.value
        resolveLaunch()
        if (!wallOpen && previous != null && mutableCurrent.value === previous) player.play(previous)
        startRecovery()
        watchStart()
    }

    fun stop() {
        started = false
        if (mutableCurrent.value != null) skipStartScreen()
        networkMonitor.stop()
        router.forgetCountry()
        stopRecovery()
        if (!released) player.stop()
    }

    fun play(channel: Channel) {
        // Another channel than the one the app is starting: he is already past the start.
        if (mutableCurrent.value != null && mutableCurrent.value?.id != channel.id) skipStartScreen()
        launchResolver?.choose(channel)
        select(channel)
    }

    private fun select(channel: Channel) {
        pendingReload?.cancel(); pendingReload = null
        recovery.channelStarted()
        sampledPosition = null
        mutableShowReload.value = false
        mutableShowLoading.value = false
        mutableCurrent.value = channel
        if (started && !released && !wallOpen) player.play(channel)
    }

    fun enterWall() {
        if (wallOpen) return
        skipStartScreen()
        val status = player.state.value.status
        resumeAfterWall = status == io.github.rhan1.antenna.player.PlaybackStatus.Playing ||
            status == io.github.rhan1.antenna.player.PlaybackStatus.Loading || status is io.github.rhan1.antenna.player.PlaybackStatus.Connecting
        wallOpen = true
        stopRecovery()
        player.stop()
    }
    fun exitWall() {
        if (!wallOpen) return
        wallOpen = false
        if (resumeAfterWall && started) mutableCurrent.value?.let(player::play)
        resumeAfterWall = false
        startRecovery()
    }

    fun prioritizeQuality(channels: List<Channel>) { repository.availability.prioritize(channels) }

    fun toggleMute() {
        val muted = !player.state.value.muted
        if (!forceMuted) prefs.muted = muted
        player.setMuted(muted)
    }

    fun toggleFavorite(id: String) {
        val favorites = prefs.favorites.value
        prefs.setFavorites(if (id in favorites) favorites - id else favorites + id)
    }

    fun release() {
        if (!released) {
            released = true
            startWatch?.cancel()
            networkMonitor.stop()
            stopRecovery()
            player.release()
        }
    }
    override fun onCleared() { release() }
}
