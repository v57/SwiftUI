package dev.v57.swiftui

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PathMeasure
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.util.Xml
import org.xmlpull.v1.XmlPullParser
import java.io.InputStream
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

/**
 * SVG pictures, which Android's own decoder doesn't read: shapes, paths, text, gradients, clips, `use` and simple style
 * sheets, as badges, icons and diagrams use them. No filters, masks, patterns or scripts, and nothing outside the file is
 * loaded.
 */
internal class Svg private constructor(private val root: Node) {
    private class Node(val name: String, val attributes: Map<String, String>, val parent: Node?) {
        val children = ArrayList<Node>()
        /** A text's pieces, in the order of `children`: null where a child is */
        val text = ArrayList<String?>()
        var style: Map<String, String> = emptyMap()

        /** A property set on the element itself: its style before its attribute */
        fun own(key: String): String? = (style[key] ?: attributes[key])?.takeIf { it != "inherit" }
    }

    private val ids = HashMap<String, Node>()
    private val classes = HashMap<String, Map<String, String>>()
    private val box: RectF?
    val width: Float
    val height: Float

    init {
        styleSheets(root)
        index(root)
        box = root.attributes["viewBox"]?.let(::numbers)?.takeIf { it.size == 4 && it[2] > 0 && it[3] > 0 }
            ?.let { RectF(it[0], it[1], it[0] + it[2], it[1] + it[3]) }
        val declaredWidth = root.attributes["width"]?.takeIf { !it.endsWith("%") }?.let { length(it, 0f) }?.takeIf { it > 0 }
        val declaredHeight = root.attributes["height"]?.takeIf { !it.endsWith("%") }?.let { length(it, 0f) }?.takeIf { it > 0 }
        width = declaredWidth ?: if (box != null && declaredHeight != null) declaredHeight * box.width() / box.height() else box?.width() ?: 300f
        height = declaredHeight ?: if (box != null) width * box.height() / box.width() else 150f
    }

