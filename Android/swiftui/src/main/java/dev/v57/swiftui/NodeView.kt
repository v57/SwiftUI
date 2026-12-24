package dev.v57.swiftui

import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Outline
import android.graphics.Path
import android.graphics.RectF
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction
import kotlin.math.roundToInt

const val KIND_CONTAINER = 0
const val KIND_TEXT = 1
const val KIND_COLOR = 2
const val KIND_SHAPE = 3
const val KIND_IMAGE = 4
const val KIND_BUTTON = 5
const val KIND_TOGGLE = 6
const val KIND_TEXT_FIELD = 7
const val KIND_SLIDER = 8
const val KIND_SCROLL = 9
const val KIND_EFFECT = 10
const val KIND_DATE_PICKER = 11
const val KIND_COLOR_WELL = 12
const val KIND_DRAWING = 13
const val KIND_PLATFORM_VIEW = 14
const val KIND_MASK_SOURCE = 15

/** SwiftUI's accessibility modifiers on a view (AndroidBackend.updateAccessibility). */
class Access(
    val label: String?, val value: String?, val hint: String?, val traits: Int, val isHeading: Boolean, val children: Int,
    /** 0: not a switch, 1: off, 2: on. */
    val state: Int, val isDisabled: Boolean,
    val actions: List<Action>,
) {
    class Action(val kind: Int, val name: String?)

    fun has(kind: Int) = actions.any { it.kind == kind }

    /** The last one given wins, as in SwiftUI. */
    fun index(kind: Int): Int? = actions.indexOfLast { it.kind == kind }.takeIf { it >= 0 }

    companion object {
        // Kinds of action.
        const val CLICK = 1
        const val DISMISS = 2
        const val NAMED = 3
        const val MENU = 4
        const val MORE = 5
        const val LESS = 6
        // accessibilityElement(children:)
        const val IGNORE = 1
        const val CONTAIN = 2
        const val COMBINE = 3
        // AccessibilityTraits
        const val BUTTON = 1
        const val SELECTED = 1 shl 2
        const val IMAGE = 1 shl 5
        const val MODAL = 1 shl 14
    }
}

/**
 * A view for one SwiftUI platform render node. Frames come from SwiftUI's layout: a node is
 * measured and laid out to its frame directly (no Android layout pass is needed for frame
 * changes); `onMeasure`/`onLayout` only re-apply the stored frames when Android asks.
 */
abstract class NodeView(val host: HostView, val nodeId: Int, val kind: Int) : ViewGroup(host.context) {
    // Frame in the parent's coordinates (px).
    var frameLeft = 0; private set
    var frameTop = 0; private set
    var frameWidth = 0; private set
    var frameHeight = 0; private set

    init {
        clipChildren = false
        clipToPadding = false
        setWillNotDraw(true)
        isMotionEventSplittingEnabled = false
        // Android tints a whole focused view gray; SwiftUI shows focus itself.
        defaultFocusHighlightEnabled = false
    }

    fun setFrame(x: Float, y: Float, w: Float, h: Float) {
        val d = host.density
        val left = (x * d).roundToInt()
        val top = (y * d).roundToInt()
        setFramePx(left, top, ((x + w) * d).roundToInt() - left, ((y + h) * d).roundToInt() - top)
    }

    fun setFramePx(left: Int, top: Int, width: Int, height: Int) {
        val sizeChanged = width != frameWidth || height != frameHeight
        frameLeft = left; frameTop = top; frameWidth = width; frameHeight = height
        if (sizeChanged) {
            measureToFrame()
            frameSizeChanged()
        }
        layoutToFrame()
        if (sizeChanged) updateTransform()
    }

