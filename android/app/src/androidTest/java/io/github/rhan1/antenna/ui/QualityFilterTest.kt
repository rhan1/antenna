package io.github.rhan1.antenna.ui

import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.*
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.github.rhan1.antenna.core.GuideFilterState
import io.github.rhan1.antenna.core.effectiveLines
import io.github.rhan1.antenna.routing.RoutingSettings
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class QualityFilterTest {
    @get:Rule val compose = mutedComposeRule()
    private lateinit var model: AntennaViewModel
    private lateinit var original: GuideFilterState
    @Before fun reset() { compose.runOnUiThread { model = ViewModelProvider(compose.activity)[AntennaViewModel::class.java]; original = model.prefs.filter.value; model.prefs.setFilter(GuideFilterState()) } }
    @After fun restore() { model.repository.availability.setPaused(false); compose.runOnUiThread { model.prefs.setFilter(original) } }
    @Test fun qualityOptionsAndRows() {
        compose.waitUntil(90_000) { model.repository.ready.value }
        model.repository.availability.setPaused(true)
        compose.waitForIdle()
        openQuality()
        listOf(0, 2160, 1080, 720).forEach { compose.onNodeWithTag("quality-option-$it").assertExists() }
        compose.onNodeWithTag("quality-option-1080").performClick()
        compose.onNodeWithText("Quality: Full HD").assertExists()
        assertRowsOrEmpty(1080)
        compose.runOnUiThread {
            val categories = model.repository.catalog.value.categories
            val base = model.prefs.filter.value.copy(minQualityLines = 2160)
            val category = categories.firstOrNull { model.repository.filtered(base.copy(category = it.id), model.prefs.favorites.value, RoutingSettings()).isEmpty() } ?: categories.firstOrNull()
            model.prefs.setFilter(model.prefs.filter.value.copy(category = category?.id))
        }
        openQuality()
        compose.onNodeWithTag("quality-option-2160").performClick()
        assertRowsOrEmpty(2160)
    }
    private fun openQuality() { compose.onNodeWithTag("pill-quality").performScrollTo().performClick() }
    private fun rows() = compose.onAllNodes(SemanticsMatcher("guide rows") {
        it.config.getOrNull(SemanticsProperties.TestTag)?.startsWith("guide-row-") == true
    }, useUnmergedTree = true).fetchSemanticsNodes().filter { node -> compose.onNodeWithTag(node.config[SemanticsProperties.TestTag], useUnmergedTree = true).isDisplayed() }
    private fun assertRowsOrEmpty(min: Int) {
        compose.waitUntil(45_000) {
            val visible = rows()
            visible.isNotEmpty() && visible.all { node ->
                val id = node.config[SemanticsProperties.TestTag].removePrefix("guide-row-")
                model.repository.channel(id)?.let { effectiveLines(it, model.repository.availability::verifiedLines) >= min } == true
            } || compose.onAllNodesWithTag("guide-empty").fetchSemanticsNodes().isNotEmpty()
        }
        if (rows().isEmpty() && min == 2160) compose.onNodeWithTag("guide-empty").assertTextContains("No 4K channels", substring = true)
        rows().forEach { node ->
            val id = node.config[SemanticsProperties.TestTag].removePrefix("guide-row-")
            val channel = requireNotNull(model.repository.channel(id))
            val lines = effectiveLines(channel, model.repository.availability::verifiedLines)
            assertTrue(lines >= min)
            if (!model.repository.availability.isUnavailable(channel, RoutingSettings())) compose.onNodeWithTag("quality-text-$id", useUnmergedTree = true).assertTextContains("${lines}p", substring = true)
        }
    }
}
