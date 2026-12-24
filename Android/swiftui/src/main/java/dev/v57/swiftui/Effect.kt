package dev.v57.swiftui

import android.graphics.Bitmap
import android.graphics.BlurMaskFilter
import android.graphics.BlendMode
import android.graphics.Canvas
import android.graphics.ColorMatrixColorFilter
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Region
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewOutlineProvider
import kotlin.math.abs
import kotlin.math.ceil

/**
 * A container applying a display effect to its children (DisplayEffect), and the touch target
 * of gestures (tap targets, pointer handlers, press state, long press).
 */
class EffectNode(host: HostView, id: Int) : NodeView(host, id, KIND_EFFECT) {
    class Effect(val type: Int, val values: FloatArray = FloatArray(0), val path: Path? = null, val flags: Int = 0)

    private var effect = Effect(0)
    private var touchFlags = 0
    private var clipPath: Path? = null
    private var hitRegion: Region? = null
    private var shadow: Shadow? = null
    private var isMask = false
    var drawingMask = false
        private set

    override fun applyContent(r: Reader) {
        effect = readEffect(r, host.density)
        touchFlags = r.u8()
        // Reset, then apply the new effect.
        baseAlpha = 1f
        clipPath = null; hitRegion = null; shadow = null; isMask = false
        if (clipToOutline) { clipToOutline = false; outlineProvider = ViewOutlineProvider.BACKGROUND }
        var transform: FloatArray? = null
        var projection: FloatArray? = null
        var layerPaint: Paint? = null
        if (isFocusable && effect.type != 10) {
            // Cleared while it still says so to SwiftUI.
            if (isFocused) clearFocus()
            isFocusable = false
        }
        val v = effect.values
        when (effect.type) {
            1 -> baseAlpha = v[0]
            2 -> clip(effect.path!!)
            4 -> transform = v
            5 -> projection = v
            // A shadow nobody sees (a card's in dark mode) isn't drawn.
            6 -> if (effect.flags ushr 24 != 0) shadow = Shadow(effect.flags, v[1], v[2], v[3])
            7 -> isMask = true
            10 -> {
                isFocusable = true
                isFocusableInTouchMode = true
                if (v[0] != 0f && !hasFocus()) post { requestFocus() }
            }
            12 -> layerPaint = Paint().apply { colorFilter = ColorMatrixColorFilter(v) }
            13 -> if (android.os.Build.VERSION.SDK_INT >= 29) layerPaint = Paint().apply { blendMode = blendMode(v[0].toInt()) }
            14 -> hitRegion = region(effect.path!!)
        }
        effectTransform = transform
        effectProjection = projection
        if (layerPaint != null) setLayerType(LAYER_TYPE_HARDWARE, layerPaint)
        else if (layerType != LAYER_TYPE_NONE) setLayerType(LAYER_TYPE_NONE, null)
        setWillNotDraw(!(shadow != null || isMask || clipPath != null))
        invalidate()
    }

    override fun describe() = " effect:${effect.type}" + (if (touchFlags != 0) " touch:$touchFlags" else "") +
        (if (clipToOutline) " clipsToOutline" else "") + (if (alpha != 1f) " alpha:$alpha" else "")

