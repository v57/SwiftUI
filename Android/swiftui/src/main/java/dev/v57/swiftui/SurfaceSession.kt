package dev.v57.swiftui

import android.content.Context
import android.graphics.Matrix
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.util.SparseArray
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import android.view.TextureView
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager

/**
 * The view behind Swift's `AndroidSurface`: something else draws into it (a video decoder), and, unless it is a picture only, it takes every finger,
 * mouse button and key as they come instead of SwiftUI's gestures. Everything runs on the main thread.
 */
internal class SurfaceSession private constructor(context: Context, takesInput: Boolean) : TextureView.SurfaceTextureListener {
    val view = InputSurfaceView(context, this, takesInput)
    val id = NativeViews.add(view)
    private var surface: Surface? = null
    /** Where the picture goes in the view, in dp; the whole view while null. */
    private var content: RectF? = null

    init {
        // The picture covers only `content`: what's behind the view shows around it.
        view.isOpaque = false
        view.surfaceTextureListener = this
    }

    // MARK: The picture

    override fun onSurfaceTextureAvailable(texture: SurfaceTexture, width: Int, height: Int) {
        surface = Surface(texture)
        placeContent()
        Native.surfaceChanged(id, surface)
    }

    override fun onSurfaceTextureDestroyed(texture: SurfaceTexture): Boolean {
        // Swift stops drawing before this returns.
        Native.surfaceChanged(id, null)
        surface?.release()
        surface = null
        return true
    }

    override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, width: Int, height: Int) = placeContent()
    override fun onSurfaceTextureUpdated(texture: SurfaceTexture) {}

    private fun placeContent() {
        if (view.width == 0 || view.height == 0) return
        val matrix = Matrix()
        content?.let {
            val density = view.resources.displayMetrics.density
            matrix.setRectToRect(
                RectF(0f, 0f, view.width.toFloat(), view.height.toFloat()),
                RectF(it.left * density, it.top * density, it.right * density, it.bottom * density), Matrix.ScaleToFit.FILL)
        }
        view.setTransform(matrix)
        view.invalidate()
    }

    private fun release() {
        view.surfaceTextureListener = null
        surface?.release()
        surface = null
        NativeViews.remove(id)
        sessions.remove(id)
    }

    /** Swift → Kotlin (surface.c). */
    companion object {
        private val sessions = SparseArray<SurfaceSession>()

        @JvmStatic fun create(takesInput: Boolean): Int = SurfaceSession(SecretStore.context, takesInput).let { sessions.put(it.id, it); it.id }

        @JvmStatic fun place(id: Int, x: Float, y: Float, width: Float, height: Float) {
            val session = sessions.get(id) ?: return
            session.content = RectF(x, y, x + width, y + height)
            session.placeContent()
        }

        @JvmStatic fun showKeyboard(id: Int, shown: Boolean) { sessions.get(id)?.view?.showKeyboard(shown) }

        @JvmStatic fun release(id: Int) { sessions.get(id)?.release() }

        /** The on-screen keyboard came or went (HostView's insets). */
        fun keyboardChanged(visible: Boolean) {
            for (i in 0 until sessions.size()) sessions.valueAt(i).view.keyboardChanged(visible)
        }
    }
}

/** The drawing surface with raw input. Coordinates go to Swift in dp, from its top left corner. */
internal class InputSurfaceView(context: Context, private val session: SurfaceSession, private val takesInput: Boolean) : TextureView(context) {
    private val density = resources.displayMetrics.density
    /** The on-screen keyboard types here while it's shown; a hardware one always does while the view has the focus. */
    private var wantsKeyboard = false
    private var keyboardVisible = false

    init {
        isFocusable = takesInput
        isFocusableInTouchMode = takesInput
        defaultFocusHighlightEnabled = false
    }