    fun measureToFrame() {
        measure(MeasureSpec.makeMeasureSpec(frameWidth, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(frameHeight, MeasureSpec.EXACTLY))
    }

    fun layoutToFrame() = layout(frameLeft, frameTop, frameLeft + frameWidth, frameTop + frameHeight)

    /** The frame's size changed (before layout). */
    open fun frameSizeChanged() {}

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        setMeasuredDimension(frameWidth, frameHeight)
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child is NodeView) child.measureToFrame()
            else child.measure(MeasureSpec.makeMeasureSpec(frameWidth, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(frameHeight, MeasureSpec.EXACTLY))
        }
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child is NodeView) child.layoutToFrame() else child.layout(0, 0, r - l, b - t)
        }
    }

    // MARK: Children

    /** The view node children are added to (scroll views: themselves; the content scrolls). */
    open val childContainer: ViewGroup get() = this

    open fun setChildren(children: List<NodeView>) {
        val container = childContainer
        val wanted = HashSet<View>(children)
        for (i in container.childCount - 1 downTo 0) {
            val child = container.getChildAt(i)
            if (child is NodeView && child !in wanted) container.removeViewInLayout(child)
        }
        var index = firstNodeChildIndex()
        for (child in children) {
            if (container.getChildAt(index) !== child) {
                (child.parent as? ViewGroup)?.removeViewInLayout(child)
                (container as NodeView).addNodeChild(child, index)
            }
            index++
        }
        container.invalidate()
    }

    /** Index where node children start (after a node's own native views). */
    open fun firstNodeChildIndex() = 0

    fun addNodeChild(child: NodeView, index: Int) {
        addViewInLayout(child, index, child.layoutParams ?: generateDefaultLayoutParams(), true)
        child.layoutToFrame()
    }

    fun removeChild(child: NodeView) = childContainer.removeViewInLayout(child)

    abstract fun applyContent(r: Reader)

    /** Extra description for tree dumps. */
    open fun describe(): String = ""

    open fun destroyed() {}

    // MARK: Presentation and transforms

    private var presentation = Presentation.IDENTITY
    /** The node's own opacity (opacity effect / disabled controls). */
    var baseAlpha = 1f
        set(value) { field = value; updateAlpha() }

    /** Effect transform: offset/scale/rotation about an anchor, or a projection (3x3, row major). */
    var effectTransform: FloatArray? = null
        set(value) { field = value; updateTransform() }
    var effectProjection: FloatArray? = null
        set(value) { field = value; updateTransform() }

    fun setPresentation(p: Presentation) {
        presentation = p
        updateAlpha()
        updateTransform()
    }

    private fun updateAlpha() {
        alpha = baseAlpha * presentation.opacity
    }

    private val matrix = Matrix()

    fun updateTransform() {
        val d = host.density
        val w = frameWidth.toFloat(); val h = frameHeight.toFloat()
        val effect = effectTransform
        val projection = effectProjection
        val p = presentation
        val hasPresentation = !p.isIdentity
        if (projection == null && (effect == null || !hasPresentation)) {
            // One anchored transform: plain view properties.
            if (android.os.Build.VERSION.SDK_INT >= 29) animationMatrix = null
            val offsetX: Float; val offsetY: Float; val sx: Float; val sy: Float; val rotation: Float; val ax: Float; val ay: Float
            if (effect != null) {
                offsetX = effect[0]; offsetY = effect[1]; sx = effect[2]; sy = effect[3]; rotation = effect[4]; ax = effect[5]; ay = effect[6]
            } else {
                offsetX = p.offsetX; offsetY = p.offsetY; sx = p.scaleX; sy = p.scaleY; rotation = p.rotation; ax = p.anchorX; ay = p.anchorY
            }
            pivotX = ax * w; pivotY = ay * h
            scaleX = sx; scaleY = sy
            this.rotation = rotation
            translationX = offsetX * d; translationY = offsetY * d
            return
        }
        // Composite: effect (projection or anchored), then the presentation, as a matrix.
        pivotX = 0f; pivotY = 0f; scaleX = 1f; scaleY = 1f; rotation = 0f; translationX = 0f; translationY = 0f
        matrix.reset()
        if (projection != null) {
            val m = projection
            matrix.setValues(floatArrayOf(m[0], m[3], m[6] * d, m[1], m[4], m[7] * d, m[2] / d, m[5] / d, m[8]))
        } else if (effect != null) {
            anchored(matrix, effect[0] * d, effect[1] * d, effect[2], effect[3], effect[4], effect[5] * w, effect[6] * h)
        }
        if (hasPresentation) {
            val pm = Matrix()
            anchored(pm, p.offsetX * d, p.offsetY * d, p.scaleX, p.scaleY, p.rotation, p.anchorX * w, p.anchorY * h)
            matrix.postConcat(pm)
        }
        if (android.os.Build.VERSION.SDK_INT >= 29) animationMatrix = Matrix(matrix)
        invalidate()
    }

    private fun anchored(m: Matrix, tx: Float, ty: Float, sx: Float, sy: Float, degrees: Float, ax: Float, ay: Float) {
        m.setTranslate(-ax, -ay)
        m.postScale(sx, sy)
        m.postRotate(degrees)
        m.postTranslate(ax + tx, ay + ty)
    }

    // MARK: Accessibility

    /** What the app says about the view for screen readers; null while it says nothing. */
    private var access: Access? = null

    /** The view answers taps by itself (a button, a tap gesture), and long presses with a menu. */
    protected open val accessibilityClicks get() = false
    protected open val accessibilityMenu get() = false

    /** Android's own control inside, which screen readers stop at: it takes the name. */
    protected open val accessibilityWidget: View? get() = null

    /** What the view itself shows as words. */
    protected open val accessibilityWords: CharSequence? get() = null

    /** For the dump: how the view stands for screen readers, where it isn't as any other. */
    fun describeAccess(): String {
        val access = access
        return (if (alpha == 0f && this !is EffectNode) " alpha:0" else "") +
            (if (importantForAccessibility == IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS) " hidden" else "") +
            (if (access == null) "" else " access:${listOf("", "ignore", "contain", "combine").getOrNull(access.children)}/${access.traits}" + (access.label?.let { " '$it'" } ?: ""))
    }

    /** What a screen reader calls the view: the app's name for it, else its words; a value goes after what it is of. */
    private fun accessibilityName(): CharSequence? {
        val name = access?.label ?: accessibilityWords ?: if (!access?.value.isNullOrEmpty() && accessibilityWidget == null) childrenWords() else null
        val value = access?.value?.ifEmpty { null } ?: return name
        return if (name.isNullOrEmpty()) value else "$name, $value"
    }

    /** A button speaks for what it shows: nothing in it is found separately, unless it takes taps of its own. */
    private fun speaksForChildren(): Boolean = when (access?.children) {
        Access.IGNORE, Access.COMBINE -> true
        Access.CONTAIN -> false
        else -> takesClicks && !hasOtherControls(this)
    }

    /** What takes taps inside a combined element: it does what the first does, the others are its actions, as on iOS. */
    private fun combinedControls(): List<NodeView> {
        if (access?.children != Access.COMBINE) return emptyList()
        val controls = ArrayList<NodeView>()
        fun visit(view: ViewGroup) {
            for (index in 0 until view.childCount) {
                val child = view.getChildAt(index) as? NodeView ?: continue
                if (child.importantForAccessibility == IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS || child.alpha == 0f) continue
                if (child.takesClicks || child.accessibilityWidget != null) {
                    // One as large as this is this.
                    if (!takesClicks || child.frameWidth != frameWidth || child.frameHeight != frameHeight) controls += child
                } else visit(child)
            }
        }
        visit(this)
        return controls
    }

    /** Whose menu a long press here opens: its own or the row's around it, which leaves it to the button inside. */
    private fun menuOwner(): NodeView? = innerMenu() ?: when {
        takesClicks || accessibilityMenu && !contains(this) { it.takesClicks } ->
            generateSequence(this as View?) { it.parent as? View }.firstOrNull { it is NodeView && it.accessibilityMenu } as NodeView?
        else -> null
    }

    /** The menu of a combined element, applied inside it: the first as large as this (a table's row). */
    private fun innerMenu(): NodeView? {
        if (access?.children != Access.COMBINE) return null
        var view = this
        while (true) {
            view = (if (view.childCount == 1) view.getChildAt(0) as? NodeView else null) ?: return null
            if (view.frameWidth != frameWidth || view.frameHeight != frameHeight) return null
            if (view.accessibilityMenu) return view
        }
    }

    private fun contains(view: ViewGroup, matches: (NodeView) -> Boolean): Boolean = (0 until view.childCount).any {
        val child = view.getChildAt(it)
        child is NodeView && (matches(child) || contains(child, matches))
    }

    private val takesClicks get() = accessibilityClicks || access?.has(Access.CLICK) == true

    /** A tap target as large as the button around it is the button itself. */
    private fun hasOtherControls(view: ViewGroup): Boolean {
        for (index in 0 until view.childCount) {
            val child = view.getChildAt(index)
            if (child !is NodeView || isOtherControl(child) || hasOtherControls(child)) return true
        }
        return false
    }

    private fun isOtherControl(child: NodeView) =
        child.accessibilityWidget != null || child.kind == KIND_TEXT_FIELD || child.kind == KIND_SCROLL ||
            child.takesClicks && (child.frameWidth != frameWidth || child.frameHeight != frameHeight)

    /** The words shown inside, but for other controls'. */
    private fun childrenWords(): String {
        val words = ArrayList<CharSequence>()
        fun visit(view: ViewGroup) {
            for (index in 0 until view.childCount) {
                val child = view.getChildAt(index) as? NodeView ?: continue
                if (child.importantForAccessibility == IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS || child.alpha == 0f || isOtherControl(child)) continue
                val name = child.accessibilityName()
                if (!name.isNullOrBlank()) words += name else visit(child)
            }
        }
        visit(this)
        return words.joinToString(", ")
    }

    /** Does what a tap does; false when nothing here takes one. */
    protected open fun accessibilityClick() = false
    protected open fun accessibilityOpenMenu() = false

    open fun applyAccessibility(hidden: Boolean, access: Access, identifier: String?) {
        this.access = access
        importantForAccessibility = when {
            hidden -> IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            access.children == Access.IGNORE || access.children == Access.COMBINE || isAccessibilityModal -> IMPORTANT_FOR_ACCESSIBILITY_YES
            else -> IMPORTANT_FOR_ACCESSIBILITY_AUTO
        }
        accessibilityWidget?.contentDescription = accessibilityName()
        isScreenReaderFocusable = access.children == Access.COMBINE || access.children == Access.IGNORE
        isAccessibilityHeading = access.isHeading
        if (identifier != null) tag = identifier
        if (isAttachedToWindow) sendAccessibilityEvent(android.view.accessibility.AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
    }

    override fun addChildrenForAccessibility(outChildren: ArrayList<View>) {
        if (importantForAccessibility == IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS || speaksForChildren()) return
        super.addChildrenForAccessibility(outChildren)
        leaveOutHidden(outChildren)
    }

    private val isAccessibilityModal get() = (access?.traits ?: 0) and Access.MODAL != 0

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        val access = access
        val traits = access?.traits ?: 0
        var name = accessibilityName()
        // As one element, in the words of what's inside; a control without any answers to its hint.
        if (name.isNullOrEmpty() && access?.children != Access.IGNORE && (takesClicks || speaksForChildren())) name = childrenWords().ifEmpty { access?.hint }
        info.contentDescription = name
        val controls = combinedControls()
        val main = if (takesClicks) null else controls.firstOrNull()
        if (main != null && main.access?.isDisabled != true) {
            info.isClickable = true
            info.addAction(AccessibilityAction.ACTION_CLICK)
        }
        if (main != null && access?.state == 0) main.addState(info)
        for ((index, control) in (if (main != null) controls.drop(1) else controls).withIndex()) {
            if (index < 16) info.addAction(AccessibilityAction(actionIDs[16 + index], control.spokenName().ifEmpty { "Action" }))
        }
        // One button off among several doesn't switch the others off.
        if (access?.isDisabled == true || main?.access?.isDisabled == true && controls.size == 1) info.isEnabled = false
        else if (takesClicks) {
            info.isClickable = true
            info.addAction(AccessibilityAction.ACTION_CLICK)
        }
        if (menuOwner() != null || access?.has(Access.MENU) == true) {
            info.isLongClickable = true
            info.addAction(AccessibilityAction(AccessibilityNodeInfo.ACTION_LONG_CLICK, "Show Menu"))
        }
        if (kind == KIND_BUTTON || traits and Access.BUTTON != 0 || takesClicks && speaksForChildren()) info.className = "android.widget.Button"
        else if (traits and Access.IMAGE != 0) info.className = "android.widget.ImageView"
        if (access == null) return
        addState(info)
        if (traits and Access.SELECTED != 0) info.isSelected = true
        if (!access.hint.isNullOrEmpty() && access.hint != name) info.tooltipText = access.hint
        if (access.has(Access.DISMISS)) { info.isDismissable = true; info.addAction(AccessibilityAction.ACTION_DISMISS) }
        if (access.has(Access.MORE) || access.has(Access.LESS)) {
            // What TalkBack turns up and down.
            info.className = "android.widget.SeekBar"
            if (access.has(Access.MORE)) info.addAction(AccessibilityAction.ACTION_SCROLL_FORWARD)
            if (access.has(Access.LESS)) info.addAction(AccessibilityAction.ACTION_SCROLL_BACKWARD)
        }
        access.actions.forEachIndexed { index, action ->
            if (action.kind == Access.NAMED && index < 16) info.addAction(AccessibilityAction(actionIDs[index], action.name.orEmpty()))
        }
    }

    /** A switch says whether it is on. */
    private fun addState(info: AccessibilityNodeInfo) {
        val state = access?.state ?: 0
        val widget = accessibilityWidget as? android.widget.Checkable
        if (state == 0 && widget == null) return
        info.className = "android.widget.Switch"
        info.isCheckable = true
        @Suppress("DEPRECATION")
        info.isChecked = widget?.isChecked ?: (state == 2)
    }

    private fun spokenName(): String = accessibilityName()?.toString()?.ifEmpty { null } ?: childrenWords().ifEmpty { access?.hint.orEmpty() }

    override fun performAccessibilityAction(action: Int, arguments: android.os.Bundle?): Boolean {
        val controls = combinedControls()
        if (controls.isNotEmpty()) {
            val main = if (takesClicks) null else controls.first()
            val others = if (main != null) controls.drop(1) else controls
            val chosen = if (action == AccessibilityNodeInfo.ACTION_CLICK) main
                else actionIDs.indexOf(action).takeIf { it >= 16 }?.let { others.getOrNull(it - 16) }
            if (chosen != null) return (chosen.accessibilityWidget ?: chosen).performAccessibilityAction(AccessibilityNodeInfo.ACTION_CLICK, null)
        }
        val index = when (action) {
            AccessibilityNodeInfo.ACTION_CLICK -> access?.index(Access.CLICK) ?: if (accessibilityClick()) return true else -1
            AccessibilityNodeInfo.ACTION_LONG_CLICK -> access?.index(Access.MENU) ?: if (menuOwner()?.accessibilityOpenMenu() == true) return true else -1
            AccessibilityNodeInfo.ACTION_DISMISS -> access?.index(Access.DISMISS) ?: -1
            AccessibilityNodeInfo.ACTION_SCROLL_FORWARD -> access?.index(Access.MORE) ?: -1
            AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD -> access?.index(Access.LESS) ?: -1
            else -> actionIDs.indexOf(action).takeIf { it < (access?.actions?.size ?: 0) } ?: -1
        }
        if (index < 0) return super.performAccessibilityAction(action, arguments)
        host.event(nodeId, Events.ACCESSIBILITY_ACTION, index.toDouble())
        return true
    }

    companion object {
        /** What a screen reader finds: not what is hidden from it, nor what lies under a sheet or a menu. */
        fun leaveOutHidden(children: ArrayList<View>) {
            children.removeAll { it is NodeView && it.importantForAccessibility == IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS }
            // The topmost, by how they are drawn: Android has put them in reading order. An empty one hides nothing.
            val modals = children.filter { it is NodeView && it.isAccessibilityModal && it.width > 0 && it.height > 0 }
            val modal = modals.reduceOrNull { top, other -> if (isUnder(top, other)) other else top } ?: return
            // One modifier over several views makes each of them modal.
            children.removeAll { it !== modal && isUnder(it, modal) && !(it in modals && it.parent === modal.parent) }
        }

        private fun isUnder(view: View, other: View): Boolean {
            val path = generateSequence(view) { it.parent as? View }.toList().asReversed()
            val otherPath = generateSequence(other) { it.parent as? View }.toList().asReversed()
            val split = path.zip(otherPath).indexOfFirst { (a, b) -> a !== b }
            if (split < 1) return false
            val parent = path[split - 1] as ViewGroup
            return parent.indexOfChild(path[split]) < parent.indexOfChild(otherPath[split])
        }

        /** The app's own actions go by resource ids: these are as good as any and always there. */
        private val actionIDs = IntArray(32) { 0x7f7f0000 + it }

        fun make(host: HostView, id: Int, kind: Int): NodeView = when (kind) {
            KIND_TEXT -> TextNode(host, id)
            KIND_COLOR -> ColorNode(host, id)
            KIND_SHAPE -> ShapeNode(host, id)
            KIND_IMAGE -> ImageNode(host, id)
            KIND_BUTTON -> ButtonNode(host, id)
            KIND_TOGGLE -> ToggleNode(host, id)
            KIND_TEXT_FIELD -> TextFieldNode(host, id)
            KIND_SLIDER -> SliderNode(host, id)
            KIND_SCROLL -> ScrollNode(host, id)
            KIND_EFFECT -> EffectNode(host, id)
            KIND_DATE_PICKER -> DatePickerNode(host, id)
            KIND_COLOR_WELL -> ColorWellNode(host, id)
            KIND_DRAWING -> CanvasNode(host, id)
            KIND_MASK_SOURCE -> MaskSourceNode(host, id)
            KIND_PLATFORM_VIEW -> PlatformViewNode(host, id)
            else -> ContainerNode(host, id)
        }

        /** Consumes a content payload for a view that no longer exists. */
        fun skipContent(host: HostView, kind: Int, r: Reader) = make(host, -1, kind).applyContent(r)
    }
}

