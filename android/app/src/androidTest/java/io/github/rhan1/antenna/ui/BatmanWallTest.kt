package io.github.rhan1.antenna.ui

import android.content.pm.ActivityInfo
import android.util.Log
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.*
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs
import kotlin.math.ceil

@RunWith(AndroidJUnit4::class)
class BatmanWallTest {
    @get:Rule val compose = mutedComposeRule()

    private fun text(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().firstOrNull()
        ?.config?.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }.orEmpty()
    private fun state(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().firstOrNull()
        ?.config?.getOrNull(SemanticsProperties.StateDescription).orEmpty()
    private fun count(key: String) = Regex("$key=(\\d+)").find(text("batman-wall"))?.groupValues?.get(1)?.toIntOrNull() ?: 0
    private fun back() = compose.activityRule.scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }

    private fun buttonsShown() = compose.onAllNodesWithTag("batman-cc").fetchSemanticsNodes().isNotEmpty()
    /** A touch that is no tap: the buttons come back and no tile changes. */
    private fun showButtons() {
        compose.onNodeWithTag("batman-wall").performTouchInput { down(center); cancel() }
        compose.waitUntil(5_000) { buttonsShown() }
    }

    /** The delay runs on the test clock, which moves only one frame per check: on a slow emulator seconds of it take minutes. */
    private fun waitForButtonsToFade() {
        repeat(20) { if (buttonsShown()) compose.mainClock.advanceTimeBy(500) }
        assertFalse("the buttons stay", buttonsShown())
    }

