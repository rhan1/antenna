package io.github.rhan1.antenna.batman

import io.github.rhan1.antenna.core.BatmanLineup
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class BatmanReplacementTest {
    @Test fun deadTilePrefersSameCountryNextCandidateThenNextExtra() {
        val wall = BatmanLineup.resolve(count = 20, isPlayable = { true }).slots.map { it.id }
        assertTrue(wall.contains("BBCNews.uk@NorthAmerica"))

        val uk = BatmanLineup.replacementEntries(region = "United Kingdom", excluding = wall)
        assertEquals("SkyNews.ie@SD", uk.first().id)
        assertFalse(uk.any { BatmanLineup.sameChannel(it.id, "BBCNews.uk@UKHD") })
        assertFalse(uk.any { BatmanLineup.sameChannel(it.id, "CNNInternational.us@Other") })
        // After the slot's own country: a country not yet on the wall (South Korea), never a second US channel.
        assertEquals("ArirangTV.kr@HD", uk[1].id)

        // Once the slot's own country is exhausted, the first candidate is the next extra country.
        val ukAfterFallbackDies = BatmanLineup.replacementEntries(
            region = "United Kingdom",
            excluding = wall + "SkyNews.ie@SD",
        )
        assertEquals("ArirangTV.kr@HD", ukAfterFallbackDies.first().id)
        assertEquals("South Korea", ukAfterFallbackDies.first().region)
        assertEquals(
            listOf("South Korea", "Nigeria", "Nigeria", "Indonesia", "Spain", "Kenya", "Italy", "Italy"),
            ukAfterFallbackDies.take(8).map { it.region },
        )

        val russia = BatmanLineup.replacementEntries(region = "Russia", excluding = wall)
        // RT.ru@SD shares the channel key with occupied RT.ru@HD, so 360News.ru@SD is the same-country fallback.
        assertEquals("360News.ru@SD", russia.first().id)
        assertEquals("South Korea", russia[1].region)
        assertEquals("NBCNewsNOW.us@SD", russia.first { it.region == "United States" }.id)
        assertTrue(russia.indexOfFirst { it.region == "Italy" } < russia.indexOfFirst { it.region == "United States" })

        // Positive controls: unused variants remain candidates until occupied/exhausted.
        assertTrue(BatmanLineup.replacementEntries(region = "United Kingdom", excluding = emptyList()).any { it.id == "BBCNews.uk@NorthAmerica" })
        assertTrue(BatmanLineup.replacementEntries(region = "United Kingdom", excluding = BatmanLineup.defaultEntries.map { it.id }).isEmpty())
    }

    @Test fun singleCandidateCountryDeadTileFallsThroughDirectlyToNextExtra() {
        val wall = BatmanLineup.resolve(count = 20, isPlayable = { true }).slots.map { it.id }

        val brazil = BatmanLineup.replacementEntries(region = "Brazil", excluding = wall)
        assertEquals("ArirangTV.kr@HD", brazil.first().id)
        assertEquals("South Korea", brazil.first().region)

        // If South Korea is already occupied or exhausted too, the next extra in order is Nigeria.
        val brazilAfterKorea = BatmanLineup.replacementEntries(
            region = "Brazil",
            excluding = wall + "ArirangTV.kr@HD",
        )
        assertEquals("NewsCentral.ng@SD", brazilAfterKorea.first().id)
        assertEquals("Nigeria", brazilAfterKorea.first().region)
    }

    @Test fun tablet16TileWallReplacesFromSameCountryThenUnshownCountriesInOrder() {
        val tabletWall = BatmanLineup.resolve(count = 16, isPlayable = { true }).slots.map { it.id }

        val russia = BatmanLineup.replacementEntries(region = "Russia", excluding = tabletWall)
        assertEquals("360News.ru@SD", russia.first().id)
        // Japan is the first country not yet on the 16-tile tablet wall.
        assertEquals("NHKWorldJapan.jp@HD", russia[1].id)
        assertEquals("Japan", russia[1].region)

        val unshownOrderedRegions = russia.drop(1).map { it.region }.distinct()
        assertEquals(
            listOf("Japan", "India", "Singapore", "Australia", "South Korea", "Nigeria", "Indonesia", "Spain", "Kenya", "Italy"),
            unshownOrderedRegions.take(10),
        )
    }
}
