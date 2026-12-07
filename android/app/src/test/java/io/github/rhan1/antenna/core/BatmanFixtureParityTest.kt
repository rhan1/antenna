package io.github.rhan1.antenna.core

import java.io.File
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Test

class BatmanFixtureParityTest {
    @Serializable data class Channel(val id: String, val language: String)
    @Serializable data class Country(val name: String, val channels: List<Channel>)
    @Serializable data class LayoutCase(val name: String? = null, val width: Double, val height: Double, val columns: Int, val rows: Int, val pixelWidth: Double? = null, val pixelHeight: Double? = null)
    @Serializable data class Fixture(val coreCount: Int, val countries: List<Country>, val layoutCases: List<LayoutCase>)
    @Test fun fixtureParity() {
        val direct = File("../../Resources/batman-lineup.json")
        val file = if (direct.isFile) direct else generateSequence(File(System.getProperty("user.dir")).absoluteFile) { it.parentFile }
            .map { File(it, "Resources/batman-lineup.json") }.first { it.isFile }
        val fixture = Json.decodeFromString<Fixture>(file.readText())
        val countries = BatmanLineup.countries.map { c -> Country(c.name, c.channels.map { Channel(it.first, it.second) }) }
        assertEquals(fixture.coreCount, BatmanLineup.CORE_COUNT)
        assertEquals(fixture.countries, countries)
        val mutated = fixture.countries.toMutableList(); java.util.Collections.swap(mutated, 0, 1)
        assertNotEquals(mutated, countries)
        for (case in fixture.layoutCases) {
            val grid = BatmanLayout.grid(case.width, case.height)
            assertEquals(case.columns, grid.columns); assertEquals(case.rows, grid.rows)
            // Fractional dp sizes are laid out in whole pixels on the device; coverage is checked there.
            val pw = case.pixelWidth ?: case.width; val ph = case.pixelHeight ?: case.height
            assertTrue(BatmanLayout.coversExactly(BatmanLayout.tileRects(grid.columns, grid.rows, pw, ph), pw, ph))
        }
    }
}
