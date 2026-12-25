package io.github.rhan1.antenna.core

import org.junit.Assert.assertEquals
import org.junit.Test

class CountryMatcherTest {
    private val options = listOf(
        CountryMatcher.Option("AE", "United Arab Emirates", "", 5), CountryMatcher.Option("UK", "United Kingdom", "", 9), CountryMatcher.Option("US", "United States", "", 20),
        CountryMatcher.Option("CI", "Côte d'Ivoire", "", 2), CountryMatcher.Option("IN", "India", "", 30), CountryMatcher.Option("ID", "Indonesia", "", 7), CountryMatcher.Option("FR", "France", "", 4),
    )
    private fun codes(q: String) = CountryMatcher.rank(options, q).map { it.code }
    @Test fun testEmptyQueryKeepsOrder() { assertEquals(options.map { it.code }, codes("")) }
    @Test fun testCodeAndAliasFirst() {
        assertEquals("US", codes("us").firstOrNull())
        assertEquals("UK", codes("UK").firstOrNull())
        assertEquals("US", codes("usa").firstOrNull())
    }
    @Test fun testPrefixBeforeSubstring() { assertEquals(listOf("IN", "ID"), codes("ind")) }
    @Test fun testWordPrefix() { assertEquals(listOf("UK"), codes("kingdom")) }
    @Test fun testDiacriticsIgnored() { assertEquals(listOf("CI"), codes("cote")) }
    @Test fun testNoMatch() { assertEquals(emptyList<String>(), codes("zzz")) }

    // Names and codes as the live channel list spells them.
    private val listed = listOf("UK" to "United Kingdom", "US" to "United States", "TR" to "Turkiye", "MO" to "Macao", "MM" to "Myanmar")
    private val shortcuts = mapOf("britain" to "UK", "England" to "UK", "gb" to "UK", "uk" to "UK", "usa" to "US", "turkey" to "TR", "Macau" to "MO", "burma" to "MM")

    @Test fun testShortcutsUseTheListsOwnCodes() {
        val rows = listed.map { CountryMatcher.Option(it.first, it.second, "", 1) }
        for ((query, code) in shortcuts) assertEquals(query, code, CountryMatcher.rank(rows, query).firstOrNull()?.code)
        for ((prefix, code) in mapOf("turke" to "TR", "engl" to "UK", "brit" to "UK", "burm" to "MM")) {
            assertEquals(prefix, code, CountryMatcher.rank(rows, prefix).firstOrNull()?.code)
        }
    }

    @Test fun testChannelSearchUsesTheSameShortcuts() {
        val channels = listed.map { Channel(it.first, "Station ${it.first}", country = it.first, categories = listOf("news"), streams = emptyList()) }
        val index = DirectoryIndex.build(channels, DirectoryData(), listed.map { CatalogCountry(it.first, it.second, "") })
        for ((query, code) in shortcuts) {
            val filtered = DirectoryFilter.apply(channels, GuideFilterState(searchText = query), DirectoryData(), index, emptyList()) { false }
            assertEquals("guide filter: $query", listOf(code), filtered.map { it.id })
            assertEquals("ranking: $query", listOf(code), PopularityRanking.rank(channels, query, PopularityContext()).map { it.id })
        }
        for ((query, code) in mapOf("usa news" to "US", "england news" to "UK", "turkey news" to "TR")) {
            val filtered = DirectoryFilter.apply(channels, GuideFilterState(searchText = query), DirectoryData(), index, emptyList()) { false }
            assertEquals("guide filter: $query", listOf(code), filtered.map { it.id })
            assertEquals("ranking: $query", listOf(code), PopularityRanking.rank(channels, query, PopularityContext()).map { it.id })
        }
    }
}
