package io.github.rhan1.antenna.player

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import io.github.rhan1.antenna.core.NetworkPathSnapshot

interface NetworkMonitor {
    fun start(onChange: (NetworkPathSnapshot) -> Unit)
    fun stop()
    /** The app's one answer to "is the internet there"; without it, no failure counts against a channel. */
    fun isOnline(): Boolean = true
    /** The network and addresses of the last report: two Wi-Fis or two VPN servers have the same snapshot. */
    val connection: Any? get() = null
}

class SystemNetworkMonitor(context: Context) : NetworkMonitor {
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private var callback: ConnectivityManager.NetworkCallback? = null
    private var generation = 0
    override var connection: Any? = null
        private set

    /** Android has reached the internet over this network; a hotel login page or a dead router does not count. */
    override fun isOnline(): Boolean = connectivity.activeNetwork?.let(connectivity::getNetworkCapabilities).let {
        hasInternet(it) && it?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
    }
    private fun hasInternet(capabilities: NetworkCapabilities?) = capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true

    override fun start(onChange: (NetworkPathSnapshot) -> Unit) {
        stop()
        val activeGeneration = ++generation
        fun publish() {
            handler.post {
                if (activeGeneration != generation) return@post
                val network = connectivity.activeNetwork
                val capabilities = network?.let(connectivity::getNetworkCapabilities)
                val interfaces = mutableListOf<String>()
                val link = network?.let(connectivity::getLinkProperties)
                link?.interfaceName?.let(interfaces::add)
                connection = network to link?.linkAddresses?.map { it.address }?.toSet()
                val transports = listOf(
                    NetworkCapabilities.TRANSPORT_CELLULAR to "cellular",
                    NetworkCapabilities.TRANSPORT_WIFI to "wifi",
                    NetworkCapabilities.TRANSPORT_BLUETOOTH to "bluetooth",
                    NetworkCapabilities.TRANSPORT_ETHERNET to "ethernet",
                    NetworkCapabilities.TRANSPORT_VPN to "vpn",
                    NetworkCapabilities.TRANSPORT_WIFI_AWARE to "wifi_aware",
                    NetworkCapabilities.TRANSPORT_LOWPAN to "lowpan",
                )
                transports.filter { capabilities?.hasTransport(it.first) == true }.forEach { interfaces.add(it.second) }
                onChange(NetworkPathSnapshot(hasInternet(capabilities), interfaces))
            }
        }
        val listener = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = publish()
            override fun onLost(network: Network) = publish()
            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) = publish()
            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) = publish()
        }
        callback = listener
        connectivity.registerDefaultNetworkCallback(listener)
        // Android stays silent when there is no network at all; say so, or its return would look like the first report.
        publish()
    }

    override fun stop() {
        generation++
        callback?.let { try { connectivity.unregisterNetworkCallback(it) } catch (_: IllegalArgumentException) { } }
        callback = null
    }
}
