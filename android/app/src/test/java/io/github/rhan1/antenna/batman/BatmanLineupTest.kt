package io.github.rhan1.antenna.batman

import io.github.rhan1.antenna.core.BatmanLayout
import io.github.rhan1.antenna.core.BatmanLineup
import io.github.rhan1.antenna.core.BatmanLineupEntry
import java.io.File
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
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
        val file = generateSequence(File(System.getProperty("user.dir")!!).absoluteFile) { it.parentFile }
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

    @Test fun androidLineupMatchesSharedJsonFixture() {
        val fixture = loadBatmanFixture()
        assertEquals(fixture.coreCount, BatmanLineup.CORE_COUNT)
        assertEquals(20, BatmanLineup.CORE_COUNT)

        val fixtureRegions = fixture.countries.map { it.name }
        val fixtureCore = fixtureRegions.take(fixture.coreCount)
        val fixtureExtras = fixtureRegions.drop(fixture.coreCount)

        assertEquals(fixtureRegions, BatmanLineup.regions)
        assertEquals(fixtureCore, BatmanLineup.coreCountries)
        assertEquals(fixtureExtras, BatmanLineup.extraCountries)

        val expectedCountries = fixture.countries.map { country ->
            country.name to country.channels.map { it.id to it.language }
        }
        val actualCountries = BatmanLineup.countries.map { it.name to it.channels }
        assertEquals(expectedCountries, actualCountries)
        val swapped = expectedCountries.toMutableList().also { java.util.Collections.swap(it, 0, 1) }
        assertNotEquals(swapped, actualCountries)

        val expectedEntries = fixture.countries.flatMap { country ->
            country.channels.map { BatmanLineupEntry(it.id, country.name, it.language) }
        }
        assertEquals(expectedEntries, BatmanLineup.defaultEntries)
    }

    @Test fun coreAndExtraCountriesMatchOrderAndExcludeRemovedChannels() {
        val core = listOf(
            "United States", "Mexico", "Brazil", "United Kingdom", "France", "Germany", "Russia", "Ukraine",
            "Qatar", "Saudi Arabia", "Israel", "Turkey", "Iran", "South Africa", "Egypt",
            "China", "Japan", "India", "Singapore", "Australia",
        )
        val extras = listOf("South Korea", "Nigeria", "Indonesia", "Spain", "Kenya", "Italy")

        assertEquals(core, BatmanLineup.coreCountries)
        assertEquals(extras, BatmanLineup.extraCountries)
        assertFalse(BatmanLineup.regions.contains("Canada"))
        val removed = setOf("CBCNewsNetwork.ca@SD", "ABCNewsLive1.us@SD", "CNN.us@SD")
        assertFalse(BatmanLineup.defaultEntries.any { it.id in removed })
    }

    @Test fun resolveFollowsScreenCountsAndHandlesFallbacksAndOverrides() {
        val core = BatmanLineup.coreCountries
        val extras = BatmanLineup.extraCountries

        val laptopTiles = BatmanLayout.grid(1800.0, 1169.0).tiles.size
        assertEquals(20, laptopTiles)
        val laptop = BatmanLineup.resolve(count = laptopTiles, isPlayable = { true })
        assertEquals(core, laptop.slots.map { it.region })
        assertEquals("CNNInternational.us@NorthAmerica", laptop.slots.first().id)

        val tabletTiles = BatmanLayout.grid(2960.0 / 1.75, 1848.0 / 1.75).tiles.size
        assertEquals(16, tabletTiles)
        val tablet = BatmanLineup.resolve(count = tabletTiles, isPlayable = { true })
        assertEquals(core.take(16), tablet.slots.map { it.region })

        val projectorTiles = BatmanLayout.grid(3840.0, 2160.0).tiles.size
        val projector = BatmanLineup.resolve(count = projectorTiles, isPlayable = { true })
        assertEquals(core + extras.take(5), projector.slots.map { it.region })
        assertEquals(25, projector.slots.size)
        assertEquals(projector.slots.size, projector.slots.map { it.id.substringBefore('@') }.toSet().size)

        assertEquals(core.take(9), BatmanLineup.resolve(count = 9, isPlayable = { true }).slots.map { it.region })
        assertTrue(BatmanLineup.resolve(count = 0, isPlayable = { true }).slots.isEmpty())

        val fallback = BatmanLineup.resolve(count = 20, isPlayable = { !it.startsWith("CNNInternational.us@") })
        assertEquals("NBCNewsNOW.us@SD", fallback.slots.first().id)
        assertEquals(listOf("CNNInternational.us@NorthAmerica", "CNNInternational.us@Europe"), fallback.skipped)

        val deadRussia = setOf("RT.ru@HD", "RT.ru@SD", "360News.ru@SD")
        val noRussia = BatmanLineup.resolve(count = 20, isPlayable = { it !in deadRussia })
        assertFalse(noRussia.slots.any { it.region == "Russia" })
        assertEquals("Ukraine", noRussia.slots[6].region)
        assertEquals("South Korea", noRussia.slots.last().region)

        val overrides = BatmanLineup.resolve(
            count = 20,
            overrides = mapOf(0 to "NHKWorldJapan.jp@HD"),
            isPlayable = { true },
            regionFor = { "Japan" },
        )
        assertEquals("NHKWorldJapan.jp@HD", overrides.slots[0].id)
        assertEquals("Japan", overrides.slots[0].region)
        assertEquals("en", overrides.slots[0].language)
        assertTrue(overrides.slots[0].isOverride)
        assertEquals(1, overrides.slots.count { BatmanLineup.sameChannel(it.id, "NHKWorldJapan.jp@SD") })

        val kept = BatmanLineup.resolve(count = 1, overrides = mapOf(0 to "dead"), isPlayable = { it != "dead" })
        assertEquals("dead", kept.slots[0].id)
        assertTrue(kept.slots[0].isOverride)
        assertEquals(emptyList<String>(), kept.skipped)
    }
}
