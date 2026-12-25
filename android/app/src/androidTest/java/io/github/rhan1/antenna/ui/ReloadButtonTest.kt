package io.github.rhan1.antenna.ui

import android.util.Log
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.*
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamSource
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** A dead feed (an address nothing listens on; no network or VPN change) shows the one centered Reload button. */
@RunWith(AndroidJUnit4::class)
class ReloadButtonTest {
    @get:Rule val compose = mutedComposeRule()

    private fun status() = compose.onAllNodesWithTag("player-status").fetchSemanticsNodes().firstOrNull()
        ?.config?.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }.orEmpty()
    private fun buttonShown() = compose.onAllNodesWithTag("reload-button").fetchSemanticsNodes().isNotEmpty()

    @Test fun deadFeedShowsReloadAndTapReloads() {
        val model = compose.runOnUiThread { ViewModelProvider(compose.activity)[AntennaViewModel::class.java] }
        val dead = Channel(id = "test-dead-feed", name = "Dead feed", streams = listOf(StreamSource(url = "http://127.0.0.1:9/dead.m3u8")))
        compose.runOnUiThread { model.play(dead) }
        // While the address is retried the button stands under "Loading…"; the verdict comes after.
        compose.waitUntil(60_000) { buttonShown() && status() == "Unavailable" }
        compose.onNodeWithTag("reload-button").assertIsDisplayed()
        compose.onNodeWithText("Reload").assertIsDisplayed()
        compose.onNodeWithText("Channel unavailable").assertIsDisplayed()
        assertEquals("Unavailable", status())
        assertTrue(compose.runOnUiThread { model.showReload.value })
        compose.onNodeWithTag("reload-button").performClick()
        // The tap starts the same channel again: the button goes away while it loads, then returns (still dead).
        compose.waitUntil(10_000) { !buttonShown() || status() in listOf("Loading", "Connecting") }
        assertEquals(dead.id, compose.runOnUiThread { model.current.value?.id })
        compose.waitUntil(60_000) { buttonShown() && status() == "Unavailable" }
        Log.i("ANTENNA_TEST", "reload_button OK status=${status()}")
    }
}
