package dev.v57.swiftui

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ImageDecoder
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.text.Editable
import android.text.Layout
import android.text.Spanned
import android.text.TextPaint
import android.text.style.ForegroundColorSpan
import android.text.style.LeadingMarginSpan
import android.text.style.LineBackgroundSpan
import android.text.style.LineHeightSpan
import android.text.style.MetricAffectingSpan
import android.text.style.ReplacementSpan
import android.text.style.UpdateLayout
import android.util.LruCache
import android.widget.EditText
import java.io.File
import kotlin.concurrent.thread
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * How a text editor's text is styled (`textEditorHighlighting`, or an attributed string's colors), and its live preview:
 * runs that show only while the caret is in their block, or only while it isn't.
 */
internal class TextStyles(private val field: EditText, private val density: Float) {
    data class Run(
        val start: Int, val end: Int, val color: Int?, val flags: Int = 0, val scale: Float = 1f, val background: Int? = null,
        val preview: Preview? = null,
        /** 0 always, 1 while the caret is in the block (the source), 2 while it isn't (the preview) */
        val shows: Int = 0, val blockStart: Int = -1, val blockEnd: Int = -1,
    ) {
        /** How many runs this one is in: it shows over them, whichever was set last. */
        var depth = 0
        fun matches(other: Run, delta: Int) = start + delta == other.start && end + delta == other.end && color == other.color &&
            flags == other.flags && scale == other.scale && background == other.background && depth == other.depth &&
            shows == other.shows && (preview?.moved(delta) == other.preview) &&
            (if (blockStart < 0) blockStart else blockStart + delta) == other.blockStart &&
            (if (blockEnd < 0) blockEnd else blockEnd + delta) == other.blockEnd
        val block get() = blockStart.toLong() shl 32 or blockEnd.toLong()
    }

    /** `TextEditorPreview` */
    sealed interface Preview {
        fun moved(delta: Int): Preview = this
        data object Hidden : Preview
        data class Text(val text: String, val indent: Float, val mark: Float) : Preview
        data class Checkbox(val on: Boolean, val start: Int, val end: Int, val toggled: String, val indent: Float, val mark: Float) : Preview {
            override fun moved(delta: Int) = copy(start = start + delta, end = end + delta)
        }
        data object Rule : Preview
        data class Column(val column: Int, val alignment: Int) : Preview
        data class Image(val path: String, val width: Float, val height: Float, val fraction: Float) : Preview
        data class Aligned(val alignment: Int) : Preview
        data class Height(val height: Float) : Preview
        data class Indent(val first: Float, val rest: Float) : Preview
        data class Ground(val radius: Float, val start: Int, val end: Int) : Preview {
            override fun moved(delta: Int) = if (start < 0) this else copy(start = start + delta, end = end + delta)
        }
    }

    private var runs: List<Run> = emptyList()
    /** Each run's span; null: not on the text now */
    private var spans: MutableList<Any?> = ArrayList()
    private var previews = false
    private var length = 0
    private var available = 0
    private var caretStart = -1
    private var caretEnd = -1
    /** Tables too wide for the editor show their source. */
    private var wide: Set<Long> = emptySet()

    private fun isActive(run: Run): Boolean {
        if (run.shows == 0) return true
        val source = run.block in wide || caretStart >= 0 && caretStart <= run.blockEnd && caretEnd >= run.blockStart
        return source == (run.shows == 1)
    }

