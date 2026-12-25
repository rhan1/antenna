package io.github.rhan1.antenna.core

import java.io.File
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Test

class BatmanLineupTest {
    @Serializable data class SharedCase(
        val name: String,
        val count: Int,
        val overrides: Map<String, String> = emptyMap(),
        val failed: List<String> = emptyList(),
        val unplayable: List<String> = emptyList(),
        val expectedIDs: List<String>,
    )
    @Serializable data class SharedCasesFixture(val cases: List<SharedCase>)

    @Test fun sharedLineupReplacementCases() {
        val direct = File("../../Tests/Fixtures/batman-lineup-cases.json")
        val file = if (direct.isFile) direct else generateSequence(File(System.getProperty("user.dir")).absoluteFile) { it.parentFile }
            .map { File(it, "Tests/Fixtures/batman-lineup-cases.json") }.first { it.isFile }
        val fixture = Json.decodeFromString<SharedCasesFixture>(file.readText())
        assertTrue(fixture.cases.isNotEmpty())
        for (item in fixture.cases) {
            val overrides = item.overrides.entries.mapNotNull { (k, v) -> k.toIntOrNull()?.let { it to v } }.toMap()
            val unplayable = item.unplayable.toSet()
            val resolved = BatmanLineup.resolve(count = item.count, overrides = overrides, isPlayable = { id ->
                id !in unplayable && item.failed.none { BatmanLineup.sameChannel(it, id) }
            })
            assertEquals(item.name, item.expectedIDs, resolved.slots.map { it.id })
            for (failed in item.failed) {
                assertFalse("${item.name}: failed channel $failed returned",
                    resolved.slots.any { BatmanLineup.sameChannel(it.id, failed) })
            }
        }
    }

    @Test fun lineup() {
        val core = listOf("United States", "Mexico", "Brazil", "United Kingdom", "France", "Germany", "Russia", "Ukraine", "Qatar", "Saudi Arabia", "Israel", "Turkey", "Iran", "South Africa", "Egypt", "China", "Japan", "India", "Singapore", "Australia")
        val extras = listOf("South Korea", "Nigeria", "Indonesia", "Spain", "Kenya", "Italy")
        assertEquals(core, BatmanLineup.coreCountries); assertEquals(extras, BatmanLineup.extraCountries)
        assertFalse("Canada" in BatmanLineup.regions)
        assertFalse(BatmanLineup.defaultEntries.any { it.id in listOf("CBCNewsNetwork.ca@SD", "ABCNewsLive1.us@SD", "CNN.us@SD") })
        val laptopTiles = BatmanLayout.grid(1800.0, 1169.0).tiles.size
        assertEquals(20, laptopTiles)
        val laptop = BatmanLineup.resolve(laptopTiles, isPlayable = { true })
        assertEquals(core, laptop.slots.map { it.region }); assertEquals("CNNInternational.us@NorthAmerica", laptop.slots.first().id)
        val projector = BatmanLineup.resolve(BatmanLayout.grid(3840.0, 2160.0).tiles.size, isPlayable = { true })
        assertEquals(core + extras.take(5), projector.slots.map { it.region })
        assertEquals(core.take(9), BatmanLineup.resolve(9, isPlayable = { true }).slots.map { it.region })
        val fallback = BatmanLineup.resolve(20, isPlayable = { !it.startsWith("CNNInternational.us@") })
        assertEquals("NBCNewsNOW.us@SD", fallback.slots.first().id)
        assertEquals(listOf("CNNInternational.us@NorthAmerica", "CNNInternational.us@Europe"), fallback.skipped)
        val noRussia = BatmanLineup.resolve(20, isPlayable = { it !in listOf("RT.ru@HD", "RT.ru@SD", "360News.ru@SD") })
        assertFalse(noRussia.slots.any { it.region == "Russia" }); assertEquals("Ukraine", noRussia.slots[6].region); assertEquals("South Korea", noRussia.slots.last().region)
        val overrides = BatmanLineup.resolve(20, overrides = mapOf(0 to "NHKWorldJapan.jp@HD"), isPlayable = { true }, regionFor = { "Japan" })
        assertEquals("NHKWorldJapan.jp@HD", overrides.slots[0].id); assertEquals("Japan", overrides.slots[0].region); assertEquals("en", overrides.slots[0].language); assertTrue(overrides.slots[0].isOverride)
        assertEquals(1, overrides.slots.count { BatmanLineup.sameChannel(it.id, "NHKWorldJapan.jp@SD") })
        val kept = BatmanLineup.resolve(1, overrides = mapOf(0 to "dead"), isPlayable = { it != "dead" })
        assertEquals("dead", kept.slots[0].id); assertTrue(kept.slots[0].isOverride); assertEquals(emptyList<String>(), kept.skipped)
        val full = BatmanLineup.resolve(25, isPlayable = { true }).slots
        assertEquals(25, full.size); assertEquals(full.size, full.map { it.id.substringBefore('@') }.toSet().size)
    }
    @Test fun replacementPrefersCountryThenSpareCountries() {
        val wall = BatmanLineup.resolve(20, isPlayable = { true }).slots.map { it.id }
        assertTrue("BBCNews.uk@NorthAmerica" in wall)
        val entries = BatmanLineup.replacementEntries("United Kingdom", wall)
        assertEquals("SkyNews.ie@SD", entries.first().id)
        assertFalse(entries.any { BatmanLineup.sameChannel(it.id, "BBCNews.uk@UKHD") })
        assertFalse(entries.any { BatmanLineup.sameChannel(it.id, "CNNInternational.us@Other") })
        assertEquals("ArirangTV.kr@HD", entries.drop(1).first().id)
        val russia = BatmanLineup.replacementEntries("Russia", wall)
        assertEquals("360News.ru@SD", russia.first().id); assertEquals("South Korea", russia.drop(1).first().region)
        assertEquals("NBCNewsNOW.us@SD", russia.first { it.region == "United States" }.id)
        assertTrue(russia.indexOfFirst { it.region == "Italy" } < russia.indexOfFirst { it.region == "United States" })
        assertTrue(BatmanLineup.replacementEntries("United Kingdom", emptyList()).any { it.id == "BBCNews.uk@NorthAmerica" })
        assertTrue(BatmanLineup.replacementEntries("United Kingdom", BatmanLineup.defaultEntries.map { it.id }).isEmpty())
    }
}