    /** The picture, `longest` pixels at its longest side at most. */
    fun bitmap(scale: Float, longest: Int): Bitmap {
        val fit = min(scale, longest / max(width, height))
        val bitmap = Bitmap.createBitmap(max(1, (width * fit).roundToInt()), max(1, (height * fit).roundToInt()), Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.scale(bitmap.width / width, bitmap.height / height)
        box?.let { view(canvas, it, width, height, root.attributes["preserveAspectRatio"]) }
        budget = 50_000
        for (child in root.children) draw(child, State().inherit(root), canvas, 0)
        return bitmap
    }

    private fun view(canvas: Canvas, box: RectF, width: Float, height: Float, aspect: String?) {
        if (aspect?.startsWith("none") == true) {
            canvas.scale(width / box.width(), height / box.height())
        } else {
            val scale = min(width / box.width(), height / box.height())
            canvas.translate((width - box.width() * scale) / 2, (height - box.height() * scale) / 2)
            canvas.scale(scale, scale)
        }
        canvas.translate(-box.left, -box.top)
    }

    /** How many elements may still be drawn: `use` in `use` could be endless. */
    private var budget = 0

    // Style

    private fun styleSheets(node: Node) {
        if (node.name == "style") {
            val sheet = node.text.filterNotNull().joinToString("").replace(Regex("/\\*.*?\\*/", RegexOption.DOT_MATCHES_ALL), "")
            for (rule in Regex("([^{}]+)\\{([^{}]*)\\}").findAll(sheet)) {
                for (selector in rule.groupValues[1].split(',')) classes.merge(selector.trim(), declarations(rule.groupValues[2])) { a, b -> a + b }
            }
        }
        node.children.forEach(::styleSheets)
    }

    private fun index(node: Node) {
        node.attributes["id"]?.let { ids.putIfAbsent(it, node) }
        var style = classes[node.name].orEmpty()
        for (name in node.attributes["class"].orEmpty().split(' ')) if (name.isNotEmpty()) style = style + classes[".$name"].orEmpty() + classes["${node.name}.$name"].orEmpty()
        node.attributes["id"]?.let { style = style + classes["#$it"].orEmpty() }
        node.attributes["style"]?.let { style = style + declarations(it) }
        node.style = style
        node.children.forEach(::index)
    }

    private fun declarations(text: String) = text.split(';').mapNotNull {
        val colon = it.indexOf(':')
        if (colon < 0) null else it.substring(0, colon).trim() to it.substring(colon + 1).replace("!important", "").trim()
    }.toMap()

    /** The properties elements inherit */
    private data class State(
        val fill: String = "black", val fillOpacity: Float = 1f, val stroke: String = "none", val strokeOpacity: Float = 1f, val strokeWidth: Float = 1f,
        val cap: String = "butt", val join: String = "miter", val miter: Float = 4f, val dash: String = "none", val dashOffset: Float = 0f,
        val evenOdd: Boolean = false, val clipEvenOdd: Boolean = false, val color: String = "black", val fontSize: Float = 16f, val family: String = "",
        val weight: Int = 400, val italic: Boolean = false, val anchor: String = "start", val spacing: Float = 0f, val visible: Boolean = true,
    )

    private fun State.inherit(node: Node): State {
        val size = node.own("font-size")?.let { if (it.endsWith("%")) fontSize * number(it) / 100 else length(it, fontSize, fontSize) } ?: fontSize
        return State(
            node.own("fill") ?: fill, node.own("fill-opacity")?.let(::part) ?: fillOpacity,
            node.own("stroke") ?: stroke, node.own("stroke-opacity")?.let(::part) ?: strokeOpacity,
            node.own("stroke-width")?.let { length(it, diagonal(), size) } ?: strokeWidth, node.own("stroke-linecap") ?: cap, node.own("stroke-linejoin") ?: join,
            node.own("stroke-miterlimit")?.let(::number) ?: miter, node.own("stroke-dasharray") ?: dash,
            node.own("stroke-dashoffset")?.let { length(it, diagonal(), size) } ?: dashOffset,
            node.own("fill-rule")?.let { it == "evenodd" } ?: evenOdd, node.own("clip-rule")?.let { it == "evenodd" } ?: clipEvenOdd,
            node.own("color") ?: color, size, node.own("font-family") ?: family,
            when (val value = node.own("font-weight")) { null -> weight; "bold", "bolder" -> 700; "normal" -> 400; "lighter" -> 300; else -> number(value).toInt().coerceIn(1, 1000) },
            node.own("font-style")?.let { it != "normal" } ?: italic, node.own("text-anchor") ?: anchor,
            node.own("letter-spacing")?.let { if (it == "normal") 0f else length(it, 0f, size) } ?: spacing,
            node.own("visibility")?.let { it == "visible" } ?: visible,
        )
    }

    private fun diagonal() = (box?.let { hypot(it.width(), it.height()) } ?: hypot(width, height)) / sqrt(2f)
    private fun across() = box?.width() ?: width
    private fun down() = box?.height() ?: height

    // Drawing

    private fun draw(node: Node, around: State, canvas: Canvas, depth: Int) {
        if (depth > 40 || --budget < 0 || node.own("display") == "none") return
        when (node.name) {
            "g", "a", "svg", "use", "switch", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "text" -> {}
            else -> return
        }
        val state = around.inherit(node)
        val opacity = node.own("opacity")?.let(::part) ?: 1f
        if (opacity <= 0f) return
        val saved = canvas.save()
        node.own("transform")?.let { canvas.concat(transform(it)) }
        reference(node.own("clip-path"))?.takeIf { it.name == "clipPath" }?.let { clip ->
            val bounds = if (clip.attributes["clipPathUnits"] == "objectBoundingBox") outline(node, state, depth).bounds() else null
            val path = Path()
            for (child in clip.children) path.op(outline(child, state.inherit(child), depth + 1, clips = true), Path.Op.UNION)
            if (bounds != null) path.transform(Matrix().apply { setScale(bounds.width(), bounds.height()); postTranslate(bounds.left, bounds.top) })
            clip.own("transform")?.let { path.transform(transform(it)) }
            canvas.clipPath(path)
        }
        if (opacity < 1f) canvas.saveLayerAlpha(null, (opacity * 255).roundToInt())
        when (node.name) {
            "g", "a" -> for (child in node.children) draw(child, state, canvas, depth + 1)
            "switch" -> node.children.firstOrNull { it.attributes["requiredExtensions"] == null }?.let { draw(it, state, canvas, depth + 1) }
            "svg" -> {
                canvas.translate(x(node, "x"), y(node, "y"))
                symbol(node, x(node, "width", across()), y(node, "height", down()), state, canvas, depth)
            }
            "use" -> target(node)?.let { used ->
                canvas.translate(x(node, "x"), y(node, "y"))
                if (used.name == "symbol") symbol(used, x(node, "width", across()), y(node, "height", down()), state.inherit(used), canvas, depth)
                else draw(used, state, canvas, depth + 1)
            }
            "text" -> if (state.visible) text(node, state) { piece, x, y, paint -> canvas.drawText(piece, x, y, paint) }
            else -> if (state.visible) shape(node, state)?.let { paint(it, state, canvas) }
        }
        canvas.restoreToCount(saved)
    }

    private fun symbol(node: Node, width: Float, height: Float, state: State, canvas: Canvas, depth: Int) {
        val box = node.attributes["viewBox"]?.let(::numbers)?.takeIf { it.size == 4 && it[2] > 0 && it[3] > 0 }
        canvas.clipRect(0f, 0f, width, height)
        if (box != null) view(canvas, RectF(box[0], box[1], box[0] + box[2], box[1] + box[3]), width, height, node.attributes["preserveAspectRatio"])
        for (child in node.children) draw(child, state, canvas, depth + 1)
    }

    /** What an element covers, for clips and gradients' bounds */
    private fun outline(node: Node, state: State, depth: Int, clips: Boolean = false): Path {
        val path = Path()
        if (depth > 40 || --budget < 0) return path
        when (node.name) {
            "g", "a" -> for (child in node.children) path.addPath(outline(child, state.inherit(child), depth + 1, clips))
            "use" -> target(node)?.let { path.addPath(outline(it, state.inherit(it), depth + 1, clips), x(node, "x"), y(node, "y")) }
            "text" -> text(node, state) { piece, x, y, paint -> Path().also { paint.getTextPath(piece, 0, piece.length, x, y, it) }.let(path::addPath) }
            else -> shape(node, state)?.let(path::addPath)
        }
        if (clips) path.fillType = if (state.clipEvenOdd) Path.FillType.EVEN_ODD else Path.FillType.WINDING
        node.own("transform")?.let { path.transform(transform(it)) }
        return path
    }

    private fun Path.bounds() = RectF().also { @Suppress("DEPRECATION") computeBounds(it, true) }

    private fun shape(node: Node, state: State): Path? {
        val path = Path()
        when (node.name) {
            "path" -> node.own("d")?.let { runCatching { path(it, path) } }
            "rect" -> {
                val width = x(node, "width"); val height = y(node, "height")
                if (width <= 0 || height <= 0) return null
                val rx = node.own("rx")?.let { length(it, across()) }; val ry = node.own("ry")?.let { length(it, down()) }
                val left = x(node, "x"); val top = y(node, "y")
                path.addRoundRect(left, top, left + width, top + height, min(rx ?: ry ?: 0f, width / 2), min(ry ?: rx ?: 0f, height / 2), Path.Direction.CW)
            }
            "circle" -> path.addCircle(x(node, "cx"), y(node, "cy"), node.own("r")?.let { length(it, diagonal()) } ?: 0f, Path.Direction.CW)
            "ellipse" -> {
                val rx = x(node, "rx"); val ry = y(node, "ry"); val cx = x(node, "cx"); val cy = y(node, "cy")
                path.addOval(cx - rx, cy - ry, cx + rx, cy + ry, Path.Direction.CW)
            }
            "line" -> { path.moveTo(x(node, "x1"), y(node, "y1")); path.lineTo(x(node, "x2"), y(node, "y2")) }
            "polyline", "polygon" -> {
                val points = numbers(node.attributes["points"] ?: "")
                for (i in 0 until points.size / 2) if (i == 0) path.moveTo(points[0], points[1]) else path.lineTo(points[2 * i], points[2 * i + 1])
                if (node.name == "polygon" && points.size >= 2) path.close()
            }
            else -> return null
        }
        path.fillType = if (state.evenOdd) Path.FillType.EVEN_ODD else Path.FillType.WINDING
        return path
    }

    private fun paint(path: Path, state: State, canvas: Canvas) {
        fill(state, path)?.let { canvas.drawPath(path, it) }
        stroke(state, path)?.let { canvas.drawPath(path, it) }
    }

    private fun fill(state: State, path: Path) = Paint(Paint.ANTI_ALIAS_FLAG).takeIf { it.set(state.fill, state.fillOpacity, state, path) }

    private fun stroke(state: State, path: Path): Paint? {
        if (state.strokeWidth <= 0) return null
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        if (!paint.set(state.stroke, state.strokeOpacity, state, path)) return null
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = state.strokeWidth
        paint.strokeCap = when (state.cap) { "round" -> Paint.Cap.ROUND; "square" -> Paint.Cap.SQUARE; else -> Paint.Cap.BUTT }
        paint.strokeJoin = when (state.join) { "round" -> Paint.Join.ROUND; "bevel" -> Paint.Join.BEVEL; else -> Paint.Join.MITER }
        paint.strokeMiter = state.miter
        if (state.dash != "none") {
            var dashes = numbers(state.dash)
            if (dashes.size % 2 == 1) dashes += dashes
            if (dashes.isNotEmpty() && dashes.sum() > 0 && dashes.all { it >= 0 }) paint.pathEffect = android.graphics.DashPathEffect(dashes, state.dashOffset)
        }
        return paint
    }

    private fun Paint.set(value: String, opacity: Float, state: State, path: Path): Boolean {
        if (value.startsWith("url(")) {
            val gradient = reference(value)
            val shader = gradient?.let { shader(it, path.bounds(), state) }
            if (shader != null) {
                this.shader = shader
                alpha = (opacity * 255).roundToInt()
                return true
            }
            // Without the paint server its fallback shows, or nothing.
            val fallback = value.substringAfter(')', "").trim()
            return fallback.isNotEmpty() && set(fallback, opacity, state, path)
        }
        val color = color(value, state) ?: return false
        this.color = color
        alpha = (Color.alpha(color) * opacity).roundToInt()
        return alpha > 0
    }

    private fun shader(node: Node, bounds: RectF, state: State): Shader? {
        // Stops and attributes come from the gradients it refers to, where it has none.
        val chain = generateSequence(node) { target(it) }.take(8).toList()
        fun value(key: String) = chain.firstNotNullOfOrNull { it.attributes[key] }
        val stops = chain.firstOrNull { gradient -> gradient.children.any { it.name == "stop" } }?.children?.filter { it.name == "stop" } ?: return null
        val local = value("gradientUnits") != "userSpaceOnUse"
        if (local && (bounds.width() <= 0 || bounds.height() <= 0)) return null
        val colors = stops.map {
            val color = color(it.own("stop-color") ?: "black", state) ?: 0
            Color.argb((Color.alpha(color) * (it.own("stop-opacity")?.let(::part) ?: 1f)).roundToInt(), Color.red(color), Color.green(color), Color.blue(color))
        }.toIntArray()
        var last = 0f
        val offsets = stops.map { max(last, it.own("offset")?.let(::part) ?: 0f).also { offset -> last = offset } }.toFloatArray()
        fun at(key: String, standard: String, whole: Float) = (value(key) ?: standard).let { if (local) part(it, clamped = false) else length(it, whole) }
        val tile = when (value("spreadMethod")) { "repeat" -> Shader.TileMode.REPEAT; "reflect" -> Shader.TileMode.MIRROR; else -> Shader.TileMode.CLAMP }
        // One stop is one color; Android wants two.
        val (ink, places) = if (colors.size == 1) intArrayOf(colors[0], colors[0]) to floatArrayOf(0f, 1f) else colors to offsets
        val shader = if (node.name == "linearGradient") {
            LinearGradient(at("x1", "0%", across()), at("y1", "0%", down()), at("x2", "100%", across()), at("y2", "0%", down()), ink, places, tile)
        } else if (node.name == "radialGradient") {
            val radius = at("r", "50%", diagonal())
            if (radius <= 0) return null
            RadialGradient(at("cx", "50%", across()), at("cy", "50%", down()), radius, ink, places, tile)
        } else return null
        val matrix = Matrix()
        value("gradientTransform")?.let { matrix.set(transform(it)) }
        if (local) matrix.postConcat(Matrix().apply { setScale(bounds.width(), bounds.height()); postTranslate(bounds.left, bounds.top) })
        shader.setLocalMatrix(matrix)
        return shader
    }

    // Text

    private class Piece(val text: String, val state: State, val x: Float?, val y: Float?, val dx: Float, val dy: Float, val length: Float?)

    private fun text(node: Node, state: State, draw: (String, Float, Float, Paint) -> Unit) {
        val pieces = ArrayList<Piece>()
        fun collect(node: Node, state: State, depth: Int) {
            var x = node.attributes["x"]?.let { list(it, across(), state).firstOrNull() }
            var y = node.attributes["y"]?.let { list(it, down(), state).firstOrNull() }
            var dx = node.attributes["dx"]?.let { list(it, across(), state).firstOrNull() } ?: 0f
            var dy = node.attributes["dy"]?.let { list(it, down(), state).firstOrNull() } ?: 0f
            val length = node.attributes["textLength"]?.let { length(it, across(), state.fontSize) }
            val children = node.children.iterator()
            for (text in node.text) {
                if (text != null) {
                    var shown = text.replace(Regex("\\s+"), " ")
                    if (pieces.isEmpty() || pieces.last().text.endsWith(' ') || x != null) shown = shown.trimStart()
                    if (shown.isEmpty()) continue
                    pieces += Piece(shown, state, x, y, dx, dy, length)
                } else {
                    val child = children.next()
                    if (depth < 10 && (child.name == "tspan" || child.name == "a") && child.own("display") != "none") {
                        val before = pieces.size
                        collect(child, state.inherit(child), depth + 1)
                        if (pieces.size == before) continue
                        // The position the text starts at goes to its first piece, also when that's in a tspan.
                        pieces[before].let { pieces[before] = Piece(it.text, it.state, it.x ?: x, it.y ?: y, it.dx + dx, it.dy + dy, it.length) }
                    } else continue
                }
                x = null; y = null; dx = 0f; dy = 0f
            }
        }
        collect(node, state, 0)
        pieces.lastOrNull()?.let { pieces[pieces.size - 1] = Piece(it.text.trimEnd(), it.state, it.x, it.y, it.dx, it.dy, it.length) }

        var x = 0f; var y = 0f
        var index = 0
        while (index < pieces.size) {
            // A new x starts a chunk, which the anchor places as a whole.
            var end = index + 1
            while (end < pieces.size && pieces[end].x == null) end++
            val chunk = pieces.subList(index, end)
            val paints = chunk.map { font(it.state) }
            val widths = chunk.mapIndexed { i, piece ->
                val natural = paints[i].measureText(piece.text)
                if (piece.length == null || natural <= 0) natural else {
                    // As badges ask: the text is spaced to the length it was drawn for.
                    if (piece.text.length > 1) paints[i].letterSpacing += (piece.length - natural) / piece.text.length / paints[i].textSize
                    piece.length
                }
            }
            chunk[0].x?.let { x = it }
            chunk[0].y?.let { y = it }
            val whole = widths.sum() + chunk.sumOf { it.dx.toDouble() }.toFloat()
            when (chunk[0].state.anchor) { "middle" -> x -= whole / 2; "end" -> x -= whole }
            for ((i, piece) in chunk.withIndex()) {
                if (i > 0) piece.y?.let { y = it }
                x += piece.dx; y += piece.dy
                val bounds = Path().apply { addRect(x, y - piece.state.fontSize, x + widths[i], y, Path.Direction.CW) }
                for (ink in listOfNotNull(fill(piece.state, bounds), stroke(piece.state, bounds))) {
                    val paint = Paint(paints[i])
                    paint.color = ink.color; paint.shader = ink.shader; paint.style = ink.style
                    paint.strokeWidth = ink.strokeWidth; paint.strokeJoin = ink.strokeJoin; paint.strokeCap = ink.strokeCap
                    draw(piece.text, x, y, paint)
                }
                x += widths[i]
            }
            index = end
        }
    }

    private fun font(state: State) = Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG).apply {
        val family = state.family.lowercase()
        val base = when {
            "mono" in family || "courier" in family || "menlo" in family || "consolas" in family -> Typeface.MONOSPACE
            "serif" in family && "sans" !in family || "times" in family || "georgia" in family -> Typeface.SERIF
            else -> Typeface.SANS_SERIF
        }
        typeface = Typeface.create(base, state.weight, state.italic)
        textSize = state.fontSize
        letterSpacing = if (state.fontSize > 0) state.spacing / state.fontSize else 0f
    }

