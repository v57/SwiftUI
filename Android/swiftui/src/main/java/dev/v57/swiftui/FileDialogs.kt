package dev.v57.swiftui

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.FileObserver
import android.os.Handler
import android.os.Looper
import android.webkit.MimeTypeMap
import android.widget.Toast
import java.io.File
import java.io.FileNotFoundException
import kotlin.concurrent.thread

/**
 * `fileImporter`, `fileExporter` and `FileDialogs`: the system's document picker. It answers with content URIs, which
 * Swift can't open as files, so:
 * - a picked document is copied into the app's Documents/Opened, and changes to the copy go back into it ([Documents]);
 * - a document to save is a file in the cache, copied into the chosen document whenever it was written;
 * - a folder is its path ([Pickers.folder] says when there is one).
 */
class FileDialogs(private val activity: Activity, private val report: (id: String, paths: List<String>?) -> Unit) {
    private class Request(val id: String, val kind: String) { val saves get() = kind == "save" }

    private val pending = HashMap<Int, Request>()
    private var nextCode = FIRST_CODE

    /** Fields (U+001F separated): id, kind (open, save, folder), multiple, default filename, MIME types (";"-separated). */
    fun present(description: String): Boolean {
        val f = description.split('\u001F')
        val saves = f[1] == "save"
        if (f[1] == "folder") return start(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), Request(f[0], f[1]))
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
            intent.addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        }
        return start(intent, Request(f[0], f[1]))
    }

    private fun start(intent: Intent, request: Request): Boolean {
        val code = nextCode++
        pending[code] = request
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
        if (request.kind == "folder") {
            Pickers.folder(activity, uris[0]) { path -> report(request.id, path?.let(::listOf)) }
            return true
        }
        val granted = data?.flags ?: 0
        // Documents can be large, or come from the network.
        thread(name = "SwiftUI files") {
            val paths = uris.mapNotNull { uri ->
                runCatching { if (request.saves) destination(uri) else copy(uri, granted) }
                    .onFailure { Documents.failed("open", uri, it) }.getOrNull()?.absolutePath
            }
            main.post { report(request.id, paths.ifEmpty { null }) }
        }
        return true
    }

    private fun copy(uri: Uri, granted: Int): File {
        val context = activity.applicationContext
        // The picker lets the app write to what it hands over, unless the document's provider can't.
        val writes = Documents.keepAccess(context, uri, granted or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        val input = context.contentResolver.openInputStream(uri) ?: throw FileNotFoundException(uri.toString())
        return input.use { Documents.copy(context, it, Documents.name(context, uri), uri.takeIf { writes }) }
    }

    private fun destination(uri: Uri): File {
        val folder = File(activity.cacheDir, "Saving/${System.nanoTime()}").apply { mkdirs() }
        val file = File(folder, Documents.name(activity, uri))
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
                Documents.write(context, file, uri)
            } catch (error: Throwable) {
                Documents.failed("save", uri, error)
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

        /** What a process that ended early left behind, and what the app's own trash (`trashItem`) held for 30 days. */
        fun cleanUp(context: android.content.Context) {
            for (name in listOf("Saving", "Picked", "Captured")) File(context.cacheDir, name).deleteRecursively()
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
