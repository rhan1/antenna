package io.github.rhan1.antenna.routing
import org.junit.Assert.*
import org.junit.Test
class NordParseTest {
    @Test fun parsesFixtures() {
        val fixture = javaClass.getResource("/routing/nord-recommendations.json")!!.readText()
        assertEquals(listOf("us12948.proxy.nordvpn.com", "us40.proxy.nordvpn.com"), parseNordServers(fixture).map { it.host })
        assertEquals(222, parseCountries(javaClass.getResource("/routing/nord-countries.json")!!.readText())[normalizedCountryCode("UK")])
    }
}
