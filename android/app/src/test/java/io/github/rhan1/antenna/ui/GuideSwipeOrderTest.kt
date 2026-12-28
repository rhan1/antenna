package io.github.rhan1.antenna.ui

import androidx.compose.foundation.lazy.LazyListState
import io.github.rhan1.antenna.core.Catalog
import io.github.rhan1.antenna.core.CatalogCountry
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.DirectoryData
import io.github.rhan1.antenna.core.GuideFilterState
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.data.AntennaRepository
import io.github.rhan1.antenna.data.CatalogSnapshotCodec
import io.github.rhan1.antenna.data.CatalogStore
import io.github.rhan1.antenna.player.TestApplication
import io.github.rhan1.antenna.routing.RoutingSettings
import io.github.rhan1.antenna.ui.design.GuideListState
import io.github.rhan1.antenna.ui.design.clearedFilter
import io.github.rhan1.antenna.ui.design.guideVisibility
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import java.io.File
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Tests the real GuideListState, AntennaRepository, AppPrefs history and PopularityRanking together. */
class GuideSwipeOrderTest {
    @get:Rule val folder = TemporaryFolder()

    private fun repositoryWithChannels(count: Int = 20): AntennaRepository = runBlocking {
        val app = TestApplication(folder.root)
        val now = System.currentTimeMillis()
        val channels = (0 until count).map { i ->
            val name = "Channel %02d".format(i)
            Channel("ch-$i", name, country = if (i % 2 == 0) "US" else "GB", streams = listOf(StreamSource("https://example.org/$i.m3u8")))
        }
        val catalog = Catalog(
            channels = channels,
            countries = listOf(CatalogCountry("US", "United States", ""), CatalogCountry("GB", "United Kingdom", "")),
            fetchedAtMillis = now,
        )
        val directory = DirectoryData(fetchedAtMillis = now)
        val snapshot = CatalogStore.Snapshot(catalog, directory)
        val snapshotFile = File(app.filesDir, "catalog/built-v2.bin").apply { parentFile?.mkdirs() }
        snapshotFile.outputStream().buffered().use { CatalogSnapshotCodec.write(snapshot, it) }

        val repo = AntennaRepository(app)
        repo.prefs.setFavorites(emptyList())
        repo.start()
        assertEquals(count, repo.catalog.value.channels.size)
        repo
    }

    @Test fun foregroundChecksCatalogAgainAtTheDailyBoundary() = runBlocking {
        val repo = repositoryWithChannels()
        val original = repo.catalog.value
        val fetched = original.fetchedAtMillis!!
        val visible = original.copy(channels = original.channels.take(1))
        (repo.catalog as MutableStateFlow).value = visible
        coroutineScope { repo.guideVisibility(true, this, fetched + CatalogStore.REFRESH_MILLIS - 1) }
        assertEquals(visible, repo.catalog.value)
        coroutineScope { repo.guideVisibility(true, this, fetched + CatalogStore.REFRESH_MILLIS) }
        assertEquals(original.channels.size, repo.catalog.value.channels.size)
    }

    // tablet-8
    @Test fun fullScreenSwipeWalksDownListWithoutBouncingBackAndForth() {
        val repo = repositoryWithChannels(20)
        val state = GuideListState(repo)
        val filter = GuideFilterState()

        val initial = state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = true)
        assertEquals(20, initial.size)

