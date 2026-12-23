package dev.v57.swiftui

import android.app.Activity
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Bundle
import android.util.Log
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher

/**
 * Runs a SwiftUI app: loads the Swift library named by the `dev.v57.swiftui.library` meta-data,
 * runs its `@main` App (which registers the scenes) and shows the launch scene in a [HostView].
 */
open class SwiftUIActivity : Activity() {
    lateinit var hostView: HostView
        private set

    private val backCallback = OnBackInvokedCallback {
        if (!Native.back(hostView.host)) leave()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Debugging: `am start -e env.NAME value` sets environment variables for the Swift app (debuggable builds:
        // any app can start this activity).
        val environment = if (debuggable) intent.extras?.keySet().orEmpty().filter { it.startsWith("env.") }
            .associate { it.removePrefix("env.") to (intent.getStringExtra(it) ?: "") } else emptyMap()
        Activities.resumed(this)
        AppHost.start(applicationContext, libraryName(), environment)
        SystemServices.sceneName = sceneName
        hostView = HostView(this, scene = if (sceneName != null) NAMED_SCENE else intent.getIntExtra(EXTRA_SCENE, -1))
        hostView.onToolbarChange = { items ->
            actionBar?.setDisplayHomeAsUpEnabled(items.any { it.id == BACK })
            invalidateOptionsMenu()
        }
        // Debugging: a phone's window on a tablet (`-e env.SWIFTUI_WINDOW 390x720 -e env.SWIFTUI_DEVICE_KIND phone`).
        val size = environment["SWIFTUI_WINDOW"]?.split("x")?.mapNotNull { it.toFloatOrNull()?.times(resources.displayMetrics.density)?.toInt() }
        if (size?.size == 2) {
            setContentView(android.widget.FrameLayout(this).apply {
                addView(hostView, android.widget.FrameLayout.LayoutParams(size[0], size[1], android.view.Gravity.BOTTOM or android.view.Gravity.CENTER_HORIZONTAL))
            })
        } else {
            setContentView(hostView)
        }
        if (hidesRecents && android.os.Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false)
        hostView.postDelayed({ releaseFreedMemory() }, 3000)
        // Debugging: `am start --ei dev.v57.swiftui.dump <ms>` logs the view tree (tag SwiftUIDump).
        val dumpDelay = if (debuggable) intent.getIntExtra(EXTRA_DUMP, -1) else -1
        if (dumpDelay >= 0) hostView.postDelayed({ hostView.dump() }, dumpDelay.toLong())
        if (android.os.Build.VERSION.SDK_INT >= 33) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, backCallback)
        }
    }

    override fun onCreateOptionsMenu(menu: android.view.Menu): Boolean {
        for ((index, item) in hostView.toolbar.withIndex()) {
            if (item.id == BACK) continue
            val menuItem = menu.add(0, index + 1, index, item.title.ifEmpty { item.glyph })
            menuItem.isEnabled = item.enabled
            if (item.glyph.isNotEmpty()) menuItem.icon = SymbolDrawable(item.glyph, item.filled, resources.displayMetrics.density).apply {
                setTint(Theme.color(this@SwiftUIActivity, android.R.attr.textColorPrimary, if (Theme.isDark(this@SwiftUIActivity)) -1 else 0xFF000000.toInt()))
            }
            menuItem.setShowAsAction(android.view.MenuItem.SHOW_AS_ACTION_IF_ROOM)
        }
        return true
    }

    override fun onOptionsItemSelected(item: android.view.MenuItem): Boolean {
        if (item.itemId == android.R.id.home) {
            hostView.toolbarAction(BACK)
            return true
        }
        val entry = hostView.toolbar.getOrNull(item.itemId - 1) ?: return super.onOptionsItemSelected(item)
        hostView.toolbarAction(entry.id)
        return true
    }

    /** Back with nothing left to go back to: the app's window goes behind, as it was, as Home does; an extra one closes. */
    private fun leave() {
        if (!isTaskRoot || !moveTaskToBack(false)) finish()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (!Native.back(hostView.host)) leave()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (hostView.fileDialogs!!.finished(requestCode, resultCode, data) || Activities.finished(requestCode, resultCode, data)) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        Activities.permissionsAnswered(requestCode, grantResults)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        hostView.configurationChanged(newConfig)
    }

    /** Debugging: `am broadcast -a dev.v57.swiftui.DUMP -p <package>` logs the view tree. */
    private val dumpReceiver = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: android.content.Context, intent: android.content.Intent) = hostView.dump()
    }

    private val debuggable get() = applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0
    private var dumping = false

    /** Whether the list of recent apps shows no picture of this one (`dev.v57.swiftui.hidesRecents` on the application). */
    private val hidesRecents by lazy {
        packageManager.getApplicationInfo(packageName, PackageManager.GET_META_DATA).metaData?.getBoolean("dev.v57.swiftui.hidesRecents") == true
    }

    override fun onResume() {
        super.onResume()
        Activities.resumed(this)
        if (KeepRunning.current == null) Background.keepRunning()
        if (hidesRecents && android.os.Build.VERSION.SDK_INT < 33) window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        hostView.phaseChanged(HostView.PHASE_ACTIVE)
        if (!debuggable) return
        dumping = true
        val filter = android.content.IntentFilter("dev.v57.swiftui.DUMP")
        if (android.os.Build.VERSION.SDK_INT >= 33) registerReceiver(dumpReceiver, filter, RECEIVER_EXPORTED)
        else registerReceiver(dumpReceiver, filter)
    }

    override fun onPause() {
        if (dumping) unregisterReceiver(dumpReceiver)
        dumping = false
        if (hidesRecents && android.os.Build.VERSION.SDK_INT < 33) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        hostView.phaseChanged(HostView.PHASE_INACTIVE)
        super.onPause()
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        releaseFreedMemory()
    }

    /** Off the main thread: it goes through the whole heap. The runtime's collector too, which otherwise keeps what the
     * start left behind (three times what's in use) until something asks for more. */
    private fun releaseFreedMemory() {
        Thread({
            Runtime.getRuntime().gc()
            Native.releaseFreedMemory()
        }, "memory").start()
    }

    override fun onStop() {
        hostView.phaseChanged(HostView.PHASE_BACKGROUND)
        // Without a media service of its own the app plays nothing out of sight.
        MediaSession.interruptAll()
        super.onStop()
    }

    override fun onDestroy() {
        if (android.os.Build.VERSION.SDK_INT >= 33) onBackInvokedDispatcher.unregisterOnBackInvokedCallback(backCallback)
        hostView.destroy()
        super.onDestroy()
    }

    /** The id of the scene an activity of its own shows; null for the launch scene, or the window being opened. */
    protected open val sceneName: String? get() = null

    protected open fun libraryName(): String {
        val info = packageManager.getActivityInfo(componentName, PackageManager.GET_META_DATA)
        return info.metaData?.getString(META_LIBRARY)
            ?: error("Set <meta-data android:name=\"$META_LIBRARY\" android:value=\"<SwiftLibrary>\"/> on the activity")
    }

    companion object {
        const val META_LIBRARY = "dev.v57.swiftui.library"
        const val BACK = "navigation.back"
        /** Index of the scene to show (default: the one that opens at launch). */
        private const val NAMED_SCENE = -2
        const val EXTRA_SCENE = "dev.v57.swiftui.scene"
        const val EXTRA_DUMP = "dev.v57.swiftui.dump"
        internal const val TAG = "SwiftUI"

        internal fun log(message: String) = Log.i(TAG, message)
    }
}
