package io.github.rhan1.antenna.ui

import android.graphics.Bitmap
import android.util.Log
import androidx.compose.ui.test.*
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** The player bar's pins: the pin button, pinned pills before recents, long-press Unpin. `-e capturePins 1` also writes screenshots. */
@RunWith(AndroidJUnit4::class)
class PinnedBarTest {
    @get:Rule val compose = mutedComposeRule(channel = "France24.fr@English")

    private fun shown(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun showBar() {
        if (!shown("pin-button")) compose.onNodeWithTag("player-status").performTouchInput { click(center.copy(y = height * .7f)) }
        compose.waitUntil(10_000) { shown("pin-button") }
    }
    private fun capture(name: String) {
        if (InstrumentationRegistry.getArguments().getString("capturePins") == null) return
        Thread.sleep(700)
        val shot = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot()
        File(compose.activity.getExternalFilesDir(null)!!, "$name.png").outputStream().use { shot.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    @Test fun pinButtonPillsAndUnpin() {
        val width = compose.activity.resources.configuration.screenWidthDp
        assumeTrue("needs a screen as wide as a large tablet's (1400 dp), this one has $width: four pins do not fit", width >= 1400)
        lateinit var model: AntennaViewModel
        compose.runOnUiThread { model = ViewModelProvider(compose.activity)[AntennaViewModel::class.java] }
        compose.waitUntil(420_000) { model.repository.ready.value && model.repository.channel("CNN.us@SD") != null && model.current.value != null }
        val pins = model.prefs.pins
        val before = pins.pinned.value
        fun id(name: String) = model.repository.channel(name)!!.id
        val four = listOf("BloombergTV.us@US", "CNN.us@SD", "BBCNews.uk@SouthAsia", "AlJazeera.qa@English").map(::id)
        val recents = listOf("ReutersTV.us@SD", "DW.de@English", "SkyNews.ie@SD", "France24.fr@English").map(::id)
        try {
            compose.runOnUiThread { pins.set(emptyList()) }
            for (channel in recents) {
                compose.runOnUiThread { model.play(model.repository.channel(channel)!!) }
                compose.waitForIdle()
            }
            compose.waitUntil(60_000) { model.player.state.value.isPlaying }
            showBar(); capture("tablet-windowed-0pins")
            // The button pins and unpins the current channel; favorites do not change.
            val favorites = model.prefs.favorites.value
            val current = model.current.value!!.id
            showBar(); compose.onNodeWithTag("pin-button").assertContentDescriptionEquals("Pin to Bar").performClick()
            compose.waitForIdle()
            assertEquals(listOf(current), pins.pinned.value)
            compose.onNodeWithTag("pin-button").assertContentDescriptionEquals("Unpin from Bar").performClick()
            compose.waitForIdle()
            assertEquals(emptyList<String>(), pins.pinned.value)
            assertEquals(favorites, model.prefs.favorites.value)

            compose.runOnUiThread { pins.set(four) }
            showBar()
            // Without a Guide button on the small picture even the long first pin fits.
            compose.onNodeWithTag("pinned-pill-${four[0]}").assertIsDisplayed()
            capture("tablet-windowed-4pins")
            compose.onNodeWithTag("header-fullscreen").performClick()
            compose.waitUntil(10_000) { !shown("header-fullscreen") }
            showBar(); capture("tablet-fullscreen-4pins")
            val lefts = four.map { compose.onNodeWithTag("pinned-pill-$it").assertIsDisplayed().fetchSemanticsNode().boundsInRoot.left }
            assertEquals("pins keep their order", lefts.sorted(), lefts)
            showBar(); compose.onNodeWithTag("pinned-pill-${four[1]}").performTouchInput { longClick() }
            compose.waitUntil(10_000) { shown("unpin") }
            capture("tablet-unpin-menu")
            compose.onNodeWithTag("unpin").performClick()
            compose.waitForIdle()
            assertEquals(four - four[1], pins.pinned.value)
            assertEquals("a long-press never switches the channel", current, model.current.value!!.id)
            showBar(); compose.onNodeWithTag("pinned-pill-${four[0]}").performClick()
            compose.waitUntil(10_000) { model.current.value?.id == four[0] }
            compose.waitUntil(60_000) { model.player.state.value.isPlaying }
            showBar(); compose.onNodeWithTag("pinned-pill-${four[0]}").assertIsDisplayed() // the playing channel's pin stays
            capture("tablet-fullscreen-current-pinned")
            Log.i("ANTENNA_TEST", "pinned_bar OK pins=${pins.pinned.value}")
        } finally {
            compose.runOnUiThread { pins.set(before) }
        }
    }
}
