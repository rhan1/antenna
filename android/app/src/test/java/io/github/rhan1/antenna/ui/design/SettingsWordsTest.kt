package io.github.rhan1.antenna.ui.design

import org.junit.Assert.assertEquals
import org.junit.Test

class SettingsWordsTest {
    @Test fun aTabletIsCalledATablet() {
        assertEquals("Stored encrypted on this tablet. Only Antenna's video traffic uses the proxy.", storedNote(tv = false))
    }

    @Test fun downNeverStartsOverAtTheTop() {
        assertEquals(true, settingsEnd(onSave = true, onCountry = false, busy = false))
        assertEquals("Test and Save are dead while a test runs", true, settingsEnd(onSave = false, onCountry = true, busy = true))
        assertEquals(false, settingsEnd(onSave = false, onCountry = true, busy = false))
    }

    @Test fun aTvIsCalledATv() {
        assertEquals("Stored encrypted on this TV. Only Antenna's video traffic uses the proxy.", storedNote(tv = true))
    }
}
