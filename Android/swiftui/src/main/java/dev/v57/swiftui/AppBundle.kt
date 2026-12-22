package dev.v57.swiftui

import android.content.Context
import java.io.File

/**
 * The app's bundle for Foundation (`Bundle.main`, `Bundle.module`): build-app puts its Info.plist and its packages'
 * resource bundles in the APK's assets under `bundle/`, and they're unpacked into private storage once per installed
 * version, since Foundation reads files. `CFProcessPath` (which the bridge hands to Foundation) makes the
 * folder the main bundle's: Foundation looks next to the process's executable, which on Android is the system's
 * `app_process64`.
 */
internal object AppBundle {
    fun install(context: Context) {
        val stamp = context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime.toString()
        val folder = File(context.noBackupFilesDir, "bundle")
        val done = File(folder, ".installed")
        if (!done.exists() || done.readText() != stamp) {
            folder.deleteRecursively()
            folder.mkdirs()
            copy(context, "bundle", folder)
            done.writeText(stamp)
        }
        val name = context.applicationInfo.loadLabel(context.packageManager).toString().replace('/', '-')
        android.system.Os.setenv("CFProcessPath", File(folder, name).absolutePath, true)
    }

    private fun copy(context: Context, asset: String, target: File) {
        val children = context.assets.list(asset).orEmpty()
        if (children.isEmpty()) {
            // A file, or an empty folder (which assets don't tell apart; aapt leaves those out).
            runCatching { context.assets.open(asset) }.getOrNull()?.use { input ->
                target.outputStream().use(input::copyTo)
            }
            return
        }
        target.mkdirs()
        for (child in children) copy(context, "$asset/$child", File(target, child))
    }
}
