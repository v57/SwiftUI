package dev.v57.swiftui

import android.content.Context
import android.content.Intent
import android.content.res.AssetFileDescriptor
import android.database.Cursor
import android.database.MatrixCursor
import android.graphics.Point
import android.net.Uri
import android.os.CancellationSignal
import android.os.FileObserver
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.DocumentsContract.Root
import android.provider.DocumentsProvider
import android.webkit.MimeTypeMap
import java.io.File
import java.io.FileNotFoundException

/**
 * The app's Documents folder in Files and in every app's file picker, opened in place: what `UIFileSharingEnabled` and
 * `LSSupportsOpeningDocumentsInPlace` are on iOS. An app that shows its Documents declares it in its own manifest,
 * App/Android/AndroidManifest.xml. The system's picker is the only one that reaches the provider
 * (`MANAGE_DOCUMENTS`); another app gets the documents the user picks for it.
 *
 * A document's id is its path in Documents ("" is the folder itself). Hidden files, and links that lead out of the
 * folder, aren't there.
 */
class AppDocuments : DocumentsProvider() {
    override fun onCreate(): Boolean {
        SecretStore.context = context!!.applicationContext
        return true
    }

    private val authority get() = authority(context!!)
    private val documents get() = documents(context!!)

    private fun file(id: String): File {
        val file = File(documents, id).canonicalFile
        val inside = file == documents || file.startsWith(documents) && file.relativeTo(documents).path.split('/').none { it.startsWith(".") }
        if (!inside || !file.exists()) throw FileNotFoundException(id)
        return file
    }

    private fun id(file: File) = if (file == documents) "" else file.relativeTo(documents).path

    override fun queryRoots(projection: Array<out String>?): Cursor = MatrixCursor(projection ?: ROOT).apply {
        val app = context!!
        documents.mkdirs()
        newRow()
            .add(Root.COLUMN_ROOT_ID, "documents")
            .add(Root.COLUMN_DOCUMENT_ID, "")
            .add(Root.COLUMN_TITLE, app.applicationInfo.loadLabel(app.packageManager))
            .add(Root.COLUMN_ICON, app.applicationInfo.icon)
            .add(Root.COLUMN_FLAGS, Root.FLAG_LOCAL_ONLY or Root.FLAG_SUPPORTS_CREATE or Root.FLAG_SUPPORTS_IS_CHILD)
            .add(Root.COLUMN_AVAILABLE_BYTES, documents.usableSpace)
    }

    override fun queryDocument(documentId: String, projection: Array<out String>?): Cursor =
        MatrixCursor(projection ?: DOCUMENT).apply { row(this, file(documentId)) }

    override fun queryChildDocuments(parentDocumentId: String, projection: Array<out String>?, sortOrder: String?): Cursor {
        val folder = file(parentDocumentId)
        val uri = DocumentsContract.buildChildDocumentsUri(authority, parentDocumentId)
        val cursor = FolderCursor(projection ?: DOCUMENT, folder) { context!!.contentResolver.notifyChange(uri, null) }
        folder.listFiles()?.sortedBy { it.name.lowercase() }?.forEach { child ->
            runCatching { file(child.relativeTo(documents).path) }.onSuccess { row(cursor, it) }
        }
        cursor.setNotificationUri(context!!.contentResolver, uri)
        return cursor
    }

    private fun row(cursor: MatrixCursor, file: File) {
        val own = file == documents
        var flags = if (file.isDirectory) Document.FLAG_DIR_SUPPORTS_CREATE else Document.FLAG_SUPPORTS_WRITE
        if (!own) flags = flags or Document.FLAG_SUPPORTS_DELETE or Document.FLAG_SUPPORTS_RENAME
        if (type(file).startsWith("image/")) flags = flags or Document.FLAG_SUPPORTS_THUMBNAIL
        cursor.newRow()
            .add(Document.COLUMN_DOCUMENT_ID, id(file))
            .add(Document.COLUMN_DISPLAY_NAME, if (own) context!!.applicationInfo.loadLabel(context!!.packageManager) else file.name)
            .add(Document.COLUMN_MIME_TYPE, type(file))
            .add(Document.COLUMN_SIZE, if (file.isDirectory) null else file.length())
            .add(Document.COLUMN_LAST_MODIFIED, file.lastModified())
            .add(Document.COLUMN_FLAGS, flags)
    }

    override fun isChildDocument(parentDocumentId: String, documentId: String): Boolean =
        runCatching { file(documentId).startsWith(file(parentDocumentId)) }.getOrDefault(false)

