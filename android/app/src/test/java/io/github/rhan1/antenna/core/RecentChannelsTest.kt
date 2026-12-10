package io.github.rhan1.antenna.core

import io.github.rhan1.antenna.ui.design.barItems
import org.junit.Assert.assertEquals
import org.junit.Test

class RecentChannelsTest {
    private class Memory : PopularityKeyValue {
        val values = mutableMapOf<String, String>()
        override fun get(key: String) = values[key]
        override fun put(key: String, value: String) { values[key] = value }
        override fun remove(key: String) { values.remove(key) }
    }

    private fun store(memory: Memory) = RecentChannelsStore(memory, PopularityHistoryStore(memory))

    @Test fun recentsSurviveARestart() {
        val memory = Memory()
        store(memory).apply { listOf("a", "b", "c", "a", "now").forEach(::noteWatched) }
        val restarted = store(memory).recents.value
        assertEquals(listOf("now", "a", "c", "b"), restarted)
        assertEquals(listOf("a", "c", "b"), barItems(restarted, listOf("favorite"), "now"))
    }

    @Test fun keepsTheNewestThirtyAndIgnoresUnreadableData() {
        val memory = Memory().apply { put("recents", "not json") }
        val store = store(memory)
        assertEquals(emptyList<String>(), store.recents.value)
        (1..35).forEach { store.noteWatched("$it") }
        assertEquals((35 downTo 6).map { "$it" }, store.recents.value)
    }

    @Test fun firstRunStartsFromTheWatchHistory() {
        val memory = Memory()
        PopularityHistoryStore(memory).apply { noteWatched("old", 1_000); noteWatched("new", 3_000); noteWatched("mid", 2_000) }
        assertEquals(listOf("new", "mid", "old"), store(memory).recents.value)
    }
}
