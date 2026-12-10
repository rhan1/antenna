package io.github.rhan1.antenna.core

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/** Port of the Mac's PinnedChannels: up to four channels in the order they were pinned (oldest first), independent of favorites. */
object PinnedChannels {
    const val capacity = 4

    /** Pins an unpinned channel at the end (a fifth pin replaces the oldest) or unpins a pinned one. */
    fun toggled(id: String, pinned: List<String>): List<String> = if (id in pinned) pinned - id else normalized(pinned + id)

    /** No duplicates; when there are too many, the newest stay. */
    fun normalized(pinned: List<String>): List<String> = pinned.distinct().takeLast(capacity)
}

/** The pins, saved next to the favorites. */
class PinnedChannelsStore(private val storage: PopularityKeyValue, private val key: String = "pinned") {
    private val mutablePinned = MutableStateFlow(
        PinnedChannels.normalized(storage.get(key)?.let { runCatching { Json.decodeFromString<List<String>>(it) }.getOrNull() }.orEmpty()))
    val pinned: StateFlow<List<String>> = mutablePinned

    fun set(value: List<String>) {
        mutablePinned.value = PinnedChannels.normalized(value)
        storage.put(key, Json.encodeToString(mutablePinned.value))
    }
    fun toggle(id: String) = set(PinnedChannels.toggled(id, mutablePinned.value))
}
