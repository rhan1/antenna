package io.github.rhan1.antenna.routing

import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test
import java.nio.file.Files

class NordDirectoryTest {
    @Test fun cacheFallbackAndExpiry() = runBlocking {
        val server = MockWebServer(); server.start()
        val dir = Files.createTempDirectory("nord-test").toFile()
        var now = System.currentTimeMillis()
        val countries = javaClass.getResource("/routing/nord-countries.json")!!.readText()
        val servers = javaClass.getResource("/routing/nord-recommendations.json")!!.readText()
        server.enqueue(MockResponse().setBody(countries)); server.enqueue(MockResponse().setBody(servers))
        val directory = NordProxyDirectory(dir, baseUrl = server.url("/").toString(), clock = { now }, connectCheck = { host, _ -> host.startsWith("us40") })
        val proxy = directory.proxyFor("UK", "user-example", "pass-example")
        assertEquals("us40.proxy.nordvpn.com", proxy.host); assertEquals(89, proxy.port); assertEquals(ProxyScheme.HTTPS, proxy.scheme)
        assertTrue(server.takeRequest().path!!.contains("countries")); assertTrue(server.takeRequest().path!!.contains("country_id%5D=222"))
        directory.proxyFor("GB", "user-example", "pass-example"); assertEquals(2, server.requestCount)
        now += 31 * 60 * 1000; server.enqueue(MockResponse().setBody(servers)); directory.proxyFor("GB", "user-example", "pass-example"); assertEquals(3, server.requestCount)
        now += 8L * 24 * 60 * 60 * 1000; server.enqueue(MockResponse().setBody(countries)); server.enqueue(MockResponse().setBody(servers)); directory.proxyFor("GB", "user-example", "pass-example"); assertEquals(5, server.requestCount)
        server.shutdown(); dir.deleteRecursively(); Unit
    }
    @Test fun choosesLowestLoad() = runBlocking {
        val server = MockWebServer(); server.start(); val dir = Files.createTempDirectory("nord-test").toFile()
        server.enqueue(MockResponse().setBody(javaClass.getResource("/routing/nord-countries.json")!!.readText()))
        server.enqueue(MockResponse().setBody(javaClass.getResource("/routing/nord-recommendations.json")!!.readText()))
        val directory = NordProxyDirectory(dir, baseUrl = server.url("/").toString(), connectCheck = { _, _ -> true })
        assertEquals("us12948.proxy.nordvpn.com", directory.proxyFor("US", "user-example", "pass-example").host)
        server.shutdown(); dir.deleteRecursively(); Unit
    }
    // playback-19
    @Test fun onlyAPassingFailureIsAnIOException() = runBlocking {
        val server = MockWebServer(); server.start(); val dir = Files.createTempDirectory("nord-test").toFile()
        val countries = javaClass.getResource("/routing/nord-countries.json")!!.readText()
        val servers = javaClass.getResource("/routing/nord-recommendations.json")!!.readText()
        var connects = false
        val directory = NordProxyDirectory(dir, baseUrl = server.url("/").toString(), connectCheck = { _, _ -> connects })
        suspend fun failure(country: String = "US", login: String? = "user-example") = runCatching { directory.proxyFor(country, login, "pass-example") }.exceptionOrNull()
        server.enqueue(MockResponse().setResponseCode(503))
        assertTrue("service down", failure() is java.io.IOException)
        server.enqueue(MockResponse().setBody(countries)); server.enqueue(MockResponse().setBody(servers))
        assertTrue("no server connects", failure() is java.io.IOException)
        assertFalse("no login", failure(login = null) is java.io.IOException)
        assertFalse("unknown country", failure("XX") is java.io.IOException)
        server.enqueue(MockResponse().setBody("[]"))
        assertFalse("no server in the country", failure() is java.io.IOException)
        connects = true; server.enqueue(MockResponse().setBody(servers))
        assertNull("and it recovers", failure())
        server.shutdown(); dir.deleteRecursively(); Unit
    }
    // playback-18
    @Test fun aFailedServerGoesToTheEndOfTheList() = runBlocking {
        val server = MockWebServer(); server.start(); val dir = Files.createTempDirectory("nord-test").toFile()
        server.enqueue(MockResponse().setBody(javaClass.getResource("/routing/nord-countries.json")!!.readText()))
        repeat(3) { server.enqueue(MockResponse().setBody(javaClass.getResource("/routing/nord-recommendations.json")!!.readText())) }
        val directory = NordProxyDirectory(dir, baseUrl = server.url("/").toString(), connectCheck = { _, _ -> true })
        val hosts = List(3) { directory.proxyFor("US", "user-example", "pass-example").host.also { directory.invalidate("US") } }
        assertEquals(listOf("us12948.proxy.nordvpn.com", "us40.proxy.nordvpn.com", "us12948.proxy.nordvpn.com"), hosts)
        assertEquals("the list itself is kept", 2, server.requestCount)
        server.shutdown(); dir.deleteRecursively(); Unit
    }
    @Test fun missingCredentialsAndUnreachableFail() = runBlocking {
        val server = MockWebServer(); server.start(); val dir = Files.createTempDirectory("nord-test").toFile()
        val directory = NordProxyDirectory(dir, baseUrl = server.url("/").toString(), connectCheck = { _, _ -> false })
        assertTrue(runCatching { directory.proxyFor("US", null, null) }.isFailure)
        server.enqueue(MockResponse().setBody(javaClass.getResource("/routing/nord-countries.json")!!.readText())); server.enqueue(MockResponse().setBody(javaClass.getResource("/routing/nord-recommendations.json")!!.readText()))
        assertTrue(runCatching { directory.proxyFor("US", "user-example", "pass-example") }.isFailure)
        server.shutdown(); dir.deleteRecursively(); Unit
    }
}