    /**
     * Sets the runs' spans. An edit moved the spans after it along, so only the ones around it are replaced: a long
     * file's thousands stay.
     */
    fun apply(text: Editable, new: List<Run>, start: Int, end: Int, focused: Boolean) {
        val delta = text.length - length
        length = text.length
        if (delta != 0 || new != runs) {
            fun kept(index: Int, run: Run) = spans[index].let { it == null || text.getSpanStart(it) == run.start && text.getSpanEnd(it) == run.end }
            val shared = min(runs.size, new.size)
            var head = 0
            while (head < shared && runs[head].matches(new[head], 0) && kept(head, new[head])) head++
            var tail = 0
            while (tail < shared - head && runs[runs.size - 1 - tail].matches(new[new.size - 1 - tail], delta) &&
                kept(runs.size - 1 - tail, new[new.size - 1 - tail])) tail++
            for (index in head until runs.size - tail) spans[index]?.let(text::removeSpan)
            val next = ArrayList<Any?>(new.size)
            next.addAll(spans.subList(0, head))
            repeat(new.size - tail - head) { next += null }
            next.addAll(spans.subList(spans.size - tail, spans.size))
            spans = next
            runs = new
            previews = new.any { it.preview != null }
            caret(start, end, focused)
            measure(text)
            sync(text)
        } else select(text, start, end, focused)
    }

    private fun caret(start: Int, end: Int, focused: Boolean): Boolean {
        val from = if (focused) min(start, end) else -1
        val to = if (focused) max(start, end) else -1
        if (from == caretStart && to == caretEnd) return false
        caretStart = from
        caretEnd = to
        return true
    }

    /** The caret moved: the block it's in shows its source, the one it left its preview. */
    fun select(text: Editable, start: Int, end: Int, focused: Boolean) {
        // Not while an edit waits for its runs: these are for the text before it.
        if (caret(start, end, focused) && text.length == length) sync(text)
    }

    /** The width the text has: a table that doesn't fit shows its source. */
    fun fit(text: Editable, width: Int) {
        if (width <= 0 || width == available) return
        available = width
        if (text.length != length) return
        val before = wide
        measure(text)
        if (wide != before) sync(text)
    }

    private fun sync(text: Editable) {
        var columns = false
        for (index in runs.indices) {
            val run = runs[index]
            val span = spans[index]
            val active = run.end <= text.length && isActive(run)
            if (active == (span != null)) continue
            if (span != null) { text.removeSpan(span); spans[index] = null } else if (run.preview is Preview.Column) columns = true else set(text, index)
        }
        if (columns) line(text)
        if (previews) redraw()
    }

    private fun set(text: Editable, index: Int, span: Any = span(runs[index])) {
        val run = runs[index]
        spans[index] = span
        text.setSpan(span, run.start, run.end,
            Spanned.SPAN_EXCLUSIVE_EXCLUSIVE or ((255 - min(run.depth, 255)) shl Spanned.SPAN_PRIORITY_SHIFT))
    }

    private fun span(run: Run): Any = when (val preview = run.preview) {
        null -> if (run.color != null) ForegroundColorSpan(run.color) else StyleSpan(run.flags, run.scale, run.background)
        Preview.Hidden -> Gap(0f)
        is Preview.Text -> TextSpan(preview.text, preview.indent * density, preview.mark * density, run.color)
        is Preview.Checkbox -> CheckboxSpan(preview, preview.indent * density, preview.mark * density, run.color, density)
        Preview.Rule -> RuleSpan(run.color)
        is Preview.Column -> Gap(0f)
        is Preview.Image -> ImageSpan(preview)
        is Preview.Aligned -> android.text.style.AlignmentSpan.Standard(when (preview.alignment) {
            1 -> Layout.Alignment.ALIGN_CENTER
            2 -> Layout.Alignment.ALIGN_OPPOSITE
            else -> Layout.Alignment.ALIGN_NORMAL
        })
        is Preview.Height -> HeightSpan((preview.height * density).roundToInt())
        is Preview.Indent -> IndentSpan((preview.first * density).roundToInt(), (preview.rest * density).roundToInt(), run.color, density)
        is Preview.Ground -> GroundSpan(run.background ?: 0, preview.radius * density, if (preview.start < 0) null else field.context.getString(android.R.string.copy), density)
    }

    // Tables

    /** The rows of each table: its columns' runs, by line */
    private fun rows(text: CharSequence): Map<Long, List<List<Int>>> {
        val found = LinkedHashMap<Long, MutableList<MutableList<Int>>>()
        for (index in runs.indices) {
            val run = runs[index]
            if (run.preview !is Preview.Column || run.end > text.length) continue
            val rows = found.getOrPut(run.block) { ArrayList() }
            val last = rows.lastOrNull()?.last()
            if (last == null || runs[last].preview.let { (it as Preview.Column).column } >= run.preview.column) rows += ArrayList<Int>()
            rows.last() += index
        }
        return found
    }

