package dev.v57.swiftui

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Rect
import android.net.Uri
import android.text.InputType
import android.util.SparseArray
import android.view.Choreographer
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.roundToInt

/**
 * Hosts one SwiftUI view graph. The Swift renderer sends batches of commands ([apply]); views
 * are positioned absolutely from SwiftUI's layout (1pt = 1dp), never by Android layout passes.
 */
class HostView(context: Context, scene: Int = -1) : ViewGroup(context), Choreographer.FrameCallback {
    val density = resources.displayMetrics.density
    /** The root of the render tree (id 0), placed inside the system bar insets. */
    val root = ContainerNode(this, 0)
    private val views = SparseArray<NodeView>()
    var host: Long = 0
        private set
    private var insets = IntArray(4) // left, top, right, bottom (px)
    private var frameRequested = false

    // Above `init`, whose `createHost` and `setEnvironment` already send updates.
    /**
     * Events the views sent while an update was being applied, for after it: removing a view that is being touched (or
     * focused) cancels its touch, and Swift, called back in the middle of its own update, sent the same update again,
     * without end.
     */
    private val eventsWhileApplying = ArrayDeque<() -> Unit>()
    private var applying = false
    /** The on-screen keyboard types into this view, as key presses (AndroidKeyboard). */
    private var typing = false

    val fileDialogs = (context as? Activity)?.let { activity ->
        FileDialogs(activity) { id, paths ->
            if (host != 0L) Native.event(host, -1, Events.FILE_DIALOG, 0.0, 0.0, 0.0, (listOf(id) + paths.orEmpty()).joinToString("\n"))
        }
    }

    init {
        KeepAwake.add(this)
        Fonts.context = context.applicationContext
        TextMeasure.density = density
        views.put(0, root)
        addView(root)
        clipChildren = false
        isMotionEventSplittingEnabled = false
        // The window's focus while no field has it: a field that goes away would pass it to the next one, and a
        // hardware keyboard's keys need a view to arrive at.
        isFocusable = true
        isFocusableInTouchMode = true
        descendantFocusability = FOCUS_BEFORE_DESCENDANTS
        defaultFocusHighlightEnabled = false
        host = Native.createHost(this, density, scene)
        Native.setEnvironment(host, EnvironmentKeys.COLOR_SCHEME, if (isNight(resources.configuration)) 1 else 0)
        Native.setEnvironment(host, EnvironmentKeys.FONT_SCALE, fontScale(resources.configuration))
        setOnApplyWindowInsetsListener { _, windowInsets ->
            val types = WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime()
            val i = windowInsets.getInsets(types)
            val updated = intArrayOf(i.left, i.top, i.right, i.bottom)
            if (!updated.contentEquals(insets)) {
                val shrinks = updated[3] > insets[3]
                insets = updated
                updateRootFrame()
                if (shrinks) revealField()
            }
            SurfaceSession.keyboardChanged(windowInsets.isVisible(WindowInsets.Type.ime()))
            DeviceState.keyboardChanged(windowInsets.isVisible(WindowInsets.Type.ime()))
            WindowInsets.CONSUMED
        }
    }

