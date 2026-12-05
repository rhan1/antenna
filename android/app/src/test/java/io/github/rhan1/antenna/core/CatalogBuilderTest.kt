package io.github.rhan1.antenna.core

import org.junit.Assert.*
import org.junit.Test

internal fun fixture(name: String): String = requireNotNull(CatalogBuilderTest::class.java.getResource("/fixtures/$name.json")).readText()
internal fun fixtureCatalog() = CatalogBuilder.build(fixture("channels"), fixture("feeds"), fixture("streams"), fixture("logos"), fixture("categories"), fixture("countries"))
class CatalogBuilderTest {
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
