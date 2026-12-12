package dev.procs.app

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import mobile.Mobile

/**
 * The Go engine lives for the application process, independently of Flutter's
 * activity. Observe its default network exactly once, including while the VPN
 * is stopped. This observer cannot create, authorize or restart a VPN.
 */
internal object UnderlayWatch {
    @Volatile private var handler: Handler? = null
    private var service: TunnelService? = null
    private var network: Network? = null
    private var caps: NetworkCapabilities? = null
    private var props: LinkProperties? = null
    private var blocked = false
    private var last: Snapshot? = null
    private var lastRefresh = 0L
    private var sleep = 0L
    private var revision = 0

    private data class Snapshot(
        val network: Network?,
        val kind: String,
        val online: Boolean,
        val validated: Boolean,
        val routes: Int,
        val addresses: Int,
        val dns: String
    )

    private fun snapshot(): Snapshot {
        val c = caps
        val p = props
        val kind = when {
            c == null -> ""
            c.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
            c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            c.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            c.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "other"
        }
        val online = !blocked && network != null && p != null && c != null &&
            c.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            c.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_SUSPENDED)
        val dns = if (online && kind != "vpn") {
            p.dnsServers.mapNotNull { it.hostAddress }.distinct().take(8).joinToString(" ")
        } else ""
        // Local comparison only. Never send SSIDs, addresses or routes to UI.
        return Snapshot(network, kind, online,
            c?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true,
            p?.routes.hashCode(), p?.linkAddresses.hashCode(), dns)
    }

    private fun publish(force: Boolean) {
        val next = snapshot()
        if (!force && next == last) return
        if (next != last) revision++
        last = next
        lastRefresh = SystemClock.elapsedRealtime()
        runCatching { service?.updateUnderlay(next.network.takeIf { next.online && next.kind != "vpn" }) }
        runCatching { Mobile.networkChanged(next.kind, next.online, next.dns, revision) }
    }

    private val apply = Runnable { publish(false) }
    private fun schedule() {
        handler?.run {
            if (!hasCallbacks(apply)) postDelayed(apply, 650)
        }
    }

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(value: Network) {
            if (network != value) {
                network = value
                blocked = false
                caps = null
                props = null
                schedule()
            }
        }
        override fun onLost(value: Network) {
            if (network != value) return
            network = null
            caps = null
            props = null
            schedule()
        }
        override fun onCapabilitiesChanged(value: Network, capabilities: NetworkCapabilities) {
            if (value != network) return
            caps = capabilities
            schedule()
        }
        override fun onLinkPropertiesChanged(value: Network, properties: LinkProperties) {
            if (value != network) return
            props = properties
            schedule()
        }
        override fun onBlockedStatusChanged(value: Network, isBlocked: Boolean) {
            if (value != network) return
            blocked = isBlocked
            schedule()
        }
    }

    @Synchronized
    fun install(app: Context) {
        if (handler != null) return
        val thread = HandlerThread("Procs-network")
        thread.start()
        val h = Handler(thread.looper)
        handler = h
        try {
            app.getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(callback, h)
            h.post { schedule() }
        } catch (_: RuntimeException) {
            handler = null
            thread.quitSafely()
        }
    }

    // No wake lock. The delayed callback only runs when the CPU is already up.
    private val resumeCheck = object : Runnable {
        override fun run() {
            if (service == null) return
            val current = SystemClock.elapsedRealtime() - SystemClock.uptimeMillis()
            if (current - sleep > 15_000L) publish(true)
            sleep = current
            handler?.postDelayed(this, 15_000L)
        }
    }

    fun resume() {
        handler?.post {
            if (SystemClock.elapsedRealtime() - lastRefresh > 30_000L) publish(true)
        }
    }

    fun attach(value: TunnelService) {
        handler?.post {
            service = value
            sleep = SystemClock.elapsedRealtime() - SystemClock.uptimeMillis()
            handler?.removeCallbacks(resumeCheck)
            handler?.postDelayed(resumeCheck, 15_000L)
            publish(true)
        }
    }

    fun detach(value: TunnelService) {
        handler?.post {
            if (service === value) {
                service = null
                handler?.removeCallbacks(resumeCheck)
            }
        }
    }
}
