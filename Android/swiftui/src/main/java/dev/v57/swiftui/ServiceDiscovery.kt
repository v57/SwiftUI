package dev.v57.swiftui

import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.util.SparseArray
import java.net.Inet6Address
import java.net.InetAddress
import java.util.concurrent.Executors

/**
 * DNS-SD (Bonjour) browsing through the system's NsdManager, for Swift's `AndroidDevice.browseServices` (Platform's
 * PlatformDiscovery). Each change sends the whole list. Everything runs on one thread of its own.
 */
internal object ServiceDiscovery {
    private val thread = Executors.newSingleThreadExecutor { Thread(it, "dev.v57.discovery").apply { isDaemon = true } }
    private val manager by lazy { SecretStore.context.getSystemService(NsdManager::class.java) }
    private val browsers = SparseArray<Browser>()

    @JvmStatic fun start(id: Int, type: String) = thread.execute { browsers.put(id, Browser(id, type).also(Browser::start)) }
    @JvmStatic fun stop(id: Int) = thread.execute { browsers.get(id)?.stop(); browsers.remove(id) }

    private class Browser(private val id: Int, private val type: String) : NsdManager.DiscoveryListener {
        private val found = LinkedHashMap<String, NsdServiceInfo>()
        private val watchers = HashMap<String, NsdManager.ServiceInfoCallback>()
        /** Before Android 14 the system resolves one service at a time. */
        private val waiting = ArrayDeque<NsdServiceInfo>()
        private var isResolving = false
        private var isStopped = false

        fun start() {
            runCatching { manager.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, this) }
                .onFailure { android.util.Log.w("SwiftUI", "DNS-SD: $it") }
        }

        fun stop() {
            isStopped = true
            runCatching { manager.stopServiceDiscovery(this) }
            if (Build.VERSION.SDK_INT >= 34) for (watcher in watchers.values) runCatching { manager.unregisterServiceInfoCallback(watcher) }
            watchers.clear()
        }

        override fun onDiscoveryStarted(type: String) {}
        override fun onDiscoveryStopped(type: String) {}
        override fun onStopDiscoveryFailed(type: String, error: Int) {}
        override fun onStartDiscoveryFailed(type: String, error: Int) {
            android.util.Log.w("SwiftUI", "DNS-SD: browsing $type failed ($error)")
        }

        override fun onServiceFound(service: NsdServiceInfo) = thread.execute { if (!isStopped) resolve(service) }

        override fun onServiceLost(service: NsdServiceInfo) = thread.execute {
            val name = service.serviceName
            if (Build.VERSION.SDK_INT >= 34) watchers.remove(name)?.let { runCatching { manager.unregisterServiceInfoCallback(it) } }
            waiting.removeAll { it.serviceName == name }
            if (found.remove(name) != null) report()
        }

        private fun resolve(service: NsdServiceInfo) {
            val name = service.serviceName
            if (Build.VERSION.SDK_INT < 34) {
                waiting.addLast(service)
                return resolveNext()
            }
            if (name in watchers) return
            val watcher = object : NsdManager.ServiceInfoCallback {
                override fun onServiceInfoCallbackRegistrationFailed(error: Int) { watchers.remove(name) }
                override fun onServiceInfoCallbackUnregistered() {}
                override fun onServiceUpdated(info: NsdServiceInfo) = resolved(name, info)
                override fun onServiceLost() { if (found.remove(name) != null) report() }
            }
            watchers[name] = watcher
            runCatching { manager.registerServiceInfoCallback(service, thread, watcher) }.onFailure { watchers.remove(name) }
        }

        @Suppress("DEPRECATION")
        private fun resolveNext() {
            if (isResolving || isStopped) return
            val service = waiting.removeFirstOrNull() ?: return
            isResolving = true
            manager.resolveService(service, object : NsdManager.ResolveListener {
                override fun onServiceResolved(info: NsdServiceInfo) = done { resolved(service.serviceName, info) }
                override fun onResolveFailed(info: NsdServiceInfo, error: Int) = done {}
                private fun done(then: () -> Unit) = thread.execute {
                    isResolving = false
                    if (!isStopped) then()
                    resolveNext()
                }
            })
        }

        private fun resolved(name: String, info: NsdServiceInfo) {
            if (isStopped) return
            found[name] = info
            report()
        }

        /** A record per service: name, port, addresses (comma-separated), then the TXT record's keys and values in turn. */
        private fun report() {
            val records = found.map { (name, info) ->
                val fields = mutableListOf(name, info.port.toString(), addresses(info).mapNotNull(::text).joinToString(","))
                for ((key, value) in info.attributes) { fields += key; fields += value?.let { String(it) }.orEmpty() }
                fields.joinToString("\u001F")
            }
            Native.servicesChanged(id, records.joinToString("\u001E"))
        }

        @Suppress("DEPRECATION")
        private fun addresses(info: NsdServiceInfo): List<InetAddress> =
            if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)

        /** A link-local IPv6 address only means something with its interface, which Android doesn't always tell. */
        private fun text(address: InetAddress): String? =
            if (address is Inet6Address && address.isLinkLocalAddress && address.scopeId == 0) null else address.hostAddress
    }
}
