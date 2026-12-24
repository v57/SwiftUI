package dev.v57.swiftui

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.SurfaceTexture
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaDataSource
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaPlayer
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.SparseArray
import android.view.Surface
import android.view.TextureView
import android.view.View
import kotlin.concurrent.thread

/** Native views Swift embeds (AndroidPlatformView), by id: each outlives the nodes that show it. */
internal object NativeViews {
    private val views = SparseArray<View>()
    private var last = 0

    fun add(view: View): Int { views.put(++last, view); return last }
    fun remove(id: Int) = views.remove(id)
    operator fun get(id: Int): View? = views.get(id)
}

/** A file Swift reads (an `AndroidMediaSource`), under the address `AndroidMediaPlayer` gave it. */
private class SwiftSource(private val id: Long) : MediaDataSource() {
    override fun getSize() = Native.mediaSize(id)
    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (size == 0) return 0
        val count = Native.mediaRead(id, position, buffer, offset, size)
        if (count < 0) throw java.io.IOException("The source can't be read.")
        return if (count == 0) -1 else count
    }
    /** Swift lets go of the source itself. */
    override fun close() {}

    companion object {
        fun of(address: String) = address.removePrefix("source:").takeIf { it.length < address.length }?.toLongOrNull()?.let(::SwiftSource)
    }
}

/**
 * The system's media player behind Swift's `AndroidMediaPlayer`, with the view its picture shows in. Everything runs on
 * the main thread, where the player also reports.
 */
internal class MediaSession private constructor(private val context: Context) : TextureView.SurfaceTextureListener {
    private val view = TextureView(context).also { it.surfaceTextureListener = this }
    private val id = NativeViews.add(view)
    private var player: MediaPlayer? = null
    private var surface: Surface? = null
    private var isPrepared = false
    private var isPlaying = false
    /** It plays from a [SwiftSource]: reads may wait for a network. */
    private var isRemote = false
    private var rate = 1f
    private var volume = 1f
    /** The player's own numbers of the tracks reported, by kind. */
    private var audioTracks = emptyList<Int>()
    private var textTracks = emptyList<Int>()

    // MARK: Transport

    private fun open(address: String) {
        close()
        val player = MediaPlayer()
        this.player = player
        player.setAudioAttributes(attributes)
        player.setOnPreparedListener { prepared(address) }
        player.setOnVideoSizeChangedListener { _, width, height -> report(SIZE, width.toDouble(), height.toDouble()) }
        player.setOnSeekCompleteListener { report(SEEKED) }
        player.setOnCompletionListener { stopped(); report(ENDED) }
        player.setOnTimedTextListener { _, text -> report(TEXT, text = text?.text?.trim() ?: "") }
        player.setOnErrorListener { _, what, extra -> stopped(); isPrepared = false; report(FAILED, text = message(what, extra)); true }
        surface?.let(player::setSurface)
        try {
            val source = SwiftSource.of(address)
            if (source != null) {
                isRemote = true
                player.setDataSource(source)
            } else if (address.startsWith("/")) {
                FragmentedMovie.open(address)?.let(player::setDataSource) ?: player.setDataSource(address)
            } else {
                player.setDataSource(context, Uri.parse(address))
            }
            player.prepareAsync()
        } catch (error: Exception) {
            // After `open` returned, as every other report.
            Handler(Looper.getMainLooper()).post {
                if (this.player === player) report(FAILED, text = error.message ?: "The file can't be opened.")
            }
        }
    }

    private fun prepared(address: String) {
        val player = player ?: return
        val source = SwiftSource.of(address)
        if (source == null) return ready(player, if (address.startsWith("/")) formats { setDataSource(address) } else emptyList())
        thread(name = "SwiftUI media tracks") {
            val formats = formats { setDataSource(source) }
            Handler(Looper.getMainLooper()).post { if (this.player === player) ready(player, formats) }
        }
    }

