#if os(Android)
import _SwiftUICore

/// The on-screen keyboard without a text field, for a view that reads keys itself (a terminal): what's typed arrives
/// as key presses, at the focused view's `onKeyPress`, like a hardware keyboard's.
@MainActor
public enum AndroidKeyboard {
    /// Shows the keyboard in the front window, again too after the user closed it, and takes it from a text field.
    public static func show() { set(true) }
    /// Ends it: the keyboard closes, unless a text field has it.
    public static func hide() { set(false) }

    private static func set(_ isOn: Bool) {
        guard let host = AndroidAppRunner.frontHost else { return }
        _ = AndroidPlatform.call(host.view, .typing, isOn ? "1" : "0")
    }
}
#endif
