package io.github.rhan1.antenna.ui

import android.util.Log
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.*
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs
import kotlin.math.roundToInt

@RunWith(AndroidJUnit4::class)
class BatSymbolButtonsTest {
    @get:Rule val compose = mutedComposeRule()

    @Test fun headerBatButtonMatchesNeighborHeights() {
        compose.waitUntil(60_000) {
            compose.onAllNodesWithTag("bat-button").fetchSemanticsNodes().isNotEmpty() &&
                compose.onAllNodesWithTag("header-fullscreen").fetchSemanticsNodes().isNotEmpty() &&
                compose.onAllNodesWithTag("header-favorite").fetchSemanticsNodes().isNotEmpty()
        }

        val batNode = compose.onNodeWithTag("bat-button").fetchSemanticsNode()
        val fullScreenNode = compose.onNodeWithTag("header-fullscreen").fetchSemanticsNode()
        val favoriteNode = compose.onNodeWithTag("header-favorite").fetchSemanticsNode()

        val batHeight = batNode.boundsInRoot.height
        val fullScreenHeight = fullScreenNode.boundsInRoot.height
        val favoriteHeight = favoriteNode.boundsInRoot.height

        Log.i("ANTENNA_TEST", "bat_button_height=${batHeight.roundToInt()} fullscreen_height=${fullScreenHeight.roundToInt()}")

        assertTrue(
            "bat-button height ($batHeight) != header-fullscreen height ($fullScreenHeight)",
            abs(batHeight - fullScreenHeight) <= 1f,
        )
        assertTrue(
            "bat-button height ($batHeight) != header-favorite height ($favoriteHeight)",
            abs(batHeight - favoriteHeight) <= 1f,
        )

        // Verify the visible rounded-rectangle surfaces beneath the 48 dp touch targets also match.
        val batSurfaceHeight = compose.onNodeWithTag("bat-button-surface", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.height
        val fullScreenSurfaceHeight = compose.onNodeWithTag("header-fullscreen-surface", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.height
        val favoriteSurfaceHeight = compose.onNodeWithTag("header-favorite-surface", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.height
        assertTrue(
            "bat surface height ($batSurfaceHeight) != fullscreen surface height ($fullScreenSurfaceHeight)",
            abs(batSurfaceHeight - fullScreenSurfaceHeight) <= 1f,
        )
        assertTrue(
            "bat surface height ($batSurfaceHeight) != favorite surface height ($favoriteSurfaceHeight)",
            abs(batSurfaceHeight - favoriteSurfaceHeight) <= 1f,
        )

        assertEquals(listOf("Batman mode"), batNode.config.getOrNull(SemanticsProperties.ContentDescription))
        val batText = batNode.config.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }.orEmpty()
        assertTrue("bat-button must be symbol-only (no visible text), got: '$batText'", batText.isEmpty())
    }

    @Test fun playerBarBatChipMatchesNeighborsLeftOfStar() {
        compose.waitUntil(60_000) {
            compose.onAllNodesWithTag("header-fullscreen").fetchSemanticsNodes().isNotEmpty()
        }

        // Windowed (docked) player bar reveals on tap and includes the same bat chip left of the star.
        revealBar { true }
        assertPlayerBarBatChipLeftOfStar()

        compose.onNodeWithTag("header-fullscreen").performClick()
        revealBar { compose.onAllNodesWithContentDescription("Exit full screen").fetchSemanticsNodes().isNotEmpty() }

        val batBar = assertPlayerBarBatChipLeftOfStar()
        val exitFullScreen = compose.onNodeWithContentDescription("Exit full screen").fetchSemanticsNode()
        assertTrue(
            "bat-button-bar height (${batBar.boundsInRoot.height}) != exit full screen height (${exitFullScreen.boundsInRoot.height})",
            abs(batBar.boundsInRoot.height - exitFullScreen.boundsInRoot.height) <= 1f,
        )

        compose.activityRule.scenario.onActivity { it.onBackPressedDispatcher.onBackPressed() }
    }

    /** The bar hides itself after 6 s; tap (off-center: a dead feed shows Reload in the middle) until it is up. */
    private fun revealBar(ready: () -> Boolean) {
        fun shown() = compose.onAllNodesWithTag("bat-button-bar").fetchSemanticsNodes().isNotEmpty() && ready()
        repeat(8) {
            try { compose.waitUntil(3_000) { shown() }; return } catch (_: ComposeTimeoutException) { }
            compose.onNodeWithTag("player-status").performTouchInput { click(androidx.compose.ui.geometry.Offset(width * .15f, height * .7f)) }
        }
        assertTrue("player bar never appeared", shown())
    }

    private fun assertPlayerBarBatChipLeftOfStar(): androidx.compose.ui.semantics.SemanticsNode {
        val batBar = compose.onNodeWithTag("bat-button-bar").fetchSemanticsNode()
        val star = compose.onAllNodes(hasContentDescription("Add to Favorites") or hasContentDescription("Remove from Favorites"))
            .fetchSemanticsNodes().first()

        assertEquals(listOf("Batman mode"), batBar.config.getOrNull(SemanticsProperties.ContentDescription))
        assertTrue(
            "bat-button-bar height (${batBar.boundsInRoot.height}) != star height (${star.boundsInRoot.height})",
            abs(batBar.boundsInRoot.height - star.boundsInRoot.height) <= 1f,
        )
        assertTrue(
            "bat-button-bar (${batBar.boundsInRoot.right}) must sit to the left of the star (${star.boundsInRoot.left})",
            batBar.boundsInRoot.right <= star.boundsInRoot.left + 1f,
        )
        return batBar
    }
}