    /** Takes the focus as it appears: a hardware keyboard types into it at once, and a field's on-screen one goes away. */
    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (takesInput) post {
            requestFocus()
            if (!wantsKeyboard) context.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(windowToken, 0)
        }
    }

    // MARK: Fingers and the mouse

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!takesInput) return false
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            if (!isFocused) requestFocus()
            parent?.requestDisallowInterceptTouchEvent(true)
        }
        if (event.isFromSource(InputDevice.SOURCE_MOUSE)) {
            pointer(MOVED, event)
            return true
        }
        // The fingers down after this event.
        val lifted = when (event.actionMasked) {
            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> event.actionIndex
            else -> -1
        }
        val cancelled = event.actionMasked == MotionEvent.ACTION_CANCEL
        val touches = ArrayList<Float>(event.pointerCount * 3)
        if (!cancelled) for (i in 0 until event.pointerCount) {
            if (i == lifted) continue
            touches += event.getPointerId(i).toFloat()
            touches += event.getX(i) / density
            touches += event.getY(i) / density
        }
        Native.surfaceTouches(session.id, touches.toFloatArray(), event.eventTime / 1000.0, cancelled)
        return true
    }

    override fun onHoverEvent(event: MotionEvent): Boolean {
        if (!takesInput) return false
        if (event.actionMasked != MotionEvent.ACTION_HOVER_EXIT) pointer(MOVED, event)
        return true
    }

    override fun onGenericMotionEvent(event: MotionEvent): Boolean {
        if (!takesInput) return super.onGenericMotionEvent(event)
        when (event.actionMasked) {
            MotionEvent.ACTION_BUTTON_PRESS -> pointer(PRESSED, event, event.actionButton)
            MotionEvent.ACTION_BUTTON_RELEASE -> pointer(RELEASED, event, event.actionButton)
            MotionEvent.ACTION_SCROLL -> pointer(
                SCROLLED, event, dx = event.getAxisValue(MotionEvent.AXIS_HSCROLL), dy = event.getAxisValue(MotionEvent.AXIS_VSCROLL))
            else -> return super.onGenericMotionEvent(event)
        }
        return true
    }

    private fun pointer(kind: Int, event: MotionEvent, button: Int = 0, dx: Float = 0f, dy: Float = 0f) =
        Native.surfacePointer(session.id, kind, button, event.x / density, event.y / density, dx, dy, event.eventTime / 1000.0)

    // MARK: Keys

    override fun onKeyDown(code: Int, event: KeyEvent): Boolean = key(event) || super.onKeyDown(code, event)
    override fun onKeyUp(code: Int, event: KeyEvent): Boolean = key(event) || super.onKeyUp(code, event)

    /** Back, the volume keys and the like stay the device's. */
    private fun key(event: KeyEvent): Boolean {
        if (event.isSystem || event.action == KeyEvent.ACTION_MULTIPLE) return false
        val typed = event.unicodeChar
        val text = if (typed > 0 && typed and android.view.KeyCharacterMap.COMBINING_ACCENT == 0) String(Character.toChars(typed)) else ""
        val modifiers = (if (event.isShiftPressed) 1 else 0) or (if (event.isCtrlPressed) 2 else 0) or
            (if (event.isAltPressed) 4 else 0) or (if (event.isMetaPressed) 8 else 0) or (if (event.isCapsLockOn) 16 else 0)
        Native.surfaceKey(session.id, event.keyCode, event.action == KeyEvent.ACTION_DOWN, modifiers, text)
        return true
    }

    private fun press(code: Int) {
        for (down in listOf(true, false)) Native.surfaceKey(session.id, code, down, 0, "")
    }

    override fun onFocusChanged(gained: Boolean, direction: Int, previous: android.graphics.Rect?) {
        super.onFocusChanged(gained, direction, previous)
        if (!gained) Native.surfaceText(session.id, FOCUS_LOST, "")
    }

    // MARK: The on-screen keyboard

    fun showKeyboard(shown: Boolean) {
        if (shown == wantsKeyboard) return
        wantsKeyboard = shown
        val manager = context.getSystemService(InputMethodManager::class.java)
        if (shown) {
            requestFocus()
            manager.restartInput(this)
            manager.showSoftInput(this, 0)
        } else {
            manager.hideSoftInputFromWindow(windowToken, 0)
            manager.restartInput(this)
        }
    }

    fun keyboardChanged(visible: Boolean) {
        val hidden = keyboardVisible && !visible
        keyboardVisible = visible
        // Put away with Back or its own button.
        if (hidden && wantsKeyboard) {
            wantsKeyboard = false
            Native.surfaceText(session.id, KEYBOARD_HIDDEN, "")
        }
    }

    override fun onCheckIsTextEditor() = wantsKeyboard

    override fun onCreateInputConnection(info: EditorInfo): InputConnection? {
        if (!wantsKeyboard) return null
        // No suggestions and no corrections: each key goes out as it's typed.
        info.inputType = EditorInfo.TYPE_CLASS_TEXT or EditorInfo.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or
            EditorInfo.TYPE_TEXT_FLAG_NO_SUGGESTIONS or EditorInfo.TYPE_TEXT_FLAG_MULTI_LINE
        info.imeOptions = EditorInfo.IME_ACTION_NONE or EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_EXTRACT_UI or
            EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        return object : BaseInputConnection(this, false) {
            /** What an input method is still composing (Chinese, Japanese): typed once it's settled. */
            private var composing = ""

            override fun commitText(text: CharSequence, position: Int): Boolean {
                composing = ""
                type(text.toString())
                return true
            }

            override fun setComposingText(text: CharSequence, position: Int): Boolean {
                composing = text.toString()
                return true
            }

            override fun finishComposingText(): Boolean {
                val text = composing
                composing = ""
                type(text)
                return true
            }

            override fun deleteSurroundingText(before: Int, after: Int): Boolean {
                repeat(before) { press(KeyEvent.KEYCODE_DEL) }
                repeat(after) { press(KeyEvent.KEYCODE_FORWARD_DEL) }
                return true
            }

            override fun sendKeyEvent(event: KeyEvent): Boolean = key(event)

            override fun performEditorAction(action: Int): Boolean {
                press(KeyEvent.KEYCODE_ENTER)
                return true
            }

            private fun type(text: String) {
                text.split("\n").forEachIndexed { index, line ->
                    if (index > 0) press(KeyEvent.KEYCODE_ENTER)
                    if (line.isNotEmpty()) Native.surfaceText(session.id, TEXT, line)
                }
            }
        }
    }

    /** `AndroidSurface`'s numbers. */
    private companion object {
        const val MOVED = 0
        const val PRESSED = 1
        const val RELEASED = 2
        const val SCROLLED = 3

        const val TEXT = 0
        const val FOCUS_LOST = 1
        const val KEYBOARD_HIDDEN = 2
    }
}