    // Values

    private fun x(node: Node, key: String, standard: Float = 0f) = node.own(key)?.takeIf { it != "auto" }?.let { length(it, across()) } ?: standard
    private fun y(node: Node, key: String, standard: Float = 0f) = node.own(key)?.takeIf { it != "auto" }?.let { length(it, down()) } ?: standard
    private fun reference(value: String?) = value?.takeIf { it.startsWith("url(") }?.substringAfter('#', "")?.substringBefore(')')?.trim('"', '\'', ' ')?.let(ids::get)
    private fun target(node: Node) = node.attributes["href"]?.takeIf { it.startsWith("#") }?.let { ids[it.substring(1)] }
    private fun list(text: String, whole: Float, state: State) = text.trim().split(Regex("[\\s,]+")).filter { it.isNotEmpty() }.map { length(it, whole, state.fontSize) }

    private fun color(value: String, state: State): Int? = when (value) {
        "none", "transparent", "context-fill", "context-stroke" -> null
        "currentColor", "currentcolor" -> if (state.color.equals("currentColor", true)) Color.BLACK else color(state.color, state)
        else -> color(value)
    }

    companion object {
        /** Whether data starts as an SVG document does. */
        fun isSvg(bytes: ByteArray): Boolean {
            val head = String(bytes, 0, min(bytes.size, 1024), Charsets.UTF_8)
            return head.trimStart('\uFEFF', ' ', '\n', '\r', '\t').startsWith("<") && "<svg" in head
        }

        fun parse(input: InputStream): Svg? = runCatching {
            val parser = Xml.newPullParser()
            parser.setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, true)
            parser.setInput(input, null)
            var root: Node? = null
            var node: Node? = null
            var count = 0
            while (true) {
                when (parser.nextToken()) {
                    XmlPullParser.START_TAG -> {
                        if (++count > 50_000) return@runCatching null
                        val attributes = HashMap<String, String>()
                        // "xlink:href" and "href" are one here.
                        for (i in 0 until parser.attributeCount) attributes.putIfAbsent(parser.getAttributeName(i), parser.getAttributeValue(i).trim())
                        val new = Node(parser.name, attributes, node)
                        node?.let { it.children += new; it.text += null }
                        if (root == null) root = new
                        node = new
                    }
                    XmlPullParser.TEXT, XmlPullParser.CDSECT -> node?.text?.add(parser.text)
                    XmlPullParser.ENTITY_REF -> parser.text?.let { node?.text?.add(it) }
                    XmlPullParser.END_TAG -> node = node?.parent
                    XmlPullParser.END_DOCUMENT -> break
                }
            }
            root?.takeIf { it.name == "svg" }?.let(::Svg)
        }.onFailure { android.util.Log.w(SwiftUIActivity.TAG, "Couldn't read an SVG picture: $it") }.getOrNull()

