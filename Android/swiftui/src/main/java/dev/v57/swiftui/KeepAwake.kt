package dev.v57.swiftui

import android.os.Handler
import android.os.Looper
import java.util.Collections
import java.util.WeakHashMap

/** Keeps the screen on while one of the app's windows shows (Swift's `AndroidDevice.keepsScreenOn`, from any thread). */
internal object KeepAwake {
    private val views: MutableSet<HostView> = Collections.newSetFromMap(WeakHashMap())
    private var isOn = false

    fun add(view: HostView) {
        views += view
        view.keepScreenOn = isOn
    }

    @JvmStatic
    fun set(on: Boolean) {
        Handler(Looper.getMainLooper()).post {
            isOn = on
            for (view in views) view.keepScreenOn = on
        }
    }
}
