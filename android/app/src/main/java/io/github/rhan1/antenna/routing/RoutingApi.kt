package io.github.rhan1.antenna.routing

import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamAvailability
import okhttp3.OkHttpClient

enum class ProxyScheme { HTTP, HTTPS, SOCKS5 }

/** One proxy exit. toString never reveals credentials. */
data class ProxyConfig(
    val host: String,
    val port: Int,
    val scheme: ProxyScheme,
    val username: String? = null,
    val password: String? = null,
) {
    override fun toString(): String = "ProxyConfig(host=$host, port=$port, scheme=$scheme, auth=${username != null})"
}

/** Normalizes a country code: uppercase, iptv-org "UK" -> "GB", "EL" -> "GR". */
fun normalizedCountryCode(code: String): String = when (val c = code.trim().uppercase()) {
    "UK" -> "GB"
    "EL" -> "GR"
    else -> c
}

sealed interface Route {
    data object Direct : Route
    data class ViaProxy(val country: String) : Route
}

data class RouteDecision(val route: Route, val reason: String)

/** What the player needs from region routing. Implemented by the routing lane; NoRouting until then. */
interface StreamRouter {
    /** Port of the Mac RegionRoutingPolicy.decide (mode/provider come from the router's own settings). */
    fun decide(channel: Channel, availability: List<StreamAvailability>, directFailureStatus: Int?): RouteDecision
    /** A proxy exiting in [countryCode] (normalized ISO), or null when the provider has none. May do network I/O; an IOException is worth another try. */
    suspend fun proxyFor(countryCode: String): ProxyConfig?
    /** An OkHttpClient that sends ONLY this client's traffic through [proxy] (stream-only routing). */
    fun httpClientFor(proxy: ProxyConfig): OkHttpClient
    /** Call when a routed stream failed or was reloaded so the next proxyFor picks another server. */
    fun invalidate(countryCode: String) {}
}

object NoRouting : StreamRouter {
    override fun decide(channel: Channel, availability: List<StreamAvailability>, directFailureStatus: Int?) =
        RouteDecision(Route.Direct, "Region routing is off")
    override suspend fun proxyFor(countryCode: String): ProxyConfig? = null
    override fun httpClientFor(proxy: ProxyConfig): OkHttpClient = OkHttpClient()
}