        private val numberPattern = Regex("[-+]?(?:\\d+\\.?\\d*|\\.\\d+)(?:[eE][-+]?\\d+)?")
        private fun numbers(text: String) = numberPattern.findAll(text).map { it.value.toFloat() }.toList().toFloatArray()
        private fun number(text: String) = numberPattern.find(text)?.value?.toFloat() ?: 0f

        /** A fraction, or a percentage */
        private fun part(text: String) = part(text, clamped = true)
        private fun part(text: String, clamped: Boolean): Float {
            val value = if (text.endsWith("%")) number(text) / 100 else number(text)
            return if (clamped) value.coerceIn(0f, 1f) else value
        }

        private fun length(text: String, whole: Float, font: Float = 16f): Float {
            val value = number(text)
            return when {
                text.endsWith("%") -> value / 100 * whole
                text.endsWith("rem") -> value * 16
                text.endsWith("em") -> value * font
                text.endsWith("ex") -> value * font / 2
                text.endsWith("pt") -> value * 4 / 3
                text.endsWith("pc") -> value * 16
                text.endsWith("mm") -> value * 96 / 25.4f
                text.endsWith("cm") -> value * 96 / 2.54f
                text.endsWith("in") -> value * 96
                else -> value
            }
        }

        private fun color(text: String): Int? {
            val value = text.trim().lowercase()
            if (value.startsWith("#")) {
                val digits = value.substring(1).takeIf { hex -> hex.all { it in '0'..'9' || it in 'a'..'f' } } ?: return null
                val full = if (digits.length <= 4) digits.flatMap { listOf(it, it) }.joinToString("") else digits
                return when (full.length) {
                    6 -> (0xFF000000 or full.toLong(16)).toInt()
                    8 -> (full.toLong(16).let { (it and 0xFF shl 24) or (it shr 8) }).toInt()
                    else -> null
                }
            }
            if (value.startsWith("rgb") || value.startsWith("hsl")) {
                val parts = value.substringAfter('(').substringBefore(')').split(Regex("[\\s,/]+")).filter { it.isNotEmpty() }
                if (parts.size < 3) return null
                val alpha = (parts.getOrNull(3)?.let(::part) ?: 1f) * 255
                if (value.startsWith("hsl")) {
                    val hue = ((number(parts[0]) % 360) + 360) % 360; val saturation = part(parts[1]); val light = part(parts[2])
                    val brightness = light + saturation * min(light, 1 - light)
                    return Color.HSVToColor(alpha.roundToInt(), floatArrayOf(hue, if (brightness == 0f) 0f else 2 * (1 - light / brightness), brightness))
                }
                fun channel(text: String) = (if (text.endsWith("%")) number(text) * 2.55f else number(text)).roundToInt().coerceIn(0, 255)
                return Color.argb(alpha.roundToInt(), channel(parts[0]), channel(parts[1]), channel(parts[2]))
            }
            return names[value]?.let { (0xFF000000 or it.toLong()).toInt() } ?: runCatching { Color.parseColor(value) }.getOrNull()
        }

