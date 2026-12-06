package io.github.rhan1.antenna.ui

import android.util.Log
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.github.rhan1.antenna.core.GuideFilterState
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class CountryPickerTest {
    @get:Rule val compose = mutedComposeRule()
    private var originalFilter: GuideFilterState? = null

    @Before fun resetFilters() {
        compose.runOnUiThread {
            val prefs = ViewModelProvider(compose.activity)[AntennaViewModel::class.java].prefs
            originalFilter = prefs.filter.value
            prefs.setFilter(GuideFilterState())
        }
    }

    @After fun restoreFilters() {
        originalFilter?.let { filter -> compose.runOnUiThread {
            ViewModelProvider(compose.activity)[AntennaViewModel::class.java].prefs.setFilter(filter)
        } }
    }

    @Test fun typeCountryAndApplyTopMatch() {
        compose.waitUntil(timeoutMillis = 90_000) {
            countText().substringAfter("Today · ").substringBefore(" channels").replace(",", "").toIntOrNull()?.let { it > 100 } == true
        }
        compose.onNodeWithTag("pill-country").performScrollTo().performClick()
        compose.onNodeWithTag("country-search").assertIsFocused().performTextInput("ind")
        compose.waitUntil(timeoutMillis = 5_000) { countryRowTags().size >= 2 }
        assertEquals(listOf("country-row-IN", "country-row-ID"), countryRowTags().take(2))

        compose.onNodeWithTag("country-search").performTextClearance()
        compose.onNodeWithTag("country-search").performTextInput("uk")
        compose.waitUntil(timeoutMillis = 5_000) {
            countryRowTags().firstOrNull() in setOf("country-row-UK", "country-row-GB")
        }
        assertTrue(countryRowTags().first() in setOf("country-row-UK", "country-row-GB"))
        compose.onNodeWithTag("country-search").performImeAction()
        compose.onNodeWithTag("country-search").assertDoesNotExist()
        compose.onNodeWithTag("guide-list").assertIsDisplayed()

        compose.waitUntil(timeoutMillis = 15_000) {
            val rows = displayedGuideRows()
            rows.isNotEmpty() && rows.all { normalizeCountry(it.config.getOrNull(ChannelCountry)) == "GB" }
        }
        val rows = displayedGuideRows()
        assertTrue("At least one British channel must be displayed", rows.isNotEmpty())
        rows.forEach { assertEquals("GB", normalizeCountry(it.config.getOrNull(ChannelCountry))) }
        Log.i("ANTENNA_TEST", "gb_rows=${rows.size} total=${countText()}")
    }

    private fun countryRowTags(): List<String> = compose.onNodeWithTag("country-list", useUnmergedTree = true)
        .onChildren().fetchSemanticsNodes().mapNotNull { it.config.getOrNull(SemanticsProperties.TestTag) }
        .filter { it.startsWith("country-row-") }

    private fun displayedGuideRows() = compose.onAllNodes(SemanticsMatcher("guide rows") {
        it.config.getOrNull(SemanticsProperties.TestTag)?.startsWith("guide-row-") == true
    }, useUnmergedTree = true).fetchSemanticsNodes().filter { node ->
        compose.onNodeWithTag(node.config[SemanticsProperties.TestTag], useUnmergedTree = true).isDisplayed()
    }

    private fun countText(): String = compose.onAllNodesWithTag("channel-count", useUnmergedTree = true)
        .fetchSemanticsNodes().firstOrNull()?.config?.getOrNull(SemanticsProperties.Text)
        ?.joinToString("") { it.text }.orEmpty()

    private fun normalizeCountry(code: String?) = if (code == "UK") "GB" else code
}
