#if os(Android)
import CSwiftUIAndroid
import Foundation
import _SwiftUICore

/// A native drawing surface something else draws into (a video decoder), with the raw input over it: every finger, mouse
/// button and key as they come, where SwiftUI's gestures would interpret them. `AndroidSurfaceView` shows it. For the
/// kits, as `onGtkInput` and `onWinUIInput` are on the other platforms.
@MainActor
public final class AndroidSurface {
    /// A finger on the view, in points from its top left corner.
    public struct Touch: Sendable, Equatable {
        public let id: Int
        public let location: CGPoint
    }

    public enum Event: Sendable {
        /// The fingers down now, after each change (none: the last one lifted). `cancelled`: the system took the touch.
        case touches([Touch], time: TimeInterval, cancelled: Bool)
        case pointerMoved(CGPoint)
        /// 1 the left button, 2 the right one, 4 the middle one (`MotionEvent`'s).
        case pointerButton(Int, down: Bool, at: CGPoint, time: TimeInterval)
        /// The wheel, in notches; positive `dy` is away from the user.
        case scroll(dx: Double, dy: Double, at: CGPoint)
        /// A key by its Android code (`KeyEvent.KEYCODE_…`), and what it types, if anything.
        case key(code: Int, down: Bool, modifiers: KeyModifiers, text: String)
        /// Text from the on-screen keyboard (its Return and Delete come as keys).
        case text(String)
        case focusLost
        /// The user put the on-screen keyboard away.
        case keyboardHidden
    }

    public struct KeyModifiers: OptionSet, Sendable {
        public let rawValue: Int32
        public init(rawValue: Int32) { self.rawValue = rawValue }
        public static let shift = KeyModifiers(rawValue: 1)
        public static let control = KeyModifiers(rawValue: 2)
        public static let alt = KeyModifiers(rawValue: 4)
        public static let meta = KeyModifiers(rawValue: 8)
        public static let capsLock = KeyModifiers(rawValue: 16)
    }

    public var onEvent: ((Event) -> Void)?
    /// The `ANativeWindow` to draw into, now and each time it changes; nil when it goes away, and then drawing must have
    /// stopped when this returns. Retain it (`ANativeWindow_acquire`) to keep it.
    public var onWindow: ((UnsafeMutableRawPointer?) -> Void)? {
        didSet { if let window { onWindow?(window) } }
    }
    fileprivate let view: AndroidPlatformView
    private var id: Int32 { view.id }
    private var window: UnsafeMutableRawPointer?

    private struct Reference { weak var surface: AndroidSurface? }
    private static var surfaces: [Int32: Reference] = [:]

    /// `takesInput`: false for a picture only, which leaves touches and keys to the views around it.
    public init(takesInput: Bool = true) {
        view = AndroidPlatformView(id: sui_surface_create(takesInput))
        Self.surfaces[view.id] = Reference(surface: self)
    }

    deinit {
        let id = view.id
        DispatchQueue.main.async {
            sui_surface_release(id)
            MainActor.assumeIsolated { AndroidSurface.surfaces[id] = nil }
        }
    }

    /// Where the picture goes in the view, in points; it may be larger than the view. All of the view until set.
    public var contentFrame: CGRect = .null {
        didSet {
            guard contentFrame != oldValue, !contentFrame.isNull else { return }
            sui_surface_place(
                id, Float(contentFrame.minX), Float(contentFrame.minY), Float(contentFrame.width), Float(contentFrame.height))
        }
    }

    /// The on-screen keyboard, typing into this surface.
    public func showKeyboard(_ shown: Bool) { sui_surface_keyboard(id, shown) }

    fileprivate static func surface(_ id: Int32) -> AndroidSurface? { surfaces[id]?.surface }

    fileprivate func changed(_ window: UnsafeMutableRawPointer?) {
        self.window = window
        onWindow?(window)
    }
}

/// An `AndroidSurface` at the size it is given, taking the keyboard's focus as it appears (when it takes input); what's behind it shows where its
/// picture doesn't reach.
public struct AndroidSurfaceView: View {
    let surface: AndroidSurface

    public init(surface: AndroidSurface) { self.surface = surface }

    public var body: some View { AndroidNativeView(view: surface.view) }
}

@_cdecl("swiftui_surface_changed")
public func swiftui_surface_changed(id: Int32, window: UnsafeMutableRawPointer?) {
    nonisolated(unsafe) let window = window
    MainActor.assumeIsolated { AndroidSurface.surface(id)?.changed(window) }
}

@_cdecl("swiftui_surface_touches")
public func swiftui_surface_touches(id: Int32, touches: UnsafePointer<Float>?, count: Int32, time: Double, cancelled: Bool) {
    let list = (0..<Int(count)).compactMap { i -> AndroidSurface.Touch? in
        guard let touches else { return nil }
        return AndroidSurface.Touch(
            id: Int(touches[i * 3]), location: CGPoint(x: CGFloat(touches[i * 3 + 1]), y: CGFloat(touches[i * 3 + 2])))
    }
    MainActor.assumeIsolated { AndroidSurface.surface(id)?.onEvent?(.touches(list, time: time, cancelled: cancelled)) }
}

@_cdecl("swiftui_surface_pointer")
public func swiftui_surface_pointer(
    id: Int32, kind: Int32, button: Int32, x: Float, y: Float, dx: Float, dy: Float, time: Double
) {
    let point = CGPoint(x: CGFloat(x), y: CGFloat(y))
    let event: AndroidSurface.Event =
        switch kind {
        case 1: .pointerButton(Int(button), down: true, at: point, time: time)
        case 2: .pointerButton(Int(button), down: false, at: point, time: time)
        case 3: .scroll(dx: Double(dx), dy: Double(dy), at: point)
        default: .pointerMoved(point)
        }
    MainActor.assumeIsolated { AndroidSurface.surface(id)?.onEvent?(event) }
}

@_cdecl("swiftui_surface_key")
public func swiftui_surface_key(id: Int32, code: Int32, down: Bool, modifiers: Int32, text: UnsafePointer<CChar>?) {
    let event = AndroidSurface.Event.key(
        code: Int(code), down: down, modifiers: AndroidSurface.KeyModifiers(rawValue: modifiers),
        text: text.map { String(cString: $0) } ?? "")
    MainActor.assumeIsolated { AndroidSurface.surface(id)?.onEvent?(event) }
}

@_cdecl("swiftui_surface_text")
public func swiftui_surface_text(id: Int32, kind: Int32, text: UnsafePointer<CChar>?) {
    let event: AndroidSurface.Event =
        switch kind {
        case 1: .focusLost
        case 2: .keyboardHidden
        default: .text(text.map { String(cString: $0) } ?? "")
        }
    MainActor.assumeIsolated { AndroidSurface.surface(id)?.onEvent?(event) }
}
#endif