        /** The names `Color.parseColor` doesn't know, or knows as another color */
        private val names = mapOf(
            "green" to 0x008000, "gray" to 0x808080, "grey" to 0x808080, "lightgray" to 0xD3D3D3, "lightgrey" to 0xD3D3D3, "darkgray" to 0xA9A9A9,
            "darkgrey" to 0xA9A9A9, "whitesmoke" to 0xF5F5F5, "gainsboro" to 0xDCDCDC, "dimgray" to 0x696969, "dimgrey" to 0x696969, "slategray" to 0x708090,
            "orange" to 0xFFA500, "gold" to 0xFFD700, "tomato" to 0xFF6347, "coral" to 0xFF7F50, "salmon" to 0xFA8072, "crimson" to 0xDC143C,
            "firebrick" to 0xB22222, "darkred" to 0x8B0000, "pink" to 0xFFC0CB, "hotpink" to 0xFF69B4, "deeppink" to 0xFF1493, "orchid" to 0xDA70D6,
            "violet" to 0xEE82EE, "indigo" to 0x4B0082, "blueviolet" to 0x8A2BE2, "rebeccapurple" to 0x663399, "slateblue" to 0x6A5ACD,
            "royalblue" to 0x4169E1, "dodgerblue" to 0x1E90FF, "deepskyblue" to 0x00BFFF, "skyblue" to 0x87CEEB, "lightblue" to 0xADD8E6,
            "steelblue" to 0x4682B4, "cornflowerblue" to 0x6495ED, "darkblue" to 0x00008B, "midnightblue" to 0x191970, "turquoise" to 0x40E0D0,
            "darkcyan" to 0x008B8B, "seagreen" to 0x2E8B57, "mediumseagreen" to 0x3CB371, "forestgreen" to 0x228B22, "darkgreen" to 0x006400,
            "limegreen" to 0x32CD32, "lightgreen" to 0x90EE90, "palegreen" to 0x98FB98, "yellowgreen" to 0x9ACD32, "olivedrab" to 0x6B8E23,
            "khaki" to 0xF0E68C, "beige" to 0xF5F5DC, "ivory" to 0xFFFFF0, "lavender" to 0xE6E6FA, "linen" to 0xFAF0E6, "tan" to 0xD2B48C,
            "chocolate" to 0xD2691E, "sienna" to 0xA0522D, "brown" to 0xA52A2A, "saddlebrown" to 0x8B4513, "goldenrod" to 0xDAA520, "darkorange" to 0xFF8C00,
            "orangered" to 0xFF4500, "aliceblue" to 0xF0F8FF, "azure" to 0xF0FFFF, "snow" to 0xFFFAFA,
        )

