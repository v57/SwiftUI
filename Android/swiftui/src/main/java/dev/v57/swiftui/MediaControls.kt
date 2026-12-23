package dev.v57.swiftui

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.media.MediaMetadata
import android.media.session.MediaSession as SystemMediaSession
import android.media.session.PlaybackState

/**
 * What plays, for the system's media controls (quick settings, lock screen, headsets, media keys): Platform's NowPlaying.
 * Its commands come back as events: play, pause, toggle, next, previous.
 */
internal object MediaControls {
    private const val CHANNEL = "playing"
    private var session: SystemMediaSession? = null
    private val context get() = SystemServices.context
    private val notifications get() = context.getSystemService(NotificationManager::class.java)

    fun register() {
        SystemServices.register("media.listen") { r -> SystemServices.main.post { start(r.int(0)) }; Answer() }
        // Fields: title, seconds long, position, playing. None: nothing plays.
        SystemServices.register("media.playing") { r -> SystemServices.main.post { update(r) }; Answer() }
        SystemServices.register("media.end") { SystemServices.main.post { end() }; Answer() }
    }

    private fun start(listener: Int) {
        end()
        session = SystemMediaSession(context, "v57").apply {
            setCallback(object : SystemMediaSession.Callback() {
                override fun onPlay() = SystemServices.emit(listener, "play")
                override fun onPause() = SystemServices.emit(listener, "pause")
                override fun onStop() = SystemServices.emit(listener, "pause")
                override fun onSkipToNext() = SystemServices.emit(listener, "next")
                override fun onSkipToPrevious() = SystemServices.emit(listener, "previous")
                override fun onSeekTo(position: Long) = SystemServices.emit(listener, "seek", (position / 1000.0).toString())
            }, SystemServices.main)
        }
    }

    private fun end() {
        notifications.cancel(CHANNEL, 1)
        session?.release()
        session = null
    }

    private fun update(r: Request) {
        val session = session ?: return
        if (r.fields.isEmpty()) {
            session.isActive = false
            notifications.cancel(CHANNEL, 1)
            return
        }
        val playing = r[3] == "1"
        session.setMetadata(MediaMetadata.Builder().putString(MediaMetadata.METADATA_KEY_TITLE, r[0])
            .putLong(MediaMetadata.METADATA_KEY_DURATION, (r.double(1) * 1000).toLong()).build())
        val actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS or PlaybackState.ACTION_SEEK_TO
        session.setPlaybackState(PlaybackState.Builder().setActions(actions)
            .setState(if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED, (r.double(2) * 1000).toLong(), if (playing) 1f else 0f).build())
        session.isActive = true
        // A media notification needs no permission; it carries the controls to the lock screen and quick settings.
        Notifications.channel(CHANNEL, "Now playing", NotificationManager.IMPORTANCE_LOW)
        val open = Intent(context, SwiftUIActivity::class.java).setAction(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        notifications.notify(CHANNEL, 1, Notification.Builder(context, CHANNEL).setSmallIcon(Notifications.icon(context)).setContentTitle(r[0])
            .setStyle(Notification.MediaStyle().setMediaSession(session.sessionToken)).setOngoing(playing).setShowWhen(false)
            .setContentIntent(PendingIntent.getActivity(context, 0, open, PendingIntent.FLAG_IMMUTABLE)).build())
    }
}