    private fun clip(path: Path) {
        val rect = RectF()
        if (path.isRect(rect)) {
            outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: Outline) {
                    outline.setRect(Rect(rect.left.toInt(), rect.top.toInt(), ceil(rect.right).toInt(), ceil(rect.bottom).toInt()))
                }
            }
            clipToOutline = true
        } else if (android.os.Build.VERSION.SDK_INT >= 33) {
            // Any path can clip through the outline on API 33+ (antialiased, no offscreen layer).
            outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: Outline) = outline.setPath(path)
            }
            clipToOutline = true
        } else {
            clipPath = path
        }
        invalidateOutline()
    }

    private fun region(path: Path): Region {
        val bounds = RectF()
        path.computeBounds(bounds, true)
        val region = Region()
        region.setPath(path, Region(bounds.left.toInt() - 1, bounds.top.toInt() - 1, bounds.right.toInt() + 1, bounds.bottom.toInt() + 1))
        return region
    }

    private fun blendMode(index: Int): BlendMode = when (index) {
        1 -> BlendMode.MULTIPLY; 2 -> BlendMode.SCREEN; 3 -> BlendMode.OVERLAY; 4 -> BlendMode.DARKEN; 5 -> BlendMode.LIGHTEN
        6 -> BlendMode.COLOR_DODGE; 7 -> BlendMode.COLOR_BURN; 8 -> BlendMode.SOFT_LIGHT; 9 -> BlendMode.HARD_LIGHT
        10 -> BlendMode.DIFFERENCE; 11 -> BlendMode.EXCLUSION; 12 -> BlendMode.HUE; 13 -> BlendMode.SATURATION
        14 -> BlendMode.COLOR; 15 -> BlendMode.LUMINOSITY; 16 -> BlendMode.SRC_ATOP; 17 -> BlendMode.DST_OVER
        18 -> BlendMode.DST_OUT; 19 -> BlendMode.DARKEN; 20 -> BlendMode.PLUS
        else -> BlendMode.SRC_OVER
    }

    // MARK: Drawing (path clips, shadows, masks)

    private val maskPaint = Paint().apply { xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_IN) }

    override fun drawChild(canvas: Canvas, child: View, drawingTime: Long): Boolean =
        if (child is MaskSourceNode && !drawingMask) false else super.drawChild(canvas, child, drawingTime)

    override fun dispatchDraw(canvas: Canvas) {
        shadow?.let { drawShadow(canvas, it) }
        val clip = clipPath
        if (isMask) {
            val save = canvas.saveLayer(null, null)
            for (i in 0 until childCount) {
                val child = getChildAt(i)
                if (child !is MaskSourceNode) drawChild(canvas, child, drawingTime)
            }
            val source = (0 until childCount).map(::getChildAt).lastOrNull { it is MaskSourceNode }
            if (source != null) {
                val mask = canvas.saveLayer(null, maskPaint)
                drawingMask = true
                drawChild(canvas, source, drawingTime)
                drawingMask = false
                canvas.restoreToCount(mask)
            }
            canvas.restoreToCount(save)
        } else if (clip != null) {
            canvas.save()
            canvas.clipPath(clip)
            super.dispatchDraw(canvas)
            canvas.restore()
        } else {
            super.dispatchDraw(canvas)
        }
    }

    /**
     * A soft shadow of the content: its alpha, blurred, in the shadow color, at the offset. Blurring leaves no detail, so
     * the alpha is drawn smaller the further it's blurred, and nothing of it stays but the bitmap the frame draws.
     *
     * A card's middle is the same all along, however long the card is: it's drawn without it and stretched, so the card
     * around a thousand rows costs what a small one does (each frame drew and blurred 60 MB before).
     */
    private fun drawShadow(canvas: Canvas, shadow: Shadow) {
        if (width <= 0 || height <= 0) return
        val d = host.density
        val blurred = shadow.radius * d
        // Without a middle to leave out, a long view's shadow loses detail instead.
        var shrink = (blurred / 4).toInt().coerceIn(1, 8)
        val kept = ceil((CORNER * d + 2 * blurred) / shrink).toInt() * shrink
        var skipX = 0
        var skipY = 0
        if ((width > 3 * kept || height > 3 * kept) && drawsOnlyShapes(this)) {
            if (height > 3 * kept && isSame(kept, height - kept, rows = true)) skipY = (height - 2 * kept) / shrink * shrink
            if (width > 3 * kept && isSame(kept, width - kept, rows = false)) skipX = (width - 2 * kept) / shrink * shrink
        }
        shrink = maxOf(shrink, (maxOf(width - skipX, height - skipY) + MAX_SHADOW - 1) / MAX_SHADOW)
        val scale = 1f / shrink
        val content = Bitmap.createBitmap((width - skipX + shrink - 1) / shrink, (height - skipY + shrink - 1) / shrink, Bitmap.Config.ALPHA_8)
        val drawing = Canvas(content).apply { scale(scale, scale) }
        for (bottom in if (skipY > 0) 0..1 else 0..0) for (right in if (skipX > 0) 0..1 else 0..0) {
            drawing.save()
            if (skipY > 0) drawing.clipRect(0, if (bottom == 0) 0 else kept, width, if (bottom == 0) kept else height - skipY)
            if (skipX > 0) drawing.clipRect(if (right == 0) 0 else kept, 0, if (right == 0) kept else width - skipX, height)
            drawing.translate(-skipX * right.toFloat(), -skipY * bottom.toFloat())
            super.dispatchDraw(drawing)
            drawing.restore()
        }
        // The canvas would keep the bitmap until it's collected.
        drawing.setBitmap(null)
        val offset = IntArray(2)
        val alpha = if (shadow.radius > 0) {
            val blur = Paint(Paint.ANTI_ALIAS_FLAG).apply { maskFilter = BlurMaskFilter(blurred * scale, BlurMaskFilter.Blur.NORMAL) }
            content.extractAlpha(blur, offset).also { content.recycle() }
        } else {
            content
        }
        canvas.save()
        canvas.translate(shadow.dx * d, shadow.dy * d)
        canvas.scale(shrink.toFloat(), shrink.toFloat())
        StretchedAlpha(alpha, skipX / shrink, skipY / shrink, kept / shrink - offset[0], kept / shrink - offset[1])
            .draw(canvas, offset[0].toFloat(), offset[1].toFloat(), Paint(Paint.FILTER_BITMAP_FLAG).apply { color = shadow.color })
        canvas.restore()
    }

    /** Whether it's a few shapes and nothing else that draws. */
    private fun drawsOnlyShapes(view: View): Boolean {
        var left = 24
        fun check(view: View): Boolean {
            left -= 1
            if (left < 0 || !(view is ShapeNode || view is EffectNode || view is ContainerNode)) return false
            for (i in 0 until (view as NodeView).childCount) if (!check(view.getChildAt(i))) return false
            return true
        }
        return check(view)
    }

    /** Whether the content's rows (or columns) between two lines look the same, by a few of them. */
    private fun isSame(from: Int, to: Int, rows: Boolean): Boolean {
        val line = Bitmap.createBitmap(if (rows) width else 1, if (rows) 1 else minOf(height, MAX_SHADOW), Bitmap.Config.ALPHA_8)
        val drawing = Canvas(line)
        fun line(at: Int): java.nio.ByteBuffer {
            line.eraseColor(0)
            drawing.save()
            drawing.translate(if (rows) 0f else -at.toFloat(), if (rows) -at.toFloat() else 0f)
            super.dispatchDraw(drawing)
            drawing.restore()
            return java.nio.ByteBuffer.allocate(line.byteCount).also { line.copyPixelsToBuffer(it); it.rewind() }
        }
        val first = line(from)
        // At uneven distances, so a dashed edge doesn't look plain.
        val same = floatArrayOf(0.083f, 0.29f, 0.47f, 0.71f, 1f).all { line(from + ((to - 1 - from) * it).toInt()) == first }
        drawing.setBitmap(null)
        line.recycle()
        return same
    }

    // MARK: Touches

    private var longPress: Runnable? = null
    private var longPressFired = false
    /** Opens the menu of a view that also drags, once the finger has stayed. */
    private var heldMenu: Runnable? = null
    /** The menu opened under this touch: moving on closes it and drags, as on iOS. */
    private var openedMenu = false
    private var downX = 0f
    private var downY = 0f
    private var pressedInside = false
    private var leadX = 0f
    private var leadY = 0f
    private var pinch: Pinch? = null

    /** Two fingers since the second came down: how far they have spread and turned (PointerEvent.Pinch). */
    private class Pinch(event: MotionEvent, private val density: Float) {
        private val x = (event.getX(0) + event.getX(1)) / 2
        private val y = (event.getY(0) + event.getY(1)) / 2
        private val spread = spread(event)
        private var angle = angle(event)
        private var turned = 0.0

        fun read(event: MotionEvent): String? {
            if (event.pointerCount < 2) return null
            val now = angle(event)
            // The short way round, added up, so more than half a turn counts on.
            turned += (now - angle + 540) % 360 - 180
            angle = now
            return "${spread(event) / spread},$turned,${x / density},${y / density}"
        }

        private fun spread(event: MotionEvent) =
            maxOf(1.0, kotlin.math.hypot((event.getX(1) - event.getX(0)).toDouble(), (event.getY(1) - event.getY(0)).toDouble()))

        private fun angle(event: MotionEvent) = Math.toDegrees(
            kotlin.math.atan2((event.getY(1) - event.getY(0)).toDouble(), (event.getX(1) - event.getX(0)).toDouble()))
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            // Outside its content shape, or not to be seen (a page under another), as on iOS.
            if (hitRegion?.contains(event.x.toInt(), event.y.toInt()) == false || baseAlpha == 0f) return false
        }
        return super.dispatchTouchEvent(event)
    }

    /** The node has hover handlers (HostView feeds them from touches and pointer hover). */
    val tracksHover get() = touchFlags and FLAG_HOVER != 0

    /** Something can be dropped on the node (DragAndDrop). */
    val takesDrops get() = touchFlags and FLAG_DROP != 0

    /** Taps on a scroll view inside come here (ScrollNode). */
    val takesTaps get() = touchFlags and (FLAG_PRIMARY or FLAG_POINTER) != 0

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val touchFlags = touchFlags and (FLAG_HOVER or FLAG_DROP).inv()
        if (touchFlags == 0 && !isFocusable) return false
        if (touchFlags == 0) {
            if (event.actionMasked == MotionEvent.ACTION_DOWN) requestFocus()
            // The touch itself goes on to a gesture around the view (a pop-up button is `focusable` inside its tap).
            return false
        }
        val d = host.density
        // The first finger leads; when it lifts before the second, the touch goes on from where it was.
        val x = (event.x + leadX) / d
        val y = (event.y + leadY) / d
        val time = event.eventTime / 1000.0
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                leadX = 0f; leadY = 0f
                pinch = null
                if (isFocusable) requestFocus()
                downX = event.x; downY = event.y
                longPressFired = false
                openedMenu = false
                pressedInside = true
                if (touchFlags and FLAG_PRESSED != 0) host.event(nodeId, Events.PRESSED, 1.0)
                if (touchFlags and FLAG_POINTER != 0) host.event(nodeId, Events.POINTER_BEGAN, x.toDouble(), y.toDouble(), time)
                val menu = holder(FLAG_SECONDARY)
                val source = holder(FLAG_DRAG)
                if (menu != null || source != null) {
                    val runnable = Runnable {
                        longPressFired = true
                        longPress = null
                        performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS)
                        parent?.requestDisallowInterceptTouchEvent(true)
                        endTouch(x, y, time)
                        when {
                            menu == null -> source!!.startDrag(this)
                            source == null -> menu.openMenu(this)
                            // Holding on opens the menu, moving drags.
                            else -> {
                                val open = Runnable { heldMenu = null; menu.openMenu(this); openedMenu = true }
                                heldMenu = open
                                postDelayed(open, HOLD_FOR_MENU)
                            }
                        }
                    }
                    // A mouse or a stylus has a button for the menu.
                    if (event.buttonState and (MotionEvent.BUTTON_SECONDARY or MotionEvent.BUTTON_STYLUS_PRIMARY) != 0) {
                        longPressFired = true
                        endTouch(x, y, time)
                        menu?.openMenu(this)
                    } else {
                        longPress = runnable
                        postDelayed(runnable, ViewConfiguration.getLongPressTimeout().toLong())
                    }
                }
            }
            MotionEvent.ACTION_MOVE -> {
                val slop = ViewConfiguration.get(context).scaledTouchSlop
                if (abs(event.x - downX) > slop || abs(event.y - downY) > slop) {
                    val source = holder(FLAG_DRAG)
                    // A mouse drags without holding first.
                    val drags = heldMenu != null || openedMenu || (longPress != null && event.getToolType(0) == MotionEvent.TOOL_TYPE_MOUSE)
                    cancelLongPress()
                    if (drags && source != null) {
                        if (!longPressFired) endTouch(x, y, time)
                        longPressFired = true
                        source.startDrag(this, closesMenu = openedMenu)
                        openedMenu = false
                        return true
                    }
                }
                if (touchFlags and FLAG_POINTER != 0 && !longPressFired) {
                    host.event(nodeId, Events.POINTER_MOVED, x.toDouble(), y.toDouble(), time, pinch?.read(event))
                }
                val inside = event.inside(this)
                if (inside != pressedInside) {
                    pressedInside = inside
                    if (touchFlags and FLAG_PRESSED != 0 && !longPressFired) host.event(nodeId, Events.PRESSED, if (inside) 1.0 else 0.0)
                }
            }
            MotionEvent.ACTION_POINTER_DOWN -> if (touchFlags and FLAG_POINTER != 0 && event.pointerCount == 2) {
                cancelLongPress()
                parent?.requestDisallowInterceptTouchEvent(true)
                pinch = Pinch(event, d)
            }
            MotionEvent.ACTION_POINTER_UP -> {
                if (event.actionIndex == 0) {
                    leadX += event.getX(0) - event.getX(1)
                    leadY += event.getY(0) - event.getY(1)
                }
                if (pinch != null) {
                    pinch = null
                    // One finger again: this ends the pinch.
                    if (!longPressFired) host.event(nodeId, Events.POINTER_MOVED, x.toDouble(), y.toDouble(), time)
                }
            }
            MotionEvent.ACTION_UP -> {
                heldMenu?.let { removeCallbacks(it); it.run() }
                cancelLongPress()
                if (touchFlags and FLAG_POINTER != 0 && !longPressFired) host.event(nodeId, Events.POINTER_ENDED, x.toDouble(), y.toDouble(), time)
                if (touchFlags and FLAG_PRESSED != 0) host.event(nodeId, Events.PRESSED, 0.0)
                if (touchFlags and FLAG_PRIMARY != 0 && event.inside(this) && !longPressFired) host.event(nodeId, Events.PRIMARY)
            }
            MotionEvent.ACTION_CANCEL -> {
                cancelLongPress()
                if (touchFlags and FLAG_POINTER != 0) host.event(nodeId, Events.POINTER_CANCELLED, x.toDouble(), y.toDouble(), time)
                if (touchFlags and FLAG_PRESSED != 0) host.event(nodeId, Events.PRESSED, 0.0)
            }
        }
        return true
    }

    override val accessibilityClicks get() = touchFlags and (FLAG_PRIMARY or FLAG_TAP) != 0
    override val accessibilityMenu get() = touchFlags and FLAG_SECONDARY != 0

    /** As a tap in the middle. */
    override fun accessibilityClick(): Boolean {
        val x = width / 2.0 / host.density
        val y = height / 2.0 / host.density
        val time = android.os.SystemClock.uptimeMillis() / 1000.0
        if (touchFlags and FLAG_PRIMARY != 0) host.event(nodeId, Events.PRIMARY)
        else if (touchFlags and FLAG_POINTER != 0) {
            if (touchFlags and FLAG_PRESSED != 0) host.event(nodeId, Events.PRESSED, 1.0)
            host.event(nodeId, Events.POINTER_BEGAN, x, y, time)
            host.event(nodeId, Events.POINTER_ENDED, x, y, time + 0.05)
            if (touchFlags and FLAG_PRESSED != 0) host.event(nodeId, Events.PRESSED, 0.0)
        } else return false
        return true
    }

    override fun accessibilityOpenMenu(): Boolean {
        if (touchFlags and FLAG_SECONDARY == 0) return false
        host.event(nodeId, Events.SECONDARY_CLICK, width / 2.0 / host.density, height / 2.0 / host.density)
        return true
    }

    /** Who answers a long press here: this view, or the closest one around it that does (a row, for its button). */
    private fun holder(flag: Int): EffectNode? =
        generateSequence(this as android.view.View?) { it.parent as? android.view.View }
            .filterIsInstance<EffectNode>().firstOrNull { it.touchFlags and flag != 0 }

    /** The touch was for a menu or a drag: letting go isn't a tap. */
    private fun endTouch(x: Float, y: Float, time: Double) {
        if (touchFlags and FLAG_POINTER != 0) host.event(nodeId, Events.POINTER_CANCELLED, x.toDouble(), y.toDouble(), time)
        if (touchFlags and FLAG_PRESSED != 0) host.event(nodeId, Events.PRESSED, 0.0)
    }

    /** Where `touched` (in this view, or itself) went down, in this view. */
    private fun point(touched: EffectNode): FloatArray {
        val here = IntArray(2)
        val there = IntArray(2)
        getLocationInWindow(here)
        touched.getLocationInWindow(there)
        return floatArrayOf(touched.downX + there[0] - here[0], touched.downY + there[1] - here[1])
    }

    private fun openMenu(touched: EffectNode) {
        val (x, y) = point(touched)
        host.event(nodeId, Events.SECONDARY_CLICK, (x / host.density).toDouble(), (y / host.density).toDouble())
    }

    /** Where the finger holds the view while it is dragged. */
    var dragPoint = floatArrayOf(0f, 0f)
        private set

    private fun startDrag(touched: EffectNode, closesMenu: Boolean = false) {
        dragPoint = point(touched)
        host.event(nodeId, Events.DRAG_STARTED, if (closesMenu) 1.0 else 0.0)
    }

    override fun cancelLongPress() {
        super.cancelLongPress()
        longPress?.let(::removeCallbacks)
        longPress = null
        heldMenu?.let(::removeCallbacks)
        heldMenu = null
    }

    override fun onFocusChanged(gainFocus: Boolean, direction: Int, previouslyFocusedRect: Rect?) {
        super.onFocusChanged(gainFocus, direction, previouslyFocusedRect)
        if (isFocusable) host.event(nodeId, Events.FOCUS_CHANGED, if (gainFocus) 1.0 else 0.0)
        if (!gainFocus) return
        // Return on a keyboard moves on from a text field to here: the on-screen one goes away with the field.
        if (host.isTyping) host.showTypingKeyboard() else host.hideKeyboard()
    }

    // The on-screen keyboard types into the focused view (AndroidKeyboard).
    override fun onCheckIsTextEditor() = isFocusable && host.isTyping

    override fun onCreateInputConnection(info: android.view.inputmethod.EditorInfo) =
        if (isFocusable) host.typingConnection(this, info) else null

    companion object {
        const val FLAG_PRIMARY = 1
        const val FLAG_POINTER = 2
        const val FLAG_PRESSED = 4
        const val FLAG_SECONDARY = 8
        const val FLAG_HOVER = 16
        const val FLAG_DRAG = 32
        const val FLAG_DROP = 64
        /** A pointer handler that answers a tap (not only drags). */
        const val FLAG_TAP = 128
        private const val HOLD_FOR_MENU = 300L

        /** Reads ByteWriter.effect. Values: opacity [o]; transform [dx, dy, sx, sy, deg, ax, ay];
         *  projection [9]; shadow [_, radius, dx, dy] + color in flags; focusable [wants, ring];
         *  color filter [20]; blend mode [index]. */
        fun readEffect(r: Reader, density: Float = 1f): Effect = when (val type = r.u8()) {
            1 -> Effect(type, floatArrayOf(r.f32()))
            2, 14 -> Effect(type, path = Paths.read(r, density))
            4 -> Effect(type, FloatArray(7) { r.f32() })
            5 -> Effect(type, FloatArray(9) { r.f32() })
            6 -> { val color = r.color(); Effect(type, floatArrayOf(0f, r.f32(), r.f32(), r.f32()), flags = color) }
            10 -> Effect(type, floatArrayOf(if (r.bool()) 1f else 0f, if (r.bool()) 1f else 0f))
            12 -> Effect(type, FloatArray(20) { r.f32() })
            13 -> Effect(type, floatArrayOf(r.u8().toFloat()))
            else -> Effect(type)
        }
    }
}

