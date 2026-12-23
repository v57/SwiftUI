package dev.v57.swiftui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import android.graphics.pdf.PdfRenderer
import android.os.Build
import android.os.ParcelFileDescriptor
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Pictures and PDF pages for the kits: sizes, thumbnails, encoding, straightened pages, copies with a watermark. */
internal object Pictures {
    fun register() {
        // Width and height with the orientation applied.
        SystemServices.register("pictures.size") { r ->
            var size: Pair<Int, Int>? = null
            decode(r) { width, height -> size = width to height; 0 }
            size?.let { Answer(it.first.toString(), it.second.toString()) }
        }
        // Fields: longest side (0: as it is), type, quality. A picture the size asked for, encoded.
        SystemServices.register("pictures.convert") { r ->
            val longest = r.int(0)
            decode(r) { width, height -> if (longest <= 0) 0 else min(longest, max(width, height)) }?.let { encoded(it, r[1], r.double(2)) }
        }
        // Fields: width, height, bytes per row, type, quality. Bytes: premultiplied RGBA rows.
        SystemServices.register("pictures.encode") { r ->
            val width = r.int(0); val height = r.int(1); val row = r.int(2)
            val bytes = r.bytes ?: return@register null
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            if (row == width * 4) {
                bitmap.copyPixelsFromBuffer(bytes)
            } else {
                val packed = ByteBuffer.allocateDirect(width * height * 4)
                for (y in 0 until height) packed.put(bytes.duplicate().apply { position(y * row); limit(y * row + width * 4) })
                bitmap.copyPixelsFromBuffer(packed.apply { rewind() })
            }
            encoded(bitmap, r[3], r.double(4))
        }
        // Longest side, or 0. Answers width, height and RGBA rows.
        SystemServices.register("pictures.pixels") { r ->
            val longest = r.int(0)
            val bitmap = decode(r) { width, height -> if (longest <= 0) 0 else min(longest, max(width, height)) } ?: return@register null
            val pixels = ByteBuffer.allocateDirect(bitmap.byteCount)
            bitmap.copyPixelsToBuffer(pixels)
            Answer(listOf(bitmap.width.toString(), bitmap.height.toString()), pixels.apply { rewind() })
        }
        // Longest side, or 0. A picture for Swift's `Image`: its id, width and height.
        SystemServices.register("pictures.bitmap") { r ->
            val longest = r.int(0)
            val bitmap = decode(r, mutable = false) { width, height -> if (longest <= 0) 0 else min(longest, max(width, height)) }
                ?: return@register null
            Answer(Images.keep(bitmap).toString(), bitmap.width.toString(), bitmap.height.toString())
        }
        SystemServices.register("pages.straighten", ::straighten)
        SystemServices.register("pages.copy", ::copy)
        SystemServices.register("pdf.pages") { r -> pdf(r) { Answer(it.pageCount.toString()) } }
        SystemServices.register("pdf.text") { r ->
            // The text of a page came with Android 15.
            if (Build.VERSION.SDK_INT < 35) return@register Answer()
            pdf(r) { document ->
                Answer((0 until document.pageCount).map { index -> document.openPage(index).use { page -> page.textContents.joinToString("\n") { it.text } } })
            }
        }
        SystemServices.register("pdf.size") { r ->
            pdf(r) { document -> document.openPage(r.int(0)).use { Answer(it.width.toString(), it.height.toString()) } }
        }
        // Fields: page, longest side, quality.
        SystemServices.register("pdf.render") { r ->
            pdf(r) { document ->
                document.openPage(r.int(0)).use { page ->
                    val scale = r.double(1) / max(page.width, page.height)
                    val bitmap = Bitmap.createBitmap(max(1, (page.width * scale).roundToInt()), max(1, (page.height * scale).roundToInt()), Bitmap.Config.ARGB_8888)
                    bitmap.eraseColor(Color.WHITE)
                    page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    encoded(bitmap, "jpeg", r.double(2))
                }
            }
        }
    }

