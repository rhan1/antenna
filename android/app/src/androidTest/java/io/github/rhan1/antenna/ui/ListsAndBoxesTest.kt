package io.github.rhan1.antenna.ui

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.*
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.github.rhan1.antenna.core.CountryMatcher
import io.github.rhan1.antenna.core.GuideFilterState
import io.github.rhan1.antenna.core.guide.GuideProgram
import io.github.rhan1.antenna.routing.RoutingSettings
import io.github.rhan1.antenna.ui.design.AntennaColors
import io.github.rhan1.antenna.ui.design.BatmanChannelPicker
import io.github.rhan1.antenna.ui.design.CountryPicker
import io.github.rhan1.antenna.ui.design.ProgramStrip
import io.github.rhan1.antenna.ui.design.Spec
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Where the filter menus open, which row of a list is lit, and boxes too narrow for text. */
@RunWith(AndroidJUnit4::class)
class ListsAndBoxesTest {
    @get:Rule val compose = mutedComposeRule()

    private val countries = (0 until 40).map { CountryMatcher.Option("C%02d".format(it), "Country %02d".format(it), "", 1) }

    private fun model() = compose.runOnUiThread { ViewModelProvider(compose.activity)[AntennaViewModel::class.java] }
    private fun exists(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().isNotEmpty()

    private fun lit(tag: String): Boolean {
        compose.waitForIdle()
        val pixels = compose.onNodeWithTag(tag).captureToImage().toPixelMap()
        return pixels[4, pixels.height / 2].toArgb() == AntennaColors.teal.toArgb()
    }

    private fun countryList(selected: String) {
        compose.runOnUiThread { compose.activity.setContent { CountryPicker(Spec(), countries, selected, onPick = {}, onDismiss = {}) } }
        compose.waitUntil(10_000) { exists("country-list") }
    }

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

    @Test fun onlyTheHighlightedCountryIsTeal() {
        countryList("C02")
        compose.waitUntil(10_000) { exists("country-row-C02") }
        assertTrue("chosen row is highlighted at opening", lit("country-row-C02"))
        if (exists("country-row-ANY")) assertTrue("Any country is lit beside the chosen one", !lit("country-row-ANY"))
        compose.onNodeWithTag("country-search").performTextInput("Country 0")
        compose.waitUntil(5_000) { !exists("country-row-ANY") }
        assertTrue("first result is highlighted", lit("country-row-C00"))
        assertTrue("chosen row is lit beside the highlighted one", !lit("country-row-C02"))
        compose.onNodeWithTag("country-row-C02").assert(hasAnyDescendant(hasContentDescription("Selected")) or hasContentDescription("Selected"))
    }

    @Test fun countryListOpensAtTheChosenCountry() {
        countryList("C25")
        compose.waitUntil("chosen country in view", 10_000) { exists("country-row-C25") }
        compose.onNodeWithTag("country-row-C25").assertIsDisplayed()
    }

    private fun loaded(): AntennaViewModel {
        val model = model()
        compose.waitUntil(420_000) { model.repository.ready.value && model.repository.catalog.value.channels.size > 300 }
        return model
    }

    private fun channels(model: AntennaViewModel, text: String) =
        model.repository.filtered(GuideFilterState(searchText = text), model.prefs.favorites.value, RoutingSettings()).take(200)

    private fun wallList(model: AntennaViewModel, selected: String) {
        compose.runOnUiThread {
            compose.activity.setContent { BatmanChannelPicker(Spec(), model, emptyMap(), selected, onPick = {}, onDismiss = {}) }
        }
        compose.waitUntil(30_000) {
            compose.onAllNodes(SemanticsMatcher("picker rows") {
                it.config.getOrElseNullable(androidx.compose.ui.semantics.SemanticsProperties.TestTag) { null }?.startsWith("batman-picker-row-") == true
            }).fetchSemanticsNodes().isNotEmpty()
        }
    }

    @Test fun onlyTheHighlightedWallChannelIsTeal() {
        val model = loaded()
        val results = channels(model, "news")
        val first = "batman-picker-row-${results[0].id}"
        val chosen = "batman-picker-row-${results[2].id}"
        wallList(model, results[2].id)
        compose.onNodeWithTag("batman-picker-search").performTextInput("news")
        compose.waitUntil(30_000) { exists(first) && exists(chosen) }
        compose.waitUntil(10_000) { lit(first) }
        assertTrue("chosen channel is lit beside the highlighted one", !lit(chosen))
    }

    @Test fun wallListOpensAtTheChosenChannel() {
        val model = loaded()
        val chosen = channels(model, "")[40].id
        wallList(model, chosen)
        compose.waitUntil("chosen channel in view", 15_000) { exists("batman-picker-row-$chosen") }
        compose.onNodeWithTag("batman-picker-row-$chosen").assertIsDisplayed()
        assertTrue("chosen channel is highlighted at opening", lit("batman-picker-row-$chosen"))
    }

    @Test fun veryShortProgramsStayEmpty() {
        val minute = 60_000L
        fun program(title: String, from: Int, to: Int) = GuideProgram(title = title, startMillis = from * minute, stopMillis = to * minute)
        val programs = listOf(program("Ends soon", -20, 4), program("Long show", 4, 34), program("Tiny show", 34, 39), program("Ten minutes", 39, 49))
        compose.runOnUiThread {
            compose.activity.setContent {
                val spec = Spec()
                val slotPx = with(LocalDensity.current) { spec.slotWidth.toPx() }
                ProgramStrip(spec, true, programs, 0L, 10 * minute, 0f, slotPx, Modifier.fillMaxWidth().height(64.dp))
            }
        }
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Long show").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Ten minutes").assertExists()
        compose.onNodeWithText("Tiny show").assertDoesNotExist()
        compose.onNodeWithText("Ends soon").assertDoesNotExist()
    }
}
