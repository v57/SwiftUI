package dev.v57.swiftui

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.FileObserver
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.util.Log
import android.widget.Toast
import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream
import java.util.zip.CRC32

/**
 * Other apps' documents the user opened here. Android names them by content URI, which Swift can't open as files, so
 * the app works on a copy in its Documents/Opened, and what it writes there goes back into the document, also after a
 * restart (the link is kept while the copy is), as if it had been opened in place.
 */
internal object Documents {
    private val main = Handler(Looper.getMainLooper())
    private var watcher: Watcher? = null
    /** What each copy held when it last matched its document: writing the same again isn't a change. */
    private val synced = HashMap<String, Long>()

    private fun links(context: Context) = context.getSharedPreferences("dev.v57.documents", Context.MODE_PRIVATE)
    private fun folder(context: Context) = File(context.filesDir, "Documents/Opened")

    fun name(context: Context, uri: Uri): String {
        val shown = runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }
        }.getOrNull()
        // The name is another app's: only its last part, never a path.
        val name = File(shown ?: uri.lastPathSegment ?: "").name
        return if (name.isEmpty() || name == "." || name == "..") "Document" else name
    }

    /** Keeps the right to a document past this process; whether that includes writing to it. */
    fun keepAccess(context: Context, uri: Uri, granted: Int): Boolean {
        val both = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        val persistable = granted and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION != 0 || granted == both
        if (persistable) {
            if (runCatching { context.contentResolver.takePersistableUriPermission(uri, both) }.isSuccess) return true
            runCatching { context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        }
        return granted and Intent.FLAG_GRANT_WRITE_URI_PERMISSION != 0
    }

    /**
     * The document's own file, when the app may read and change it there for good, or it's too large to copy. The right to
     * one document reaches its file too, but only until this process ends.
     */
    fun path(context: Context, uri: Uri): File? = runCatching {
        val name = if (uri.authority == "com.android.externalstorage.documents") {
            val (volume, path) = android.provider.DocumentsContract.getDocumentId(uri).split(":", limit = 2)
            if (volume == "primary") "${android.os.Environment.getExternalStorageDirectory()}/$path" else "/storage/$volume/$path"
        } else {
            @Suppress("DEPRECATION")
            context.contentResolver.query(uri, arrayOf(android.provider.MediaStore.MediaColumns.DATA), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
        }
        // Not a file of this app's, whatever another app's provider says.
        name?.let { File(it).canonicalFile }?.takeIf {
            it.isFile && it.canRead() && (it.canWrite() && managesFiles() || it.length() > 64 shl 20) && it.path.startsWith("/storage/") &&
                !it.path.contains("/${context.packageName}/")
        }
    }.getOrNull()

    /** Whether the app may use every shared file (before Android 11 the storage permission says so by itself). */
    private fun managesFiles() =
        android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.R || android.os.Environment.isExternalStorageManager()

    /** Copies a document's contents; `linked` is where changes go back. A document opened again keeps its copy's path. */
    fun copy(context: Context, input: InputStream, name: String, linked: Uri?): File {
        val folder = folder(context).apply { mkdirs() }
        val links = links(context)
        val known = linked?.let { uri -> links.all.entries.firstOrNull { it.value == uri.toString() }?.key }?.let { File(folder, it) }
        val base = name.substringBeforeLast('.', name)
        val extension = name.removePrefix(base)
        // createNewFile claims the name, for documents picked together under one name.
        val file = known ?: generateSequence(1) { it + 1 }.map { File(folder, if (it == 1) name else "$base $it$extension") }.first { it.createNewFile() }
        val partial = File(context.cacheDir, "opening-${System.nanoTime()}")
        try {
            partial.outputStream().use { input.copyTo(it) }
            synchronized(synced) { synced[file.name] = sum(partial) }
            if (!partial.renameTo(file)) partial.copyTo(file, overwrite = true)
        } catch (error: Throwable) {
            if (known == null) file.delete()
            throw error
        } finally {
            partial.delete()
        }
        if (linked != null) {
            links.edit().putString(file.name, linked.toString()).apply()
            watch(context)
        }
        return file
    }

    /** At launch: goes on watching the copies linked before. */
    fun start(context: Context) {
        val links = links(context)
        val gone = links.all.keys.filter { !File(folder(context), it).exists() }
        for (name in gone) forget(context, name)
        if (links.all.isNotEmpty()) watch(context)
    }

    private fun forget(context: Context, name: String) {
        val links = links(context)
        links.getString(name, null)?.let { uri ->
            val both = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            runCatching { context.contentResolver.releasePersistableUriPermission(Uri.parse(uri), both) }
        }
        links.edit().remove(name).apply()
    }

    private fun watch(context: Context) = synchronized(this) {
        if (watcher == null) watcher = Watcher(context.applicationContext, folder(context).apply { mkdirs() }).apply { startWatching() }
    }

    private fun sum(file: File): Long {
        val crc = CRC32()
        val buffer = ByteArray(1 shl 16)
        file.inputStream().use { input -> while (true) { val count = input.read(buffer); if (count < 0) break; crc.update(buffer, 0, count) } }
        return crc.value xor (file.length() shl 32)
    }

    /** Copies a file back once a writer closed it or moved it into place (an atomic write). */
    @Suppress("DEPRECATION") // The File initializer needs Android 10.
    private class Watcher(val context: Context, val folder: File) : FileObserver(folder.path, CLOSE_WRITE or MOVED_TO) {
        override fun onEvent(event: Int, path: String?) {
            val uri = links(context).getString(path ?: return, null)?.let(Uri::parse) ?: return
            val file = File(folder, path)
            try {
                val now = sum(file)
                synchronized(synced) {
                    if (synced[path] == now) return
                    synced[path] = now
                }
                write(context, file, uri)
            } catch (error: Throwable) {
                synchronized(synced) { synced.remove(path) }
                failed("save", uri, error)
                main.post { Toast.makeText(context, "Couldn’t save ${file.name} where it was opened from", Toast.LENGTH_LONG).show() }
            }
        }
    }

    fun write(context: Context, file: File, uri: Uri) {
        (context.contentResolver.openOutputStream(uri, "wt") ?: throw FileNotFoundException(uri.toString())).use { output ->
            file.inputStream().use { it.copyTo(output) }
        }
    }

    fun failed(what: String, uri: Uri, error: Throwable) {
        Log.w(SwiftUIActivity.TAG, "Couldn't $what a document of ${uri.authority}: $error")
    }
}