    private fun isNight(configuration: Configuration) =
        (configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES

    /** The system's font size in thousandths; SWIFTUI_FONT_SCALE tries another one out. */
    private fun fontScale(configuration: Configuration) =
        ((android.system.Os.getenv("SWIFTUI_FONT_SCALE")?.toFloatOrNull() ?: configuration.fontScale) * 1000).roundToInt()

    fun configurationChanged(configuration: Configuration) {
        updateWindowBackground(configuration)
        if (host != 0L) {
            Native.setEnvironment(host, EnvironmentKeys.COLOR_SCHEME, if (isNight(configuration)) 1 else 0)
            Native.setEnvironment(host, EnvironmentKeys.FONT_SCALE, fontScale(configuration))
        }
    }

    /** The activity became active, inactive or went to the background (SwiftUI's scene phase). */
    fun phaseChanged(phase: Int) {
        if (host != 0L) Native.setEnvironment(host, EnvironmentKeys.SCENE_PHASE, phase)
    }

    fun destroy() {
        if (host != 0L) Native.destroyHost(host)
        host = 0
        Choreographer.getInstance().removeFrameCallback(this)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), MeasureSpec.getSize(heightMeasureSpec))
        root.measureToFrame()
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        if (changed) updateRootFrame()
        root.layoutToFrame()
    }

    /** The field that opened the keyboard may be under it, or under what moved up with it: once that's laid out. */
    private fun revealField() = postDelayed({
        (findFocus() as? EditText)?.let { it.requestRectangleOnScreen(Rect(0, 0, it.width, it.height)) }
    }, 100)

    private fun updateRootFrame() {
        if (width == 0 || height == 0 || host == 0L) return
        val w = width - insets[0] - insets[2]
        val h = height - insets[1] - insets[3]
        root.setFramePx(insets[0], insets[1], w, h)
        Native.setSize(host, w / density, h / density)
    }

    // MARK: Commands

    private fun sendDelayedEvents() {
        while (!applying) (eventsWhileApplying.removeFirstOrNull() ?: return)()
    }

    fun apply(buffer: ByteBuffer) {
        applying = true
        try {
            applyCommands(buffer)
        } finally {
            applying = false
            if (eventsWhileApplying.isNotEmpty()) post { sendDelayedEvents() }
        }
    }

    private fun applyCommands(buffer: ByteBuffer) {
        buffer.order(ByteOrder.LITTLE_ENDIAN)
        val r = Reader(buffer)
        while (buffer.hasRemaining()) {
            when (val op = r.u8()) {
                OP_CREATE -> {
                    val id = r.i32()
                    val kind = r.u8()
                    views.put(id, NodeView.make(this, id, kind))
                }
                OP_DESTROY -> {
                    val id = r.i32()
                    val view = views[id] ?: continue
                    views.remove(id)
                    (view.parent as? NodeView)?.removeChild(view)
                    view.destroyed()
                }
                OP_FRAME -> {
                    val id = r.i32()
                    val x = r.f32(); val y = r.f32(); val w = r.f32(); val h = r.f32()
                    views[id]?.setFrame(x, y, w, h)
                }
                OP_CHILDREN -> {
                    val id = r.i32()
                    val count = r.i32()
                    val children = ArrayList<NodeView>(count)
                    repeat(count) { views[r.i32()]?.let(children::add) }
                    views[id]?.setChildren(children)
                }
                OP_CONTENT -> {
                    val id = r.i32()
                    val kind = r.u8()
                    val view = views[id]
                    if (view != null && view.kind == kind) view.applyContent(r) else NodeView.skipContent(this, kind, r)
                }
                OP_PRESENTATION -> {
                    val id = r.i32()
                    val p = Presentation(r.f32(), r.f32(), r.f32(), r.f32(), r.f32(), r.f32(), r.f32(), r.f32())
                    views[id]?.setPresentation(p)
                }
                OP_ACCESSIBILITY -> {
                    val id = r.i32()
                    val hidden = r.bool()
                    val label = r.string(); val value = r.string(); val hint = r.string(); val identifier = r.string()
                    val access = Access(label, value, hint, r.i32(), r.bool(), r.u8(), r.u8(), r.bool(), List(r.i32()) { Access.Action(r.u8(), r.string()) })
                    views[id]?.applyAccessibility(hidden, access, identifier)
                }
                else -> error("Unknown render command $op")
            }
        }
    }

    // MARK: Frames

    fun requestFrame() {
        if (frameRequested) return
        frameRequested = true
        Choreographer.getInstance().postFrameCallback(this)
    }

    override fun doFrame(frameTimeNanos: Long) {
        frameRequested = false
        if (host != 0L) Native.frame(host, frameTimeNanos)
    }

    // MARK: Keys

    /** A field with the keyboard went away. */
    override fun onFocusChanged(gainFocus: Boolean, direction: Int, previouslyFocusedRect: Rect?) {
        super.onFocusChanged(gainFocus, direction, previouslyFocusedRect)
        if (!gainFocus) return
        if (typing) showTypingKeyboard() else hideKeyboard()
    }

    private val inputMethods get() = context.getSystemService(InputMethodManager::class.java)

    private fun setTyping(on: Boolean) {
        val changed = typing != on
        typing = on
        val focus = findFocus()
        if (on) {
            if (focus == null || focus is EditText) requestFocus()
            showTypingKeyboard()
        } else if (changed && focus !is EditText) {
            // Also with nothing focused: what had the keyboard may have gone, or been disabled, along with it.
            inputMethods.hideSoftInputFromWindow(windowToken, 0)
            focus?.let(inputMethods::restartInput)
        }
    }

    /**
     * For the focused view: this one, or the `focusable` view that reads the keys. Posted: a view that just took the
     * focus isn't served by the input method yet.
     */
    fun showTypingKeyboard() = post {
        val focus = findFocus()
        if (!typing || focus == null || focus is EditText) return@post
        // It got the focus before it took text.
        if (!inputMethods.isAcceptingText) inputMethods.restartInput(focus)
        inputMethods.showSoftInput(focus, 0)
    }

    fun hideKeyboard() { inputMethods.hideSoftInputFromWindow(windowToken, 0) }

    val isTyping get() = typing

    override fun onCheckIsTextEditor() = typing

    override fun onCreateInputConnection(info: EditorInfo): InputConnection? = typingConnection(this, info)

    fun typingConnection(view: View, info: EditorInfo): InputConnection? {
        if (!typing) return null
        // No type: keyboards send plain keys, with no suggestions or corrections.
        info.inputType = InputType.TYPE_NULL
        info.imeOptions = EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_ACTION_NONE or
            EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        return TypingConnection(view)
    }

    /** Text from the on-screen keyboard as key presses; keys it sends as such come through [dispatchKeyEvent]. */
    private inner class TypingConnection(view: View) : BaseInputConnection(view, false) {
        /** Letters a keyboard is still composing (some do even without a text type), typed once it's done. */
        private var composing = ""

        override fun commitText(text: CharSequence, newCursorPosition: Int): Boolean {
            composing = ""
            type(text.toString())
            return true
        }

        override fun setComposingText(text: CharSequence, newCursorPosition: Int): Boolean {
            composing = text.toString()
            return true
        }

        override fun finishComposingText(): Boolean {
            val text = composing
            composing = ""
            type(text)
            return true
        }

        override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
            repeat(beforeLength) { press(-3, "\b") }
            repeat(afterLength) { press(-4, "\u007F") }
            return true
        }

        private fun type(text: String) {
            text.codePoints().forEach { point ->
                when (point) {
                    '\n'.code, '\r'.code -> press(-1, "\r")
                    '\t'.code -> press(-5, "\t")
                    ' '.code -> press(-6, " ")
                    else -> press(Character.toLowerCase(point), String(Character.toChars(point)))
                }
            }
        }

        private fun press(code: Int, characters: String) {
            for (phase in intArrayOf(0, 2)) if (host != 0L) Native.key(host, code, characters, 0, phase)
        }
    }

    /** Keys go to SwiftUI (`onKeyPress`, shortcuts) before the focused view; plain typing goes to the field alone. */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        // A surface with raw input takes every key, shortcuts too.
        if (findFocus() is InputSurfaceView) return super.dispatchKeyEvent(event)
        val code = keyCode(event)
        if (code == 0 || host == 0L) return super.dispatchKeyEvent(event)
        val modifiers = (if (event.isShiftPressed) 1 else 0) or (if (event.isCtrlPressed) 2 else 0) or
            (if (event.isAltPressed) 4 else 0) or (if (event.isMetaPressed) 8 else 0)
        val phase = if (event.action == KeyEvent.ACTION_UP) 2 else if (event.repeatCount > 0) 1 else 0
        if (findFocus() is EditText && modifiers and 14 == 0 && code != ESCAPE) return super.dispatchKeyEvent(event)
        val typed = event.getUnicodeChar(event.metaState and (KeyEvent.META_SHIFT_MASK or KeyEvent.META_CAPS_LOCK_ON))
        val characters = when (code) {
            -1 -> "\r"
            ESCAPE -> "\u001B"
            -3 -> "\b"
            -4 -> "\u007F"
            else -> if (typed > 0) String(Character.toChars(typed)) else ""
        }
        if (Native.key(host, code, characters, modifiers, phase)) return true
        if (code != ESCAPE) return super.dispatchKeyEvent(event)
        // Escape is Android's Back on keyboards without one, but it never leaves the app.
        if (phase == 0) Native.back(host)
        return true
    }

    // MARK: Hover

    /** Nodes currently hovered, by the mouse or stylus over them. */
    private var hovered = emptyList<EffectNode>()
    private var hoverSuppressed = false

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        // Fingers don't hover, as on iOS: tooltips and hover effects are for a mouse, touchpad or stylus, which keep
        // hovering while they press.
        if (event.getToolType(0) == MotionEvent.TOOL_TYPE_FINGER) {
            if (event.actionMasked == MotionEvent.ACTION_DOWN && hovered.isNotEmpty()) endHover()
        } else when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> { hoverSuppressed = false; updateHover(event.x, event.y) }
            MotionEvent.ACTION_MOVE -> if (!hoverSuppressed) updateHover(event.x, event.y)
            MotionEvent.ACTION_CANCEL -> endHover()
        }
        return super.dispatchTouchEvent(event)
    }

    override fun dispatchHoverEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_HOVER_ENTER, MotionEvent.ACTION_HOVER_MOVE -> { hoverSuppressed = false; updateHover(event.x, event.y) }
            MotionEvent.ACTION_HOVER_EXIT -> endHover()
        }
        return super.dispatchHoverEvent(event)
    }

    /** Ends hovering until the next touch (e.g. the touch started scrolling). */
    fun endHover() {
        hoverSuppressed = true
        for (node in hovered) {
            event(node.nodeId, Events.HOVER_LOCATION)
            event(node.nodeId, Events.HOVER, 0.0)
        }
        hovered = emptyList()
    }

    private fun updateHover(x: Float, y: Float) {
        val found = ArrayList<Pair<EffectNode, FloatArray>>()
        collectHovered(root, floatArrayOf(x - root.left, y - root.top), found)
        val now = found.map { it.first }
        for (node in hovered) if (node !in now) {
            event(node.nodeId, Events.HOVER_LOCATION)
            event(node.nodeId, Events.HOVER, 0.0)
        }
        for ((node, point) in found) {
            if (node !in hovered) event(node.nodeId, Events.HOVER, 1.0)
            event(node.nodeId, Events.HOVER_LOCATION, (point[0] / density).toDouble(), (point[1] / density).toDouble(), 1.0)
        }
        hovered = now
    }

    /** Hover-tracking nodes containing `point` (in `view`'s coordinates), with local points. */
    private fun collectHovered(view: ViewGroup, point: FloatArray, into: MutableList<Pair<EffectNode, FloatArray>>) {
        for (i in view.childCount - 1 downTo 0) {
            val child = view.getChildAt(i) as? NodeView ?: continue
            if (child.visibility != VISIBLE || child.alpha == 0f) continue
            val local = floatArrayOf(point[0] + view.scrollX - child.left, point[1] + view.scrollY - child.top)
            if (!child.matrix.isIdentity) {
                val inverse = android.graphics.Matrix()
                if (child.matrix.invert(inverse)) inverse.mapPoints(local)
            }
            val inside = local[0] >= 0 && local[1] >= 0 && local[0] < child.width && local[1] < child.height
            if (inside && child is EffectNode && child.tracksHover) into += child to local.copyOf()
            // Content can extend past a node's frame: descend regardless.
            collectHovered(child, local, into)
        }
    }

    private val drags = DragAndDrop(this)

    override fun dispatchDragEvent(event: android.view.DragEvent) = drags.event(event)

    fun event(node: Int, type: Int, a: Double = 0.0, b: Double = 0.0, c: Double = 0.0, text: String? = null) =
        inOrder { if (host != 0L) Native.event(host, node, type, a, b, c, text) }

    /** A scroll view moved. Where it is by the time Swift hears, as an event before this one may have moved it on. */
    fun scrolled(node: ScrollNode) = inOrder {
        if (host != 0L) Native.event(
            host, node.nodeId, Events.SCROLLED, node.scrollX / density.toDouble(), node.scrollY / density.toDouble(), 0.0, null)
    }

    /** Sends an event after the ones held back while commands applied, or holds it back too. */
    private fun inOrder(send: () -> Unit) {
        if (applying) {
            eventsWhileApplying.addLast(send)
            return
        }
        sendDelayedEvents()
        send()
    }

    // MARK: Platform services

    fun platform(op: Int, argument: String?): String? = when (op) {
        PLATFORM_OPEN_URL -> {
            SharedFiles.open(context, Uri.parse(argument))
            null
        }
        PLATFORM_REVEAL -> {
            Uri.parse(argument).path?.let { SharedFiles.reveal(context, java.io.File(it)) }
            null
        }
        PLATFORM_HAPTIC -> {
            performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
            null
        }
        PLATFORM_SHARE -> {
            val lines = (argument ?: "").split("\n")
            if (lines.all { it.startsWith("file://") }) {
                SharedFiles.share(context, lines.mapNotNull { Uri.parse(it).path }.map { java.io.File(it) })
            } else {
                val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, argument)
                runCatching { context.startActivity(Intent.createChooser(send, null)) }
            }
            null
        }
        PLATFORM_COPY -> {
            val clipboard = context.getSystemService(ClipboardManager::class.java)
            clipboard.setPrimaryClip(ClipData.newPlainText("text", argument))
            null
        }
        PLATFORM_PASTE -> {
            val clipboard = context.getSystemService(ClipboardManager::class.java)
            clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString()
        }
        PLATFORM_CONTROL_METRICS -> Widgets.controlMetrics(context, density)
        PLATFORM_IMAGE_SIZE -> Images.size(context, argument ?: "", density)
        PLATFORM_SHOW_KEYBOARD -> {
            context.getSystemService(InputMethodManager::class.java).showSoftInput(findFocus(), 0)
            null
        }
        PLATFORM_HIDE_KEYBOARD -> {
            context.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(windowToken, 0)
            null
        }
        PLATFORM_SET_TITLE -> {
            (context as? Activity)?.let { activity ->
                activity.title = argument ?: activity.packageManager.getActivityInfo(activity.componentName, 0).loadLabel(activity.packageManager)
            }
            null
        }
        PLATFORM_SET_TOOLBAR -> {
            toolbar = (argument ?: "").split("\n").filter { it.isNotEmpty() }.map { line ->
                val f = line.split('\u001F')
                ToolbarItem(f[0], f[1], f[2], f[3], f[4] == "1", f.getOrNull(5) == "1")
            }
            onToolbarChange?.invoke(toolbar)
            null
        }
        PLATFORM_CONFIGURE_WINDOW -> {
            configureWindow((argument ?: "").split("\n"))
            null
        }
        PLATFORM_TYPING -> {
            setTyping(argument == "1")
            null
        }
        PLATFORM_START_DRAG -> {
            val lines = (argument ?: "").split("\n")
            (views[lines[0].toInt()] as? EffectNode)?.let { drags.start(it, lines.drop(1)) }
        }
        PLATFORM_SCROLL_TO -> {
            val (id, x, y) = (argument ?: "").split(",")
            (views[id.toInt()] as? ScrollNode)?.settle(x.toFloat(), y.toFloat())
            null
        }
        PLATFORM_FILE_DIALOG -> if (fileDialogs?.present(argument ?: "") == true) "" else null
        PLATFORM_OPEN_WINDOW -> {
            // Another window of the app: an activity over this one, which Back closes.
            val window = Intent(context, context.javaClass).putExtra(SwiftUIActivity.EXTRA_SCENE, argument?.toIntOrNull() ?: -1)
            runCatching { context.startActivity(window) }
            null
        }
        PLATFORM_CLOSE_WINDOW -> {
            (context as? Activity)?.finish()
            null
        }
        else -> null
    }

    private var windowBackground = intArrayOf(-1, 0xFF000000.toInt()) // light, dark

    private fun configureWindow(lines: List<String>) {
        val activity = context as? Activity ?: return
        if (lines[0] == "1") activity.actionBar?.hide() else activity.actionBar?.show()
        fun color(text: String) = text.split(",").map { it.toInt() }.let { android.graphics.Color.rgb(it[0], it[1], it[2]) }
        windowBackground = intArrayOf(color(lines[1]), color(lines[2]))
        updateWindowBackground(resources.configuration)
        if (android.os.Build.VERSION.SDK_INT >= 31) {
            // The change arrives as a new configuration (the activity handles uiMode itself).
            context.getSystemService(android.app.UiModeManager::class.java).setApplicationNightMode(when (lines[3]) {
                "dark" -> android.app.UiModeManager.MODE_NIGHT_YES
                "light" -> android.app.UiModeManager.MODE_NIGHT_NO
                else -> android.app.UiModeManager.MODE_NIGHT_AUTO
            })
        }
    }

    /** The app's ground behind the system bars and the app bar, not the device's tinted one. */
    private fun updateWindowBackground(configuration: Configuration) {
        val activity = context as? Activity ?: return
        val night = isNight(configuration)
        val color = windowBackground[if (night) 1 else 0]
        activity.window.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(color))
        activity.actionBar?.setBackgroundDrawable(android.graphics.drawable.ColorDrawable(color))
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            val light = android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
            activity.window.insetsController?.setSystemBarsAppearance(if (night) 0 else light, light)
        }
    }

    fun px(dp: Float): Int = (dp * density).roundToInt()

    /** Toolbar items reported by the graph (SwiftUIActivity shows them in the app bar). */
    class ToolbarItem(val id: String, val placement: String, val title: String, val glyph: String, val enabled: Boolean, val filled: Boolean)
    var toolbar: List<ToolbarItem> = emptyList()
        private set
    var onToolbarChange: ((List<ToolbarItem>) -> Unit)? = null

    fun toolbarAction(id: String) = event(-1, Events.PRIMARY, text = id)

    /** Logs the node tree with frames in dp, relative to the root (tag SwiftUIDump). */
    fun dump() {
        val lines = ArrayList<String>()
        fun fmt(v: Float) = if (v == v.roundToInt().toFloat()) v.roundToInt().toString() else String.format("%.1f", v)
        fun visit(view: View, depth: Int, ox: Float, oy: Float) {
            val node = view as? NodeView
            val x = ox + view.left + view.translationX
            val y = oy + view.top + view.translationY
            if (node != null && node !== root) {
                val name = node.javaClass.simpleName.removeSuffix("Node")
                lines += "  ".repeat(depth) + "$name #${node.nodeId} (${fmt(x / density)}, ${fmt(y / density)}, ${fmt(view.width / density)}, ${fmt(view.height / density)})" + node.describe() + node.describeAccess()
            }
            if (view is ViewGroup && (node != null)) {
                for (i in 0 until view.childCount) {
                    val child = view.getChildAt(i)
                    if (child is NodeView) visit(child, if (node === root) depth else depth + 1, x - view.scrollX, y - view.scrollY)
                }
            }
        }
        visit(root, 0, -root.left.toFloat(), -root.top.toFloat())
        lines.chunked(40).forEach { android.util.Log.i("SwiftUIDump", it.joinToString("\n")) }
        val location = IntArray(2)
        root.getLocationOnScreen(location)
        android.util.Log.i("SwiftUIDump", "END ${lines.size} nodes; root at (${location[0]}, ${location[1]}) px, density $density")
    }

    companion object {
        const val ESCAPE = -2

        /** The key's character without Shift, a negative code for the keys without one, 0 for keys SwiftUI has no name for. */
        fun keyCode(event: KeyEvent): Int = when (event.keyCode) {
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> -1
            KeyEvent.KEYCODE_ESCAPE -> ESCAPE
            KeyEvent.KEYCODE_DEL -> -3
            KeyEvent.KEYCODE_FORWARD_DEL -> -4
            KeyEvent.KEYCODE_TAB -> -5
            KeyEvent.KEYCODE_SPACE -> -6
            KeyEvent.KEYCODE_DPAD_UP -> -7
            KeyEvent.KEYCODE_DPAD_DOWN -> -8
            KeyEvent.KEYCODE_DPAD_LEFT -> -9
            KeyEvent.KEYCODE_DPAD_RIGHT -> -10
            KeyEvent.KEYCODE_MOVE_HOME -> -11
            KeyEvent.KEYCODE_MOVE_END -> -12
            KeyEvent.KEYCODE_PAGE_UP -> -13
            KeyEvent.KEYCODE_PAGE_DOWN -> -14
            // F1-F12 as AppKit's function-key characters (NSF1FunctionKey, U+F704…), which key equivalents use.
            in KeyEvent.KEYCODE_F1..KeyEvent.KEYCODE_F12 -> 0xF704 + event.keyCode - KeyEvent.KEYCODE_F1
            else -> event.getUnicodeChar(0).coerceAtLeast(0)
        }

        const val OP_CREATE = 1
        const val OP_DESTROY = 2
        const val OP_FRAME = 3
        const val OP_CHILDREN = 4
        const val OP_CONTENT = 5
        const val OP_PRESENTATION = 6
        const val OP_ACCESSIBILITY = 7

        const val PLATFORM_OPEN_URL = 1
        const val PLATFORM_HAPTIC = 2
        const val PLATFORM_SHARE = 3
        const val PLATFORM_COPY = 4
        const val PLATFORM_PASTE = 5
        const val PLATFORM_CONTROL_METRICS = 6
        const val PLATFORM_IMAGE_SIZE = 7
        const val PLATFORM_SHOW_KEYBOARD = 8
        const val PLATFORM_HIDE_KEYBOARD = 9
        const val PLATFORM_SET_TITLE = 10
        const val PLATFORM_SET_TOOLBAR = 11
        const val PLATFORM_OPEN_WINDOW = 12
        const val PLATFORM_CLOSE_WINDOW = 13
        const val PLATFORM_CONFIGURE_WINDOW = 14
        const val PLATFORM_FILE_DIALOG = 15
        const val PLATFORM_REVEAL = 16
        const val PLATFORM_TYPING = 17
        const val PLATFORM_SCROLL_TO = 18
        const val PLATFORM_START_DRAG = 19

        const val PHASE_ACTIVE = 0
        const val PHASE_INACTIVE = 1
        const val PHASE_BACKGROUND = 2
    }
}

/** Reads the little-endian command stream written by Swift's `ByteWriter`. */
class Reader(private val buffer: ByteBuffer) {
    fun u8(): Int = buffer.get().toInt() and 0xFF
    fun bool(): Boolean = u8() != 0
    fun i32(): Int = buffer.int
    fun f32(): Float = buffer.float
    fun f64(): Double = buffer.double
    fun color(): Int = buffer.int
    fun optColor(): Int? = if (bool()) buffer.int else null

    fun string(): String? {
        val length = buffer.int
        if (length < 0) return null
        if (length == 0) return ""
        val bytes = ByteArray(length)
        buffer.get(bytes)
        return String(bytes, Charsets.UTF_8)
    }
}

/** Transition presentation (RenderPresentation). */
data class Presentation(
    val opacity: Float, val scaleX: Float, val scaleY: Float, val anchorX: Float, val anchorY: Float,
    val offsetX: Float, val offsetY: Float, val rotation: Float,
) {
    val isIdentity get() = opacity == 1f && scaleX == 1f && scaleY == 1f && offsetX == 0f && offsetY == 0f && rotation == 0f

    companion object {
        val IDENTITY = Presentation(1f, 1f, 1f, 0.5f, 0.5f, 0f, 0f, 0f)
    }
}