/** The part of a card's edge that a shadow draws at each end (in points): the largest corners and some. */
private const val CORNER = 64f
/** The most pixels of a shadow's bitmap along a side. */
private const val MAX_SHADOW = 4096

/**
 * A shadow's alpha without the rows and columns that repeat in its middle: a card's keeps its corners and edges (a few KB
 * instead of the card's size), and the middle is stretched back when drawn. `skippedColumns` and `skippedRows` were left out
 * of the alpha already, at `column` and `row`, and come back with it.
 */
private class StretchedAlpha(alpha: Bitmap, private val skippedColumns: Int, private val skippedRows: Int, column: Int, row: Int) {
    private val width = alpha.width
    private val height = alpha.height
    private val columns: IntRange
    private val rows: IntRange
    private val kept: Bitmap
    private val isWhole: Boolean

    init {
        val stride = alpha.rowBytes
        val bytes = ByteArray(stride * height)
        alpha.copyPixelsToBuffer(java.nio.ByteBuffer.wrap(bytes))
        fun row(y: Int) = java.nio.ByteBuffer.wrap(bytes, y * stride, width)
        rows = if (skippedRows > 0) run(row, height) { y -> row(y) == row(y - 1) } else longestRun(height) { y -> row(y) == row(y - 1) }
        // The rows of the run are the same: one of them is enough.
        val distinct = IntArray(height - (rows.last - rows.first)) { source(it, rows) * stride }
        val sameColumn = { x: Int -> distinct.all { bytes[it + x] == bytes[it + x - 1] } }
        columns = if (skippedColumns > 0) run(column, width, sameColumn) else longestRun(width, sameColumn)
        // One row and one column stand for each run.
        val keptWidth = width - (columns.last - columns.first)
        val keptHeight = height - (rows.last - rows.first)
        isWhole = skippedColumns == 0 && skippedRows == 0 && keptWidth.toLong() * keptHeight * 2 > width.toLong() * height
        if (isWhole) {
            kept = alpha
        } else {
            kept = Bitmap.createBitmap(keptWidth, keptHeight, Bitmap.Config.ALPHA_8)
            val small = ByteArray(kept.rowBytes * keptHeight)
            for (y in 0 until keptHeight) for (x in 0 until keptWidth) {
                small[y * kept.rowBytes + x] = bytes[source(y, rows) * stride + source(x, columns)]
            }
            kept.copyPixelsFromBuffer(java.nio.ByteBuffer.wrap(small))
            alpha.recycle()
        }
    }