    // looks-40
    @Test fun buttonsFadeAndATapBringsThemBack() {
        compose.waitUntil(60_000) { compose.onAllNodesWithTag("bat-button").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("bat-button").performClick()
        compose.waitUntil(60_000) { count("tiles") > 0 }
        assertTrue(buttonsShown())
        waitForButtonsToFade()
        compose.onNodeWithTag("batman-exit").assertDoesNotExist()
        compose.onNodeWithTag("batman-tile-0").performTouchInput { click() }
        compose.waitUntil(5_000) { buttonsShown() }
        compose.mainClock.advanceTimeBy(350)
        assertTrue("the tile still gets the tap", state("batman-tile-0").contains("audible"))
        waitForButtonsToFade()
        showButtons()
        compose.onNodeWithTag("batman-exit").performClick()
        compose.waitUntil(10_000) { compose.onAllNodesWithTag("batman-wall").fetchSemanticsNodes().isEmpty() }
    }

    // tablet-19
    @Test fun aTurnKeepsTheSoundAndTheTiles() {
        compose.waitUntil(60_000) { compose.onAllNodesWithTag("bat-button").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("bat-button").performClick()
        compose.waitUntil(60_000) { count("tiles") > 0 }
        compose.onNodeWithTag("batman-tile-0").performTouchInput { click() }
        compose.mainClock.advanceTimeBy(350)
        assertTrue(state("batman-tile-0").contains("audible"))
        fun size() = compose.onNodeWithTag("batman-wall").fetchSemanticsNode().boundsInRoot
        val start = size()
        val tiles = count("tiles")
        val turned = if (start.width > start.height) ActivityInfo.SCREEN_ORIENTATION_PORTRAIT else ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
        try {
            compose.activityRule.scenario.onActivity { it.requestedOrientation = turned }
            compose.waitUntil(20_000) { size().let { it.width > it.height } != (start.width > start.height) }
            compose.waitForIdle()
            assertTrue("the sound went off", (0 until count("tiles")).any { state("batman-tile-$it").contains("audible") })
            if (count("tiles") == tiles) assertTrue("the sound left its tile", state("batman-tile-0").contains("audible"))
        } finally {
            compose.activityRule.scenario.onActivity { it.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED }
        }
        back()
        compose.waitUntil(10_000) { compose.onAllNodesWithTag("batman-wall").fetchSemanticsNodes().isEmpty() }
    }

    @Test fun wallRoundTrip() {
        compose.waitUntil(60_000) { compose.onAllNodesWithTag("bat-button").fetchSemanticsNodes().isNotEmpty() }
        val model = compose.runOnUiThread { ViewModelProvider(compose.activity)[AntennaViewModel::class.java] }
        // Start from the default lineup: an interrupted earlier run can leave a replaced tile behind.
        val savedOverrides = compose.runOnUiThread { model.prefs.batmanOverrides.also { model.prefs.batmanOverrides = emptyMap() } }
        try { roundTrip(model) } finally { compose.runOnUiThread { model.prefs.batmanOverrides = savedOverrides } }
    }

    private fun roundTrip(model: AntennaViewModel) {
        // The launch channel is provisional (a seed id) until the catalog is ready; record it after that.
        compose.waitUntil(420_000) { compose.runOnUiThread { model.repository.ready.value } } // first catalog download on a slow emulator
        compose.waitForIdle()
        val before = compose.runOnUiThread { model.current.value?.id }
        val wasPlaying = compose.runOnUiThread { model.player.state.value.status.let { it == io.github.rhan1.antenna.player.PlaybackStatus.Playing || it == io.github.rhan1.antenna.player.PlaybackStatus.Loading || it is io.github.rhan1.antenna.player.PlaybackStatus.Connecting } }
        compose.onNodeWithTag("bat-button").performClick()
        compose.waitUntil(60_000) { count("tiles") > 0 }
        val tiles = count("tiles")
        val goal = ceil(tiles * .8).toInt()
        try { compose.waitUntil(60_000) { count("playing") >= goal } } catch (_: ComposeTimeoutException) { }
        val playing = count("playing")
        Log.i("ANTENNA_TEST", "batman_playing tiles=$tiles playing=$playing")
        assertTrue(playing >= 1)
        compose.onNodeWithTag("batman-tile-0").performTouchInput { click() }
        compose.mainClock.advanceTimeBy(350)
        assertTrue(state("batman-tile-0").contains("audible"))
        compose.onNodeWithTag("batman-tile-0").performTouchInput { click() }
        compose.mainClock.advanceTimeBy(350)
        assertFalse(state("batman-tile-0").contains("audible"))
        val target = if (tiles > 1) 1 else 0
        compose.onNodeWithTag("batman-tile-$target").performTouchInput { doubleClick() }
        assertTrue(state("batman-tile-$target").contains("enlarged"))
        back()
        compose.waitUntil(10_000) { !state("batman-tile-$target").contains("enlarged") }
        showButtons()
        if (compose.runOnUiThread { model.prefs.batmanCaptions }) compose.onNodeWithTag("batman-cc").performClick()
        compose.onNodeWithTag("batman-cc").performClick()
        assertTrue(compose.runOnUiThread { model.prefs.batmanCaptions })
        back()
        compose.waitUntil(10_000) { compose.onAllNodesWithTag("batman-wall").fetchSemanticsNodes().isEmpty() }
        assertEquals(before, compose.runOnUiThread { model.current.value?.id })
        if (wasPlaying) compose.waitUntil(30_000) { text("player-status") in listOf("Loading", "Connecting", "Playing") }
        compose.onNodeWithTag("bat-button").performClick()
        compose.waitUntil(60_000) { count("tiles") > 0 }
        assertTrue(compose.runOnUiThread { model.prefs.batmanCaptions })
        compose.onNodeWithTag("batman-cc").assertIsSelected()
        compose.onNodeWithTag("batman-cc").performClick()
        back()
        Log.i("ANTENNA_TEST", "batman OK tiles=$tiles playing=$playing")
        // Live channels can be off the air: the rest of the round trip is checked, a short wall shows as a skip.
        assumeTrue("only $playing of $tiles tiles played, goal $goal", playing >= goal)
    }

    @Test fun tileMenuPickerAndChannelLabel() {
        compose.waitUntil(60_000) { compose.onAllNodesWithTag("bat-button").fetchSemanticsNodes().isNotEmpty() }
        val model = compose.runOnUiThread { ViewModelProvider(compose.activity)[AntennaViewModel::class.java] }
        val originalCaptions = compose.runOnUiThread { model.prefs.batmanCaptions }
        val originalOverrides = compose.runOnUiThread { model.prefs.batmanOverrides }
        compose.runOnUiThread {
            model.prefs.batmanCaptions = false
            model.prefs.batmanOverrides = emptyMap()
        }
        try {
            compose.onNodeWithTag("bat-button").performClick()
            compose.waitUntil(60_000) { count("tiles") > 0 }

            val ccHeight = compose.onNodeWithTag("batman-cc").fetchSemanticsNode().boundsInRoot.height
            val exitHeight = compose.onNodeWithTag("batman-exit").fetchSemanticsNode().boundsInRoot.height
            assertTrue("CC chip height ($ccHeight) != exit chip height ($exitHeight)", abs(ccHeight - exitHeight) <= 1f)
            val ccSurfaceHeight = compose.onNodeWithTag("batman-cc-surface", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.height
            val exitSurfaceHeight = compose.onNodeWithTag("batman-exit-surface", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.height
            assertTrue("CC surface height ($ccSurfaceHeight) != exit surface height ($exitSurfaceHeight)", abs(ccSurfaceHeight - exitSurfaceHeight) <= 1f)

            compose.onNodeWithTag("batman-tile-0").performTouchInput { longClick() }
            compose.waitUntil(5_000) { compose.onAllNodesWithTag("batman-tile-menu").fetchSemanticsNodes().isNotEmpty() }

            val replaceBounds = compose.onNodeWithText("Replace channel…").fetchSemanticsNode().boundsInRoot
            val captionsBounds = compose.onNodeWithText("Show captions").fetchSemanticsNode().boundsInRoot
            val resetBounds = compose.onNodeWithText("Reset lineup").fetchSemanticsNode().boundsInRoot
            assertTrue("Menu items must be in Mac order", replaceBounds.top < captionsBounds.top && captionsBounds.top < resetBounds.top)

            compose.onNodeWithText("Show captions").performClick()
            compose.waitUntil(5_000) { compose.runOnUiThread { model.prefs.batmanCaptions } }
            showButtons()
            compose.onNodeWithTag("batman-cc").assertIsSelected()

            compose.onNodeWithTag("batman-tile-0").performTouchInput { longClick() }
            compose.waitUntil(5_000) { compose.onAllNodesWithTag("batman-tile-menu").fetchSemanticsNodes().isNotEmpty() }
            compose.onNode(hasText("Show captions") and hasContentDescription("Selected")).assertExists()

            compose.onNodeWithText("Replace channel…").performClick()
            compose.waitUntil(5_000) { compose.onAllNodesWithTag("batman-picker").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithTag("batman-picker-search").assertExists()
            compose.waitUntil(10_000) { pickerRowNodes().isNotEmpty() }

            val firstRow = pickerRowNodes().first()
            val pickedTag = firstRow.config[SemanticsProperties.TestTag]
            val pickedId = pickedTag.removePrefix("batman-picker-row-")
            compose.onNodeWithTag(pickedTag).performClick()
            compose.waitUntil(5_000) { compose.onAllNodesWithTag("batman-picker").fetchSemanticsNodes().isEmpty() }
            assertEquals(pickedId, compose.runOnUiThread { model.prefs.batmanOverrides[0] })

            compose.onNodeWithTag("batman-tile-0").performTouchInput { doubleClick() }
            compose.waitUntil(5_000) {
                state("batman-tile-0").contains("enlarged") &&
                    compose.onAllNodesWithTag("batman-tile-label-0").fetchSemanticsNodes().isNotEmpty()
            }
            back()
            compose.waitUntil(10_000) {
                !state("batman-tile-0").contains("enlarged") &&
                    compose.onAllNodesWithTag("batman-tile-label-0").fetchSemanticsNodes().isEmpty()
            }

            compose.onNodeWithTag("batman-tile-0").performTouchInput { click() }
            compose.mainClock.advanceTimeBy(350)
            compose.waitUntil(5_000) { compose.onAllNodesWithTag("batman-tile-label-0").fetchSemanticsNodes().isNotEmpty() }

            compose.onNodeWithTag("batman-tile-0").performTouchInput { longClick() }
            compose.waitUntil(5_000) { compose.onAllNodesWithTag("batman-tile-menu").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText("Reset lineup").performClick()
            compose.waitUntil(5_000) { compose.runOnUiThread { model.prefs.batmanOverrides.isEmpty() } }

            showButtons()
            compose.onNodeWithTag("batman-exit").performClick()
            compose.waitUntil(10_000) { compose.onAllNodesWithTag("batman-wall").fetchSemanticsNodes().isEmpty() }
        } finally {
            compose.runOnUiThread {
                model.prefs.batmanCaptions = originalCaptions
                model.prefs.batmanOverrides = originalOverrides
            }
        }
    }

    private fun pickerRowNodes() = compose.onAllNodes(SemanticsMatcher("picker rows") {
        it.config.getOrNull(SemanticsProperties.TestTag)?.startsWith("batman-picker-row-") == true
    }).fetchSemanticsNodes().sortedBy { it.boundsInRoot.top }
}