/** Layout-only container (the root, groups). */
open class ContainerNode(host: HostView, id: Int) : NodeView(host, id, KIND_CONTAINER) {
    override fun applyContent(r: Reader) { r.u8() }
}

/**
 * `.mask { }` content: drawn only into its container's mask, which the container decides (EffectNode.drawChild). Android
 * records a changed child again without its parent, so what this node records can't depend on who asked.
 */
class MaskSourceNode(host: HostView, id: Int) : NodeView(host, id, KIND_MASK_SOURCE) {
    override fun applyContent(r: Reader) { EffectNode.readEffect(r); r.u8() }
}

class ColorNode(host: HostView, id: Int) : NodeView(host, id, KIND_COLOR) {
    private var color = 0
    private val paint = android.graphics.Paint()
    init { setWillNotDraw(false) }

    override fun applyContent(r: Reader) {
        val updated = r.color()
        if (updated != color) {
            color = updated
            invalidate()
        }
    }

    // drawColor would fill the whole clip (parents don't clip their children).
    override fun onDraw(canvas: Canvas) {
        paint.color = color
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), paint)
    }
}

/** Paths (ByteWriter.path), in dp; scaled to px when built. */
object Paths {
    fun read(r: Reader, density: Float, into: Path = Path()): Path {
        into.reset()
        val count = r.i32()
        repeat(count) {
            when (r.u8()) {
                0 -> into.moveTo(r.f32() * density, r.f32() * density)
                1 -> into.lineTo(r.f32() * density, r.f32() * density)
                2 -> { val cx = r.f32(); val cy = r.f32(); val x = r.f32(); val y = r.f32(); into.quadTo(cx * density, cy * density, x * density, y * density) }
                3 -> {
                    val c1x = r.f32(); val c1y = r.f32(); val c2x = r.f32(); val c2y = r.f32(); val x = r.f32(); val y = r.f32()
                    into.cubicTo(c1x * density, c1y * density, c2x * density, c2y * density, x * density, y * density)
                }
                else -> into.close()
            }
        }
        return into
    }

