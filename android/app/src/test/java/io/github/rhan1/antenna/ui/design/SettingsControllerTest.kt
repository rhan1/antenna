package io.github.rhan1.antenna.ui.design

import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.NetworkPathSnapshot
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.observeRoutingChanges
import io.github.rhan1.antenna.player.FakeEngine
import io.github.rhan1.antenna.player.NetworkMonitor
import io.github.rhan1.antenna.player.TestApplication
import io.github.rhan1.antenna.player.httpError
import io.github.rhan1.antenna.routing.AppStreamRouter
import io.github.rhan1.antenna.routing.CustomProxyRow
import io.github.rhan1.antenna.routing.NordProxyDirectory
import io.github.rhan1.antenna.routing.ProviderKind
import io.github.rhan1.antenna.routing.ProxyScheme
import io.github.rhan1.antenna.routing.RoutingSettings
import io.github.rhan1.antenna.routing.RoutingSettingsStore
import io.github.rhan1.antenna.routing.SecretBox
import io.github.rhan1.antenna.ui.AntennaViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import okhttp3.Credentials
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import kotlin.concurrent.thread

@OptIn(ExperimentalCoroutinesApi::class)
class SettingsControllerTest {
    @get:Rule val folder = TemporaryFolder()

    private class CountingBox : SecretBox {
        var writes = 0
        override fun seal(plain: ByteArray): ByteArray { writes++; return plain }
        override fun open(sealed: ByteArray): ByteArray = sealed
    }

    private fun store(box: SecretBox = CountingBox()) =
        RoutingSettingsStore(File(folder.root, "routing.bin"), box)

    private fun router(store: RoutingSettingsStore, countryUrl: String = "http://127.0.0.1:1/", directory: NordProxyDirectory = NordProxyDirectory(folder.root)) =
        AppStreamRouter(TestApplication(folder.root), store, directory = directory, countryUrl = countryUrl)

    @Test fun saveDoesNotReportSavedWhenNordLoginIsMissingOrPartial() {
        val box = CountingBox()
        val s = store(box)
        val controller = RoutingSettingsController(router(s))
        controller.selectProvider(ProviderKind.NORD)

        assertFalse("empty login must not save", controller.save())
        assertEquals("Enter both the username and the password.", controller.status)
        assertEquals(ProviderKind.NONE, s.settings.value.provider)
        assertEquals(0, box.writes)

        controller.nordUsername = "user-example"
        assertFalse("half-filled login must not save", controller.save())
        assertEquals("Enter both the username and the password.", controller.status)
        assertEquals(ProviderKind.NONE, s.settings.value.provider)
        assertEquals(0, box.writes)

        controller.nordUsername = "user-example"
        controller.nordPassword = "pass-example"
        assertTrue(controller.save())
        assertEquals("Saved", controller.status)
        assertEquals(ProviderKind.NORD, s.settings.value.provider)
        assertEquals("user-example", s.settings.value.nordUsername)
        assertEquals("pass-example", s.settings.value.nordPassword)
        assertTrue(s.settings.value.routeBlocked)
        assertEquals(1, box.writes)
    }

    @Test fun selectingFirstProviderTurnsRouteBlockedOn() {
        val s = store()
        val controller = RoutingSettingsController(router(s))
        assertFalse(controller.routeBlocked)
        controller.selectProvider(ProviderKind.NORD)
        assertTrue("first provider turns routeBlocked on", controller.routeBlocked)
        controller.toggleRouteBlocked(false)
        controller.selectProvider(ProviderKind.CUSTOM)
        assertFalse("explicitly disabled switch stays off when switching providers", controller.routeBlocked)
    }

