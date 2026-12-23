package dev.v57.swiftui

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle

/** Notifications the app shows by itself (Platform's PlatformNotifications). */
internal object Notifications {
    private const val CHANNEL = "notifications"
    /** Beside a notification's id (its tag), which Android numbers too. */
    private const val NUMBER = 1
    private val context get() = SystemServices.context
    private val manager get() = context.getSystemService(NotificationManager::class.java)
    private val preferences get() = context.getSharedPreferences("dev.v57.notifications", Context.MODE_PRIVATE)

    /** Who hears of opened ones, and those opened before it listened (the one that started the app). */
    private var listener = 0
    private val opened = ArrayList<Array<String>>()

    fun register() {
        SystemServices.register("notifications.permission") { Answer(permission()) }
        SystemServices.register("notifications.request") { r ->
            val id = r.int(0)
            if (Build.VERSION.SDK_INT < 33 || !SystemServices.declares(Manifest.permission.POST_NOTIFICATIONS)) {
                SystemServices.emit(id, if (permission() == "allowed") "1" else "0")
            } else {
                preferences.edit().putBoolean("asked", true).apply()
                Activities.requestPermissions(listOf(Manifest.permission.POST_NOTIFICATIONS)) { SystemServices.emit(id, if (it) "1" else "0") }
            }
            Answer()
        }
        SystemServices.register("notifications.post") { r -> post(r); Answer() }
        SystemServices.register("notifications.remove") { r -> manager.cancel(r[0], NUMBER); Answer() }
        SystemServices.register("notifications.onOpen") { r ->
            val waiting = synchronized(opened) {
                listener = r.int(0)
                opened.toList().also { opened.clear() }
            }
            for (info in waiting) SystemServices.emit(r.int(0), *info)
            Answer()
        }
    }

    private fun permission(): String = when {
        manager.areNotificationsEnabled() -> "allowed"
        // Before Android 13 they are on until the user turns them off.
        Build.VERSION.SDK_INT < 33 || preferences.getBoolean("asked", false) -> "denied"
        else -> "notAsked"
    }

    /** Fields: id, title, subtitle, body, thread, then the info's keys and values in turn. Bytes: a picture. */
    private fun post(r: Request) {
        channel(CHANNEL, "Notifications", NotificationManager.IMPORTANCE_HIGH)
        val picture = r.byteArray()?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
        val open = Intent(context, OpenActivity::class.java).setAction(OpenActivity.NOTIFICATION).putExtra(OpenActivity.INFO, r.from(5).toTypedArray())
        // Notifications differ in their extras only, which don't tell pending intents apart: the id does.
        open.data = android.net.Uri.fromParts("notification", r[0], null)
        val builder = Notification.Builder(context, CHANNEL)
            .setSmallIcon(icon(context)).setContentTitle(r[1]).setContentText(r[3]).setAutoCancel(true).setWhen(System.currentTimeMillis())
            .setShowWhen(true)
            .setContentIntent(PendingIntent.getActivity(context, 0, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        if (r[2].isNotEmpty()) builder.setSubText(r[2])
        if (r[4].isNotEmpty()) builder.setGroup(r[4])
        if (picture != null) builder.setLargeIcon(picture).setStyle(Notification.BigPictureStyle().bigPicture(picture).bigLargeIcon(null as Bitmap?).setSummaryText(r[3]))
        else builder.setStyle(Notification.BigTextStyle().bigText(r[3]))
        manager.notify(r[0], NUMBER, builder.build())
    }

    fun channel(id: String, name: String, importance: Int) {
        if (manager.getNotificationChannel(id) == null) manager.createNotificationChannel(NotificationChannel(id, name, importance))
    }

    /** The user opened one, which [OpenActivity] hears first. */
    fun opened(extras: Bundle?) {
        val info = extras?.getStringArray(OpenActivity.INFO) ?: return
        val id = synchronized(opened) { listener.also { if (it == 0) opened += info } }
        if (id != 0) SystemServices.emit(id, *info)
    }

    private var cachedIcon: Icon? = null

    /** The status bar's icon is a stencil: the app icon's white glyph without its ground. */
    fun icon(context: Context): Icon {
        cachedIcon?.let { return it }
        val size = 96
        val source = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val drawable = context.packageManager.getApplicationIcon(context.applicationInfo)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(Canvas(source))
        val pixels = IntArray(size * size)
        source.getPixels(pixels, 0, size, 0, 0, size, size)
        for (i in pixels.indices) {
            val c = pixels[i]
            val darkest = minOf(c shr 16 and 0xFF, c shr 8 and 0xFF, c and 0xFF)
            val alpha = ((darkest - 140) * 255 / 90).coerceIn(0, 255) * (c ushr 24) / 255
            pixels[i] = (alpha shl 24) or 0xFFFFFF
        }
        return Icon.createWithBitmap(Bitmap.createBitmap(pixels, size, size, Bitmap.Config.ARGB_8888)).also { cachedIcon = it }
    }
}
