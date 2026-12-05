package io.github.rhan1.antenna.core

import io.github.rhan1.antenna.routing.ProxyConfig
import io.github.rhan1.antenna.routing.ProxyScheme
import io.github.rhan1.antenna.routing.normalizedCountryCode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class ModelsTest {
    @Test fun qualityLinesParsesResolution() {
        assertEquals(1080, StreamSource(url = "https://example.test/live", quality = "1080p").qualityLines)
    }

    @Test fun qualityLinesDefaultsToZero() {
        assertEquals(0, StreamSource(url = "https://example.test/live").qualityLines)
    }

    @Test fun proxyDescriptionHidesPassword() {
        val proxy = ProxyConfig("proxy.example.test", 8080, ProxyScheme.HTTP, "test-user", "test-password")
        assertFalse(proxy.toString().contains("test-password"))
        assertEquals("ProxyConfig(host=proxy.example.test, port=8080, scheme=HTTP, auth=true)", proxy.toString())
    }

    @Test fun countryAliasesAreNormalized() {
        assertEquals("GB", normalizedCountryCode("uk"))
    }
}