    /** Boolean operation of two encoded paths (dp), for Swift's `Path.union` & co. */
    @JvmStatic
    fun op(buffer: java.nio.ByteBuffer, operation: Int, evenOdd: Boolean): ByteArray {
        buffer.order(java.nio.ByteOrder.LITTLE_ENDIAN)
        val r = Reader(buffer)
        val a = read(r, 1f)
        val b = read(r, 1f)
        if (evenOdd) { a.fillType = Path.FillType.EVEN_ODD; b.fillType = Path.FillType.EVEN_ODD }
        val op = when (operation) {
            1, 4 -> Path.Op.INTERSECT
            2, 5 -> Path.Op.DIFFERENCE
            3 -> Path.Op.XOR
            else -> Path.Op.UNION
        }
        val result = Path()
        result.op(a, b, op)
        return encode(result)
    }

    /** Encodes a path like Swift's ByteWriter.path (dp). */
    fun encode(path: Path): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val buffer = java.nio.ByteBuffer.allocate(4 + 25).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        val elements = ArrayList<Pair<Int, FloatArray>>()
        if (android.os.Build.VERSION.SDK_INT >= 34) {
            val iterator = path.pathIterator
            val points = FloatArray(8)
            while (iterator.hasNext()) {
                when (iterator.next(points, 0)) {
                    android.graphics.PathIterator.VERB_MOVE -> elements += 0 to floatArrayOf(points[0], points[1])
                    android.graphics.PathIterator.VERB_LINE -> elements += 1 to floatArrayOf(points[2], points[3])
                    android.graphics.PathIterator.VERB_QUAD -> elements += 2 to floatArrayOf(points[2], points[3], points[4], points[5])
                    android.graphics.PathIterator.VERB_CUBIC -> elements += 3 to floatArrayOf(points[2], points[3], points[4], points[5], points[6], points[7])
                    android.graphics.PathIterator.VERB_CLOSE -> elements += 4 to floatArrayOf()
                    android.graphics.PathIterator.VERB_CONIC -> elements += 2 to floatArrayOf(points[2], points[3], points[4], points[5])
                    else -> {}
                }
            }
        } else {
            // Before API 34: a polyline approximation (one contour per jump).
            val approx = path.approximate(0.25f)
            var i = 0
            var lastFraction = -1f
            while (i < approx.size) {
                val fraction = approx[i]; val x = approx[i + 1]; val y = approx[i + 2]
                elements += (if (fraction == lastFraction || elements.isEmpty()) 0 else 1) to floatArrayOf(x, y)
                lastFraction = fraction
                i += 3
            }
        }
        buffer.putInt(elements.size)
        out.write(buffer.array(), 0, 4)
        for ((verb, values) in elements) {
            buffer.clear()
            buffer.put(verb.toByte())
            for (v in values) buffer.putFloat(v)
            out.write(buffer.array(), 0, buffer.position())
        }
        return out.toByteArray()
    }

    /** A rounded-rect clip (the common case) can use the view outline: fast and antialiased. */
    fun roundedRect(path: Path): Pair<RectF, Float>? {
        val rect = RectF()
        if (path.isRect(rect)) return rect to 0f
        return null
    }
}

