package io.github.rhan1.antenna.routing

import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamAvailability
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.core.StreamStatus
import io.github.rhan1.antenna.player.AntennaPlayer
import io.github.rhan1.antenna.player.FakeEngine
import io.github.rhan1.antenna.player.PlaybackPolicy
import io.github.rhan1.antenna.player.PlaybackStatus
import io.github.rhan1.antenna.player.TestApplication
import io.github.rhan1.antenna.player.connectionError
import io.github.rhan1.antenna.player.httpError
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import okhttp3.Credentials
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.mockwebserver.MockWebServer
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.Closeable
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.UnknownHostException
import java.util.concurrent.CopyOnWriteArrayList
import javax.net.ssl.SSLSocketFactory
import kotlin.concurrent.thread

/** The real router and player with custom proxies on 127.0.0.1; the NordVPN directory is there only to prove that nobody asks it. */
@OptIn(ExperimentalCoroutinesApi::class)
class CustomProxyEverywhereTest {
    @get:Rule val folder = TemporaryFolder()
    private val clock = TestCoroutineScheduler()
    private val scope = CoroutineScope(StandardTestDispatcher(clock))
    private val nord = MockWebServer().apply { start() }
    private val certificate = HeldCertificate.Builder().addSubjectAlternativeName("127.0.0.1").addSubjectAlternativeName("::1").build()
    private val serverTls = HandshakeCertificates.Builder().heldCertificate(certificate).build().sslContext().serverSocketFactory
    private val trusted: SSLSocketFactory = HandshakeCertificates.Builder().addTrustedCertificate(certificate.certificate).build().sslSocketFactory()
    private val servers = mutableListOf<Closeable>()
    private val direct = OkHttpClient.Builder().dns { throw UnknownHostException(it) }.build()
    private val login = "user-example" to "pass-example"
    private val url = "http://stream.example/live.m3u8"

    @After fun end() {
        scope.cancel(); servers.forEach { it.close() }
        val lookups = nord.requestCount
        nord.shutdown()
        assertEquals("NordVPN must not be asked", 0, lookups)
    }

