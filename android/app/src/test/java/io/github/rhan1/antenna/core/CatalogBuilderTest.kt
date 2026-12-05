package io.github.rhan1.antenna.core

import org.junit.Assert.*
import org.junit.Test

internal fun fixture(name: String): String = requireNotNull(CatalogBuilderTest::class.java.getResource("/fixtures/$name.json")).readText()
internal fun fixtureCatalog() = CatalogBuilder.build(fixture("channels"), fixture("feeds"), fixture("streams"), fixture("logos"), fixture("categories"), fixture("countries"))
class CatalogBuilderTest {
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
