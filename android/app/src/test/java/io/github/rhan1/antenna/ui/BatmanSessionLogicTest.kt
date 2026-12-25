package io.github.rhan1.antenna.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import io.github.rhan1.antenna.core.BatmanLineup
import org.junit.Test

class BatmanSessionLogicTest {
    @Test fun replacementPrefersSameCountryThenSpareCountries() {
        val wall = listOf("CNNInternational.us@NorthAmerica", "ImagenTV.mx@SD")
        val candidates = setOf("NBCNewsNOW.us@SD", "RecordNews.br@SD", "MilenioTelevision.mx@SD")
        assertEquals("NBCNewsNOW.us@SD", chooseBatmanReplacement("United States", wall) { it in candidates }?.id)
        assertEquals("RecordNews.br@SD", chooseBatmanReplacement("United States", wall + "NBCNewsNOW.us@SD") { it in candidates }?.id)
    }

    @Test fun ukTileThreeFallsBackToSkyThenSouthKoreaOnSixteenTileWall() {
        val core = BatmanLineup.resolve(20, isPlayable = { true }).slots.map { it.id }
        val wall = core.take(16)
        assertEquals(16, wall.size)
        assertEquals("BBCNews.uk@NorthAmerica", wall[3])
        // Decision: unshown core feeds are unavailable in this fixture; spare-country ordering is unchanged.
        val unavailableCountries = BatmanLineup.coreCountries.drop(16).toSet()
        val unavailable = BatmanLineup.defaultEntries.filter { it.region in unavailableCountries }.map { it.id }.toSet()
        val isPlayable: (String) -> Boolean = { it !in unavailable }
        val sky = chooseBatmanReplacement("United Kingdom", wall, isPlayable = isPlayable)
        assertEquals("SkyNews.ie@SD", sky?.id)
        val next = chooseBatmanReplacement("United Kingdom", wall + sky!!.id, isPlayable = isPlayable)
        assertEquals("ArirangTV.kr@HD", next?.id)
        assertEquals("South Korea", next?.region)
        // Positive control: an available unshown core country still precedes the extras.
        assertEquals("NHKWorldJapan.jp@HD", chooseBatmanReplacement("United Kingdom", wall + sky.id) { true }?.id)
        assertNull(chooseBatmanReplacement("United Kingdom", wall) { false })
    }

    @Test fun smallerWallKeepsWorkingTilesInOrder() {
        val channel = List(16) { it != 5 }
        val playing = List(16) { it != 5 && it != 2 }
        assertEquals(listOf(0, 1, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13), carriedTiles(channel, playing, null, 12))
        assertEquals("the tile with sound stays", listOf(0, 1, 3, 4, 6, 7, 8, 9, 10, 11, 12, 15), carriedTiles(channel, playing, 15, 12))
    }

    @Test fun theOtherListingOfAFailedChannelIsTriedFirst() {
        val next = chooseBatmanReplacement("Russia", emptyList(), setOf("RT.ru@HD")) { true }
        assertEquals("RT.ru@SD", next?.id)
        assertTrue("no doubles on the wall", chooseBatmanReplacement("Russia", listOf("RT.ru@SD"), setOf("RT.ru@HD")) { true }?.id != "RT.ru@SD")
    }
}