    /** Where a row's cells end: at the next cell's run, or the hidden mark that closes the row. */
    private fun cellEnd(text: CharSequence, row: List<Int>, position: Int): Int {
        val start = runs[row[position]].end
        if (position + 1 < row.size) return max(start, runs[row[position + 1]].start)
        var end = start
        while (end < text.length && text[end] != '\n') end++
        // The bar that closes the row, and the space before it.
        if (end > start && text.subSequence(start, end).trimEnd().endsWith("|")) end = start + text.subSequence(start, end).trimEnd().length - 1
        while (end > start && text[end - 1] == ' ') end--
        return end
    }

    private fun width(text: CharSequence, start: Int, end: Int) = if (end > start) Layout.getDesiredWidth(text, start, end, field.paint) else 0f

    private fun gap() = 18 * density

    /** Which tables don't fit. */
    private fun measure(text: Editable) {
        if (runs.none { it.preview is Preview.Column }) { wide = emptySet(); return }
        val found = HashSet<Long>()
        for ((block, rows) in rows(text)) {
            // Measured without its marks hidden and its header bold: close enough to decide.
            val widths = HashMap<Int, Float>()
            for (row in rows) for (position in row.indices) {
                val column = (runs[row[position]].preview as Preview.Column).column
                widths[column] = max(widths[column] ?: 0f, width(text, runs[row[position]].end, cellEnd(text, row, position)))
            }
            if (available > 0 && widths.values.sum() + gap() * widths.size > available) found += block
        }
        wide = found
    }

    /** Lines the columns up: what's between two cells is as wide as the table needs there. */
    private fun line(text: Editable) {
        for ((_, rows) in rows(text)) {
            if (rows.none { row -> row.any { spans[it] == null && isActive(runs[it]) } }) continue
            val widths = java.util.TreeMap<Int, Float>()
            val cells = rows.map { row ->
                row.mapIndexed { position, index ->
                    width(text, runs[index].end, cellEnd(text, row, position)).also {
                        val column = (runs[index].preview as Preview.Column).column
                        widths[column] = max(widths[column] ?: 0f, it)
                    }
                }
            }
            val starts = HashMap<Int, Float>()
            var x = 0f
            for ((column, width) in widths) { starts[column] = x; x += width + gap() }
            for ((number, row) in rows.withIndex()) {
                var end = 0f
                for ((position, index) in row.withIndex()) {
                    val preview = runs[index].preview as Preview.Column
                    val cell = cells[number][position]
                    val room = widths[preview.column]!! - cell
                    val start = starts[preview.column]!! + when (preview.alignment) { 1 -> room / 2; 2 -> room; else -> 0f }
                    if (isActive(runs[index])) {
                        spans[index]?.let(text::removeSpan)
                        set(text, index, Gap(max(0f, start - end)))
                    }
                    end = start + cell
                }
            }
        }
    }

    // Checkboxes

    fun toggle(text: Editable, box: CheckboxSpan) {
        val index = spans.indexOfFirst { it === box }
        val preview = runs.getOrNull(index)?.preview as? Preview.Checkbox ?: return
        if (text.length == length && preview.end <= text.length) text.replace(preview.start, preview.end, preview.toggled)
    }

    /** Copies the block's text; its button says so for a moment. */
    fun copy(text: Editable, ground: GroundSpan) {
        val preview = runs.getOrNull(spans.indexOfFirst { it === ground })?.preview as? Preview.Ground ?: return
        if (text.length != length || preview.end > text.length) return
        val copied = text.subSequence(preview.start, preview.end).toString()
        field.context.getSystemService(android.content.ClipboardManager::class.java)?.setPrimaryClip(android.content.ClipData.newPlainText(null, copied))
        fun say(done: Boolean) { ground.copied = done; redraw() }
        say(true)
        field.postDelayed({ say(false) }, 1500)
    }

