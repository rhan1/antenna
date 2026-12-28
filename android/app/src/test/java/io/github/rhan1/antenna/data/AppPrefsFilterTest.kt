package io.github.rhan1.antenna.data

import android.content.Context
import io.github.rhan1.antenna.core.GuideFilterState
import io.github.rhan1.antenna.player.TestApplication
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Tests real AppPrefs filter persistence across simulated app restarts. */
class AppPrefsFilterTest {
    @get:Rule val folder = TemporaryFolder()

    // tablet-13
    @Test fun searchTextIsNotSavedAcrossRestartWhileOtherFiltersStay() {
        val app = TestApplication(folder.root)
        val first = AppPrefs(app)
        val active = GuideFilterState(
            searchText = "cnn",
            favoritesOnly = true,
            hasGuideOnly = true,
            hideUnavailable = true,
            region = "AMER",
            country = "US",
            category = "news",
            language = "eng",
            minQualityLines = 1080,
        )
        first.setFilter(active)
        assertEquals("live filter keeps search text while typing", "cnn", first.filter.value.searchText)

        val restarted = AppPrefs(app)
        assertEquals("search word must not survive a restart", "", restarted.filter.value.searchText)
        assertEquals("other filters must stay saved across a restart", active.copy(searchText = ""), restarted.filter.value)
    }

    // tablet-13
    @Test fun previouslySavedSearchTextIsClearedOnStart() {
        val app = TestApplication(folder.root)
        val legacy = GuideFilterState(searchText = "cnn", country = "GB", hasGuideOnly = true)
        app.getSharedPreferences("antenna", Context.MODE_PRIVATE)
            .edit().putString("filter", Json.encodeToString(legacy)).apply()

        val prefs = AppPrefs(app)
        assertEquals("old saved search word must be dropped on launch", "", prefs.filter.value.searchText)
        assertEquals("GB", prefs.filter.value.country)
        assertTrue(prefs.filter.value.hasGuideOnly)
    }

    @Test fun startsOnTheUnitedStatesUntilACountryIsPicked() {
        val app = TestApplication(folder.root)
        fun shown() = AppPrefs(app).filter.value.withDefaultCountry().country
        assertEquals("fresh install", "US", shown())
        // Saved by a version before the default existed.
        app.getSharedPreferences("antenna", Context.MODE_PRIVATE).edit().putString("filter", """{"hideUnavailable":true}""").apply()
        assertEquals("update without a picked country", "US", shown())
        assertTrue("the update keeps the other filters", AppPrefs(app).filter.value.hideUnavailable)
        app.getSharedPreferences("antenna", Context.MODE_PRIVATE).edit().putString("filter", """{"country":"GB"}""").apply()
        assertEquals("update with a picked country", "GB", shown())
        AppPrefs(app).setFilter(GuideFilterState(countryChosen = true))
        assertNull("All Countries survives a restart", shown())
        AppPrefs(app).setFilter(GuideFilterState(region = "EUR", countryChosen = true))
        assertNull("a region is not narrowed", shown())
        assertNull("search covers every country", GuideFilterState(searchText = "bbc").withDefaultCountry().country)
        assertNull("Favorites covers every country", GuideFilterState(favoritesOnly = true).withDefaultCountry().country)
    }
}
