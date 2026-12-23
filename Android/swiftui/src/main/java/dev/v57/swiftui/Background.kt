package dev.v57.swiftui

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Work while the app isn't in front: a [KeepRunning] service with its notification while the app does something the user
 * started (a hub that serves, a camera that watches), and turns the system gives now and then ([RefreshJob]). An app's
 * manifest declares the ones it uses.
 */
internal object Background {
    private val context get() = SystemServices.context
    private const val CHANNEL = "running"

    fun register() {
        // Fields: title, text, kinds ("camera", "special", … as in foregroundServiceType). Called again it changes them.
        SystemServices.register("background.keepRunning") { r ->
            wanted = Intent(context, KeepRunning::class.java).putExtra("title", r[0]).putExtra("text", r[1]).putExtra("kinds", r[2])
            keepRunning()
            Answer()
        }
        SystemServices.register("background.stopRunning") {
            wanted = null
            context.stopService(Intent(context, KeepRunning::class.java))
            Answer()
        }
        // Fields: identifier, seconds from now at the soonest.
        SystemServices.register("background.schedule") { r ->
            val scheduler = context.getSystemService(JobScheduler::class.java)
            val job = JobInfo.Builder(number(r[0]), ComponentName(context, RefreshJob::class.java))
                .setMinimumLatency((r.double(1) * 1000).toLong()).setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setExtras(android.os.PersistableBundle().apply { putString("id", r[0]) }).build()
            Answer(if (scheduler.schedule(job) == JobScheduler.RESULT_SUCCESS) "1" else "0")
        }
        SystemServices.register("background.cancel") { r -> context.getSystemService(JobScheduler::class.java).cancel(number(r[0])); Answer() }
        SystemServices.register("background.listen") { r -> RefreshJob.listening(r.int(0)); Answer() }
        SystemServices.register("background.finished") { r -> RefreshJob.finished(r[0], r[1] == "1"); Answer() }
    }

    /** What the app asked to keep running for, until it stops it. */
    private var wanted: Intent? = null

    /**
     * Starts the service, or shows what changed. A plain start: the system allows it while the app is in front, and refuses
     * it otherwise, then it starts when the app is in front again. (Asked for as a foreground service, the system would
     * end the app whenever the service couldn't become one: it was left, or stopped, a moment after.)
     */
    fun keepRunning() {
        val intent = wanted ?: return
        KeepRunning.current?.let { return it.show(intent) }
        runCatching { context.startService(intent) }.onFailure { android.util.Log.w(SwiftUIActivity.TAG, "Can't keep running yet: $it") }
    }

    private fun number(id: String) = id.hashCode() and 0x7FFFFFFF

    fun notification(context: Context, title: String, text: String): Notification {
        Notifications.channel(CHANNEL, "While running in the background", NotificationManager.IMPORTANCE_LOW)
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName)
        return Notification.Builder(context, CHANNEL).setSmallIcon(Notifications.icon(context)).setContentTitle(title).setContentText(text)
            .setOngoing(true).setShowWhen(false)
            .setContentIntent(open?.let { PendingIntent.getActivity(context, 0, it, PendingIntent.FLAG_IMMUTABLE) })
            .apply { if (Build.VERSION.SDK_INT >= 31) setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE) }
            .build()
    }
}

/** Keeps the app's process going, awake, with a notification that says why. */
class KeepRunning : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Without the process there is nothing to keep: the system doesn't start it again.
        if (intent == null) stopSelf() else show(intent)
        return START_NOT_STICKY
    }

    fun show(intent: Intent) {
        val notification = Background.notification(this, intent.getStringExtra("title") ?: "", intent.getStringExtra("text") ?: "")
        try {
            if (Build.VERSION.SDK_INT >= 29) startForeground(1, notification, types(intent.getStringExtra("kinds") ?: "")) else startForeground(1, notification)
        } catch (error: Exception) {
            android.util.Log.w(SwiftUIActivity.TAG, "Can't keep running: $error")
            // Running already, it goes on as it was.
            if (current == null) stopSelf()
            return
        }
        current = this
        if (wakeLock == null) {
            @Suppress("WakelockTimeout") // Until the user stops what runs.
            wakeLock = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "v57:running").apply { acquire() }
        }
    }

    private fun types(kinds: String): Int {
        val declared = packageManager.getServiceInfo(ComponentName(this, javaClass), PackageManager.GET_META_DATA).foregroundServiceType
        var types = 0
        for (kind in kinds.split(',')) types = types or when (kind) {
            "camera" -> ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
            "media" -> ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            "special" -> if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0
            else -> 0
        }
        return (types and declared).takeIf { it != 0 } ?: declared
    }

    override fun onDestroy() {
        current = null
        wakeLock?.release()
        wakeLock = null
        super.onDestroy()
    }

    companion object {
        /** The service while it keeps the app running. */
        internal var current: KeepRunning? = null
    }
}

/** A turn in the background: starts the app's process without a window when it isn't running, and lets Swift work. */
class RefreshJob : JobService() {
    override fun onStartJob(parameters: JobParameters): Boolean {
        val id = parameters.extras.getString("id") ?: return false
        running[id] = this to parameters
        val library = packageManager.getLaunchIntentForPackage(packageName)?.component
            ?.let { packageManager.getActivityInfo(it, PackageManager.GET_META_DATA).metaData?.getString(SwiftUIActivity.META_LIBRARY) } ?: return false
        AppHost.start(applicationContext, library)
        if (listener != 0) SystemServices.emit(listener, id) else waiting += id
        return true
    }

    override fun onStopJob(parameters: JobParameters): Boolean {
        parameters.extras.getString("id")?.let { running.remove(it); if (listener != 0) SystemServices.emit(listener, it, "stop") }
        return false
    }

    internal companion object {
        private var listener = 0
        private val waiting = ArrayList<String>()
        private val running = HashMap<String, Pair<RefreshJob, JobParameters>>()

        fun listening(id: Int) = SystemServices.main.post {
            listener = id
            for (job in waiting) SystemServices.emit(id, job)
            waiting.clear()
        }

        fun finished(id: String, again: Boolean) = SystemServices.main.post {
            running.remove(id)?.let { (job, parameters) -> job.jobFinished(parameters, again) }
        }
    }
}
