package io.github.rhan1.antenna.routing

import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.NetworkPathSnapshot
import io.github.rhan1.antenna.core.StreamAvailability
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.core.StreamStatus
import io.github.rhan1.antenna.player.FakeEngine
import io.github.rhan1.antenna.player.NetworkMonitor
import io.github.rhan1.antenna.player.PlaybackStatus
import io.github.rhan1.antenna.player.TestApplication
import io.github.rhan1.antenna.player.httpError
import io.github.rhan1.antenna.ui.AntennaViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.TimeUnit

@OptIn(ExperimentalCoroutinesApi::class)
class AppStreamRouterCountryTest {
    @get:Rule val folder = TemporaryFolder()

    private val plain = object : SecretBox {
        override fun seal(plain: ByteArray): ByteArray = plain
        override fun open(sealed: ByteArray): ByteArray = sealed
    }

    private val usChannel = Channel("us-news", "US News", country = "US", streams = listOf(StreamSource("http://example.com/a.m3u8")))
    private val blocked = listOf(StreamAvailability(StreamStatus.BLOCKED))
    private val ok = listOf(StreamAvailability(StreamStatus.OK))

    private val clock = TestCoroutineScheduler()
    private val lookups = TestCoroutineScheduler()
    private lateinit var engine: FakeEngine
    private lateinit var pathChanged: (NetworkPathSnapshot) -> Unit
    private val wifi = NetworkPathSnapshot(true, listOf("wifi"))
    private val vpn = NetworkPathSnapshot(true, listOf("wifi", "vpn"))
    private var country = "US"
    private var requests = 0
    private var connected: Any? = "home"
    private var beforeReply: () -> Unit = {}

    private fun withRouting(check: (AntennaViewModel) -> Unit) {
        engine = FakeEngine { clock.currentTime }
        val app = TestApplication(folder.root)
        val store = RoutingSettingsStore(File(folder.root, "custom.bin"), plain)
        store.update { RoutingSettings(ProviderKind.CUSTOM, true, customRows = listOf(
            CustomProxyRow("US", "127.0.0.1", 8080, ProxyScheme.HTTP))) }
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            requests++
            val reply = country
            beforeReply()
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1)
                .code(200).message("OK").body(reply.toResponseBody()).build()
        }.build()
        val network = object : NetworkMonitor {
            override fun start(onChange: (NetworkPathSnapshot) -> Unit) { pathChanged = onChange }
            override fun stop() { pathChanged = {} }
            override val connection get() = connected
        }
        Dispatchers.setMain(StandardTestDispatcher(clock))
        val model = AntennaViewModel(app, network, engine.parts) {
            AppStreamRouter(app, store, directClient = client, clock = { clock.currentTime },
                countryDispatcher = StandardTestDispatcher(lookups))
        }
        try {
            model.start()
            pathChanged(vpn)
            model.router.decide(usChannel, blocked, null)
            lookups.runCurrent()
            assertEquals(1, requests)
            check(model)
        } finally {
            model.release()
            Dispatchers.resetMain()
        }
    }

    @Test fun networkChangesForgetTheCountryBeforeTheCacheExpires() = withRouting { model ->
        assertEquals(Route.Direct, model.router.decide(usChannel, blocked, null).route)
        country = "GB"
        pathChanged(wifi)
        assertEquals(Route.ViaProxy("US"), model.router.decide(usChannel, blocked, null).route)
        lookups.runCurrent()
        assertEquals(2, requests)
        model.enterWall()
        country = "US"
        pathChanged(vpn)
        model.router.decide(usChannel, blocked, null)
        lookups.runCurrent()
        assertEquals(Route.Direct, model.router.decide(usChannel, blocked, null).route)
        assertEquals(3, requests)
    }

    // RB-13
    @Test fun aReportWithoutAChangeKeepsTheCountry() = withRouting { model ->
        repeat(20) { pathChanged(vpn.copy()) }
        assertEquals("the country is still known", Route.Direct, model.router.decide(usChannel, blocked, null).route)
        lookups.runCurrent()
        assertEquals("a new signal strength asks for no new lookup", 1, requests)

        connected = "another server of the same VPN"
        country = "GB"
        pathChanged(vpn.copy())
        assertEquals("another network of the same kind is a change", Route.ViaProxy("US"), model.router.decide(usChannel, blocked, null).route)
        pathChanged(vpn.copy())
        lookups.runCurrent()
        assertEquals("a report without a change does not stop the running lookup", 2, requests)
    }

    @Test fun aReplyFromTheOldNetworkCannotRestoreItsCountry() {
        beforeReply = { pathChanged(wifi) }
        withRouting { model ->
            beforeReply = {}
            country = "GB"
            assertEquals(Route.ViaProxy("US"), model.router.decide(usChannel, blocked, null).route)
            lookups.runCurrent()
            assertEquals(2, requests)
        }
    }

    @Test fun ownCountryRefusalsWaitForTheLookupBeforeRetryingThroughTheProxy() {
        for (status in listOf(401, 403, 451)) {
            country = "US"
            requests = 0
            withRouting { model ->
                model.play(usChannel)
                val attempts = engine.opened.size
                assertNull(engine.opened.last().second.proxy)
                country = "GB"
                engine.fails(httpError(status))
                clock.runCurrent()
                assertFalse("HTTP $status gave up before the lookup", model.player.state.value.status is PlaybackStatus.Unavailable)
                assertEquals(attempts, engine.opened.size)
                lookups.runCurrent()
                clock.runCurrent()
                assertEquals(2, requests)
                assertEquals(attempts + 1, engine.opened.size)
                assertNotNull(engine.opened.last().second.proxy)
            }
        }
    }

    @Test fun confirmedHomeCountrySkipsProxyOnlyAfterRechecking() = withRouting { model ->
        model.play(usChannel)
        engine.fails(httpError(403))
        clock.runCurrent()
        assertFalse("gave up before confirming the country", model.player.state.value.status is PlaybackStatus.Unavailable)
        lookups.runCurrent()
        clock.runCurrent()
        assertEquals(2, requests)
        assertEquals(1, engine.opened.size)
        assertTrue(model.player.state.value.status is PlaybackStatus.Unavailable)
    }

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
