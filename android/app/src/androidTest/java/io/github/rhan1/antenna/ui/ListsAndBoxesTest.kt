package io.github.rhan1.antenna.ui

import androidx.activity.compose.setContent
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.test.*
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.github.rhan1.antenna.core.GuideFilterState
import io.github.rhan1.antenna.ui.design.AntennaColors
import io.github.rhan1.antenna.ui.design.Spec
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Where the filter menus open, which row of a list is lit, and boxes too narrow for text. */
@RunWith(AndroidJUnit4::class)
class ListsAndBoxesTest {
    @get:Rule val compose = mutedComposeRule()

    private fun model() = compose.runOnUiThread { ViewModelProvider(compose.activity)[AntennaViewModel::class.java] }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()

    @Test fun filterMenuStartsBelowItsButton() {
        compose.waitUntil(90_000) { exists("pill-quality") }
        compose.onNodeWithTag("pill-quality").performScrollTo()
        val button = compose.onNodeWithTag("pill-quality").fetchSemanticsNode()
        val density = button.layoutInfo.density.density
        // The visible button is 36 dp high, centered in the touch area.
        val visibleBottom = button.positionOnScreen.y + button.size.height / 2f + 18f * density
        compose.onNodeWithTag("pill-quality").performClick()
        compose.waitUntil(10_000) { exists("quality-option-0") }
        compose.waitForIdle()
        // The first entry sits under the menu's own 5 dp padding.
        val menuTop = compose.onNodeWithTag("quality-option-0").fetchSemanticsNode().positionOnScreen.y - 5f * density
        val gap = (menuTop - visibleBottom) / density
        assertTrue("menu starts $gap dp below the visible button", gap in 3f..5f)
    }
}
