package dev.v57.swiftui

import android.graphics.Bitmap
import android.media.MediaCodec
import android.media.MediaCodecInfo.CodecCapabilities
import android.media.MediaCodecInfo.EncoderCapabilities
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.view.textclassifier.TextClassificationManager
import android.view.textclassifier.TextLanguage
import java.io.File
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** What's in a video or a sound, a video's pictures, text read aloud into a file, and the language of a text. */
internal object MediaFiles {
    fun register() {
        // Field: path. Answers seconds, width, height (as it shows), title, artist.
        SystemServices.register("media.info") { r ->
            open(r[0]) { file ->
                fun text(key: Int) = file.extractMetadata(key) ?: ""
                val turned = text(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION).let { it == "90" || it == "270" }
                val width = text(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH); val height = text(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                val seconds = (text(MediaMetadataRetriever.METADATA_KEY_DURATION).toLongOrNull() ?: 0) / 1000.0
                Answer(
                    seconds.toString(), if (turned) height else width, if (turned) width else height,
                    text(MediaMetadataRetriever.METADATA_KEY_TITLE), text(MediaMetadataRetriever.METADATA_KEY_ARTIST),
                )
            }
        }
        // Fields: path, seconds, longest side, type, quality. The picture shown then.
        SystemServices.register("media.frame") { r ->
            open(r[0]) { file ->
                val frame = file.getFrameAtTime((r.double(1) * 1_000_000).toLong(), MediaMetadataRetriever.OPTION_CLOSEST) ?: return@open null
                val scale = min(1.0, r.double(2) / max(frame.width, frame.height))
                val picture = if (scale < 1) Bitmap.createScaledBitmap(frame, max(1, (frame.width * scale).roundToInt()), max(1, (frame.height * scale).roundToInt()), true) else frame
                Pictures.encoded(picture, r[3], r.double(4))
            }
        }
        // Fields: listener, text, language tag or nothing, rate (1: normal), path of the WAV file to write. Event: nothing, or why not.
        SystemServices.register("speech.write") { r -> Speech.write(r.int(0), r[1], r[2], r.double(3), File(r[4])); Answer() }
        // Field: listener. Event: the languages with a voice that needs no network.
        SystemServices.register("speech.languages") { r -> Speech.languages(r.int(0)); Answer() }
        // Field: text. Language tags and how sure (0…1) in turn, the likeliest first.
        SystemServices.register("text.language") { r ->
            val classifier = SystemServices.context.getSystemService(TextClassificationManager::class.java).textClassifier
            if (android.os.Build.VERSION.SDK_INT < 29) return@register null
            val found = classifier.detectLanguage(TextLanguage.Request.Builder(r[0]).build())
            Answer((0 until found.localeHypothesisCount).flatMap { found.getLocale(it).let { locale -> listOf(locale.toLanguageTag(), found.getConfidenceScore(locale).toString()) } })
        }
    }

    private fun open(path: String, use: (MediaMetadataRetriever) -> Answer?): Answer? {
        val file = MediaMetadataRetriever()
        return try { FragmentedMovie.open(path)?.let(file::setDataSource) ?: file.setDataSource(path); use(file) } finally { file.release() }
    }
}

/** The system's speech, one text at a time. */
private object Speech {
    private var engine: TextToSpeech? = null
    private var isReady = false
    private val waiting = ArrayList<(TextToSpeech?) -> Unit>()
    private val done = HashMap<String, (String?) -> Unit>()
    private var count = 0

    private fun use(action: (TextToSpeech?) -> Unit) = SystemServices.main.post {
        if (isReady) return@post action(engine)
        waiting += action
        if (engine != null) return@post
        engine = TextToSpeech(SystemServices.context) { status ->
            SystemServices.main.post {
                val speech = engine.takeIf { status == TextToSpeech.SUCCESS }
                isReady = speech != null
                if (speech == null) engine = null
                speech?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(id: String) {}
                    override fun onDone(id: String) = finished(id, null)
                    @Deprecated("Deprecated in Java") override fun onError(id: String) = finished(id, "The text couldn’t be read.")
                    override fun onError(id: String, code: Int) = finished(id, "The text couldn’t be read ($code).")
                })
                waiting.forEach { it(speech) }
                waiting.clear()
            }
        }
    }

    private fun finished(id: String, error: String?) { SystemServices.main.post { done.remove(id)?.invoke(error) } }

    fun write(listener: Int, text: String, language: String, rate: Double, file: File) = use { speech ->
        val answer = { error: String? -> if (error == null) SystemServices.emit(listener) else SystemServices.emit(listener, error) }
        if (speech == null) return@use answer("This device has no speech.")
        val locale = if (language.isEmpty()) Locale.getDefault() else Locale.forLanguageTag(language)
        if (speech.setLanguage(locale) < TextToSpeech.LANG_AVAILABLE) return@use answer("This device has no voice for ${locale.displayLanguage}.")
        if (text.length > TextToSpeech.getMaxSpeechInputLength()) return@use answer("The text is longer than ${TextToSpeech.getMaxSpeechInputLength()} characters.")
        speech.setSpeechRate(if (rate > 0) rate.toFloat() else 1f)
        val id = "text-${count++}"
        done[id] = answer
        if (speech.synthesizeToFile(text, Bundle(), file, id) != TextToSpeech.SUCCESS) finished(id, "The text couldn’t be read.")
    }

    fun languages(listener: Int) = use { speech ->
        val tags = runCatching { speech?.voices }.getOrNull().orEmpty()
            .filter { !it.isNetworkConnectionRequired && TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features }
            .map { it.locale.toLanguageTag() }.distinct().sorted()
        SystemServices.emit(listener, *tags.toTypedArray())
    }
}

