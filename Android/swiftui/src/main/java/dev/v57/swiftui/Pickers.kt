package dev.v57.swiftui

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.Settings
import android.widget.Toast
import java.io.File
import kotlin.concurrent.thread

/** The system's photo picker and camera app, which need no permission, and folders. */
internal object Pickers {
    private val context get() = SystemServices.context

    fun register() {
        // Fields: listener, "images", "videos" or "both", how many at most. Event: the paths of copies.
        SystemServices.register("pick.photos") { r -> SystemServices.main.post { photos(r.int(0), r[1], r.int(2)) }; Answer() }
        // Fields: listener. Event: the photo's path.
        SystemServices.register("pick.camera") { r -> SystemServices.main.post { camera(r.int(0)) }; Answer() }
    }

    private fun photos(listener: Int, kind: String, most: Int) {
        val type = when (kind) { "images" -> "image/*"; "videos" -> "video/*"; else -> "*/*" }
        val intent = if (Build.VERSION.SDK_INT >= 33) {
            Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                if (kind != "both") this.type = type
                if (most > 1) putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, minOf(most, MediaStore.getPickImagesMaxLimit()))
            }
        } else {
            Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType(type).putExtra(Intent.EXTRA_ALLOW_MULTIPLE, most > 1)
                .apply { if (kind == "both") putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "video/*")) }
        }
        val started = Activities.startForResult(intent) { result, data ->
            val clip = data?.clipData
            val uris = if (clip != null) (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri } else listOfNotNull(data?.data)
            if (result != Activity.RESULT_OK || uris.isEmpty()) return@startForResult SystemServices.emit(listener)
            thread(name = "SwiftUI photos") {
                val folder = File(context.cacheDir, "Picked/${System.nanoTime()}").apply { mkdirs() }
                val paths = uris.mapIndexedNotNull { index, uri ->
                    runCatching {
                        val file = File(folder.resolve(index.toString()).apply { mkdirs() }, Documents.name(context, uri))
                        context.contentResolver.openInputStream(uri)!!.use { input -> file.outputStream().use { input.copyTo(it) } }
                        file.path
                    }.onFailure { Documents.failed("open", uri, it) }.getOrNull()
                }
                SystemServices.emit(listener, *paths.toTypedArray())
            }
        }
        if (!started) SystemServices.emit(listener)
    }

    private fun camera(listener: Int) {
        val file = File(context.cacheDir, "Captured/${System.nanoTime()}.jpg").apply { parentFile!!.mkdirs(); createNewFile() }
        val uri = SharedFiles.uri(context, file)
        val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).putExtra(MediaStore.EXTRA_OUTPUT, uri)
            .addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        // The permission to write goes with the clip.
        intent.clipData = ClipData.newRawUri(null, uri)
        fun start() {
            val started = Activities.startForResult(intent) { result, _ ->
                if (result == Activity.RESULT_OK && file.length() > 0) SystemServices.emit(listener, file.path)
                else { file.delete(); SystemServices.emit(listener) }
            }
            if (!started) { file.delete(); SystemServices.emit(listener) }
        }
        // An app that may use the camera itself must be allowed to before it opens the camera app; others needn't.
        val permission = android.Manifest.permission.CAMERA
        if (!SystemServices.declares(permission)) return start()
        Activities.requestPermissions(listOf(permission)) { if (it) start() else { file.delete(); SystemServices.emit(listener) } }
    }

    /**
     * A folder's path, for `answer`: where the user's files are, which an app reads by path once it's allowed to manage
     * files. That is asked for when the first folder is picked and only by apps that work on folders (the permission is in
     * their manifest); without it, and for folders elsewhere (a cloud's), there is no path.
     */
    fun folder(activity: Activity, tree: Uri, answer: (String?) -> Unit) {
        val id = runCatching { DocumentsContract.getTreeDocumentId(tree) }.getOrNull() ?: ""
        val volume = id.substringBefore(':')
        val root = when {
            tree.authority != "com.android.externalstorage.documents" -> null
            volume == "primary" -> Environment.getExternalStorageDirectory()
            volume == "home" -> Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS)
            else -> File("/storage", volume)
        }
        val folder = root?.let { if (':' in id && id.substringAfter(':').isNotEmpty()) File(it, id.substringAfter(':')) else it }
        fun refuse(why: String) { Toast.makeText(activity, why, Toast.LENGTH_LONG).show(); answer(null) }
        if (folder == null) return refuse("Only folders on this device can be opened")
        if (Build.VERSION.SDK_INT < 30 || Environment.isExternalStorageManager()) return answer(folder.path)
        if (!SystemServices.declares(android.Manifest.permission.MANAGE_EXTERNAL_STORAGE)) return refuse("This app can’t open folders")
        val settings = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.fromParts("package", activity.packageName, null))
        val started = Activities.startForResult(settings) { _, _ ->
            if (Environment.isExternalStorageManager()) answer(folder.path) else refuse("Without access to files the folder can’t be opened")
        }
        if (!started) refuse("This app can’t open folders")
    }
}
