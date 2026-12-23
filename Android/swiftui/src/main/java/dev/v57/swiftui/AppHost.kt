package dev.v57.swiftui

import android.content.Context
import android.provider.Settings
import android.system.Os
import java.io.File
import java.util.TimeZone

/** The app's Swift library in this process: started once, by its first window, or by a service that needs no window. */
internal object AppHost {
    private var started = false

    fun start(context: Context, library: String, environment: Map<String, String> = emptyMap()) {
        if (started) return
        // Foundation's home/temporary directories: the app's private storage.
        if (Os.getenv("HOME").isNullOrEmpty() || Os.getenv("HOME") == "/") Os.setenv("HOME", context.filesDir.absolutePath, true)
        Os.setenv("TMPDIR", context.cacheDir.absolutePath, true)
        // The folders every other system gives a home (URL.documentsDirectory and the rest name them).
        SharedFiles.linkDownloads(context)
        for (name in listOf("Documents", "Downloads", ".cache", ".config", ".local/share")) File(context.filesDir, name).mkdirs()
        // The system's language, or the app's own (Android's per-app languages): Swift's AppLanguage reads it.
        Os.setenv("LANG", context.resources.configuration.locales[0].toLanguageTag(), true)
        // Foundation doesn't know Android's time zone and falls back to UTC.
        Os.setenv("TZ", TimeZone.getDefault().id, true)
        // The device's kind and name for Swift (SwiftUIPortability's AndroidDevice).
        Os.setenv("SWIFTUI_DEVICE_KIND", if (context.resources.configuration.smallestScreenWidthDp >= 600) "tablet" else "phone", true)
        val name = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
        if (!name.isNullOrBlank()) Os.setenv("SWIFTUI_DEVICE_NAME", name, true)
        for ((key, value) in environment) Os.setenv(key, value, true)
        SecretStore.context = context
        // The Vault app may have to start to answer: meanwhile this one loads.
        kotlin.concurrent.thread(name = "SharedStore") { SharedStore.link }
        AppBundle.install(context)
        FileDialogs.cleanUp(context)
        Documents.start(context)
        Stalls.start(context.applicationInfo)
        System.loadLibrary(library)
        check(Native.runMain(library)) { "lib$library.so has no SwiftUI App entry point" }
        started = true
    }
}
