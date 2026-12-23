package dev.v57.swiftui

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Parcelable
import java.io.File
import kotlin.concurrent.thread

/**
 * What other apps and the system open in this one: links, documents (Open with), what they share, and its own
 * notifications. Each arrives in an activity without a window, which hands it to the app's window and is gone.
 * An app's manifest declares it with the links and types it takes (`App/Android/AndroidManifest.xml`).
 */
class OpenActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        when (intent.action) {
            NOTIFICATION -> Notifications.opened(intent.extras)
            Intent.ACTION_VIEW, Intent.ACTION_EDIT -> intent.data?.let { Opening.open(this, listOf(it), "open") }
            Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE -> Opening.share(this, intent)
        }
        // The window that is open, under this activity: without these flags Android puts a second one on top.
        val window = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
        packageManager.getLaunchIntentForPackage(packageName)?.let { startActivity(it.addFlags(window)) }
        finish()
    }

    companion object {
        const val NOTIFICATION = "dev.v57.swiftui.NOTIFICATION"
        const val INFO = "info"
    }
}

internal object Opening {
    private var listener = 0
    private val waiting = ArrayList<Array<String>>()

    fun register() {
        // Events: "open" with addresses (links, file URLs of documents), or "share" with file URLs and "text:…".
        SystemServices.register("opening.listen") { r ->
            val early = synchronized(waiting) {
                listener = r.int(0)
                waiting.toList().also { waiting.clear() }
            }
            for (event in early) SystemServices.emit(r.int(0), *event)
            Answer()
        }
    }

    private fun send(kind: String, what: List<String>) {
        if (what.isEmpty()) return
        val event = arrayOf(kind, *what.toTypedArray())
        val id = synchronized(waiting) { listener.also { if (it == 0) waiting += event } }
        if (id != 0) SystemServices.emit(id, *event)
    }

    fun open(activity: Activity, uris: List<Uri>, kind: String, texts: List<String> = emptyList()) {
        // A file the app can use where it is (it has all-files access, or a video too big for a copy) isn't copied.
        val inPlace = uris.filter { it.scheme == "content" }.associateWith { if (kind == "open") Documents.path(activity, it) else null }
        val documents = uris.filter { it.scheme == "content" && inPlace[it] == null }
        val paths = inPlace.values.filterNotNull().map { Uri.fromFile(it).toString() }
        // The right to read a document ends with the activity it was given to: its file is opened now and read later.
        val opened = documents.map { uri -> uri to runCatching { activity.contentResolver.openAssetFileDescriptor(uri, "r") }.getOrNull() }
        val links = uris.filter { it.scheme != "content" && it.scheme != "file" }.map { it.toString() } + texts.map { "text:$it" }
        if (documents.isEmpty()) return send(kind, paths + links)
        val context = activity.applicationContext
        val names = documents.associateWith { Documents.name(context, it) }
        val writable = documents.filter { kind == "open" && Documents.keepAccess(context, it, activity.intent.flags) }
        thread(name = "SwiftUI opening") {
            val files = opened.mapNotNull { (uri, descriptor) ->
                descriptor ?: return@mapNotNull null
                runCatching { descriptor.createInputStream().use { Documents.copy(context, it, names[uri]!!, uri.takeIf { it in writable }) } }
                    .onFailure { android.util.Log.w(SwiftUIActivity.TAG, "Couldn't open a document: $it") }.getOrNull()
            }
            SystemServices.main.post { send(kind, files.map { Uri.fromFile(it).toString() } + paths + links) }
        }
    }

    fun share(activity: Activity, intent: Intent) {
        @Suppress("DEPRECATION")
        val streams: List<Parcelable> =
            if (intent.action == Intent.ACTION_SEND_MULTIPLE) intent.getParcelableArrayListExtra<Parcelable>(Intent.EXTRA_STREAM).orEmpty()
            else listOfNotNull(intent.getParcelableExtra<Parcelable>(Intent.EXTRA_STREAM))
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        open(activity, streams.filterIsInstance<Uri>(), "share", listOfNotNull(text))
    }
}
