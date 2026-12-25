package io.github.rhan1.antenna.ui.design

import io.github.rhan1.antenna.routing.ProxyConfig
import io.github.rhan1.antenna.routing.ProxyScheme
import io.github.rhan1.antenna.routing.proxyClient
import org.junit.Assert.*
import org.junit.Test
import java.net.Proxy

class ProxySchemeHintTest {
    @Test fun customProxyHintMatchesOfferedSchemesWhenApproved() {
        assertFalse("new text stays off until picture is approved", APPROVED_CUSTOM_PROXY_TEXT)
        assertEquals(
            "One HTTP or HTTPS proxy per country. SOCKS proxies are not supported.",
            customProxyHint(),
        )
        val approved = customProxyHint(SUPPORTED_PROXY_SCHEMES, approvedText = true)
        assertEquals("One HTTP, HTTPS or SOCKS5 proxy per country.", approved)
        SUPPORTED_PROXY_SCHEMES.forEach { scheme ->
            assertTrue("hint must list offered scheme ${scheme.name}", approved.contains(scheme.name))
        }
        assertFalse("hint must not deny SOCKS when SOCKS5 is offered", approved.contains("not supported", ignoreCase = true))
        assertEquals(
            "One HTTP or HTTPS proxy per country. SOCKS proxies are not supported.",
            customProxyHint(listOf(ProxyScheme.HTTP, ProxyScheme.HTTPS), approvedText = true),
        )
    }

    @Test fun socks5StaysInMenuAndBuildsSocksProxyClient() {
        assertTrue(ProxyScheme.SOCKS5 in SUPPORTED_PROXY_SCHEMES)
        val client = proxyClient(ProxyConfig("127.0.0.1", 1080, ProxyScheme.SOCKS5, "user-example", "pass-example"))
        assertEquals(Proxy.Type.SOCKS, client.proxy?.type())
    }
}