    @Test fun customProxyValidationBlocksInvalidSaveAndAvoidsWritingPerEdit() {
        val box = CountingBox()
        val s = store(box)
        val controller = RoutingSettingsController(router(s))
        controller.selectProvider(ProviderKind.CUSTOM)
        controller.addCustomRow()
        controller.updateCustomRow(0, CustomProxyRow("US", "proxy.example.com", 0, ProxyScheme.SOCKS5))
        assertEquals("editing does not write on every keystroke", 0, box.writes)

        assertFalse("port 0 is invalid", controller.save())
        assertEquals("Port must be between 1 and 65535", controller.status)
        assertEquals(0, box.writes)

        controller.updateCustomRow(0, CustomProxyRow("US", "proxy.example.com", 1080, ProxyScheme.SOCKS5))
        controller.addCustomRow()
        controller.updateCustomRow(1, CustomProxyRow("us", "other.example.com", 1080, ProxyScheme.HTTP))
        assertFalse("duplicate country is invalid", controller.save())
        assertEquals("Use a unique two-letter country for each proxy.", controller.status)
        assertEquals(0, box.writes)

        controller.deleteCustomRow(1)
        assertTrue(controller.save())
        assertEquals("Saved", controller.status)
        assertEquals(1, box.writes)
        assertEquals(ProxyScheme.SOCKS5, s.settings.value.customRows.single().scheme)
    }