/** A picture as HEIC: one frame through the HEVC encoder, in a HEIF file. */
internal object Heic {
    private const val HEIC = "image/vnd.android.heic"

    fun encode(source: Bitmap, quality: Double): ByteArray? {
        // The encoder takes whole pairs of pixels.
        val width = source.width and 1.inv(); val height = source.height and 1.inv()
        if (width < 16 || height < 16) return null
        for (type in listOf(HEIC, MediaFormat.MIMETYPE_VIDEO_HEVC)) {
            runCatching { encode(source, width, height, quality, type) }.getOrNull()?.let { return it }
        }
        return null
    }

    private fun encode(source: Bitmap, width: Int, height: Int, quality: Double, type: String): ByteArray? {
        val codec = MediaCodec.createEncoderByType(type)
        val file = File.createTempFile("picture", ".heic", SystemServices.context.cacheDir)
        var muxer: MediaMuxer? = null
        try {
            val capabilities = codec.codecInfo.getCapabilitiesForType(type)
            if (!capabilities.videoCapabilities.isSizeSupported(width, height)) return null
            val format = MediaFormat.createVideoFormat(type, width, height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, CodecCapabilities.COLOR_FormatYUV420Flexible)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 0)
                setInteger(MediaFormat.KEY_FRAME_RATE, 1)
                setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_FULL)
                setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT601_PAL)
                setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
                val encoder = capabilities.encoderCapabilities
                if (encoder.isBitrateModeSupported(EncoderCapabilities.BITRATE_MODE_CQ)) {
                    val range = encoder.qualityRange
                    setInteger(MediaFormat.KEY_BITRATE_MODE, EncoderCapabilities.BITRATE_MODE_CQ)
                    setInteger(MediaFormat.KEY_QUALITY, (range.lower + (range.upper - range.lower) * quality).roundToInt())
                } else {
                    val bits = width.toDouble() * height * (0.15 + 2.2 * quality * quality)
                    setInteger(MediaFormat.KEY_BIT_RATE, capabilities.videoCapabilities.bitrateRange.clamp(bits.coerceAtMost(1e9).toInt()))
                }
            }
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            codec.start()
            val input = codec.dequeueInputBuffer(2_000_000)
            if (input < 0) return null
            fill(codec.getInputImage(input) ?: return null, source, width, height)
            codec.queueInputBuffer(input, 0, width * height * 3 / 2, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
            var track = -1
            val info = MediaCodec.BufferInfo()
            while (true) {
                val index = codec.dequeueOutputBuffer(info, 10_000_000)
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    muxer = MediaMuxer(file.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_HEIF)
                    track = muxer.addTrack(codec.outputFormat.apply { setString(MediaFormat.KEY_MIME, HEIC) })
                    muxer.start()
                } else if (index >= 0) {
                    if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                        muxer!!.writeSampleData(track, codec.getOutputBuffer(index)!!, info)
                    }
                    codec.releaseOutputBuffer(index, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                } else if (index == MediaCodec.INFO_TRY_AGAIN_LATER) {
                    return null
                }
            }
            muxer?.stop() ?: return null
            return file.readBytes()
        } finally {
            runCatching { codec.stop() }
            codec.release()
            runCatching { muxer?.release() }
            file.delete()
        }
    }

    private fun fill(image: android.media.Image, source: Bitmap, width: Int, height: Int) {
        val (luma, cb, cr) = image.planes
        val even = IntArray(width); val odd = IntArray(width)
        fun lumaRow(y: Int, row: IntArray) {
            val start = y * luma.rowStride
            for (x in 0 until width) {
                val p = row[x]
                luma.buffer.put(start + x * luma.pixelStride, ((19595 * (p shr 16 and 255) + 38470 * (p shr 8 and 255) + 7471 * (p and 255) + 32768) shr 16).toByte())
            }
        }
        for (y in 0 until height step 2) {
            source.getPixels(even, 0, width, 0, y, width, 1)
            source.getPixels(odd, 0, width, 0, y + 1, width, 1)
            lumaRow(y, even); lumaRow(y + 1, odd)
            for (x in 0 until width step 2) {
                val p = even[x]; val q = even[x + 1]; val s = odd[x]; val t = odd[x + 1]
                val r = (p shr 16 and 255) + (q shr 16 and 255) + (s shr 16 and 255) + (t shr 16 and 255)
                val g = (p shr 8 and 255) + (q shr 8 and 255) + (s shr 8 and 255) + (t shr 8 and 255)
                val b = (p and 255) + (q and 255) + (s and 255) + (t and 255)
                val u = ((-11059 * r - 21709 * g + 32768 * b) shr 18) + 128; val v = ((32768 * r - 27439 * g - 5329 * b) shr 18) + 128
                cb.buffer.put(y / 2 * cb.rowStride + x / 2 * cb.pixelStride, u.coerceIn(0, 255).toByte())
                cr.buffer.put(y / 2 * cr.rowStride + x / 2 * cr.pixelStride, v.coerceIn(0, 255).toByte())
            }
        }
    }
}
