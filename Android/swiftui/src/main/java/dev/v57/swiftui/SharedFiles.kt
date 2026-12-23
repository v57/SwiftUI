package dev.v57.swiftui

import android.content.ClipData
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.database.MatrixCursor
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.FileObserver
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.system.Os
import android.webkit.MimeTypeMap
import android.widget.Toast
import java.io.File
import java.io.FileNotFoundException

/**
 * The app's files for other apps (`openURL` with a file, `ShareLink`, `SystemFiles`): another app may read exactly the
 * file it was handed, for as long as it shows it. The provider isn't exported, so nothing else reaches it.
 */
class SharedFiles : ContentProvider() {
    override fun onCreate(): Boolean {
        // Every process of the app starts with its providers, one that a service or a job started too.
        SecretStore.context = context!!.applicationContext
        return true
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        // Only a photo another app takes for this one is written ([Pickers]).
        if (mode != "r" && file(uri).parentFile == File(context!!.cacheDir, "Captured")) {
            return ParcelFileDescriptor.open(file(uri), ParcelFileDescriptor.parseMode(mode))
        }
        if (mode != "r") throw SecurityException("Shared files are read-only")
        return ParcelFileDescriptor.open(file(uri), ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun getType(uri: Uri): String = type(file(uri))

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, args: Array<out String>?, order: String?): Cursor {
        val file = file(uri)
        val columns = (projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE))
            .filter { it == OpenableColumns.DISPLAY_NAME || it == OpenableColumns.SIZE }
        return MatrixCursor(columns.toTypedArray(), 1).apply {
            addRow(columns.map { if (it == OpenableColumns.SIZE) file.length() else file.name })
        }
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<out String>?) = 0
    override fun delete(uri: Uri, selection: String?, args: Array<out String>?) = 0

    companion object {
        fun uri(context: Context, file: File): Uri =
            Uri.Builder().scheme("content").authority(context.packageName + ".swiftui.files").path(file.absolutePath).build()

        private fun file(uri: Uri): File =
            File(uri.path ?: "").takeIf { it.isFile } ?: throw FileNotFoundException(uri.lastPathSegment)

        private fun type(file: File) =
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"

        /** Opens a link or a file in the app the user has for it. */
        fun open(context: Context, target: Uri) {
            if (target.scheme != "file") {
                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, target)) }
                return
            }
            val file = File(target.path ?: return)
            if (file.isDirectory) return reveal(context, file)
            val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri(context, file), type(file)).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            runCatching { context.startActivity(view) }.onFailure {
                Toast.makeText(context, "No app here opens ${file.name}", Toast.LENGTH_LONG).show()
            }
        }

        /**
         * Shows a file's folder in Files when it is in the user's Downloads or in the Documents an app shows there
         * ([AppDocuments]); the app's other files can only be sent on.
         */
        fun reveal(context: Context, file: File) {
            val folder = (if (file.isDirectory) file else file.parentFile)?.canonicalFile ?: return
            if (AppDocuments.uri(context, folder)?.let { AppDocuments.show(context, it) } == true) return
            val downloads = downloads.canonicalFile
            if (!folder.startsWith(downloads)) return share(context, listOf(file))
            val id = "primary:" + Environment.DIRECTORY_DOWNLOADS + folder.path.removePrefix(downloads.path)
            val view = Intent(Intent.ACTION_VIEW).setDataAndType(
                DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", id), DocumentsContract.Document.MIME_TYPE_DIR)
            runCatching { context.startActivity(view) }.onFailure {
                runCatching { context.startActivity(Intent(android.app.DownloadManager.ACTION_VIEW_DOWNLOADS)) }
            }
        }

        fun share(context: Context, files: List<File>) {
            val uris = files.filter { it.isFile }.map { uri(context, it) }
            if (uris.isEmpty()) return
            val send = Intent(if (uris.size == 1) Intent.ACTION_SEND else Intent.ACTION_SEND_MULTIPLE)
            send.type = files.map(::type).distinct().singleOrNull() ?: "*/*"
            if (uris.size == 1) send.putExtra(Intent.EXTRA_STREAM, uris[0]) else send.putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
            // The permission to read goes with the clip.
            send.clipData = ClipData.newRawUri(null, uris[0]).apply { uris.drop(1).forEach { addItem(ClipData.Item(it)) } }
            send.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            runCatching { context.startActivity(Intent.createChooser(send, null)) }
        }

        private val downloads get() = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)

        /** What the app downloads, moves or trashes there reaches the media library, which other apps list files from. */
        private class Scanner(val context: Context, val folder: File) : FileObserver(folder, CLOSE_WRITE or MOVED_TO or MOVED_FROM or DELETE) {
            override fun onEvent(event: Int, path: String?) {
                if (path != null) MediaScannerConnection.scanFile(context, arrayOf(File(folder, path).path), null, null)
            }
        }

        private var scanner: Scanner? = null

        /**
         * Makes the app's ~/Downloads (`URL.downloadsDirectory`) the user's: from Android 11 an app may write there, and
         * read what it wrote, by path and without a permission. What other apps put there it doesn't see.
         */
        fun linkDownloads(context: Context) {
            val own = File(context.filesDir, "Downloads")
            if (Build.VERSION.SDK_INT < 30 || !downloads.isDirectory) return
            if (scanner == null) scanner = Scanner(context, downloads).also { it.startWatching() }
            // An empty folder makes way (delete() leaves one with files in it); a link is there already.
            if (runCatching { Os.readlink(own.path) }.isSuccess || (own.exists() && !own.delete())) return
            runCatching { Os.symlink(downloads.path, own.path) }.onFailure { own.mkdirs() }
        }
    }
}