    /** The folders down to a document, which Files walks to open one of them. */
    override fun findDocumentPath(parentDocumentId: String?, childDocumentId: String): DocumentsContract.Path {
        val top = file(parentDocumentId ?: "")
        val path = generateSequence(file(childDocumentId)) { if (it == top || it == documents) null else it.parentFile }.map(::id).toList().reversed()
        return DocumentsContract.Path(if (parentDocumentId == null) "documents" else null, path)
    }

    override fun getDocumentType(documentId: String): String = type(file(documentId))

    override fun openDocument(documentId: String, mode: String, signal: CancellationSignal?): ParcelFileDescriptor =
        ParcelFileDescriptor.open(file(documentId), ParcelFileDescriptor.parseMode(mode))

    override fun openDocumentThumbnail(documentId: String, sizeHint: Point, signal: CancellationSignal?): AssetFileDescriptor =
        AssetFileDescriptor(openDocument(documentId, "r", signal), 0, AssetFileDescriptor.UNKNOWN_LENGTH)

    override fun createDocument(parentDocumentId: String, mimeType: String, displayName: String): String {
        val file = free(file(parentDocumentId), name(displayName))
        if (!(if (mimeType == Document.MIME_TYPE_DIR) file.mkdir() else file.createNewFile())) throw FileNotFoundException(displayName)
        return id(file)
    }

    override fun renameDocument(documentId: String, displayName: String): String? {
        val file = file(documentId)
        if (file == documents) throw FileNotFoundException(displayName)
        if (file.name == name(displayName)) return null
        val renamed = free(file.parentFile!!, name(displayName))
        if (!file.renameTo(renamed)) throw FileNotFoundException(displayName)
        revokeDocumentPermission(documentId)
        return id(renamed)
    }

    override fun deleteDocument(documentId: String) {
        val file = file(documentId)
        // deleteRecursively doesn't follow links: what one points at stays.
        if (file == documents || !file.deleteRecursively()) throw FileNotFoundException(documentId)
        revokeDocumentPermission(documentId)
    }

    /** Another app's name for a document: one visible file in the folder, never a path. */
    private fun name(name: String) = name.replace('/', '-').trimStart('.').ifBlank { "Document" }

    private fun free(folder: File, name: String): File {
        val base = name.substringBeforeLast('.', name)
        return generateSequence(1) { it + 1 }.map { File(folder, if (it == 1) name else "$base $it${name.removePrefix(base)}") }.first { !it.exists() }
    }

    /** A folder's files, which tells Files when they change while it shows them. */
    private class FolderCursor(columns: Array<out String>, folder: File, changed: () -> Unit) : MatrixCursor(columns) {
        private val main = Handler(Looper.getMainLooper())
        @Suppress("DEPRECATION") // The one with a File is Android 10's.
        private val observer = object : FileObserver(folder.path, CREATE or DELETE or MOVED_FROM or MOVED_TO or CLOSE_WRITE) {
            override fun onEvent(event: Int, path: String?) {
                main.removeCallbacksAndMessages(null)
                main.postDelayed(changed, 200)
            }
        }.apply { startWatching() }

        override fun close() {
            super.close()
            observer.stopWatching()
        }
    }

    companion object {
        private val ROOT = arrayOf(
            Root.COLUMN_ROOT_ID, Root.COLUMN_DOCUMENT_ID, Root.COLUMN_TITLE, Root.COLUMN_ICON, Root.COLUMN_FLAGS, Root.COLUMN_AVAILABLE_BYTES)
        private val DOCUMENT = arrayOf(
            Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE,
            Document.COLUMN_LAST_MODIFIED, Document.COLUMN_FLAGS)

        private fun authority(context: Context) = context.packageName + ".documents"
        private fun documents(context: Context) = File(context.filesDir, "Documents").canonicalFile

        private fun type(file: File) = if (file.isDirectory) Document.MIME_TYPE_DIR
            else MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"

        /** A folder of the app's in Files; null when the app doesn't show its Documents, or the folder is elsewhere. */
        fun uri(context: Context, folder: File): Uri? {
            val documents = documents(context)
            if (folder != documents && !folder.startsWith(documents)) return null
            val shown = context.packageManager.resolveContentProvider(authority(context), 0) != null
            return if (shown) DocumentsContract.buildDocumentUri(authority(context), folder.relativeTo(documents).path) else null
        }

        /** Opens a folder in Files. */
        fun show(context: Context, folder: Uri): Boolean =
            runCatching { context.startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(folder, Document.MIME_TYPE_DIR)) }.isSuccess
    }
}