    private fun ready(player: MediaPlayer, formats: List<MediaFormat>) {
        isPrepared = true
        player.setVolume(volume, volume)
        report(READY, maxOf(player.duration, 0) / 1000.0, text = tracks(player, formats))
        // A prepared player shows its first picture once it seeks.
        if (!isPlaying) player.seekTo(0)
    }

    private fun play(rate: Float) {
        val player = player?.takeIf { isPrepared } ?: return
        this.rate = rate
        audio.requestAudioFocus(focus)
        if (!isPlaying) context.registerReceiver(unplugged, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        isPlaying = true
        view.keepScreenOn = true
        player.start()
        applyRate()
    }

    private fun pause() {
        if (isPrepared && isPlaying) player?.pause()
        stopped()
    }

    /** No sound comes any more: the headphones and the other apps' sound are left alone again. */
    private fun stopped() {
        if (!isPlaying) return
        isPlaying = false
        view.keepScreenOn = false
        context.unregisterReceiver(unplugged)
        audio.abandonAudioFocusRequest(focus)
    }

    /** The system or the user stopped it from outside: a call, another player, the headphones pulled, the app left. */
    private fun interrupt() {
        if (!isPlaying) return
        pause()
        report(INTERRUPTED)
    }

    private fun applyRate() {
        // Setting a speed starts a paused player.
        val player = player?.takeIf { isPrepared && isPlaying } ?: return
        runCatching { player.playbackParams = player.playbackParams.setSpeed(rate) }
    }

    private fun seek(seconds: Double, mode: Int) {
        if (isPrepared) player?.seekTo((seconds * 1000).toLong(), mode)
    }

    private fun close() {
        stopped()
        isPrepared = false
        player?.let {
            // Its reader may be waiting for the network, which the main thread doesn't.
            if (isRemote) { it.setSurface(null); thread(name = "SwiftUI media release") { it.release() } } else it.release()
        }
        isRemote = false
        player = null
        audioTracks = emptyList()
        textTracks = emptyList()
    }

    private fun report(kind: Int, a: Double = 0.0, b: Double = 0.0, text: String = "") = Native.mediaEvent(id, kind, a, b, text)

    // MARK: Tracks

    /** A line per track: kind, 1 when it plays, codec, language, channels, sample rate. */
    private fun tracks(player: MediaPlayer, formats: List<MediaFormat>): String {
        val info = runCatching { player.trackInfo.toList() }.getOrDefault(emptyList())
        fun of(type: Int) = info.indices.filter { info[it].trackType == type }
        audioTracks = of(MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_AUDIO)
        textTracks = of(MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_TIMEDTEXT)
        // The player names no codecs: the file's tracks of a kind come in the same order in `formats`.
        fun lines(kind: String, type: Int, tracks: List<Int>, prefix: String): List<String> {
            val selected = runCatching { player.getSelectedTrack(type) }.getOrDefault(-1)
            val details = formats.filter { it.getString(MediaFormat.KEY_MIME).orEmpty().startsWith(prefix) }.takeIf { it.size == tracks.size }
            return tracks.mapIndexed { index, track ->
                val format = details?.get(index)
                fun number(key: String) = if (format?.containsKey(key) == true) format.getInteger(key).toString() else ""
                val codec = format?.getString(MediaFormat.KEY_MIME)?.substringAfter('/').orEmpty()
                val language = info[track].language.takeIf { it != "und" }.orEmpty()
                listOf(kind, if (track == selected) "1" else "0", codec, language, number(MediaFormat.KEY_CHANNEL_COUNT), number(MediaFormat.KEY_SAMPLE_RATE))
                    .joinToString("\t")
            }
        }
        return (lines("video", MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_VIDEO, of(MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_VIDEO), "video/")
            + lines("audio", MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_AUDIO, audioTracks, "audio/")
            + lines("subtitle", MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_TIMEDTEXT, textTracks, "text/")).joinToString("\n")
    }

    private fun formats(open: MediaExtractor.() -> Unit): List<MediaFormat> {
        val extractor = MediaExtractor()
        return try {
            extractor.open()
            List(extractor.trackCount) { extractor.getTrackFormat(it) }
        } catch (_: Exception) {
            emptyList()
        } finally {
            extractor.release()
        }
    }

    private fun selectText(index: Int) {
        val player = player?.takeIf { isPrepared } ?: return
        val selected = runCatching { player.getSelectedTrack(MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_TIMEDTEXT) }.getOrDefault(-1)
        if (selected >= 0) runCatching { player.deselectTrack(selected) }
        report(TEXT)
        textTracks.getOrNull(index)?.let { runCatching { player.selectTrack(it) } }
    }

    private fun message(what: Int, extra: Int) = when (extra) {
        MediaPlayer.MEDIA_ERROR_UNSUPPORTED -> "This device has no decoder for it."
        MediaPlayer.MEDIA_ERROR_MALFORMED -> "The file is damaged or no media this device knows."
        MediaPlayer.MEDIA_ERROR_IO -> "The file or address can't be read."
        MediaPlayer.MEDIA_ERROR_TIMED_OUT -> "The server doesn't answer."
        else -> "This device can't play it ($what, $extra)."
    }

    // MARK: The picture

    override fun onSurfaceTextureAvailable(texture: SurfaceTexture, width: Int, height: Int) {
        surface = Surface(texture)
        val player = player ?: return
        player.setSurface(surface)
        // A paused player draws its picture again when it seeks.
        if (isPrepared && !isPlaying) player.seekTo(player.currentPosition.toLong(), MediaPlayer.SEEK_CLOSEST)
    }

    override fun onSurfaceTextureDestroyed(texture: SurfaceTexture): Boolean {
        player?.setSurface(null)
        surface?.release()
        surface = null
        return true
    }

    override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, width: Int, height: Int) {}
    override fun onSurfaceTextureUpdated(texture: SurfaceTexture) {}

