package io.github.rhan1.antenna.routing

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.*
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.net.InetSocketAddress
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

class NordProxyDirectory(
    private val cacheDir: File,
    private val client: OkHttpClient = OkHttpClient(),
    private val baseUrl: String = "https://api.nordvpn.com/",
    private val clock: () -> Long = System::currentTimeMillis,
    private val connectCheck: (String, Int) -> Boolean = ::tlsReachable,
    private val port: Int = 89,
) {
    private val json = Json { ignoreUnknownKeys = true }
    private val servers = mutableMapOf<String, Pair<Long, List<NordServer>>>()
    private val lastUsed = mutableMapOf<String, String>()
    private fun get(url: String): String = client.newCall(Request.Builder().url(url).build()).execute().use { if (!it.isSuccessful) throw IOException("Directory request failed (${it.code})"); it.body.string() }
    private fun countries(): Map<String, Int> {
        val file = File(cacheDir, "nord-countries.json")
        val text = if (file.isFile && clock() - file.lastModified() in 0 until 7L * 24 * 60 * 60 * 1000) file.readText() else {
            val result = get(baseUrl.toHttpUrl().resolve("v1/servers/countries")!!.toString())
            parseCountries(result)
            cacheDir.mkdirs(); file.writeText(result); file.setLastModified(clock()); result
        }
        return parseCountries(text)
    }
    /** An IOException may be over in a moment; anything else (no login, no server in the country) stays. */
    suspend fun proxyFor(country: String, username: String?, password: String?): ProxyConfig = withContext(Dispatchers.IO) {
        require(!username.isNullOrBlank() && !password.isNullOrBlank()) { "NordVPN credentials are missing" }
        val cc = normalizedCountryCode(country)
        val id = countries()[cc] ?: error("No NordVPN servers for $cc")
        val now = clock()
        val list = synchronized(servers) { servers[cc]?.takeIf { now - it.first in 0 until 30L * 60 * 1000 }?.second } ?: run {
            val url = baseUrl.toHttpUrl().resolve("v1/servers/recommendations")!!.newBuilder()
                .addQueryParameter("filters[servers_technologies][identifier]", "proxy_ssl")
                .addQueryParameter("filters[country_id]", id.toString()).addQueryParameter("limit", "5").build()
            parseNordServers(get(url.toString())).also { synchronized(servers) { servers[cc] = now to it } }
        }
        if (list.isEmpty()) { synchronized(servers) { servers.remove(cc) }; error("No NordVPN servers for $cc") }
        val host = list.firstOrNull { connectCheck(it.host, port) }?.host ?: run {
            synchronized(servers) { servers.remove(cc) }
            throw IOException("No reachable NordVPN proxy for $cc")
        }
        synchronized(servers) { lastUsed[cc] = host }
        ProxyConfig(host, port, ProxyScheme.HTTPS, username, password)
    }
    /** Moves the server used last to the end of the country's list. */
    fun invalidate(country: String) = synchronized(servers) {
        val cc = normalizedCountryCode(country)
        servers[cc]?.let { (at, list) -> servers[cc] = at to list.sortedBy { it.host == lastUsed[cc] } }
        Unit
    }
    companion object {
        private fun tlsReachable(host: String, port: Int): Boolean = runCatching {
            (SSLSocketFactory.getDefault().createSocket() as SSLSocket).use { s ->
                val deadline = System.nanoTime() + 6_000_000_000L
                s.connect(InetSocketAddress(host, port), 6000)
                val remaining = ((deadline - System.nanoTime()) / 1_000_000).toInt()
                check(remaining > 0) { "Proxy connection timed out" }
                s.soTimeout = remaining
                s.sslParameters = s.sslParameters.apply { endpointIdentificationAlgorithm = "HTTPS" }
                s.startHandshake()
            }; true
        }.getOrDefault(false)
    }
}
data class NordServer(val host: String, val load: Int)
fun parseCountries(text: String): Map<String, Int> = Json.parseToJsonElement(text).jsonArray.associate { val o = it.jsonObject; o.getValue("code").jsonPrimitive.content.uppercase() to o.getValue("id").jsonPrimitive.int }
fun parseNordServers(text: String): List<NordServer> = Json.parseToJsonElement(text).jsonArray.mapNotNull { item ->
    val o = item.jsonObject
    if (o["status"]?.jsonPrimitive?.contentOrNull?.lowercase()?.let { it != "online" } == true) return@mapNotNull null
    val technology = o["technologies"]?.jsonArray?.firstOrNull { it.jsonObject["identifier"]?.jsonPrimitive?.contentOrNull == "proxy_ssl" }?.jsonObject
    val host = technology?.get("metadata")?.jsonArray?.firstOrNull { it.jsonObject["name"]?.jsonPrimitive?.contentOrNull == "proxy_hostname" }?.jsonObject?.get("value")?.jsonPrimitive?.contentOrNull
    if (host.isNullOrBlank()) null else NordServer(host, o["load"]?.jsonPrimitive?.intOrNull ?: Int.MAX_VALUE)
}.sortedBy { it.load }