    private fun source(index: Int, run: IntRange) = if (index <= run.first) index else index + run.last - run.first

    /** The lines around one that are equal to it. */
    private inline fun run(line: Int, count: Int, sameAsPrevious: (Int) -> Boolean): IntRange {
        var first = line
        var last = line
        while (first > 0 && sameAsPrevious(first)) first -= 1
        while (last + 1 < count && sameAsPrevious(last + 1)) last += 1
        return first..last
    }

    /** The longest range of lines each equal to the one before it (a single line when none is). */
    private inline fun longestRun(count: Int, sameAsPrevious: (Int) -> Boolean): IntRange {
        var best = 0..0
        var start = 0
        for (line in 1..count) {
            if (line < count && sameAsPrevious(line)) continue
            if (line - 1 - start > best.last - best.first) best = start..line - 1
            start = line
        }
        return best
    }

    fun draw(canvas: Canvas, left: Float, top: Float, paint: Paint) {
        if (isWhole) {
            canvas.drawBitmap(kept, left, top, paint)
            return
        }
        // From and to, before the run, the run, and after it.
        fun parts(run: IntRange, full: Int, skipped: Int) = listOf(
            (0 to run.first) to (0 to run.first),
            (run.first to run.first + 1) to (run.first to run.last + 1 + skipped),
            (run.first + 1 to full - (run.last - run.first)) to (run.last + 1 + skipped to full + skipped),
        ).filter { it.first.first < it.first.second }
        val from = Rect()
        val to = RectF()
        for ((fromY, toY) in parts(rows, height, skippedRows)) for ((fromX, toX) in parts(columns, width, skippedColumns)) {
            from.set(fromX.first, fromY.first, fromX.second, fromY.second)
            to.set(left + toX.first, top + toY.first, left + toX.second, top + toY.second)
            canvas.drawBitmap(kept, from, to, paint)
        }
    }
}
