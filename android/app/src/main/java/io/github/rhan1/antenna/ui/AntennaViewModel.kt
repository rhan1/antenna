package io.github.rhan1.antenna.ui

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import io.github.rhan1.antenna.AntennaLog
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.LaunchResolver
import io.github.rhan1.antenna.data.AntennaRepository
import io.github.rhan1.antenna.player.AntennaPlayer
import io.github.rhan1.antenna.routing.AppStreamRouter
import io.github.rhan1.antenna.routing.RoutingSettingsStore
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch

/** Owns one app session, including the channel that Player.stop deliberately clears. */
class AntennaViewModel(application: Application) : AndroidViewModel(application) {
    val repository = AntennaRepository(application)
    val prefs = repository.prefs
    val routingSettings = RoutingSettingsStore(application)
    val router = AppStreamRouter(application, routingSettings)
    val player = AntennaPlayer(application, router, repository.availability::availability,
        { id, succeeded, status ->
            repository.availability.recordPlayback(id, succeeded, status)
            if (succeeded && launchResolver?.shouldRecordPlaying(id) == true) {
                prefs.lastChannelId = id
                prefs.noteWatched(id)
            }
        }, viewModelScope)
    private val mutableCurrent = MutableStateFlow<Channel?>(null)
    val current = mutableCurrent.asStateFlow()
    private var configured = false
    private var forceMuted = false
    private var launchResolver: LaunchResolver? = null
    private var launchLogged = false
    private var started = false
    private var released = false
    private var wallOpen = false
    private var resumeAfterWall = false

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
        val previous = mutableCurrent.value
        resolveLaunch()
        if (!wallOpen && previous != null && mutableCurrent.value === previous) player.play(previous)
    }

    fun stop() {
        started = false
        if (!released) player.stop()
    }

    fun play(channel: Channel) {
        launchResolver?.choose(channel)
        select(channel)
    }

    private fun select(channel: Channel) {
        mutableCurrent.value = channel
        if (started && !released && !wallOpen) player.play(channel)
    }

    fun enterWall() {
        if (wallOpen) return
        val status = player.state.value.status
        resumeAfterWall = status == io.github.rhan1.antenna.player.PlaybackStatus.Playing ||
            status == io.github.rhan1.antenna.player.PlaybackStatus.Loading || status is io.github.rhan1.antenna.player.PlaybackStatus.Connecting
        wallOpen = true
        player.stop()
    }
    fun exitWall() {
        if (!wallOpen) return
        wallOpen = false
        if (resumeAfterWall && started) mutableCurrent.value?.let(player::play)
        resumeAfterWall = false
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
            player.release()
        }
    }
    override fun onCleared() { release() }
}