    /**
     * EditText keeps its drawn lines, and reuses them where spans moved the lines around (and when a picture has loaded).
     * This is the call that has it draw them all again.
     */
    private fun redraw() = field.setShadowLayer(0f, 0f, 0f, 0)

    // Spans

    private class StyleSpan(val flags: Int, val scale: Float, val background: Int?) : MetricAffectingSpan() {
        override fun updateMeasureState(paint: TextPaint) {
            if (flags and 11 != 0) {
                val base = if (flags and 8 != 0) Typeface.MONOSPACE else paint.typeface ?: Typeface.DEFAULT
                val bold = flags and 1 != 0 || base.isBold
                paint.typeface = Typeface.create(base, (if (bold) Typeface.BOLD else 0) or (if (flags and 2 != 0 || base.isItalic) Typeface.ITALIC else 0))
            }
            if (scale != 1f) paint.textSize *= scale
        }

        override fun updateDrawState(paint: TextPaint) {
            updateMeasureState(paint)
            if (flags and 4 != 0) paint.isStrikeThruText = true
            if (background != null) paint.bgColor = background
        }
    }

    /** Room in place of the text; none hides it. */
    private class Gap(val width: Float) : ReplacementSpan() {
        override fun getSize(paint: Paint, text: CharSequence?, start: Int, end: Int, metrics: Paint.FontMetricsInt?) = width.roundToInt()
        override fun draw(canvas: Canvas, text: CharSequence?, start: Int, end: Int, x: Float, top: Int, y: Int, bottom: Int, paint: Paint) {}
    }

    private class TextSpan(val mark: String, val indent: Float, val width: Float, val color: Int?) : ReplacementSpan() {
        private fun room(paint: Paint) = max(width, paint.measureText(mark))
        override fun getSize(paint: Paint, text: CharSequence?, start: Int, end: Int, metrics: Paint.FontMetricsInt?) = (indent + room(paint)).roundToInt()
        override fun draw(canvas: Canvas, text: CharSequence?, start: Int, end: Int, x: Float, top: Int, y: Int, bottom: Int, paint: Paint) {
            val before = paint.color
            if (color != null) paint.color = color
            canvas.drawText(mark, x + indent + (room(paint) - paint.measureText(mark)) / 2, y.toFloat(), paint)
            paint.color = before
        }
    }

    class CheckboxSpan(private val box: Preview.Checkbox, private val indent: Float, private val mark: Float, private val color: Int?, private val density: Float) :
        ReplacementSpan() {
        /** Where it was drawn, for taps */
        var left = 0f; private set
        val width get() = indent + mark

        override fun getSize(paint: Paint, text: CharSequence?, start: Int, end: Int, metrics: Paint.FontMetricsInt?) = width.roundToInt()
        override fun draw(canvas: Canvas, text: CharSequence?, start: Int, end: Int, x: Float, top: Int, y: Int, bottom: Int, paint: Paint) {
            left = x
            val side = min(mark * 0.75f, paint.textSize)
            val metrics = paint.fontMetrics
            val middle = y + (metrics.ascent + metrics.descent) / 2
            val rect = RectF(x + indent, middle - side / 2, x + indent + side, middle + side / 2)
            val own = Paint(Paint.ANTI_ALIAS_FLAG)
            own.color = color ?: paint.color
            val radius = side * 0.22f
            if (box.on) {
                canvas.drawRoundRect(rect, radius, radius, own)
                own.style = Paint.Style.STROKE
                own.color = -1
                own.strokeWidth = side * 0.12f
                own.strokeCap = Paint.Cap.ROUND
                own.strokeJoin = Paint.Join.ROUND
                canvas.drawLines(floatArrayOf(
                    rect.left + side * 0.25f, rect.top + side * 0.52f, rect.left + side * 0.43f, rect.top + side * 0.70f,
                    rect.left + side * 0.43f, rect.top + side * 0.70f, rect.left + side * 0.76f, rect.top + side * 0.32f), own)
            } else {
                own.style = Paint.Style.STROKE
                own.strokeWidth = 1.2f * density
                rect.inset(own.strokeWidth / 2, own.strokeWidth / 2)
                canvas.drawRoundRect(rect, radius, radius, own)
            }
        }
    }