    /** `side` answers the longest side to decode to for the picture's size; 0 for the size it has. */
    private fun decode(r: Request, mutable: Boolean = true, side: (Int, Int) -> Int): Bitmap? {
        val bytes = r.byteArray() ?: return null
        return ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes))) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.isMutableRequired = mutable
            val size = info.size
            val longest = side(size.width, size.height)
            if (longest in 1 until max(size.width, size.height)) {
                val scale = longest.toDouble() / max(size.width, size.height)
                decoder.setTargetSize(max(1, (size.width * scale).roundToInt()), max(1, (size.height * scale).roundToInt()))
            }
        }
    }

    fun encoded(bitmap: Bitmap, type: String, quality: Double): Answer? {
        if (type == "heic") return Heic.encode(opaque(bitmap), quality)?.let { Answer(listOf(bitmap.width.toString(), bitmap.height.toString()), it) }
        val output = ByteArrayOutputStream()
        val percent = (quality * 100).roundToInt().coerceIn(0, 100)
        @Suppress("DEPRECATION")
        val done = when (type) {
            "png" -> bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
            "webp" -> bitmap.compress(if (Build.VERSION.SDK_INT >= 30) Bitmap.CompressFormat.WEBP_LOSSY else Bitmap.CompressFormat.WEBP, percent, output)
            "jpeg" -> opaque(bitmap).compress(Bitmap.CompressFormat.JPEG, percent, output)
            else -> false
        }
        return if (done) Answer(listOf(bitmap.width.toString(), bitmap.height.toString()), output.toByteArray()) else null
    }

    /** JPEG has no transparency: what shows through is white, not black. */
    private fun opaque(bitmap: Bitmap): Bitmap {
        if (!bitmap.hasAlpha()) return bitmap
        val result = Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888)
        Canvas(result).apply { drawColor(Color.WHITE); drawBitmap(bitmap, 0f, 0f, null) }
        return result
    }

    /** Fields: the page's corners (top left, top right, bottom right, bottom left, each x, y in 0…1), look, longest side, quality. */
    private fun straighten(r: Request): Answer? {
        val photo = decode(r) { _, _ -> 0 } ?: return null
        val w = photo.width.toFloat(); val h = photo.height.toFloat()
        val corners = FloatArray(8) { (r.double(it) * (if (it % 2 == 0) w else h)).toFloat() }
        fun side(a: Int, b: Int) = hypot(corners[a] - corners[b], corners[a + 1] - corners[b + 1])
        val width = max(side(0, 2), side(6, 4)); val height = max(side(0, 6), side(2, 4))
        if (width < 1 || height < 1) return null
        val scale = min(1f, r.double(9).toFloat() / max(width, height))
        val page = Bitmap.createBitmap(max(1, (width * scale).roundToInt()), max(1, (height * scale).roundToInt()), Bitmap.Config.ARGB_8888)
        val matrix = Matrix()
        val pw = page.width.toFloat(); val ph = page.height.toFloat()
        if (!matrix.setPolyToPoly(corners, 0, floatArrayOf(0f, 0f, pw, 0f, pw, ph, 0f, ph), 0, 4)) return null
        val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
        when (r[8]) {
            "grayscale" -> paint.colorFilter = look(saturation = 0f, contrast = 1.15f, lift = 0f)
            // Paper towards white, ink towards black.
            "document" -> paint.colorFilter = look(saturation = 0.2f, contrast = 1.45f, lift = 18f)
        }
        Canvas(page).apply { drawColor(Color.WHITE); drawBitmap(photo, matrix, paint) }
        return encoded(page, "jpeg", r.double(10))
    }

    private fun look(saturation: Float, contrast: Float, lift: Float): ColorMatrixColorFilter {
        val matrix = ColorMatrix().apply { setSaturation(saturation) }
        val offset = 128 * (1 - contrast) + lift
        matrix.postConcat(ColorMatrix(floatArrayOf(contrast, 0f, 0f, 0f, offset, 0f, contrast, 0f, 0f, offset, 0f, 0f, contrast, 0f, offset, 0f, 0f, 0f, 1f, 0f)))
        return ColorMatrixColorFilter(matrix)
    }

    /**
     * One page of a copy as a picture (JPEG), with its hidden parts black and the watermark across it. Fields: watermark,
     * longest side, quality, then the hidden parts, each x, y, width, height in 0…1.
     * With no bytes: the PDF of the JPEG pages at the paths in the fields after the title.
     */
    private fun copy(r: Request): Answer? {
        if (r.bytes == null) return pdfOf(r.from(1))
        val longest = r.int(1)
        val page = decode(r) { width, height -> min(longest, max(width, height)) } ?: return null
        val canvas = Canvas(page)
        val w = page.width.toFloat(); val h = page.height.toFloat()
        val black = Paint().apply { color = Color.BLACK; isAntiAlias = false }
        for (i in 3 until r.fields.size - 3 step 4) {
            val x = r.double(i).toFloat() * w; val y = r.double(i + 1).toFloat() * h
            val box = RectF(x, y, x + r.double(i + 2).toFloat() * w, y + r.double(i + 3).toFloat() * h)
            canvas.drawRect(kotlin.math.floor(box.left), kotlin.math.floor(box.top), kotlin.math.ceil(box.right), kotlin.math.ceil(box.bottom), black)
        }
        if (r[0].isNotEmpty()) watermark(canvas, r[0], w, h)
        return encoded(page, "jpeg", r.double(2))
    }

    /** In rows across the page at 30°, see-through, so no part of the page is clear of it. */
    private fun watermark(canvas: Canvas, text: String, w: Float, h: Float) {
        val size = max(14f, min(w, h) / 24)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = size; typeface = Typeface.DEFAULT_BOLD; color = Color.argb(71, 115, 26, 26)
        }
        val line = "   $text   "
        val width = paint.measureText(line)
        if (width <= 0) return
        canvas.save()
        canvas.translate(w / 2, h / 2)
        canvas.rotate(-30f)
        val reach = hypot(w, h) / 2
        var row = -reach
        var shift = 0f
        while (row <= reach) {
            var x = -reach - width + shift
            while (x <= reach) { canvas.drawText(line, x, row, paint); x += width }
            row += size * 4.5f
            shift = if (shift == 0f) width / 2 else 0f
        }
        canvas.restore()
    }

    /** The pages at `paths`, each as wide as A4 (595 points). */
    private fun pdfOf(paths: List<String>): Answer {
        val document = PdfDocument()
        for ((index, path) in paths.withIndex()) {
            val picture = BitmapFactory.decodeFile(path) ?: throw java.io.IOException("not a picture: page $index")
            val height = (595f * picture.height / picture.width).roundToInt()
            val page = document.startPage(PdfDocument.PageInfo.Builder(595, height, index + 1).create())
            page.canvas.drawBitmap(picture, null, RectF(0f, 0f, 595f, height.toFloat()), Paint(Paint.FILTER_BITMAP_FLAG))
            document.finishPage(page)
            picture.recycle()
        }
        val output = ByteArrayOutputStream()
        document.writeTo(output)
        document.close()
        return Answer(emptyList(), output.toByteArray())
    }

    /** PdfRenderer reads a file it can seek in: the bytes go into one that has no name any more once it's open. */
    private fun <T> pdf(r: Request, use: (PdfRenderer) -> T): T {
        val file = File.createTempFile("pages", ".pdf", SystemServices.context.cacheDir)
        val descriptor = try {
            file.outputStream().channel.use { it.write(r.bytes ?: ByteBuffer.allocate(0)) }
            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        } finally {
            file.delete()
        }
        return PdfRenderer(descriptor).use(use)
    }
}
