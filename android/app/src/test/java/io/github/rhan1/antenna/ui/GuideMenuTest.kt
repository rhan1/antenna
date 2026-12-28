package io.github.rhan1.antenna.ui

import io.github.rhan1.antenna.core.*
import io.github.rhan1.antenna.data.AntennaRepository
import io.github.rhan1.antenna.data.FilterOption
import io.github.rhan1.antenna.player.TestApplication
import io.github.rhan1.antenna.routing.RoutingSettings
import io.github.rhan1.antenna.ui.design.guideMenuOptions
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class GuideMenuTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun countsOffCallerThreadWithoutScoringChannels() = runBlocking {
        val repo = AntennaRepository(TestApplication(folder.root))
        val caller = Thread.currentThread()
        var callerReads = 0
        var streamReads = 0
        val streams = object : AbstractList<StreamSource>() {
            override val size: Int get() { streamReads++; return 1 }
            override fun get(index: Int) = StreamSource("https://example.org/video")
        }
        val en = DirectoryNamedCode("en", "English")
        val fr = DirectoryNamedCode("fr", "French")
        val details = mapOf(
            "a" to ChannelDetails(categories = listOf("news"), languages = listOf(en, en, fr)),
            "b" to ChannelDetails(categories = listOf("music"), languages = listOf(en)),
            "c" to ChannelDetails(categories = listOf("news"), languages = listOf(fr)),
        )
        val counted = object : Map<String, ChannelDetails> by details {
            override fun get(key: String): ChannelDetails? {
                if (Thread.currentThread() === caller) callerReads++
                return details[key]
            }
        }
        val channels = details.keys.map { Channel(it, it, streams = streams) }
        (repo.catalog as MutableStateFlow).value = Catalog(channels)
        (repo.directory as MutableStateFlow).value = DirectoryData(details = counted)
        val filter = GuideFilterState(searchText = "ignored", category = "news", language = "en")
        // Each menu counts under the other filters, but not under its own.
        val expected = listOf(FilterOption("music", "music", 1), FilterOption("news", "news", 1)) to
            listOf(FilterOption("English", "en", 1), FilterOption("French", "fr", 2))
        val options = guideMenuOptions(repo, filter)
        assertEquals(expected, options)
        assertEquals("no channel scoring", 0, streamReads)
        assertEquals("no menu scans on caller", 0, callerReads)
        repo.prefs.setFavorites(listOf("a"))
        val favorites = guideMenuOptions(repo, filter.copy(favoritesOnly = true))
        assertEquals(listOf(FilterOption("news", "news", 1)), favorites.first)
        assertEquals(listOf(FilterOption("English", "en", 1), FilterOption("French", "fr", 1)), favorites.second)
    }

    // guide-20
    @Test fun menusCountUnavailableFavoritesOnlyInFavorites() = runBlocking {
        val minuteAgo = System.currentTimeMillis() - 60_000
        File(TestApplication(folder.root).filesDir, "availability.json").writeText(
            """{"a":{"status":"UNKNOWN","checkedAt":$minuteAgo,"firstFailureAt":$minuteAgo}}""")
        val repo = AntennaRepository(TestApplication(folder.root))
        val channels = listOf("a", "b").map { Channel(it, it, categories = listOf("news"), streams = listOf(StreamSource("https://example.org/$it"))) }
        (repo.catalog as MutableStateFlow).value = Catalog(channels)
        repo.prefs.setFavorites(listOf("a", "b"))
        repo.availability.recordPlayback("a", false, 404)
        assertTrue(repo.availability.isUnavailable(channels[0], RoutingSettings()))
        val hide = GuideFilterState(hideUnavailable = true)
        assertEquals("hidden outside Favorites", 1, guideMenuOptions(repo, hide).first.single().count)
        assertEquals("counted as in the Favorites list", 2, guideMenuOptions(repo, hide.copy(favoritesOnly = true)).first.single().count)
    }
}
