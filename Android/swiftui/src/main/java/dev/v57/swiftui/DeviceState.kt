package dev.v57.swiftui

import android.content.Context
import android.hardware.camera2.CameraManager
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.PowerManager
import android.view.Display
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager

/** The display's rotation, the keyboard, the device's temperature, and which cameras run at once. */
internal object DeviceState {
    private val context get() = SystemServices.context
    private var thermal = emptySet<Int>()
    private var watchesHeat = false

    private val keyboardListeners = java.util.concurrent.CopyOnWriteArraySet<Int>()
    private var showsKeyboard = false

    fun keyboardChanged(shown: Boolean) {
        if (shown == showsKeyboard) return
        showsKeyboard = shown
        for (listener in keyboardListeners) SystemServices.emit(listener, if (shown) "1" else "0")
    }

    fun register() {
        // Degrees the screen is turned from the device's natural orientation
        SystemServices.register("display.rotation") {
            val display = context.getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY)
            Answer(((display?.rotation ?: 0) * 90).toString())
        }
        // Fields: whether the status bar and the navigation bar hide ("1"). A swipe from the edge shows them for a moment.
        SystemServices.register("window.hideBars") { r ->
            val status = r[0] == "1"; val navigation = r[1] == "1"
            SystemServices.main.post {
                val window = Activities.current?.window ?: return@post
                if (Build.VERSION.SDK_INT >= 30) {
                    val bars = window.insetsController ?: return@post
                    bars.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                    if (status) bars.hide(WindowInsets.Type.statusBars()) else bars.show(WindowInsets.Type.statusBars())
                    if (navigation) bars.hide(WindowInsets.Type.navigationBars()) else bars.show(WindowInsets.Type.navigationBars())
                }
            }
            Answer()
        }
        // Field: 0 (the darkest) to 1, or nothing for the system's own. Only while the app is in front.
        SystemServices.register("window.brightness") { r ->
            val level = r[0].toFloatOrNull() ?: WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
            SystemServices.main.post {
                Activities.current?.window?.let { it.attributes = it.attributes.apply { screenBrightness = level } }
            }
            Answer()
        }
        // Field: a listener for changes, or none. PowerManager's THERMAL_STATUS, 0 (none) to 6 (shutdown).
        SystemServices.register("device.thermal") { r ->
            if (Build.VERSION.SDK_INT < 29) return@register Answer("0")
            val power = context.getSystemService(Context.POWER_SERVICE) as PowerManager
            if (r.int(0) != 0) synchronized(this) {
                thermal = thermal + r.int(0)
                if (!watchesHeat) {
                    watchesHeat = true
                    power.addThermalStatusListener { status -> for (listener in thermal) SystemServices.emit(listener, status.toString()) }
                }
            }
            Answer(power.currentThermalStatus.toString())
        }
        // Posted: Swift may be in the middle of an update, and a field it focuses in the same one keeps its keyboard.
        // Emits "1" when the on-screen keyboard comes up and "0" when it goes.
        SystemServices.register("keyboard.listen") { r -> keyboardListeners += r.int(0); Answer() }
        SystemServices.register("keyboard.stopListening") { r -> keyboardListeners -= r.int(0); Answer() }
        SystemServices.register("keyboard.dismiss") {
            val activity = Activities.current
            val field = activity?.currentFocus as? android.widget.EditText ?: return@register Answer()
            SystemServices.main.post {
                if (!field.isFocused) return@post
                field.clearFocus()
                activity.getSystemService(android.view.inputmethod.InputMethodManager::class.java).hideSoftInputFromWindow(field.windowToken, 0)
            }
            Answer()
        }
        SystemServices.register("keyboard.isConnected") {
            Answer(if (context.resources.configuration.keyboard == android.content.res.Configuration.KEYBOARD_QWERTY) "1" else "0")
        }
        // The sets of cameras that can run together, each its identifiers with commas
        SystemServices.register("camera.together") {
            if (Build.VERSION.SDK_INT < 30) return@register Answer()
            val cameras = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
            Answer(cameras.concurrentCameraIds.map { it.joinToString(",") })
        }
    }
}
