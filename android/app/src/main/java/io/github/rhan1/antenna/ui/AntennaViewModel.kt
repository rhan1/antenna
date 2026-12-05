package io.github.rhan1.antenna.ui

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import io.github.rhan1.antenna.core.Channel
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
            if (succeeded) {
                prefs.lastChannelId = id
                prefs.noteWatched(id)
            }
        }, viewModelScope)
    private val mutableCurrent = MutableStateFlow<Channel?>(null)
    val current = mutableCurrent.asStateFlow()
    private var configured = false
    private var forceMuted = false
    private var launchId = Seed.FIRST_LAUNCH_CHANNEL_ID
    private var started = false
    private var released = false

    fun configureLaunch(muted: Boolean, channelId: String?) {
        if (configured) return
        configured = true
        forceMuted = muted
        // A first launch can play immediately, before the remote catalog exists.
        launchId = channelId ?: prefs.lastChannelId ?: Seed.channels.first().id
        player.setMuted(muted || prefs.muted)
        viewModelScope.launch {
            combine(repository.cachedLoaded, repository.loading, repository.catalog) { cached, loading, _ ->
                cached to loading
            }.collect { (cached, loading) ->
                if (cached && started && mutableCurrent.value == null) {
                    val channel = repository.channel(launchId)
                        ?: if (!loading) fallbackChannel() else null
                    channel?.let(::play)
                }
            }
        }
        viewModelScope.launch { repository.start() }
    }

    private fun fallbackChannel(): Channel = repository.channel(Seed.FIRST_LAUNCH_CHANNEL_ID) ?: Seed.channels.first()

    fun start() {
        if (released) return
        started = true
        val channel = mutableCurrent.value ?: if (repository.cachedLoaded.value) {
            repository.channel(launchId) ?: if (!repository.loading.value) fallbackChannel() else null
        } else null
        channel?.let(::play)
    }

    fun stop() {
        started = false
        if (!released) player.stop()
    }

    fun play(channel: Channel) {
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
