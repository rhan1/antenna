package io.github.rhan1.antenna.ui

import androidx.compose.ui.test.*
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamSource
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** The bar on the guide's small picture has no Guide button; in full screen it does. */
@RunWith(AndroidJUnit4::class)
class SmallPictureBarTest {
    @get:Rule val compose = mutedComposeRule()

    private fun shown(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()
    private fun showBar() {
        if (!shown("pin-button")) compose.onNodeWithTag("player-status").performTouchInput { click(center.copy(y = height * .7f)) }
        compose.waitUntil(10_000) { shown("pin-button") }
    }

    @Test fun guideButtonOnlyInFullScreen() {
        val model = compose.runOnUiThread { ViewModelProvider(compose.activity)[AntennaViewModel::class.java] }
        val dead = Channel(id = "test-bar-feed", name = "Bar feed", streams = listOf(StreamSource(url = "http://127.0.0.1:9/dead.m3u8")))
        compose.runOnUiThread { model.play(dead) }
        compose.waitUntil(10_000) { shown("header-fullscreen") }
        showBar()
        compose.onAllNodesWithText("Guide").assertCountEquals(0)
        compose.onNodeWithTag("header-fullscreen").performClick()
        compose.waitUntil(10_000) { !shown("header-fullscreen") }
        showBar()
        compose.onNodeWithText("Guide").assertIsDisplayed().performClick()
        compose.waitUntil(10_000) { shown("header-fullscreen") }
    }
}
