package io.github.rhan1.antenna.routing

import android.content.Context
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamAvailability
import io.github.rhan1.antenna.core.StreamStatus
import kotlinx.coroutines.*
import okhttp3.Call
import okhttp3.Credentials
import okhttp3.EventListener
import okhttp3.OkHttpClient
import okhttp3.Request
import java.net.*
import java.util.Locale
import java.util.concurrent.TimeUnit
import javax.net.SocketFactory
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

private val REGION_REFUSALS = setOf(401, 403, 451)
private const val COUNTRY_TTL_MS = 10 * 60 * 1000L

private fun defaultCountryClient(): OkHttpClient = OkHttpClient.Builder()
    .connectTimeout(5, TimeUnit.SECONDS)
    .readTimeout(5, TimeUnit.SECONDS)
    .build()

class AppStreamRouter(
    context: Context,
    val store: RoutingSettingsStore,
    private val directory: NordProxyDirectory = NordProxyDirectory(context.cacheDir),
    private val directClient: OkHttpClient = defaultCountryClient(),
    private val countryUrl: String = "https://ipinfo.io/country",
    private val tlsFactory: SSLSocketFactory = SSLSocketFactory.getDefault() as SSLSocketFactory,
    private val clock: () -> Long = System::currentTimeMillis,
    private val countryDispatcher: CoroutineDispatcher = Dispatchers.IO,
) : StreamRouter {
    @Volatile private var currentCountry: String? = null
    private var countryFetchedAt: Long? = null
    private val countryLock = Any()
    private var countryJob: Job? = null
    private var recheckingCountry: String? = null
    private val scope = CoroutineScope(SupervisorJob() + countryDispatcher)

    private fun isCountryFresh(now: Long = clock()): Boolean {
        val fetchedAt = countryFetchedAt ?: return false
        return now - fetchedAt in 0 until COUNTRY_TTL_MS
    }

    internal fun forgetCountry() = synchronized(countryLock) {
        countryJob?.cancel()
        countryJob = null
        currentCountry = null
        countryFetchedAt = null
        recheckingCountry = null
    }

    private fun refreshCountryIfStale(refusedCountry: String?) {
        val job = synchronized(countryLock) {
            val recheck = refusedCountry != null && refusedCountry == currentCountry
            if (recheck) forgetCountry()
            if (isCountryFresh() || countryJob?.isCompleted == false) return
            recheckingCountry = if (recheck) refusedCountry else null
            scope.launch(start = CoroutineStart.LAZY) {
                val code = runCatching {
                    directClient.newCall(Request.Builder().url(countryUrl).build()).execute().use {
                        if (it.isSuccessful) it.body.string().trim().takeIf { c -> c.matches(Regex("[A-Za-z]{2}")) }?.let(::normalizedCountryCode)
                        else null
                    }
                }.getOrNull()
                if (code != null) synchronized(countryLock) {
                    if (countryJob !== coroutineContext.job) return@launch
                    currentCountry = code
                    countryFetchedAt = clock()
                }
            }.also { countryJob = it }
        }
        job.start()
    }

    override fun decide(channel: Channel, availability: List<StreamAvailability>, directFailureStatus: Int?): RouteDecision {
        val settings = store.settings.value
        val withoutLocation = routingDecision(settings, channel.country, availability, directFailureStatus, null)
        if (withoutLocation.route !is Route.ViaProxy) return withoutLocation
        refreshCountryIfStale(withoutLocation.route.country.takeIf { directFailureStatus in REGION_REFUSALS })
        return routingDecision(settings, channel.country, availability, directFailureStatus, currentCountry)
    }

    private suspend fun proxyFor(countryCode: String, s: RoutingSettings): ProxyConfig? = when (s.provider) {
        ProviderKind.NONE -> null
        ProviderKind.NORD -> directory.proxyFor(countryCode, s.nordUsername, s.nordPassword)
        ProviderKind.CUSTOM -> s.customRow(countryCode)?.let { ProxyConfig(it.host, it.port, it.scheme, it.username, it.password) }
    }

    override suspend fun proxyFor(countryCode: String): ProxyConfig? {
        val recheck = synchronized(countryLock) { countryJob.takeIf { recheckingCountry == countryCode } }
        if (recheck != null) {
            recheck.join()
            if (currentCountry == countryCode) return null
        }
        return proxyFor(countryCode, store.settings.value)
    }
    override fun invalidate(countryCode: String) = directory.invalidate(countryCode)
    override fun httpClientFor(proxy: ProxyConfig): OkHttpClient = proxyClient(proxy, tlsFactory)
    suspend fun test(countryCode: String, settings: RoutingSettings = store.settings.value): Result<String> = withContext(Dispatchers.IO) {
        runCatching {
            val proxy = proxyFor(countryCode, settings) ?: error("No proxy available for ${normalizedCountryCode(countryCode)}")
            val code = httpClientFor(proxy).newCall(Request.Builder().url(countryUrl).build()).execute().use { check(it.isSuccessful) { "Proxy check failed (HTTP ${it.code})" }; it.body.string().trim().uppercase() }
            check(code.matches(Regex("[A-Z]{2}"))) { "Proxy check returned an invalid country" }
            "Works — ${Locale("", code).getDisplayCountry(Locale.US).ifEmpty { code }} (exit $code)"
        }.recoverCatching { throw IllegalStateException("Proxy check failed; check settings and connectivity") }
    }
}

