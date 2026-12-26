package io.github.rhan1.antenna.ui

import androidx.compose.ui.test.*
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.github.rhan1.antenna.core.GuideFilterState
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** A guide without any match says so under the time row, counts what is hidden and clears every filter. */
@RunWith(AndroidJUnit4::class)
class EmptyGuideTest {
    @get:Rule val compose = mutedComposeRule()

    private fun shown(text: String) = compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()

    @Test fun emptyGuideSaysWhyAndClears() {
        val model = compose.runOnUiThread { ViewModelProvider(compose.activity)[AntennaViewModel::class.java] }
        compose.waitUntil(420_000) { model.repository.ready.value && model.repository.catalog.value.channels.size > 100 }
        val before = model.prefs.filter.value
        val all = model.repository.catalog.value.channels
        // One address, and a name no other channel contains: hiding it leaves nothing.
        val channel = all.first { c -> c.streams.size == 1 && c.name.length > 12 && all.count { it.name.contains(c.name, ignoreCase = true) } == 1 }
        try {
            compose.runOnUiThread { model.prefs.setFilter(GuideFilterState(searchText = "zzzzqqqq")) }
            compose.waitUntil("No channels match", 30_000) { shown("No channels match") }
            compose.onNodeWithTag("channel-count").assertTextContains("0 channels", substring = true)
            compose.onNodeWithText("Clear filters").performClick()
            compose.waitUntil(30_000) { !shown("No channels match") }
            compose.runOnIdle { check(model.prefs.filter.value == GuideFilterState()) }

            // A failed play counts only the second time, 30 seconds later; no check of its own comes in between.
            model.repository.availability.setPaused(true)
            model.repository.availability.recordPlayback(channel.id, false, 404)
            Thread.sleep(30_500)
            compose.runOnUiThread {
                model.repository.availability.recordPlayback(channel.id, false, 404)
                model.prefs.setFilter(GuideFilterState(searchText = channel.name, hideUnavailable = true))
            }
            compose.waitUntil("hidden count", 30_000) {
                compose.onAllNodesWithText("1 hidden as unavailable").fetchSemanticsNodes().isNotEmpty()
            }
        } finally {
            model.repository.availability.setPaused(false)
            compose.runOnUiThread {
                model.repository.availability.recordPlayback(channel.id, true, null)
                model.prefs.setFilter(before)
            }
        }
    }
}
