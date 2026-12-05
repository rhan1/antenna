package io.github.rhan1.antenna.core

import org.junit.Assert.assertEquals
import org.junit.Test

class DirectoryFilterTest {
    @Test fun filtersExactCountryFavoritesAndSearchTokens() {
        val rows = listOf(Channel("a", "British News", country = "GB", streams = emptyList()), Channel("b", "British Sports", country = "GB", streams = emptyList()), Channel("c", "British News", country = "UK", streams = emptyList()))
        val data = DirectoryData(); val index = DirectoryIndex.build(rows, data, emptyList())
        fun apply(f: GuideFilterState, fav: List<String> = emptyList()) = DirectoryFilter.apply(rows, f, data, index, fav) { false }.map { it.id }
        assertEquals(listOf("a", "b"), apply(GuideFilterState(country = "GB")))
        assertEquals(listOf("b", "a"), apply(GuideFilterState(favoritesOnly = true), listOf("b", "a")))
        assertEquals(listOf("a"), apply(GuideFilterState(searchText = "brit news", country = "GB")))
    }
}
