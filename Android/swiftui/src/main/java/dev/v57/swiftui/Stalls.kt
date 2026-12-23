package dev.v57.swiftui

import android.content.pm.ApplicationInfo
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import kotlin.concurrent.thread

/**
 * Debug builds say what holds the main thread: calls into the system that take longer than two frames, and, for anything
 * that stops it for half a second, its Java and native stacks (`adb logcat -s SwiftUIStall`; the native names are mangled).
 */
internal object Stalls {
    private const val TAG = "SwiftUIStall"
    private const val LIMIT = 500L
    private var watches = false
    @Volatile private var answered = 0L

    /** From the first window. */
    fun start(info: ApplicationInfo) {
        if (watches || info.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0) return
        watches = true
        val main = Handler(Looper.getMainLooper())
        thread(name = "SwiftUI stalls", isDaemon = true) {
            while (true) {
                val asked = SystemClock.uptimeMillis()
                main.postAtFrontOfQueue { answered = SystemClock.uptimeMillis() }
                Thread.sleep(LIMIT)
                if (answered >= asked) continue
                Log.i(TAG, "The main thread is stuck:")
                for (line in Looper.getMainLooper().thread.stackTrace.take(30)) Log.i(TAG, "  $line")
                runCatching { Native.mainStack() }.onFailure { Log.i(TAG, "$it") }
                while (answered < asked) Thread.sleep(50)
                Log.i(TAG, "It was for ${answered - asked} ms")
            }
        }
    }

    inline fun <T> watch(name: () -> String, call: () -> T): T {
        val start = SystemClock.uptimeMillis()
        try { return call() } finally {
            val spent = SystemClock.uptimeMillis() - start
            if (watches && spent >= 32 && Looper.myLooper() == Looper.getMainLooper()) Log.i(TAG, "${name()}: $spent ms")
        }
    }
}