    private inner class RuleSpan(val color: Int?) : ReplacementSpan() {
        override fun getSize(paint: Paint, text: CharSequence?, start: Int, end: Int, metrics: Paint.FontMetricsInt?) = max(1, available - 1)
        override fun draw(canvas: Canvas, text: CharSequence?, start: Int, end: Int, x: Float, top: Int, y: Int, bottom: Int, paint: Paint) {
            val own = Paint().apply { this.color = this@RuleSpan.color ?: paint.color; strokeWidth = density }
            val middle = (top + bottom) / 2f
            canvas.drawLine(x, middle, x + available, middle, own)
        }
    }

    private class HeightSpan(val height: Int) : LineHeightSpan, UpdateLayout {
        override fun chooseHeight(text: CharSequence?, start: Int, end: Int, top: Int, lineHeight: Int, metrics: Paint.FontMetricsInt) {
            val now = metrics.descent - metrics.ascent
            if (now <= 0) return
            metrics.descent = (metrics.descent * height.toFloat() / now).roundToInt()
            metrics.ascent = metrics.descent - height
            metrics.top = metrics.ascent
            metrics.bottom = metrics.descent
        }
    }

    private class IndentSpan(val first: Int, val rest: Int, val bar: Int?, val density: Float) : LeadingMarginSpan, UpdateLayout {
        override fun getLeadingMargin(isFirst: Boolean) = if (isFirst) first else rest
        override fun drawLeadingMargin(
            canvas: Canvas, paint: Paint, x: Int, direction: Int, top: Int, baseline: Int, bottom: Int,
            text: CharSequence?, start: Int, end: Int, isFirst: Boolean, layout: Layout?,
        ) {
            if (bar == null) return
            val color = paint.color
            val style = paint.style
            paint.color = bar
            paint.style = Paint.Style.FILL
            canvas.drawRect(x.toFloat(), top.toFloat(), x + direction * 3 * density, bottom.toFloat(), paint)
            paint.color = color
            paint.style = style
        }
    }

    class GroundSpan(private val color: Int, private val radius: Float, private val copy: String?, private val density: Float) :
        LineBackgroundSpan, UpdateLayout {
        /** Whether its text was just copied: the button says so. */
        var copied = false
        private var button = 0f

        /** Whether a tap at `x` on its first line is on the button, in a text `width` wide */
        fun copies(x: Float, width: Int) = copy != null && x >= width - button - 20 * density

        override fun drawBackground(
            canvas: Canvas, paint: Paint, left: Int, right: Int, top: Int, baseline: Int, bottom: Int,
            text: CharSequence, start: Int, end: Int, line: Int,
        ) {
            val spanned = text as? Spanned ?: return
            val before = paint.color
            paint.color = color
            // Rounded where the block begins and ends: the other corners are drawn outside the line and cut off.
            val first = start <= spanned.getSpanStart(this)
            val last = end >= spanned.getSpanEnd(this)
            canvas.save()
            canvas.clipRect(left, top, right, bottom)
            canvas.drawRoundRect(left.toFloat(), top - if (first) 0f else radius * 2, right.toFloat(), bottom + if (last) 0f else radius * 2, radius, radius, paint)
            canvas.restore()
            if (first && copy != null) {
                val label = Paint(Paint.ANTI_ALIAS_FLAG)
                label.color = (color and 0xFFFFFF) or (0x90 shl 24)
                label.textSize = 11 * density
                label.typeface = Typeface.create(Typeface.SANS_SERIF, 600, false)
                val shown = if (copied) "\u2713" else copy
                button = label.measureText(shown)
                val metrics = label.fontMetrics
                // On the first line, or right below its top where that line is only a fence's.
                val middle = top + max(bottom - top, (16 * density).roundToInt()) / 2f
                canvas.drawText(shown, right - button - 10 * density, middle - (metrics.ascent + metrics.descent) / 2, label)
            }
            paint.color = before
        }
    }

