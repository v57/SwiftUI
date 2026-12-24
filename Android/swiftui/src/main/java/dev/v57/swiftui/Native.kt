package dev.v57.swiftui

/** Kotlin → Swift calls (registered by the Swift library's JNI_OnLoad; see CSwiftUIAndroid.h). */
object Native {
    /** Runs the app library's `main` (registers the `@main App`'s scenes). */
    @JvmStatic external fun runMain(library: String): Boolean
    @JvmStatic external fun createHost(view: HostView, density: Float, scene: Int): Long
    @JvmStatic external fun destroyHost(host: Long)
    @JvmStatic external fun setSize(host: Long, width: Float, height: Float)
    @JvmStatic external fun setInsets(host: Long, top: Float, left: Float, bottom: Float, right: Float)
    @JvmStatic external fun setEnvironment(host: Long, key: Int, value: Int)
    @JvmStatic external fun event(host: Long, node: Int, type: Int, a: Double, b: Double, c: Double, text: String?)
    @JvmStatic external fun frame(host: Long, frameTimeNanos: Long)
    @JvmStatic external fun back(host: Long): Boolean
    /** Gives the memory freed so far back to the system: the allocator keeps it, and making the first screen frees a lot. */
    @JvmStatic external fun releaseFreedMemory()
    /** Debug: logs the main thread's native stack (Stalls). */
    @JvmStatic external fun mainStack()
    /** A key no text field takes: a code of [HostView.keyCode], Shift 1 | Ctrl 2 | Alt 4 | Meta 8; phase 0 down, 1 repeat, 2 up. */
    @JvmStatic external fun key(host: Long, code: Int, characters: String, modifiers: Int, phase: Int): Boolean
    /** What a [MediaSession]'s player reports. */
    @JvmStatic external fun mediaEvent(session: Int, kind: Int, a: Double, b: Double, text: String)
    /** The bytes of a file only the app can read ([SwiftSource]), on any thread: how many there were, 0 at the end, -1 when they can't be read. */
    @JvmStatic external fun mediaRead(source: Long, position: Long, buffer: ByteArray, offset: Int, size: Int): Int
    @JvmStatic external fun mediaSize(source: Long): Long
    /** What a [WebSession]'s page reports, and whether a navigation it starts goes ahead. */
    @JvmStatic external fun webEvent(session: Int, kind: Int, value: Int, text: String)
    @JvmStatic external fun webDecide(session: Int, url: String, isMainFrame: Boolean, isLink: Boolean): Boolean
    /** What a [SurfaceSession] draws into (null: gone, drawing has stopped when this returns), and its raw input. */
    @JvmStatic external fun surfaceChanged(session: Int, surface: android.view.Surface?)
    /** The fingers down now, each as id, x and y. */
    @JvmStatic external fun surfaceTouches(session: Int, touches: FloatArray, time: Double, cancelled: Boolean)
    @JvmStatic external fun surfacePointer(session: Int, kind: Int, button: Int, x: Float, y: Float, dx: Float, dy: Float, time: Double)
    @JvmStatic external fun surfaceKey(session: Int, code: Int, down: Boolean, modifiers: Int, text: String)
    @JvmStatic external fun surfaceText(session: Int, kind: Int, text: String)
    /** The services a [ServiceDiscovery] browser sees now; any thread. */
    @JvmStatic external fun servicesChanged(browser: Int, services: String)
    /** What a [SystemServices] listener hears: text and bytes (ByteArray, or a direct ByteBuffer read during the call). */
    @JvmStatic external fun serviceEvent(listener: Int, fields: Array<String>, bytes: Any?)
}

/** Event types (AndroidHost.Event). */
object Events {
    const val PRIMARY = 1
    const val SET_BOOL = 2
    const val SET_TEXT = 3
    const val SET_DOUBLE = 4
    const val EDITING_CHANGED = 5
    const val PRESSED = 6
    const val SUBMIT = 8
    const val FOCUS_CHANGED = 9
    const val SECONDARY_CLICK = 10
    const val SCROLLED = 11
    const val SCROLL_PHASE = 12
    const val OPEN_URL = 13
    const val SET_DATE = 14
    const val SET_COLOR = 15
    const val POINTER_BEGAN = 20
    const val POINTER_MOVED = 21
    const val POINTER_ENDED = 22
    const val POINTER_CANCELLED = 23
    const val HOVER = 24
    const val HOVER_LOCATION = 25
    const val SET_SELECTION = 30
    const val FILE_DIALOG = 31
    const val SCROLL_REST = 32
    const val DRAG_STARTED = 33
    const val DRAG_ENTERED = 34
    const val DRAG_MOVED = 35
    const val DROPPED = 36
    const val DRAG_ENDED = 37
    const val ACCESSIBILITY_ACTION = 38
}

/** Environment keys (AndroidHost.setEnvironment). */
object EnvironmentKeys {
    const val COLOR_SCHEME = 1
    const val SCENE_PHASE = 2
    const val FONT_SCALE = 3
}