        // Start on the sixth channel (non-favorite) and open full screen.
        var current = initial[5]
        state.onFullScreen(true)
        state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = false)

        val visited = mutableListOf<String>()
        repeat(10) {
            val next = requireNotNull(state.adjacent(current.id, +1))
            visited += next.id
            current = next
            // Playback succeeds: channel counts as watched and triggers availability update.
            repo.prefs.noteWatched(current.id)
            repo.availability.recordPlayback(current.id, true, null)
            state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = false)
        }

        val expected = initial.subList(6, 16).map { it.id }
        assertEquals("swiping up 10 times must walk down the list", expected, visited)
    }

    // tablet-8
    @Test fun tappedRowStaysInPlaceUntilGuideReopensOrFilterChanges() {
        val repo = repositoryWithChannels(20)
        val state = GuideListState(repo)
        val filter = GuideFilterState(hideUnavailable = true)

        val initial = state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = true)
        val tapped = initial[5]

        // Tap row 6 in the guide: playback succeeds, watch history and availability update.
        repo.prefs.noteWatched(tapped.id)
        repo.availability.recordPlayback(tapped.id, true, null)
        val whileOpen = state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = true)
        assertEquals("tapped row must not jump away while the guide stays open", tapped.id, whileOpen[5].id)

        // Leave guide (full screen) and return to guide: now it re-sorts with the new watch history.
        state.onFullScreen(true)
        state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = false)
        state.onFullScreen(false)
        val afterReopen = state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = true)
        assertEquals("reopening the guide must sort with updated watch history", tapped.id, afterReopen[0].id)

        // Tap another US channel, then change filter to US: changing the filter re-sorts too.
        val anotherUS = afterReopen.first { it.country == "US" && it.id != tapped.id && afterReopen.indexOf(it) > 2 }
        repo.prefs.noteWatched(anotherUS.id)
        repo.prefs.noteWatched(anotherUS.id)
        val filtered = state.computeRows(filter.copy(country = "US"), emptyList(), routing = RoutingSettings(), guideOpen = true)
        assertEquals("filtering the guide must sort with updated watch history", anotherUS.id, filtered[0].id)
    }

    // tablet-8
    @Test fun fullScreenSwipeStepsBackwardAndWraps() {
        val repo = repositoryWithChannels(6)
        val state = GuideListState(repo)
        val filter = GuideFilterState()

        val initial = state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = true)
        state.onFullScreen(true)

        val prev = requireNotNull(state.adjacent(initial[0].id, -1))
        assertEquals(initial.last().id, prev.id)
        repo.prefs.noteWatched(prev.id)
        state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = false)

        val back = requireNotNull(state.adjacent(prev.id, +1))
        assertEquals(initial[0].id, back.id)
    }

    /** One failed play is only a first sign; with an earlier one on file the next counts. */
    private fun everyChannelFailedAMinuteAgo(count: Int) {
        val minuteAgo = System.currentTimeMillis() - 60_000
        File(TestApplication(folder.root).filesDir, "availability.json").writeText((0 until count).joinToString(",", "{", "}") {
            "\"ch-$it\":{\"status\":\"UNKNOWN\",\"checkedAt\":$minuteAgo,\"firstFailureAt\":$minuteAgo}" })
    }

    // tablet-8
    @Test fun fullScreenSwipeContinuesPastChannelThatBecomesUnavailable() {
        everyChannelFailedAMinuteAgo(8)
        val repo = repositoryWithChannels(8)
        val state = GuideListState(repo)
        val filter = GuideFilterState(hideUnavailable = true)

        val initial = state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = true)
        state.onFullScreen(true)
        state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = false)

        val current = initial[2]
        val next = requireNotNull(state.adjacent(current.id, +1))
        assertEquals(initial[3].id, next.id)

        // The swiped channel fails playback and becomes unavailable while hideUnavailable is on.
        repo.availability.recordPlayback(next.id, false, 404)
        assertTrue(repo.availability.isUnavailable(next, RoutingSettings()))
        state.computeRows(filter, emptyList(), routing = RoutingSettings(), guideOpen = false)

        val afterDead = requireNotNull(state.adjacent(next.id, +1))
        assertEquals("frozen full-screen list must step to the next channel instead of resetting to row 0", initial[4].id, afterDead.id)
    }

    // avail-1
    @Test fun theListNamesTheRowsItHides() {
        everyChannelFailedAMinuteAgo(6)
        val repo = repositoryWithChannels(6)
        val state = GuideListState(repo)
        val hide = GuideFilterState(hideUnavailable = true)
        fun compute(filter: GuideFilterState) = state.computeRows(filter, emptyList(), RoutingSettings(), guideOpen = true).map { it.id }
        val order = compute(hide)
        assertEquals(emptyList<Channel>(), state.hidden)
        for (id in listOf("ch-4", "ch-1", "ch-2")) repo.availability.recordPlayback(id, false, 404)
        val gone = setOf("ch-4", "ch-1", "ch-2")
        assertEquals(order - gone, compute(hide))
        assertEquals("in the list's order", order.filter { it in gone }, state.hidden.map { it.id })
        compute(hide.copy(country = "GB"))
        assertEquals("only of the current list", listOf("ch-1"), state.hidden.map { it.id })
        assertEquals("switch off", 6, compute(GuideFilterState()).size)
        assertEquals(emptyList<Channel>(), state.hidden)
    }

    // guide-20
    @Test fun unavailableFavoritesStayInTheirPlaceInFavorites() {
        everyChannelFailedAMinuteAgo(6)
        val repo = repositoryWithChannels(6)
        val state = GuideListState(repo)
        val starred = listOf("ch-4", "ch-1", "ch-2")
        fun compute(filter: GuideFilterState) = state.computeRows(filter, starred, RoutingSettings(), guideOpen = true).map { it.id }
        val favorites = GuideFilterState(favoritesOnly = true, hideUnavailable = true)
        val order = compute(favorites)
        assertEquals(starred.toSet(), order.toSet())
        for (id in listOf("ch-1", "ch-3")) repo.availability.recordPlayback(id, false, 404)
        assertTrue(repo.availability.isUnavailable(repo.channel("ch-1")!!, RoutingSettings()))
        assertEquals("an unavailable favorite stays in its place", order, compute(favorites))
        assertEquals("nothing is hidden in Favorites", emptyList<Channel>(), state.hidden)
        assertEquals("the other filters still work", listOf("ch-1"), compute(favorites.copy(country = "GB")))
        assertEquals("outside Favorites it is hidden", setOf("ch-0", "ch-2", "ch-4", "ch-5"), compute(favorites.copy(favoritesOnly = false)).toSet())
        assertEquals(setOf("ch-1", "ch-3"), state.hidden.map { it.id }.toSet())
    }

    // RB-10
    @Test fun aNewSearchOrFilterShowsTheListFromTheTop() {
        val state = GuideListState(repositoryWithChannels(2))
        val list = LazyListState(17, 8)
        fun place() = list.firstVisibleItemIndex to list.firstVisibleItemScrollOffset

        state.showRows(GuideFilterState(), list)
        assertEquals("coming back to the guide keeps the place", 17 to 8, place())
        state.showRows(GuideFilterState(), list)
        state.showRows(GuideFilterState(hideUnavailable = true), list)
        assertEquals("Hide unavailable keeps the place", 17 to 8, place())
        state.showRows(GuideFilterState(hideUnavailable = true, searchText = "news"), list)
        assertEquals("a search starts at its best match", 0 to 0, place())

        val other = GuideListState(repositoryWithChannels(2))
        val scrolled = LazyListState(17, 8)
        other.showRows(GuideFilterState(), scrolled)
        other.showRows(GuideFilterState(country = "US"), scrolled)
        assertEquals("a filter starts at the top", 0, scrolled.firstVisibleItemIndex)
    }

    // RB-12
    @Test fun clearFiltersKeepsHideUnavailableUnlessNothingWouldBeLeft() {
        everyChannelFailedAMinuteAgo(3)
        val repo = repositoryWithChannels(3)
        val hide = GuideFilterState(hideUnavailable = true)
        val routing = RoutingSettings()
        repo.availability.recordPlayback("ch-0", false, 404)
        assertEquals("clearing a search should keep Hide unavailable on", hide,
            repo.clearedFilter(hide.copy(searchText = "zzzz", country = "US"), routing))
        assertEquals(GuideFilterState(), repo.clearedFilter(GuideFilterState(searchText = "zzzz"), routing))

        repo.availability.recordPlayback("ch-1", false, 404)
        repo.availability.recordPlayback("ch-2", false, 404)
        assertEquals("every channel is hidden: the switch goes off too", GuideFilterState(),
            repo.clearedFilter(hide.copy(searchText = "zzzz"), routing))
        assertEquals(GuideFilterState(), repo.clearedFilter(hide, routing))
    }

    @Test fun aNewFavoriteStaysInItsPlaceOnATvUntilTheGuideOpensAgain() {
        val filter = GuideFilterState()
        for (tv in listOf(true, false)) {
            val state = GuideListState(repositoryWithChannels(), keepsPlaces = tv)
            fun rows(favorites: List<String>, open: Boolean = true, by: GuideFilterState = filter) = state.computeRows(by, favorites, RoutingSettings(), open).map { it.id }
            val before = rows(emptyList())
            val low = before[12]
            assertEquals("tv=$tv", if (tv) 12 else 0, rows(listOf(low)).indexOf(low))
            assertEquals("only favorites", listOf(low), rows(listOf(low), by = filter.copy(favoritesOnly = true)))
            rows(listOf(low), open = false)
            assertEquals("the guide opens again", low, rows(listOf(low)).first())
        }
    }
}
