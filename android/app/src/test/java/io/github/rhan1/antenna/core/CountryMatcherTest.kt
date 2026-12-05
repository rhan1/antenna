package io.github.rhan1.antenna.core

import org.junit.Assert.assertEquals
import org.junit.Test

class CountryMatcherTest {
    private val options = listOf(
        CountryMatcher.Option("AE", "United Arab Emirates", "", 5), CountryMatcher.Option("GB", "United Kingdom", "", 9), CountryMatcher.Option("US", "United States", "", 20),
        CountryMatcher.Option("CI", "Côte d'Ivoire", "", 2), CountryMatcher.Option("IN", "India", "", 30), CountryMatcher.Option("ID", "Indonesia", "", 7), CountryMatcher.Option("FR", "France", "", 4),
    )
    private fun codes(q: String) = CountryMatcher.rank(options, q).map { it.code }
    @Test fun testEmptyQueryKeepsOrder() { assertEquals(options.map { it.code }, codes("")) }
    @Test fun testCodeAndAliasFirst() {
        assertEquals("US", codes("us").firstOrNull())
        assertEquals("GB", codes("UK").firstOrNull())
        assertEquals("US", codes("usa").firstOrNull())
    }
    @Test fun testPrefixBeforeSubstring() { assertEquals(listOf("IN", "ID"), codes("ind")) }
    @Test fun testWordPrefix() { assertEquals(listOf("GB"), codes("kingdom")) }
    @Test fun testDiacriticsIgnored() { assertEquals(listOf("CI"), codes("cote")) }
    @Test fun testNoMatch() { assertEquals(emptyList<String>(), codes("zzz")) }
}
