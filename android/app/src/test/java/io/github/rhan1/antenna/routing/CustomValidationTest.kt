package io.github.rhan1.antenna.routing

import org.junit.Assert.*
import org.junit.Test

class CustomValidationTest {
    private val good = CustomProxyRow("US", "proxy.example.com", 8080, ProxyScheme.HTTP)
    @Test fun invalidValuesFail() {
        assertNotNull(validate(good.copy(port = 0)))
        assertNotNull(validate(good.copy(host = "")))
        assertNotNull(validate(good.copy(host = "user@host")))
        assertNotNull(validate(good.copy(country = "XYZ")))
        assertNotNull(validate(good.copy(username = "user-example")))
    }
    @Test fun validValuesPass() {
        assertNull(validate(good))
        assertNull(validate(good.copy(scheme = ProxyScheme.SOCKS5)))
        assertEquals("GB", normalizedCountryCode("UK"))
    }
}
