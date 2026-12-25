package io.github.rhan1.antenna.routing

import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamAvailability
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.core.StreamStatus
import io.github.rhan1.antenna.player.TestApplication
import kotlinx.coroutines.Dispatchers
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.TimeUnit

class AppStreamRouterCountryTest {
    @get:Rule val folder = TemporaryFolder()

    private val plain = object : SecretBox {
        override fun seal(plain: ByteArray): ByteArray = plain
        override fun open(sealed: ByteArray): ByteArray = sealed
    }

    private val usChannel = Channel("us-news", "US News", country = "US", streams = listOf(StreamSource("http://example.com/a.m3u8")))
    private val blocked = listOf(StreamAvailability(StreamStatus.BLOCKED))
    private val ok = listOf(StreamAvailability(StreamStatus.OK))

    @Test fun doesNotFetchLocationWhenRegionRoutingIsOff() {
        val server = MockWebServer()
        server.enqueue(MockResponse().setBody("US"))
        server.start()
        try {
            val store = RoutingSettingsStore(File(folder.root, "routing.bin"), plain)
            val router = AppStreamRouter(
                TestApplication(folder.root),
                store,
                countryUrl = server.url("/country").toString(),
            )
            assertEquals(Route.Direct, router.decide(usChannel, blocked, 403).route)
            val unexpected = server.takeRequest(300, TimeUnit.MILLISECONDS)
            assertNull("must not request location while region routing is off", unexpected)
            assertEquals(0, server.requestCount)
        } finally {
            server.shutdown()
        }
    }

    @Test fun doesNotFetchLocationForUnblockedChannelsEvenWhenRoutingIsOn() {
        val server = MockWebServer()
        server.enqueue(MockResponse().setBody("GB"))
        server.start()
        try {
            val store = RoutingSettingsStore(File(folder.root, "routing.bin"), plain)
            store.importNord("user-example", "pass-example", routeBlocked = true)
            val router = AppStreamRouter(
                TestApplication(folder.root),
                store,
                countryUrl = server.url("/country").toString(),
                countryDispatcher = Dispatchers.Unconfined,
            )
            assertEquals(Route.Direct, router.decide(usChannel, ok, null).route)
            assertEquals(Route.Direct, router.decide(usChannel, emptyList(), null).route)
            assertEquals("unblocked channels must not ask for location", 0, server.requestCount)
        } finally {
            server.shutdown()
        }
    }

    @Test fun fetchesLocationOnlyWhenRoutedChannelNeedsItAndCachesForTenMinutes() {
        val server = MockWebServer()
        server.enqueue(MockResponse().setBody("US"))
        server.enqueue(MockResponse().setBody("GB"))
        server.start()
        try {
            var now = 0L
            val store = RoutingSettingsStore(File(folder.root, "routing.bin"), plain)
            store.importNord("user-example", "pass-example", routeBlocked = true)
            val router = AppStreamRouter(
                TestApplication(folder.root),
                store,
                countryUrl = server.url("/country").toString(),
                clock = { now },
                countryDispatcher = Dispatchers.Unconfined,
            )
            assertEquals("no fetch on startup", 0, server.requestCount)

            val first = router.decide(usChannel, blocked, null)
            assertEquals(1, server.requestCount)
            assertEquals(Route.Direct, first.route)
            assertEquals("Already in United States", first.reason)

            now = 9 * 60 * 1000L + 59_000L
            val cached = router.decide(usChannel, blocked, null)
            assertEquals("must reuse cached location for 10 minutes", 1, server.requestCount)
            assertEquals(Route.Direct, cached.route)

            now = 10 * 60 * 1000L
            val refreshed = router.decide(usChannel, blocked, null)
            assertEquals("must refresh once older than 10 minutes", 2, server.requestCount)
            assertEquals(Route.ViaProxy("US"), refreshed.route)

            // Turning routing off stops all further location requests even after another 20 minutes.
            store.update { it.copy(provider = ProviderKind.NONE, routeBlocked = false) }
            now += 20 * 60 * 1000L
            assertEquals(Route.Direct, router.decide(usChannel, blocked, 403).route)
            assertEquals(2, server.requestCount)
        } finally {
            server.shutdown()
        }
    }

    @Test fun preservesCachedCountryWhenRefreshFails() {
        val server = MockWebServer()
        server.enqueue(MockResponse().setBody("US"))
        server.enqueue(MockResponse().setResponseCode(500))
        server.start()
        try {
            var now = 0L
            val store = RoutingSettingsStore(File(folder.root, "routing.bin"), plain)
            store.importNord("user-example", "pass-example", routeBlocked = true)
            val router = AppStreamRouter(
                TestApplication(folder.root),
                store,
                countryUrl = server.url("/country").toString(),
                clock = { now },
                countryDispatcher = Dispatchers.Unconfined,
            )
            assertEquals(Route.Direct, router.decide(usChannel, blocked, null).route)
            assertEquals(1, server.requestCount)

            now = 10 * 60 * 1000L
            val fallback = router.decide(usChannel, blocked, null)
            assertEquals(2, server.requestCount)
            assertEquals("keeps last known country when refresh fails", Route.Direct, fallback.route)
        } finally {
            server.shutdown()
        }
    }

    @Test fun deduplicatesConcurrentCountryLookups() {
        val server = MockWebServer()
        server.enqueue(MockResponse().setBody("GB").setBodyDelay(150, TimeUnit.MILLISECONDS))
        server.start()
        try {
            val store = RoutingSettingsStore(File(folder.root, "routing.bin"), plain)
            store.importNord("user-example", "pass-example", routeBlocked = true)
            val router = AppStreamRouter(
                TestApplication(folder.root),
                store,
                countryUrl = server.url("/country").toString(),
            )
            repeat(5) { router.decide(usChannel, blocked, null) }
            assertNotNull(server.takeRequest(2, TimeUnit.SECONDS))
            assertNull("concurrent routed decisions share one lookup", server.takeRequest(250, TimeUnit.MILLISECONDS))
            assertEquals(1, server.requestCount)
        } finally {
            server.shutdown()
        }
    }
}