    /** A picture from a file. Its size is read at once, the picture itself in the background. */
    private inner class ImageSpan(val image: Preview.Image) : ReplacementSpan() {
        private val path = image.path
        private val key = "$path ${File(path).lastModified()}"
        private val size = Pictures.size(path)
        /** What shows for a picture that can't be read */
        private val name = File(path).name

        private fun shown(): Pair<Int, Int>? {
            val (width, height) = size ?: return null
            val room = available.toFloat() - 1
            val scale = if (image.width <= 0 && image.height <= 0 && image.fraction <= 0) min(density, min(room, 720 * density) / width) else {
                // The size the document asks for
                val wide = when {
                    image.fraction > 0 -> room * image.fraction
                    image.width > 0 -> image.width * density
                    else -> Float.MAX_VALUE
                }
                min(min(wide, room) / width, if (image.height > 0) image.height * density / height else Float.MAX_VALUE)
            }
            return if (scale > 0) max(1, (width * scale).toInt()) to max(1, (height * scale).toInt()) else null
        }

        override fun getSize(paint: Paint, text: CharSequence?, start: Int, end: Int, metrics: Paint.FontMetricsInt?): Int {
            val (width, height) = shown() ?: return paint.measureText(name).roundToInt()
            if (metrics != null) {
                metrics.ascent = -height - (4 * density).roundToInt()
                metrics.top = metrics.ascent
                metrics.descent = (4 * density).roundToInt()
                metrics.bottom = metrics.descent
            }
            return width
        }

        override fun draw(canvas: Canvas, text: CharSequence?, start: Int, end: Int, x: Float, top: Int, y: Int, bottom: Int, paint: Paint) {
            val (width, height) = shown() ?: return canvas.drawText(name, x, y.toFloat(), paint)
            val bounds = RectF(x, (y - height).toFloat(), x + width, y.toFloat())
            val film = Pictures.film(key, path, width) { redraw() }
            if (film != null) return play(film, canvas, bounds)
            val bitmap = Pictures.bitmap(key, path, width) { redraw() } ?: return
            canvas.drawBitmap(bitmap, null, bounds, Paint(Paint.FILTER_BITMAP_FLAG))
        }

        /** A picture that moves asks for its next frame each time it's drawn, so one that is scrolled away rests. */
        private fun play(film: android.graphics.drawable.AnimatedImageDrawable, canvas: Canvas, bounds: RectF) {
            film.setBounds(0, 0, film.intrinsicWidth, film.intrinsicHeight)
            canvas.save()
            canvas.translate(bounds.left, bounds.top)
            canvas.scale(bounds.width() / film.intrinsicWidth, bounds.height() / film.intrinsicHeight)
            film.draw(canvas)
            canvas.restore()
            if (!film.isRunning) film.start()
            if (!Pictures.isDue(film)) return
            field.postDelayed({ Pictures.drawn(film); if (field.isShown) redraw() }, 50)
        }
    }

    private object Pictures {
        private val loaded = object : LruCache<String, Bitmap>(24 shl 20) {
            override fun sizeOf(key: String, value: Bitmap) = value.byteCount
        }
        private val loading = HashSet<String>()

        private fun svg(path: String) =
            if (path.endsWith(".svg", ignoreCase = true)) File(path).takeIf { it.length() < 4 shl 20 }?.inputStream()?.use(Svg::parse) else null

        fun size(path: String): Pair<Int, Int>? {
            svg(path)?.let { return max(1, it.width.roundToInt()) to max(1, it.height.roundToInt()) }
            val options = android.graphics.BitmapFactory.Options().apply { inJustDecodeBounds = true }
            android.graphics.BitmapFactory.decodeFile(path, options)
            return if (options.outWidth > 0 && options.outHeight > 0) options.outWidth to options.outHeight else null
        }

