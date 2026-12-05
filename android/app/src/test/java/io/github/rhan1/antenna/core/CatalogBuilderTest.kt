package io.github.rhan1.antenna.core

import org.junit.Assert.*
import org.junit.Test

internal fun fixture(name: String): String = requireNotNull(CatalogBuilderTest::class.java.getResource("/fixtures/$name.json")).readText()
internal fun fixtureCatalog() = CatalogBuilder.build(fixture("channels"), fixture("feeds"), fixture("streams"), fixture("logos"), fixture("categories"), fixture("countries"))
class CatalogBuilderTest {
    @Test fun naturalOrderingMatchesOriginalRunComparator() {
        val parts = Regex("\\d+|\\D+")
        val names = listOf("", "Station 1", "station 01", "Station 2", "Station 10", "News", "News 0", "News 00", "News 0001 A", "News 1 B", "9", "0010", "a1b2", "a1b10", "ABC", "abc", "ab", "á", "I", "i", "İ", "ı")
        fun original(a: String, b: String): Int {
            val x = parts.findAll(a).map { it.value }.toList()
            val y = parts.findAll(b).map { it.value }.toList()
            for (i in 0 until minOf(x.size, y.size)) {
                val l = x[i]; val r = y[i]
                val order = if (l.all(Char::isDigit) && r.all(Char::isDigit)) {
                    val left = l.trimStart('0').ifEmpty { "0" }; val right = r.trimStart('0').ifEmpty { "0" }
                    left.length.compareTo(right.length).takeIf { it != 0 } ?: left.compareTo(right)
                } else l.compareTo(r, ignoreCase = true)
                if (order != 0) return order
            }
            return x.size.compareTo(y.size)
        }
        for (a in names) for (b in names) assertEquals("$a versus $b", original(a, b).compareTo(0), naturalNameComparator.compare(a, b).compareTo(0))
        assertTrue(naturalNameComparator.compare("Station 2", "Station 10") < 0)
    }

    @Test fun streamedFixtureMatchesExpectedCatalog() {
        val inputs = listOf("channels", "feeds", "streams", "logos", "categories", "countries").map {
            requireNotNull(javaClass.getResourceAsStream("/fixtures/$it.json"))
        }
        try {
            val catalog = CatalogBuilder.build(inputs[0], inputs[1], inputs[2], inputs[3], inputs[4], inputs[5])
            assertEquals(fixtureCatalog(), catalog)
            assertEquals(10, catalog.channels.size)
            assertEquals("Station 1", catalog.channels.first { it.id == "Station1.us@main" }.name)
        } finally { inputs.forEach { it.close() } }
    }

    @Test fun streamedRowsSkipInvalidSchemasAndKeepValidNeighbors() {
        val input = """[{}, {"id":7}, {"id":"ok","name":"Valid"}, null]""".byteInputStream()
        input.use { assertEquals(listOf("ok"), rows<CatalogCategory>(it).map { row -> row.id }.toList()) }
    }

    @Test fun buildsLossyPlayableCatalog() {
        val catalog = fixtureCatalog()
        assertEquals(listOf("Adult.us@main", "Station1.us@extra", "Station1.us@main", "Station2.us@main", "Station3.us@main", "Station4.us@main", "Station5.us@main", "Station6.us@main", "Station7.us@main", "Station8.us@main"), catalog.channels.map { it.id })
        val first = catalog.channels.first { it.id == "Station1.us@main" }
        assertEquals("Station 1", first.name)
        assertEquals(listOf("1080p", "720p"), first.streams.map { it.quality })
        assertEquals("https://example.org/feed.png", first.logoUrl)
        assertEquals(1, catalog.channels.first { it.id == "Station2.us@main" }.streams.size)
    }
}