        private fun transform(text: String): Matrix {
            val result = Matrix()
            for (match in Regex("(\\w+)\\s*\\(([^)]*)\\)").findAll(text)) {
                val v = numbers(match.groupValues[2])
                val matrix = Matrix()
                when (match.groupValues[1]) {
                    "matrix" -> if (v.size == 6) matrix.setValues(floatArrayOf(v[0], v[2], v[4], v[1], v[3], v[5], 0f, 0f, 1f))
                    "translate" -> if (v.isNotEmpty()) matrix.setTranslate(v[0], v.getOrElse(1) { 0f })
                    "scale" -> if (v.isNotEmpty()) matrix.setScale(v[0], v.getOrElse(1) { v[0] })
                    "rotate" -> if (v.size >= 3) matrix.setRotate(v[0], v[1], v[2]) else if (v.isNotEmpty()) matrix.setRotate(v[0])
                    "skewX" -> if (v.isNotEmpty()) matrix.setSkew(tan(Math.toRadians(v[0].toDouble())).toFloat(), 0f)
                    "skewY" -> if (v.isNotEmpty()) matrix.setSkew(0f, tan(Math.toRadians(v[0].toDouble())).toFloat())
                }
                result.preConcat(matrix)
            }
            return result
        }

        /** Reads a path's `d`; what comes before a mistake in it is drawn. */
        private fun path(d: String, path: Path) {
            var i = 0
            fun skip() { while (i < d.length && (d[i].isWhitespace() || d[i] == ',')) i++ }
            fun more(): Boolean { skip(); return i < d.length && (d[i].isDigit() || d[i] in "+-.") }
            fun next(): Float {
                skip()
                val match = numberPattern.matchAt(d, i) ?: throw NumberFormatException(d.substring(i, min(d.length, i + 10)))
                i = match.range.last + 1
                return match.value.toFloat()
            }
            // An arc's flags may stand together with what follows: "a1 1 0 00.5.5".
            fun flag(): Boolean { skip(); return d[i++] == '1' }
            var x = 0f; var y = 0f; var startX = 0f; var startY = 0f
            var controlX = 0f; var controlY = 0f
            var last = ' '
            while (true) {
                skip()
                if (i >= d.length) return
                var command = d[i++]
                do {
                    val relative = command.isLowerCase()
                    val ox = if (relative) x else 0f; val oy = if (relative) y else 0f
                    when (val kind = command.uppercaseChar()) {
                        'M' -> { x = ox + next(); y = oy + next(); path.moveTo(x, y); startX = x; startY = y }
                        'L' -> { x = ox + next(); y = oy + next(); path.lineTo(x, y) }
                        'H' -> { x = ox + next(); path.lineTo(x, y) }
                        'V' -> { y = oy + next(); path.lineTo(x, y) }
                        'C', 'S' -> {
                            val ax: Float; val ay: Float
                            if (kind == 'C') { ax = ox + next(); ay = oy + next() }
                            else if (last in "CS") { ax = 2 * x - controlX; ay = 2 * y - controlY } else { ax = x; ay = y }
                            controlX = ox + next(); controlY = oy + next()
                            x = ox + next(); y = oy + next()
                            path.cubicTo(ax, ay, controlX, controlY, x, y)
                        }
                        'Q', 'T' -> {
                            if (kind == 'Q') { controlX = ox + next(); controlY = oy + next() }
                            else if (last in "QT") { controlX = 2 * x - controlX; controlY = 2 * y - controlY } else { controlX = x; controlY = y }
                            x = ox + next(); y = oy + next()
                            path.quadTo(controlX, controlY, x, y)
                        }
                        'A' -> {
                            val rx = abs(next()); val ry = abs(next()); val turn = next(); val large = flag(); val sweep = flag()
                            val toX = ox + next(); val toY = oy + next()
                            arc(path, x, y, toX, toY, rx, ry, turn, large, sweep)
                            x = toX; y = toY
                        }
                        'Z' -> { path.close(); x = startX; y = startY }
                        else -> return
                    }
                    last = command.uppercaseChar()
                    // More pairs after a move are lines.
                    if (command == 'M') command = 'L' else if (command == 'm') command = 'l'
                } while (last != 'Z' && more())
            }
        }