        /** Pictures that move (GIF, WebP); null in it: the picture is a still one */
        private val films = HashMap<String, android.graphics.drawable.AnimatedImageDrawable?>()
        private val waiting = HashSet<android.graphics.drawable.AnimatedImageDrawable>()

        /** Whether the next frame is yet to be asked for */
        fun isDue(film: android.graphics.drawable.AnimatedImageDrawable) = waiting.add(film)
        fun drawn(film: android.graphics.drawable.AnimatedImageDrawable) { waiting -= film }

        fun film(key: String, path: String, width: Int, then: () -> Unit): android.graphics.drawable.AnimatedImageDrawable? {
            if (key in films) return films[key]
            if (path.endsWith(".svg", ignoreCase = true)) return null
            // The few last ones: their frames are drawn from the file's data.
            if (films.size >= 16) films.clear()
            films[key] = null
            thread(name = "SwiftUI text film") {
                val film = runCatching {
                    ImageDecoder.decodeDrawable(ImageDecoder.createSource(File(path))) { decoder, info, _ ->
                        // Ends the decoding: a still picture is `bitmap`'s.
                        check(info.isAnimated)
                        decoder.setTargetSampleSize(max(1, info.size.width / max(1, width)))
                    } as? android.graphics.drawable.AnimatedImageDrawable
                }.getOrNull() ?: return@thread
                SystemServices.main.post { films[key] = film; then() }
            }
            return null
        }

        fun bitmap(key: String, path: String, width: Int, then: () -> Unit): Bitmap? {
            loaded.get(key)?.let { return it }
            if (!loading.add(key)) return null
            thread(name = "SwiftUI text picture") {
                val bitmap = runCatching {
                    svg(path)?.let { return@runCatching it.bitmap(width / it.width, 2048) }
                    ImageDecoder.decodeBitmap(ImageDecoder.createSource(File(path))) { decoder, info, _ ->
                        decoder.setTargetSampleSize(max(1, info.size.width / max(1, width)))
                    }
                }.getOrNull()
                SystemServices.main.post {
                    // One that can't be read stays in `loading`: it isn't tried on every drawing.
                    if (bitmap != null) { loading -= key; loaded.put(key, bitmap); then() }
                }
            }
            return null
        }
    }

    companion object {
        fun read(r: Reader): List<Run> {
            val colors = List(r.i32()) { Run(r.i32(), r.i32(), r.color()) }
            val styles = List(r.i32()) { style(r) }
            nest(colors)
            nest(styles)
            return if (styles.isEmpty()) colors else colors + styles
        }

        private fun style(r: Reader): Run {
            val start = r.i32(); val end = r.i32()
            val flags = r.u8(); val scale = r.f32(); val background = r.optColor()
            if (flags and 16 == 0) return Run(start, end, null, flags, scale, background)
            val shows = r.u8()
            val blockStart = r.i32(); val blockEnd = r.i32()
            val color = r.optColor()
            val preview = when (r.u8()) {
                1 -> Preview.Hidden
                2 -> Preview.Text(r.string() ?: "", r.f32(), r.f32())
                3 -> Preview.Checkbox(r.bool(), r.i32(), r.i32(), r.string() ?: "", r.f32(), r.f32())
                4 -> Preview.Rule
                5 -> Preview.Column(r.i32(), r.u8())
                6 -> Preview.Image(r.string() ?: "", r.f32(), r.f32(), r.f32())
                7 -> Preview.Height(r.f32())
                8 -> Preview.Indent(r.f32(), r.f32())
                9 -> Preview.Ground(r.f32(), r.i32(), r.i32())
                10 -> Preview.Aligned(r.u8())
                else -> null
            }
            return Run(start, end, color, flags and 15, scale, background, preview, shows, blockStart, blockEnd)
        }

        private fun nest(runs: List<Run>) {
            val around = ArrayList<Run>()
            for (run in runs) {
                while (around.isNotEmpty() && around.last().end <= run.start) around.removeAt(around.size - 1)
                run.depth = around.size
                around += run
            }
        }
    }
}