    @Test fun testUsesTypedLoginNotStoredLogin() = runBlocking {
        val goodAuth = Credentials.basic("typed-user", "typed-pass")
        val seenAuth = mutableListOf<String?>()
        val proxy = MockWebServer()
        proxy.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val auth = request.getHeader("Proxy-Authorization")
                seenAuth += auth
                return if (auth == goodAuth) MockResponse().setBody("US")
                else MockResponse().setResponseCode(407).addHeader("Proxy-Authenticate", "Basic realm=\"test\"")
            }
        }
        proxy.start()
        try {
            val s = store()
            s.update {
                RoutingSettings(
                    provider = ProviderKind.CUSTOM,
                    routeBlocked = true,
                    customRows = listOf(CustomProxyRow("US", proxy.hostName, proxy.port, ProxyScheme.HTTP, "old-user", "old-pass")),
                )
            }
            val controller = RoutingSettingsController(router(s, countryUrl = "http://example.com/country"))
            // Type new credentials without clicking Save.
            controller.updateCustomRow(0, CustomProxyRow("US", proxy.hostName, proxy.port, ProxyScheme.HTTP, "typed-user", "typed-pass"))
            val result = controller.test()
            assertTrue("expected typed credentials to succeed, got: $result", result.startsWith("Works — United States"))
            assertTrue("proxy must receive typed credentials", goodAuth in seenAuth)
            assertEquals("store must still keep old credentials until Save", "old-user", s.settings.value.customRows.single().username)

            // Now clear password in the form without saving: test must fail instead of falling back to stored login.
            controller.updateCustomRow(0, CustomProxyRow("US", proxy.hostName, proxy.port, ProxyScheme.HTTP, "typed-user", null))
            val missingPass = controller.test()
            assertFalse("half-filled typed login must fail test, got: $missingPass", missingPass.startsWith("Works"))
        } finally {
            proxy.shutdown()
        }
    }

    @Test fun nordTestUsesTypedLoginNotStoredLogin() = runBlocking {
        val cert = HeldCertificate.Builder().addSubjectAlternativeName("localhost").build()
        val serverCerts = HandshakeCertificates.Builder().heldCertificate(cert).build()
        val clientCerts = HandshakeCertificates.Builder().addTrustedCertificate(cert.certificate).build()
        val expectedAuth = "Proxy-Authorization: ${Credentials.basic("typed-nord", "typed-secret")}"
        val api = MockWebServer()
        api.enqueue(MockResponse().setBody("""[{"id":228,"code":"US"}]"""))
        api.enqueue(MockResponse().setBody("""[{"status":"online","load":1,"technologies":[{"identifier":"proxy_ssl","metadata":[{"name":"proxy_hostname","value":"localhost"}]}]}]"""))
        api.start()
        val sslContext = SSLContext.getInstance("TLS").apply { init(arrayOf(serverCerts.keyManager), arrayOf(serverCerts.trustManager), null) }
        val proxyServer = sslContext.serverSocketFactory.createServerSocket(0) as SSLServerSocket
        proxyServer.soTimeout = 10_000
        val worker = thread(isDaemon = true) {
            repeat(2) {
                runCatching {
                    proxyServer.accept().use { socket ->
                        socket.soTimeout = 10_000
                        val input = socket.getInputStream()
                        val out = socket.getOutputStream()
                        fun line(): String {
                            val bytes = ArrayList<Byte>()
                            while (true) {
                                val b = input.read()
                                if (b < 0 || b == 10) break
                                if (b != 13) bytes.add(b.toByte())
                            }
                            return bytes.toByteArray().decodeToString()
                        }
                        line()
                        val headers = mutableListOf<String>()
                        while (true) {
                            val h = line()
                            if (h.isEmpty()) break
                            headers.add(h)
                        }
                        if (headers.any { it.equals(expectedAuth, true) }) {
                            out.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nUS".toByteArray())
                        } else {
                            out.write("HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"test\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toByteArray())
                        }
                        out.flush()
                    }
                }
            }
        }
        try {
            val s = store()
            s.importNord("old-nord", "old-secret", true)
            val directory = NordProxyDirectory(
                folder.newFolder("nord-cache"),
                baseUrl = api.url("/").toString(),
                connectCheck = { _, _ -> true },
                port = proxyServer.localPort,
            )
            val r = AppStreamRouter(
                TestApplication(folder.root),
                s,
                directory = directory,
                countryUrl = "http://example.com/country",
                tlsFactory = clientCerts.sslSocketFactory(),
            )
            val controller = RoutingSettingsController(r)
            controller.nordUsername = "typed-nord"
            controller.nordPassword = "typed-secret"
            val result = controller.test()
            assertTrue("expected Nord test to use typed login, got: $result", result.startsWith("Works — United States"))
            assertEquals("stored Nord login unchanged before Save", "old-nord", s.settings.value.nordUsername)
        } finally {
            proxyServer.close()
            worker.join(2000)
            api.shutdown()
        }
    }

    @Test fun providerChangeRestartsPlayingChannel() {
        val clock = TestCoroutineScheduler()
        val dispatcher = StandardTestDispatcher(clock)
        Dispatchers.setMain(dispatcher)
        val app = TestApplication(folder.root)
        val s = store()
        val engine = FakeEngine { clock.currentTime }
        val network = object : NetworkMonitor {
            override fun start(onChange: (NetworkPathSnapshot) -> Unit) {}
            override fun stop() {}
        }
        val model = AntennaViewModel(app, network, engine.parts) {
            AppStreamRouter(app, s, countryUrl = "http://127.0.0.1:1/")
        }
        try {
            val watcher = kotlinx.coroutines.CoroutineScope(dispatcher).launch { observeRoutingChanges(model) }
            val channel = Channel("us-news", "US News", country = "US", streams = listOf(StreamSource("http://stream.example.com/live.m3u8")))
            model.start()
            model.play(channel)
            clock.runCurrent()
            engine.fails(httpError(403))
            clock.runCurrent()
            assertEquals("initial direct attempt", 1, engine.opened.size)
            assertNull(engine.opened.last().second.proxy)

            val controller = RoutingSettingsController(model.router)
            controller.selectProvider(ProviderKind.CUSTOM)
            controller.addCustomRow()
            controller.updateCustomRow(0, CustomProxyRow("US", "127.0.0.1", 8080, ProxyScheme.HTTP))
            assertTrue(controller.save())
            clock.runCurrent()

            assertEquals("saving a new provider restarts the current channel", 2, engine.opened.size)
            // One refusal is only a first sign (RA-2): it is tried from here once more, then through the proxy.
            assertNull(engine.opened.last().second.proxy)
            engine.fails(httpError(403))
            clock.runCurrent()
            assertEquals(3, engine.opened.size)
            assertNotNull("restarted channel uses the new proxy", engine.opened.last().second.proxy)

            // Switching provider back to Off restarts it direct.
            controller.selectProvider(ProviderKind.NONE)
            assertTrue(controller.save())
            clock.runCurrent()
            assertEquals("turning provider off restarts the current channel", 4, engine.opened.size)
            assertNull("channel is back on direct", engine.opened.last().second.proxy)
            watcher.cancel()
        } finally {
            model.release()
            Dispatchers.resetMain()
        }
    }
}