/** Outline clipping for rectangular clips. */
class RectOutline(private val rect: RectF, private val radius: Float) : ViewOutlineProvider() {
    override fun getOutline(view: View, outline: Outline) {
        outline.setRoundRect(rect.left.toInt(), rect.top.toInt(), rect.right.toInt(), rect.bottom.toInt(), radius)
    }
}

/** An embedded native view ([NativeViews]) at the node's size. */
class PlatformViewNode(host: HostView, id: Int) : NodeView(host, id, KIND_PLATFORM_VIEW) {
    override fun applyContent(r: Reader) {
        val view = NativeViews[r.i32()]
        if (view != null && view.parent === this) return
        removeAllViews()
        if (view == null) return
        (view.parent as? ViewGroup)?.removeView(view)
        (view.context as? android.content.MutableContextWrapper)?.baseContext = context
        addView(view)
        // Android's next layout pass may never come: the frame is known already.
        view.measure(MeasureSpec.makeMeasureSpec(frameWidth, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(frameHeight, MeasureSpec.EXACTLY))
        view.layout(0, 0, frameWidth, frameHeight)
    }

    // Nodes don't clip their children, and a web view paints all it may.
    override fun dispatchDraw(canvas: Canvas) {
        val state = canvas.save()
        canvas.clipRect(0, 0, width, height)
        super.dispatchDraw(canvas)
        canvas.restoreToCount(state)
    }
}

/** Touch helpers. */
fun MotionEvent.inside(view: View) = x >= 0 && y >= 0 && x < view.width && y < view.height
