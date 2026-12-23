package dev.v57.swiftui

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.lang.ref.WeakReference
import java.nio.ByteBuffer

/** What a service answers: text, and bytes (a ByteArray or a direct ByteBuffer) when it has any. */
internal class Answer(val fields: List<String> = emptyList(), val bytes: Any? = null) {
    constructor(vararg fields: String) : this(fields.toList())
}

/** What Swift asks: the call's fields, and its bytes, which are only there during the call. */
internal class Request(val fields: Array<String>, val bytes: ByteBuffer?) {
    operator fun get(index: Int) = fields.getOrElse(index) { "" }
    fun int(index: Int) = get(index).toIntOrNull() ?: 0
    fun double(index: Int) = get(index).toDoubleOrNull() ?: 0.0
    fun from(index: Int) = fields.drop(index)
    fun byteArray(): ByteArray? = bytes?.let { ByteArray(it.remaining()).also { copy -> it.duplicate().get(copy) } }
}

/**
 * Android's system services for Swift's `AndroidServices`: one call by name, from any thread. A service that answers
 * later takes a listener's number as its first field and sends it events.
 */
@SuppressLint("StaticFieldLeak") // the application context
internal object SystemServices {
    private val services = HashMap<String, (Request) -> Answer?>()
    /** The scene, by its id, that the window being made shows (SwiftUIActivity.sceneName) */
    var sceneName: String? = null
    val main = Handler(Looper.getMainLooper())
    val context: Context get() = SecretStore.context

    init {
        register("activity.permission") { r -> Answer(if (granted(r[0])) "1" else "0") }
        register("activity.requestPermission") { r ->
            val listener = r.int(0)
            Activities.requestPermissions(r.from(1)) { emit(listener, if (it) "1" else "0") }
            Answer()
        }
        // A listener for each time the app comes to the front, until `activity.resumed.stop`.
        register("activity.resumed") { r -> Activities.listeners += r.int(0); Answer() }
        register("activity.resumed.stop") { r -> Activities.listeners -= r.int(0); Answer() }
        // Longest side. The app's icon as a PNG, the whole square; drawn once per installed version, as it takes a while.
        register("app.icon") { r ->
            val updated = context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime
            val kept = java.io.File(context.cacheDir, "app-icon-${r[0]}-$updated.png")
            if (kept.exists()) return@register Answer(bytes = kept.readBytes())
            val id = context.resources.getIdentifier("app_icon", "drawable", context.packageName)
            val picture = (if (id != 0) context.getDrawable(id) else context.packageManager.getApplicationIcon(context.applicationInfo)) ?: return@register null
            val side = r.int(0)
            val bitmap = android.graphics.Bitmap.createBitmap(side, side, android.graphics.Bitmap.Config.ARGB_8888)
            picture.setBounds(0, 0, side, side)
            picture.draw(android.graphics.Canvas(bitmap))
            Pictures.encoded(bitmap, "png", 1.0)?.also { answer -> (answer.bytes as? ByteArray)?.let(kept::writeBytes) }
        }
        Notifications.register()
        Pictures.register()
        DeviceLock.register()
        Opening.register()
        MediaControls.register()
        Background.register()
        Pickers.register()
        DeviceState.register()
        MediaFiles.register()
        Tunnels.register()
        AutofillActivity.register()
        SharedStore.register()
        register("window.scene") { sceneName?.let { Answer(it) }.also { sceneName = null } }
    }

    fun register(name: String, service: (Request) -> Answer?) { services[name] = service }

    @JvmStatic
    fun call(name: String, fields: Array<String>, bytes: ByteBuffer?): Array<Any?>? {
        val service = services[name] ?: return null.also { Log.w(SwiftUIActivity.TAG, "No service $name") }
        val answer = try {
            Stalls.watch({ name }) { service(Request(fields, bytes)) }
        } catch (error: Exception) {
            Log.w(SwiftUIActivity.TAG, "$name: $error")
            null
        } ?: return null
        return arrayOf(answer.fields.toTypedArray(), answer.bytes)
    }

    fun emit(listener: Int, vararg fields: String, bytes: Any? = null) = Native.serviceEvent(listener, arrayOf(*fields), bytes)

    fun granted(permission: String) = context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    /** Whether the app's manifest asks for `permission` at all: asking for another one fails without a word. */
    fun declares(permission: String): Boolean =
        context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS).requestedPermissions?.contains(permission) == true
}

/** The activity in front, for what only an activity can do: permission prompts and other apps' screens with a result. */
internal object Activities {
    private var front = WeakReference<Activity>(null)
    val current: Activity? get() = front.get()?.takeIf { !it.isDestroyed }

    private var nextCode = 0x6000
    private val permissions = HashMap<Int, (Boolean) -> Unit>()
    private val results = HashMap<Int, (Int, Intent?) -> Unit>()

    @Volatile var listeners = emptySet<Int>()

    fun resumed(activity: Activity) {
        front = WeakReference(activity)
        for (listener in listeners) SystemServices.emit(listener)
    }

    /** `answer` gets whether all of them are allowed; at once when they were already, or there is no window to ask in. */
    fun requestPermissions(names: List<String>, answer: (Boolean) -> Unit) = SystemServices.main.post {
        val missing = names.filter { !SystemServices.granted(it) }
        val activity = current
        if (missing.isEmpty() || activity == null) return@post answer(missing.isEmpty())
        val code = nextCode++
        permissions[code] = answer
        activity.requestPermissions(missing.toTypedArray(), code)
    }

    /** From the activity's `onRequestPermissionsResult`. */
    fun permissionsAnswered(code: Int, results: IntArray) {
        // An interrupted request comes back empty.
        permissions.remove(code)?.invoke(results.isNotEmpty() && results.all { it == PackageManager.PERMISSION_GRANTED })
    }

    /** Main thread. False when no app handles `intent`. */
    @Suppress("DEPRECATION")
    fun startForResult(intent: Intent, result: (Int, Intent?) -> Unit): Boolean {
        val activity = current ?: return false
        val code = nextCode++
        results[code] = result
        return runCatching { activity.startActivityForResult(intent, code) }.onFailure { results.remove(code) }.isSuccess
    }

    fun finished(code: Int, result: Int, data: Intent?): Boolean {
        (results.remove(code) ?: return false)(result, data)
        return true
    }
}
