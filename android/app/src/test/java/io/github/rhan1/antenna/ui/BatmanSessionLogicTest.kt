package io.github.rhan1.antenna.ui

import org.junit.Assert.assertEquals
import org.junit.Test

class BatmanSessionLogicTest {
    @Test fun replacementPrefersSameCountryThenSpareCountries() {
        val wall = listOf("CNNInternational.us@NorthAmerica", "ImagenTV.mx@SD")
        val candidates = setOf("NBCNewsNOW.us@SD", "RecordNews.br@SD", "MilenioTelevision.mx@SD")
        assertEquals("NBCNewsNOW.us@SD", chooseBatmanReplacement("United States", wall) { it in candidates }?.id)
        assertEquals("RecordNews.br@SD", chooseBatmanReplacement("United States", wall + "NBCNewsNOW.us@SD") { it in candidates }?.id)
    }
}
