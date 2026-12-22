package dev.v57.swiftui

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.FileObserver
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.MimeTypeMap
import android.widget.Toast
import java.io.File
import java.io.FileNotFoundException
import kotlin.concurrent.thread

/**
 * `fileImporter`, `fileExporter` and `FileDialogs`: the system's document picker. It answers with content URIs, which
 * Swift can't open as files, so:
 * - a picked document is copied into the app's Documents/Opened, and the app works on that copy;
 * - a document to save is a file in the cache, copied into the chosen document whenever it was written.
 * Folders have no path an app could use: those requests end like a cancelled one.
 */
class FileDialogs(private val activity: Activity, private val report: (id: String, paths: List<String>?) -> Unit) {
    private class Request(val id: String, val saves: Boolean)

    private val pending = HashMap<Int, Request>()
    private var nextCode = FIRST_CODE

    /** Fields (U+001F separated): id, kind (open, save), multiple, default filename, MIME types (";"-separated). */
    fun present(description: String): Boolean {
        val f = description.split('\u001F')
        val saves = f[1] == "save"
        val types = f[4].split(';').filter { it.isNotEmpty() }
        val intent = Intent(if (saves) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
        if (saves) {
            val extension = f[3].substringAfterLast('.', "").lowercase()
            intent.type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: "application/octet-stream"
            intent.putExtra(Intent.EXTRA_TITLE, f[3])
        } else {
            intent.type = types.singleOrNull() ?: "*/*"
            if (types.size > 1) intent.putExtra(Intent.EXTRA_MIME_TYPES, types.toTypedArray())
            intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, f[2] == "1")
        }
        val code = nextCode++
        pending[code] = Request(f[0], saves)
        return runCatching { @Suppress("DEPRECATION") activity.startActivityForResult(intent, code) }.onFailure { pending.remove(code) }.isSuccess
    }

    /** From the activity's `onActivityResult`; false for a code that isn't a dialog's. */
    fun finished(code: Int, result: Int, data: Intent?): Boolean {
        val request = pending.remove(code) ?: return false
        val clip = data?.clipData
        val uris = if (clip != null) (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri } else listOfNotNull(data?.data)
        if (result != Activity.RESULT_OK || uris.isEmpty()) {
            report(request.id, null)
            return true
        }
        // Documents can be large, or come from the network.
        thread(name = "SwiftUI files") {
            val paths = uris.mapNotNull { uri ->
                runCatching { if (request.saves) destination(uri) else copy(uri) }
                    .onFailure { failed("open", uri, it) }.getOrNull()?.absolutePath
            }
            main.post { report(request.id, paths.ifEmpty { null }) }
        }
        return true
    }

    private fun name(uri: Uri): String {
        val shown = activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
        // The name is another app's: only its last part, never a path.
        val name = File(shown ?: uri.lastPathSegment ?: "").name
        return if (name.isEmpty() || name == "." || name == "..") "Document" else name
    }

    private fun copy(uri: Uri): File {
        val folder = File(activity.filesDir, "Documents/Opened").apply { mkdirs() }
        val name = name(uri)
        val base = name.substringBeforeLast('.', name)
        val extension = name.removePrefix(base)
        // createNewFile claims the name, for documents picked together under one name.
        val file = generateSequence(1) { it + 1 }.map { File(folder, if (it == 1) name else "$base $it$extension") }.first { it.createNewFile() }
        try {
            (activity.contentResolver.openInputStream(uri) ?: throw FileNotFoundException(uri.toString())).use { input ->
                file.outputStream().use { input.copyTo(it) }
            }
        } catch (error: Throwable) {
            file.delete()
            throw error
        }
        return file
    }

    private fun destination(uri: Uri): File {
        val folder = File(activity.cacheDir, "Saving/${System.nanoTime()}").apply { mkdirs() }
        val file = File(folder, name(uri))
        saving.add(Saving(activity.applicationContext, uri, file).apply { startWatching() })
        return file
    }

    /** Copies `file` into its document once a writer closed it or moved it into place (an atomic write), then removes it. */
    @Suppress("DEPRECATION") // The File initializer needs Android 10.
    private class Saving(val context: android.content.Context, val uri: Uri, val file: File) :
        FileObserver(file.parentFile!!.path, CLOSE_WRITE or MOVED_TO) {
        private var writes = 0

        override fun onEvent(event: Int, path: String?) {
            if (path != file.name) return
            val written = ++writes
            try {
                (context.contentResolver.openOutputStream(uri, "wt") ?: throw FileNotFoundException(uri.toString())).use { output ->
                    file.inputStream().use { it.copyTo(output) }
                }
            } catch (error: Throwable) {
                failed("save", uri, error)
                main.post { Toast.makeText(context, "Couldn’t save ${file.name}", Toast.LENGTH_LONG).show() }
                return
            }
            // The app may still read it, or write it again.
            main.postDelayed({
                if (writes != written) return@postDelayed
                stopWatching()
                file.parentFile?.deleteRecursively()
                saving.remove(this)
            }, 30_000)
        }
    }

    companion object {
        private const val FIRST_CODE = 0x5F00
        private val main = Handler(Looper.getMainLooper())
        /** An observer stops when it's collected; the app may write after its window is gone. */
        private val saving = java.util.Collections.synchronizedSet(HashSet<FileObserver>())

        private fun failed(what: String, uri: Uri, error: Throwable) {
            Log.w(SwiftUIActivity.TAG, "Couldn't $what a document of ${uri.authority}: $error")
        }

        /** What a process that ended early left behind, and what the app's own trash (`trashItem`) held for 30 days. */
        fun cleanUp(context: android.content.Context) {
            File(context.cacheDir, "Saving").deleteRecursively()
            val trash = File(context.filesDir, ".local/share/Trash")
            val expired = System.currentTimeMillis() - 30L * 24 * 60 * 60 * 1000
            for (info in File(trash, "info").listFiles().orEmpty()) {
                if (info.lastModified() > expired) continue
                File(trash, "files/" + info.name.removeSuffix(".trashinfo")).deleteRecursively()
                info.delete()
            }
        }
    }
}
