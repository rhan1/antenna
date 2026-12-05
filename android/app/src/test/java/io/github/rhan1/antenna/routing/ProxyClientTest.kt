package io.github.rhan1.antenna.routing
import okhttp3.Request
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test
class ProxyClientTest {
    @Test fun httpProxyRespondsToChallenge() {
        val server = MockWebServer(); server.start()
        server.enqueue(MockResponse().setResponseCode(407).addHeader("Proxy-Authenticate", "Basic realm=\"test\""))
        server.enqueue(MockResponse().setBody("ok"))
        val proxy = ProxyConfig(server.hostName, server.port, ProxyScheme.HTTP, "user-example", "pass-example")
        proxyClient(proxy).newCall(Request.Builder().url("http://example.com/test").build()).execute().use { assertEquals("ok", it.body.string()) }
        server.takeRequest(); val second = server.takeRequest()
        assertEquals("Basic dXNlci1leGFtcGxlOnBhc3MtZXhhbXBsZQ==", second.getHeader("Proxy-Authorization"))
        server.shutdown()
    }
}