internal fun routingDecision(s: RoutingSettings, country: String?, availability: List<StreamAvailability>, directFailureStatus: Int?, currentCountry: String?): RouteDecision {
    fun direct(reason: String) = RouteDecision(Route.Direct, reason)
    if (!s.routeBlocked || !s.hasProvider) return direct("Region routing is off")
    val raw = country?.trim()?.takeIf { it.isNotEmpty() } ?: return direct("Channel has no country")
    val target = normalizedCountryCode(raw)
    val name = Locale("", target).getDisplayCountry(Locale.US).ifEmpty { target }
    if (s.provider == ProviderKind.CUSTOM && s.customRow(target) == null) return direct("No proxy for $name")
    if (currentCountry?.let { normalizedCountryCode(it) } == target) return direct("Already in $name")
    fun via(reason: String) = RouteDecision(Route.ViaProxy(target), "$reason; playing via $name")
    if (directFailureStatus in REGION_REFUSALS) return via("Blocked here (HTTP $directFailureStatus)")
    if (availability.any { it.status == StreamStatus.OK }) return direct("Plays from here")
    if (availability.any { it.status == StreamStatus.BLOCKED }) return via("Blocked here")
    if (availability.any { a -> a.labels.any { it.contains("geo-blocked", true) || it.contains("geo blocked", true) } }) return via("Geo-blocked")
    return direct("Not blocked")
}

