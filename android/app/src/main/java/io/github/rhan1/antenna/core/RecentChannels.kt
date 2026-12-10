package io.github.rhan1.antenna.core

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/** Port of the Mac's RecentChannels: most recently watched first, no duplicates, the newest 30. */
object RecentChannels {
    const val capacity = 30
    fun noteWatched(id: String, recents: List<String>): List<String> = normalized(listOf(id) + recents)
    fun normalized(recents: List<String>): List<String> = recents.distinct().take(capacity)
}

/**
 * The recent channels, saved so the player bar still has them after the app restarts.
 * An install that has never saved any starts from its watch history, newest first.
 */
class RecentChannelsStore(private val storage: PopularityKeyValue, history: PopularityHistoryStore, private val key: String = "recents") {
    private val mutableRecents = MutableStateFlow(
        RecentChannels.normalized(storage.get(key)?.let { runCatching { Json.decodeFromString<List<String>>(it) }.getOrNull() }
            ?: history.snapshot().entries.sortedByDescending { it.value.updatedAtMillis }.map { it.key }))
    val recents: StateFlow<List<String>> = mutableRecents

    fun noteWatched(id: String) {
        mutableRecents.value = RecentChannels.noteWatched(id, mutableRecents.value)
        storage.put(key, Json.encodeToString(mutableRecents.value))
    }
}
