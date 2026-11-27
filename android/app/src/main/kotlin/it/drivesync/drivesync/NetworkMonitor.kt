package it.drivesync.drivesync

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

/** Conservative default-network classification. Unknown and VPN are denied. */
class NetworkMonitor(context: Context) : EventChannel.StreamHandler {
    private val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var sink: EventChannel.EventSink? = null
    private var registered = false
    @Volatile private var currentNetwork: Network? = null
    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            currentNetwork = network
            publish("unknown")
        }
        override fun onLost(network: Network) {
            if (currentNetwork == network) { currentNetwork = null; publish("offline") }
        }
        override fun onUnavailable() = publish("offline")
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            if (currentNetwork == network) publish(classify(caps))
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        close()
        sink = events
        publish("unknown")
        try {
            manager.registerDefaultNetworkCallback(callback)
            registered = true
            if (manager.activeNetwork == null) publish("offline")
        } catch (e: Exception) {
            publish("unknown")
        }
    }

    override fun onCancel(arguments: Any?) = close()

    fun close() {
        sink = null
        currentNetwork = null
        if (registered) {
            try { manager.unregisterNetworkCallback(callback) } catch (_: IllegalArgumentException) { }
            registered = false
        }
    }

    private fun publish(value: String) {
        val recipient = sink ?: return
        main.post { if (sink === recipient) recipient.success(value) }
    }

    private fun classify(caps: NetworkCapabilities): String {
        if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) ||
            !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) return "offline"
        if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) return "unknown"
        val wifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
        val cellular = caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)
        if (wifi == cellular) return "unknown"
        if (wifi) return "wifi"
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return "unknown"
        return if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_ROAMING)) "mobile" else "roaming"
    }
}
