package io.github.rhan1.antenna.ui

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import io.github.rhan1.antenna.AntennaLog
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.LaunchResolver
import io.github.rhan1.antenna.core.Seed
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

    fun configureLaunch(muted: Boolean, channelId: String?) {
        if (configured) return
        configured = true
        forceMuted = muted
        // A first launch can play immediately, before the remote catalog exists.
        launchResolver = LaunchResolver(channelId ?: prefs.lastChannelId ?: Seed.channels.first().id)
        player.setMuted(muted || prefs.muted)
        viewModelScope.launch {
            combine(repository.ready, repository.catalog) { ready, _ -> ready }
                .collect { resolveLaunch() }
        }
        viewModelScope.launch { repository.start() }
    }

    private fun resolveLaunch() {
        if (!started || released) return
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
        if (previous != null && mutableCurrent.value === previous) player.play(previous)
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
        if (started && !released) player.play(channel)
    }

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