        /** SVG's arc between two points, as Android's around a center (SVG 1.1, F.6.5) */
        private fun arc(path: Path, x1: Float, y1: Float, x2: Float, y2: Float, radiusX: Float, radiusY: Float, turn: Float, large: Boolean, sweep: Boolean) {
            if (x1 == x2 && y1 == y2) return
            if (radiusX == 0f || radiusY == 0f) return path.lineTo(x2, y2)
            val angle = Math.toRadians(turn.toDouble())
            val dx = (x1 - x2) / 2.0; val dy = (y1 - y2) / 2.0
            val px = cos(angle) * dx + sin(angle) * dy; val py = -sin(angle) * dx + cos(angle) * dy
            var rx = radiusX.toDouble(); var ry = radiusY.toDouble()
            val stretch = px * px / (rx * rx) + py * py / (ry * ry)
            if (stretch > 1) { rx *= sqrt(stretch); ry *= sqrt(stretch) }
            val over = rx * rx * py * py + ry * ry * px * px
            val factor = sqrt(max(0.0, (rx * rx * ry * ry - over) / over)) * if (large == sweep) -1 else 1
            val cx = factor * rx * py / ry; val cy = -factor * ry * px / rx
            fun angle(ux: Double, uy: Double, vx: Double, vy: Double) =
                Math.toDegrees(acos(((ux * vx + uy * vy) / (hypot(ux, uy) * hypot(vx, vy))).coerceIn(-1.0, 1.0))) * if (ux * vy - uy * vx < 0) -1 else 1
            val start = angle(1.0, 0.0, (px - cx) / rx, (py - cy) / ry)
            var extent = angle((px - cx) / rx, (py - cy) / ry, (-px - cx) / rx, (-py - cy) / ry) % 360
            if (!sweep && extent > 0) extent -= 360 else if (sweep && extent < 0) extent += 360
            val centerX = cos(angle) * cx - sin(angle) * cy + (x1 + x2) / 2.0
            val centerY = sin(angle) * cx + cos(angle) * cy + (y1 + y2) / 2.0
            val matrix = Matrix().apply { setRotate(turn); postTranslate(centerX.toFloat(), centerY.toFloat()) }
            // Drawn by itself and turned: `arcTo` knows no turned oval.
            val piece = Path().apply { addArc(RectF(-rx.toFloat(), -ry.toFloat(), rx.toFloat(), ry.toFloat()), start.toFloat(), extent.toFloat()) }
            piece.transform(matrix)
            val approximated = PathMeasure(piece, false)
            val end = FloatArray(2)
            if (approximated.length > 0 && approximated.getPosTan(0f, end, null)) path.append(piece, x2, y2)
        }

        /** Goes on from the path's end with a piece that starts there, so the two stay one contour. */
        private fun Path.append(piece: Path, toX: Float, toY: Float) {
            // As points close enough for any size a picture is shown at.
            val points = piece.approximate(0.02f)
            for (i in 3 until points.size step 3) lineTo(points[i + 1], points[i + 2])
            lineTo(toX, toY)
        }
    }
}