    /** Answers every request itself with "US"; [accepts] null: no login wanted. [seen]: host, path and user of each request. */
    private inner class FakeProxy(val scheme: ProxyScheme, val accepts: ((String, String) -> Boolean)?, address: String = "127.0.0.1") : Closeable {
        val seen = CopyOnWriteArrayList<Triple<String, String, String?>>()
        private val server: ServerSocket = InetAddress.getByName(address).let { if (scheme == ProxyScheme.HTTPS) serverTls.createServerSocket(0, 50, it) else ServerSocket(0, 50, it) }
        val port get() = server.localPort
        init {
            servers += this
            thread(isDaemon = true) { while (true) { val socket = runCatching { server.accept() }.getOrNull() ?: break; thread(isDaemon = true) { runCatching { socket.use(::serve) }; Unit } } }
        }
        private fun serve(socket: Socket) {
            val input = DataInputStream(socket.getInputStream()); val out = socket.getOutputStream()
            var host: String? = null; var user: String? = null
            if (scheme == ProxyScheme.SOCKS5) {
                fun text() = ByteArray(input.readUnsignedByte()).also(input::readFully).decodeToString()
                input.readByte()
                val methods = ByteArray(input.readUnsignedByte()).also(input::readFully)
                if (accepts != null) {
                    if (2.toByte() !in methods) { out.write(byteArrayOf(5, -1)); return }
                    out.write(byteArrayOf(5, 2)); input.readByte()
                    user = text()
                    if (!accepts.invoke(user, text())) { out.write(byteArrayOf(1, 1)); return }
                    out.write(byteArrayOf(1, 0))
                } else out.write(byteArrayOf(5, 0))
                input.skipBytes(3)
                if (input.readByte().toInt() != 3) return // the name must be looked up by the proxy
                host = text(); input.readUnsignedShort()
                out.write(byteArrayOf(5, 0, 0, 1, 0, 0, 0, 0, 0, 0))
            }
            @Suppress("DEPRECATION") val target = input.readLine().split(' ')[1]
            @Suppress("DEPRECATION") val headers = generateSequence { input.readLine() }.takeWhile { it.isNotEmpty() }.toList()
            if (scheme != ProxyScheme.SOCKS5 && accepts != null) {
                val sent = headers.firstOrNull { it.startsWith("Proxy-Authorization: ", true) }?.substringAfter(": ")
                if (sent != Credentials.basic(login.first, login.second)) {
                    out.write("HTTP/1.1 407 Login\r\nProxy-Authenticate: Basic realm=\"test\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toByteArray()); return
                }
                user = login.first
            }
            seen += Triple(host ?: target.removePrefix("http://").substringBefore('/'), "/" + target.removePrefix("http://").substringAfter('/'), user)
            out.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nUS".toByteArray())
        }
        override fun close() = server.close()
    }

    private fun row(proxy: FakeProxy, country: String = "US", user: String? = null, password: String? = null) = CustomProxyRow(country, "127.0.0.1", proxy.port, proxy.scheme, user, password)
    private fun router(vararg rows: CustomProxyRow): AppStreamRouter {
        val plain = object : SecretBox { override fun seal(plain: ByteArray) = plain; override fun open(sealed: ByteArray) = sealed }
        val store = RoutingSettingsStore(File(folder.newFolder(), "routing.bin"), plain)
        store.update { RoutingSettings(ProviderKind.CUSTOM, true, customRows = rows.toList()) }
        return AppStreamRouter(TestApplication(folder.root), store, NordProxyDirectory(folder.root, baseUrl = nord.url("/").toString()), direct, "http://ip.example/country", trusted)
    }
    private fun player(router: StreamRouter, engine: FakeEngine, saved: StreamStatus, tile: Boolean = false) = AntennaPlayer(TestApplication(folder.root), router,
        { channel -> channel.streams.map { StreamAvailability(saved) } }, { _, _, _ -> }, scope, tile = tile, directClient = direct, parts = engine.parts)
    private fun channel(country: String = "US") = Channel("test", "Test", country = country, streams = listOf(StreamSource(url)))
    private fun OkHttpClient.fetch(address: String) = newCall(Request.Builder().url(address).build()).execute().use { it.code to it.body.string() }

    private fun everythingWorks(scheme: ProxyScheme, withLogin: Boolean) = runBlocking {
        val proxy = FakeProxy(scheme, if (withLogin) { user, password -> user to password == login } else null)
        val other = FakeProxy(ProxyScheme.HTTP, null)
        val row = if (withLogin) row(proxy, user = login.first, password = login.second) else row(proxy)
        val router = router(row(other, "GB"), row(other, "FR"), row)
        fun plays(engine: FakeEngine, what: String) {
            clock.runCurrent()
            val client = engine.opened.last().second
            assertNotSame("$what goes through the proxy", direct, client)
            proxy.seen.clear()
            for (path in listOf("/live.m3u8", "/segment.ts", "/key.bin")) assertEquals("$what $path", 200 to "US", client.fetch("http://stream.example$path"))
            assertEquals(what, listOf("/live.m3u8", "/segment.ts", "/key.bin").map { Triple("stream.example", it, login.first.takeIf { withLogin }) }, proxy.seen)
        }
        for (tile in listOf(false, true)) {
            val what = if (tile) "wall tile" else "player"
            val engine = FakeEngine { clock.currentTime }
            val player = player(router, engine, StreamStatus.BLOCKED, tile)
            player.play(channel()); plays(engine, "$what blocked before")
            engine.pictureArrives()
            assertEquals("US", player.state.value.routedVia)
            engine.fails(connectionError()); plays(engine, "$what after a failure")
            assertEquals(2, engine.opened.size)
            player.play(channel()); plays(engine, "$what Reload")
            player.release()

            val fresh = FakeEngine { clock.currentTime }
            val refused = player(router, fresh, StreamStatus.UNKNOWN, tile)
            refused.play(channel()); clock.runCurrent()
            assertSame(direct, fresh.opened.single().second)
            fresh.fails(httpError(403)); plays(fresh, "$what refused just now")
            refused.release()
        }
        assertEquals("Works — United States (exit US)", router.test("us").getOrThrow())
        assertEquals("only the row of the channel's country", emptyList<Any>(), other.seen)
        if (withLogin) for (bad in listOf(row.copy(password = "wrong"), row.copy(username = null, password = null))) {
            val answer = router.test("US", router.store.settings.value.copy(customRows = listOf(bad)))
            assertEquals("Proxy check failed; check settings and connectivity", answer.exceptionOrNull()?.message)
        }
        proxy.close()
        assertTrue("a proxy that refuses the connection", router.test("US").isFailure)
    }
    @Test fun httpWithoutLogin() = everythingWorks(ProxyScheme.HTTP, false)
    @Test fun httpWithLogin() = everythingWorks(ProxyScheme.HTTP, true)
    @Test fun httpsWithoutLogin() = everythingWorks(ProxyScheme.HTTPS, false)
    @Test fun httpsWithLogin() = everythingWorks(ProxyScheme.HTTPS, true)
    @Test fun socksWithoutLogin() = everythingWorks(ProxyScheme.SOCKS5, false)
    @Test fun socksWithLogin() = everythingWorks(ProxyScheme.SOCKS5, true)

    @Test fun socksLoginBelongsToItsOwnRow() = runBlocking {
        val proxy = FakeProxy(ProxyScheme.SOCKS5, { _, password -> password == "pass-example" })
        val router = router(row(proxy, "US", "user-us", "pass-example"), row(proxy, "GB", "user-gb", "pass-example"))
        val us = router.httpClientFor(router.proxyFor("US")!!)
        val gb = router.httpClientFor(router.proxyFor("GB")!!)
        val typed = router.store.settings.value.copy(customRows = listOf(row(proxy, "US", "user-us", "typo")))
        assertTrue(router.test("US", typed).isFailure)
        assertEquals(200 to "US", us.fetch(url)); assertEquals(200 to "US", gb.fetch(url))
        assertEquals(listOf("user-us", "user-gb"), proxy.seen.map { it.third })
    }

    @Test fun countryWithoutARowIsTriedFromHere() {
        val engine = FakeEngine { clock.currentTime }
        val player = player(router(row(FakeProxy(ProxyScheme.HTTP, null))), engine, StreamStatus.BLOCKED)
        player.play(channel("FR")); clock.runCurrent()
        assertEquals(listOf(url to direct), engine.opened)
        engine.fails(httpError(403)); clock.runCurrent()
        assertEquals(PlaybackStatus.Unavailable(PlaybackPolicy.REGION), player.state.value.status)
        assertEquals(1, engine.opened.size)
    }

    @Test fun httpsProxyHostThatIsNoServerName() {
        val proxy = FakeProxy(ProxyScheme.HTTPS, null, "::1")
        assertEquals(200 to "US", proxyClient(ProxyConfig("::1", proxy.port, ProxyScheme.HTTPS), trusted).fetch(url))
        val odd = proxyClient(ProxyConfig("my_proxy.example", proxy.port, ProxyScheme.HTTPS), trusted).newBuilder().dns { listOf(InetAddress.getByName("::1")) }.build()
        assertThrows("a failed connection, not a crash", IOException::class.java) { odd.fetch(url) }
    }
}
