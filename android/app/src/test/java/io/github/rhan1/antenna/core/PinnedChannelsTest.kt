package io.github.rhan1.antenna.core

import io.github.rhan1.antenna.ui.design.barItems
import org.junit.Assert.assertEquals
import org.junit.Test

class PinnedChannelsTest {
    private class Memory : PopularityKeyValue {
        val values = mutableMapOf<String, String>()
        override fun get(key: String) = values[key]
        override fun put(key: String, value: String) { values[key] = value }
        override fun remove(key: String) { values.remove(key) }
    }

    @Test fun pinsKeepTheOrderTheyWereAdded() {
        val store = PinnedChannelsStore(Memory())
        assertEquals(emptyList<String>(), store.pinned.value)
        listOf("c", "a", "b").forEach(store::toggle)
        assertEquals(listOf("c", "a", "b"), store.pinned.value)
    }

    @Test fun unpinRemovesOnlyThatChannel() {
        assertEquals(listOf("c", "b"), PinnedChannels.toggled("a", listOf("c", "a", "b")))
        assertEquals(listOf("c", "b", "a"), PinnedChannels.toggled("a", listOf("c", "b")))
    }

    @Test fun fifthPinReplacesTheOldest() {
        assertEquals(listOf("b", "c", "d", "e"), PinnedChannels.toggled("e", listOf("a", "b", "c", "d")))
        assertEquals(listOf("b", "c", "d", "e"), PinnedChannels.normalized(listOf("a", "a", "b", "c", "d", "e")))
    }

    @Test fun pinsPersistAndLeaveOtherSettingsAlone() {
        val memory = Memory()
        memory.put("favorites", "[\"a\",\"x\"]")
        val store = PinnedChannelsStore(memory)
        listOf("a", "b", "c", "d", "e").forEach(store::toggle)
        assertEquals(listOf("b", "c", "d", "e"), PinnedChannelsStore(memory).pinned.value)
        assertEquals("[\"a\",\"x\"]", memory.get("favorites"))
        memory.put("favorites", "[]") // unfavoriting keeps the pins
        assertEquals(listOf("b", "c", "d", "e"), PinnedChannelsStore(memory).pinned.value)
    }

    @Test fun unreadableSavedPinsStartEmpty() {
        val memory = Memory().apply { put("pinned", "not json") }
        assertEquals(emptyList<String>(), PinnedChannelsStore(memory).pinned.value)
    }

    @Test fun pinnedChannelsAreNotRepeatedInRecents() {
        assertEquals(listOf("r1", "r2", "r3"),
            barItems(listOf("now", "p1", "r1", "p2", "r2", "r3"), emptyList(), "now", pinned = listOf("p1", "p2")))
        // Nor do they come back as the favorites that fill a short history.
        assertEquals(listOf("r1", "f1", "f2"),
            barItems(listOf("p1", "r1"), listOf("p2", "f1", "f2", "f3"), null, pinned = listOf("p1", "p2")))
    }

    @Test fun pinsTakeTheSpaceBeforeRecents() {
        val pills = listOf(100f, 60f, 90f, 120f, 80f, 80f) // four pins, two recents
        assertEquals(4, HoverBarSpace.plan(400f, pills, 300f, false, 4f, 10f).pillCount)
        assertEquals(3, HoverBarSpace.plan(300f, pills, 300f, false, 4f, 10f).pillCount)
    }
}