// Decision: use a per-client TLS-wrapping socket factory for HTTPS proxies; SOCKS authentication requires a process-wide JVM authenticator, which answers with the login of the client that is connecting on this thread.
fun proxyClient(proxy: ProxyConfig, tlsFactory: SSLSocketFactory = SSLSocketFactory.getDefault() as SSLSocketFactory): OkHttpClient {
    val type = if (proxy.scheme == ProxyScheme.SOCKS5) Proxy.Type.SOCKS else Proxy.Type.HTTP
    val builder = OkHttpClient.Builder().proxy(Proxy(type, InetSocketAddress.createUnresolved(proxy.host, proxy.port))).connectTimeout(15, TimeUnit.SECONDS).readTimeout(20, TimeUnit.SECONDS)
    if (proxy.scheme == ProxyScheme.HTTPS) builder.socketFactory(ProxyTlsSocketFactory(proxy.host, tlsFactory))
    if (proxy.scheme == ProxyScheme.SOCKS5) builder.eventListener(SocksAuthentication.listener(proxy))
    if (type == Proxy.Type.HTTP && !proxy.username.isNullOrEmpty() && !proxy.password.isNullOrEmpty()) builder.proxyAuthenticator { _, response ->
        if (response.request.header("Proxy-Authorization") != null) null else response.request.newBuilder().header("Proxy-Authorization", Credentials.basic(proxy.username, proxy.password)).build()
    }
    return builder.build()
}
private object SocksAuthentication {
    private val connecting = ThreadLocal<PasswordAuthentication?>()
    init {
        java.net.Authenticator.setDefault(object : java.net.Authenticator() {
            // The JDK asks for a SOCKS login as RequestorType.SERVER, so only the protocol tells it apart.
            override fun getPasswordAuthentication(): PasswordAuthentication? = if (requestingProtocol.equals("SOCKS5", true)) connecting.get() else null
        })
    }
    /** OkHttp calls connectStart on the thread that opens the socket, right before it does. */
    fun listener(p: ProxyConfig): EventListener {
        val login = if (p.username.isNullOrEmpty() || p.password.isNullOrEmpty()) null else PasswordAuthentication(p.username, p.password.toCharArray())
        return object : EventListener() {
            override fun connectStart(call: Call, inetSocketAddress: InetSocketAddress, proxy: Proxy) = connecting.set(login)
        }
    }
}
private class ProxyTlsSocketFactory(private val host: String, private val factory: SSLSocketFactory) : SocketFactory() {
    override fun createSocket(): Socket = ProxyTlsSocket(host, factory)
    override fun createSocket(host: String, port: Int): Socket = createSocket().apply { connect(InetSocketAddress(host, port)) }
    override fun createSocket(host: String, port: Int, localHost: InetAddress, localPort: Int): Socket = createSocket().apply { bind(InetSocketAddress(localHost, localPort)); connect(InetSocketAddress(host, port)) }
    override fun createSocket(host: InetAddress, port: Int): Socket = createSocket().apply { connect(InetSocketAddress(host, port)) }
    override fun createSocket(address: InetAddress, port: Int, localAddress: InetAddress, localPort: Int): Socket = createSocket().apply { bind(InetSocketAddress(localAddress, localPort)); connect(InetSocketAddress(address, port)) }
}
private class ProxyTlsSocket(private val host: String, private val factory: SSLSocketFactory) : Socket() {
    private val raw = Socket()
    private var socket: Socket = raw
    override fun connect(endpoint: SocketAddress, timeout: Int) {
        raw.connect(endpoint, timeout)
        try {
            val tls = factory.createSocket(raw, host, (endpoint as InetSocketAddress).port, true) as SSLSocket
            tls.sslParameters = tls.sslParameters.apply { endpointIdentificationAlgorithm = "HTTPS"
                // An IPv6 address or my_proxy.example is no valid SNI name; connect without one.
                runCatching { javax.net.ssl.SNIHostName(host) }.onSuccess { serverNames = listOf(it) } }
            tls.soTimeout = timeout; tls.startHandshake(); socket = tls
        } catch (e: Exception) { raw.close(); throw e }
    }
    override fun connect(endpoint: SocketAddress) = connect(endpoint, 0)
    override fun bind(bindpoint: SocketAddress) = raw.bind(bindpoint)
    override fun getInputStream() = socket.getInputStream()
    override fun getOutputStream() = socket.getOutputStream()
    override fun close() = socket.close()
    override fun setSoTimeout(timeout: Int) { socket.soTimeout = timeout }
    override fun getSoTimeout() = socket.soTimeout
    override fun setTcpNoDelay(on: Boolean) { socket.tcpNoDelay = on }
    override fun getTcpNoDelay() = socket.tcpNoDelay
    override fun isConnected() = socket.isConnected
    override fun isClosed() = socket.isClosed
    override fun getRemoteSocketAddress() = socket.remoteSocketAddress
    override fun getLocalSocketAddress() = socket.localSocketAddress
    override fun shutdownInput() = socket.shutdownInput()
    override fun shutdownOutput() = socket.shutdownOutput()
}