    // MARK: Other sound

    private val audio = context.getSystemService(AudioManager::class.java)
    private val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build()
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN).setAudioAttributes(attributes)
        .setOnAudioFocusChangeListener {
            if (it == AudioManager.AUDIOFOCUS_LOSS || it == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) interrupt()
        }.build()
    private val unplugged = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = interrupt()
    }

    /** Swift → Kotlin (media.c). The numbers are `AndroidMediaPlayer`'s. */
    companion object {
        private const val READY = 1
        private const val SIZE = 2
        private const val SEEKED = 3
        private const val ENDED = 4
        private const val FAILED = 5
        private const val INTERRUPTED = 6
        private const val TEXT = 7

        private val sessions = SparseArray<MediaSession>()

        @JvmStatic fun create(): Int = MediaSession(SecretStore.context).let { sessions.put(it.id, it); it.id }

        @JvmStatic fun open(id: Int, address: String) { sessions.get(id)?.open(address) }

        @JvmStatic fun position(id: Int): Double =
            sessions.get(id)?.let { if (it.isPrepared) (it.player?.currentPosition ?: 0) / 1000.0 else 0.0 } ?: 0.0

        @JvmStatic fun command(id: Int, command: Int, value: Double) {
            val session = sessions.get(id) ?: return
            when (command) {
                1 -> session.play(value.toFloat())
                2 -> session.pause()
                3 -> session.seek(value, MediaPlayer.SEEK_CLOSEST_SYNC)
                4 -> session.seek(value, MediaPlayer.SEEK_CLOSEST)
                5 -> { session.volume = value.toFloat(); if (session.isPrepared) session.player?.setVolume(session.volume, session.volume) }
                6 -> { session.rate = value.toFloat(); session.applyRate() }
                7 -> session.audioTracks.getOrNull(value.toInt())?.let { track -> runCatching { session.player?.selectTrack(track) } }
                8 -> session.selectText(value.toInt())
                9 -> session.close()
                10 -> { session.close(); sessions.remove(id); NativeViews.remove(id) }
            }
        }

        /** The app went out of sight. */
        fun interruptAll() { for (i in 0 until sessions.size()) sessions.valueAt(i).interrupt() }
    }
}
