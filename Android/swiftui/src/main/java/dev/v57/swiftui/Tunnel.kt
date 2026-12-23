package dev.v57.swiftui

import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.ParcelFileDescriptor
import android.system.OsConstants
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** The device's VPN for an app that makes a network of its own (PlatformVPN): the app reads and writes its packets. */
internal object Tunnels {
    @Volatile private var service: Tunnel? = null
    @Volatile private var started = CountDownLatch(1)
    private var revoked = 0
    /** Protecting needs the user's consent to the VPN, not the service. */
    private val protector by lazy { Tunnel() }

    fun register() {
        val context = SystemServices.context
        SystemServices.register("tunnel.allowed") { Answer(if (VpnService.prepare(context) == null) "1" else "0") }
        // Field: a listener, told "1" when the user lets the app set up a VPN (at once when they did already).
        SystemServices.register("tunnel.request") { r ->
            SystemServices.main.post {
                val ask = VpnService.prepare(context)
                val asks = ask != null && Activities.startForResult(ask) { _, _ -> SystemServices.emit(r.int(0), if (VpnService.prepare(context) == null) "1" else "0") }
                if (!asks) SystemServices.emit(r.int(0), if (ask == null) "1" else "0")
            }
            Answer()
        }
        // Fields: name, largest packet, then addresses, routes ("10.0.0.0/8") and DNS servers, each with spaces. Answers the
        // tunnel's file descriptor, the caller's to close. Not on the main thread: it waits for the service.
        SystemServices.register("tunnel.open") { r ->
            val tunnel = service ?: run {
                context.startService(Intent(context, Tunnel::class.java))
                started.await(5, TimeUnit.SECONDS)
                service
            } ?: return@register null
            fun list(field: Int) = r[field].split(' ').filter { it.isNotEmpty() }
            tunnel.open(r[0], r.int(1), list(2), list(3), list(4))?.let { Answer(it.toString()) }
        }
        // Field: a socket of this process that stays out of the tunnel.
        SystemServices.register("tunnel.protect") { r -> Answer(if (protector.protect(r.int(0))) "1" else "0") }
        SystemServices.register("tunnel.close") { service?.stopSelf(); Answer() }
        // The DNS servers of the network the device is on, not a VPN's.
        SystemServices.register("network.dns") {
            val manager = context.getSystemService(ConnectivityManager::class.java)
            @Suppress("DEPRECATION") // what's there now, not what comes
            val networks = manager.allNetworks.filter { network ->
                val capabilities = manager.getNetworkCapabilities(network)
                capabilities != null && capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                    !capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
            }
            Answer(networks.flatMap { manager.getLinkProperties(it)?.dnsServers.orEmpty() }.mapNotNull { it.hostAddress })
        }
        // Field: a listener, told when the user or another VPN ended it.
        SystemServices.register("tunnel.onRevoke") { r -> revoked = r.int(0); Answer() }
    }

    fun created(tunnel: Tunnel) { service = tunnel; started.countDown() }

    fun destroyed(tunnel: Tunnel) {
        if (service !== tunnel) return
        service = null
        started = CountDownLatch(1)
    }

    fun revoked() { if (revoked != 0) SystemServices.emit(revoked) }
}

/** An app that uses it declares it in its manifest, with BIND_VPN_SERVICE and the `android.net.VpnService` action. */
class Tunnel : VpnService() {
    override fun onCreate() {
        super.onCreate()
        // The system starts it without a window when the user keeps the VPN always on.
        val library = packageManager.getLaunchIntentForPackage(packageName)?.component
            ?.let { packageManager.getActivityInfo(it, PackageManager.GET_META_DATA).metaData?.getString(SwiftUIActivity.META_LIBRARY) }
        if (library != null) AppHost.start(applicationContext, library)
        Tunnels.created(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_NOT_STICKY

    fun open(name: String, mtu: Int, addresses: List<String>, routes: List<String>, dns: List<String>): Int? {
        val builder = Builder().setSession(name).setMtu(mtu)
            // What the routes don't name goes on as it did, on both.
            .allowFamily(OsConstants.AF_INET).allowFamily(OsConstants.AF_INET6)
        for (address in addresses) builder.addAddress(address, if (':' in address) 128 else 32)
        for (route in routes) builder.addRoute(route.substringBefore('/'), route.substringAfter('/').toInt())
        for (server in dns) builder.addDnsServer(server)
        if (android.os.Build.VERSION.SDK_INT >= 29) builder.setMetered(false)
        packageManager.getLaunchIntentForPackage(packageName)?.let {
            builder.setConfigureIntent(PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE))
        }
        val descriptor: ParcelFileDescriptor = builder.establish() ?: return null
        return descriptor.detachFd()
    }

    override fun onRevoke() {
        Tunnels.revoked()
        super.onRevoke()
    }

    override fun onDestroy() {
        Tunnels.destroyed(this)
        super.onDestroy()
    }
}
