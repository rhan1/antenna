package io.github.rhan1.antenna

import org.junit.Assert.assertTrue
import org.junit.Test

class VersionNameTest {
    @Test fun versionCarriesTheDateAndTheChange() {
        val name = System.getProperty("antenna.versionName").orEmpty()
        assertTrue("version name says no build: $name", name.matches(Regex("""\d+\.\d+\.\d+ \(\d{4}-\d{2}-\d{2}\.[0-9a-f]{7,}\)""")))
    }
}
