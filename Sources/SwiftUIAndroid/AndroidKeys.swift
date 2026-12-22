import _SwiftUICore

// Hardware keyboards (a tablet's cover, USB, Bluetooth): HostView sends the keys no text field takes.

enum AndroidKeys {
    /// Keys the host sends as negative codes; others are Unicode scalars (the key without Shift).
    static func key(_ code: Int32) -> KeyEquivalent? {
        switch code {
        case -1: return .return
        case -2: return .escape
        case -3: return .delete
        case -4: return .deleteForward
        case -5: return .tab
        case -6: return .space
        case -7: return .upArrow
        case -8: return .downArrow
        case -9: return .leftArrow
        case -10: return .rightArrow
        case -11: return .home
        case -12: return .end
        case -13: return .pageUp
        case -14: return .pageDown
        default:
            guard code > 0, let scalar = Unicode.Scalar(UInt32(code)) else { return nil }
            return KeyEquivalent(Character(scalar))
        }
    }

    /// Host modifier bits: 1 Shift, 2 Ctrl, 4 Alt, 8 Meta. SwiftUI's ⌘ shortcuts are Ctrl shortcuts here, as on Windows
    /// and Linux; ⌃ maps to Meta (the Search or Windows key), ⌥ to Alt.
    static func modifiers(_ raw: Int32) -> EventModifiers {
        var modifiers: EventModifiers = []
        if raw & 1 != 0 { modifiers.insert(.shift) }
        if raw & 2 != 0 { modifiers.insert(.command) }
        if raw & 4 != 0 { modifiers.insert(.option) }
        if raw & 8 != 0 { modifiers.insert(.control) }
        return modifiers
    }
}

extension AndroidHost {
    /// A key event: `onKeyPress` handlers first, then (key down only) the shortcuts of the app's `.commands`, which have
    /// no menu bar here, and of the views. Returns whether it was handled.
    func key(code: Int32, characters: String, modifiers raw: Int32, phase: KeyPress.Phases) -> Bool {
        guard let key = AndroidKeys.key(code) else { return false }
        let modifiers = AndroidKeys.modifiers(raw)
        var handled = graph.handleKeyPress(KeyPress(key: key, characters: characters, modifiers: modifiers, phase: phase))
        if !handled, phase != .up {
            let shortcut = KeyboardShortcut(key, modifiers: modifiers)
            handled = Self.performCommand(shortcut) || graph.performKeyboardShortcut(shortcut)
        }
        if handled { flushNow() }
        return handled
    }

    private static func performCommand(_ shortcut: KeyboardShortcut) -> Bool {
        for entry in AppRuntime.commandEntries() {
            let items: [MenuItem] = switch entry {
            case .group(_, _, let content): content()
            case .menu(_, let content): content()
            // Text editing and the like: Android's fields have their own.
            case .standard: []
            }
            if perform(shortcut, in: items) { return true }
        }
        return false
    }

    private static func perform(_ shortcut: KeyboardShortcut, in items: [MenuItem]) -> Bool {
        for item in items {
            switch item {
            case .button(_, _, shortcut, true, _, let action):
                action()
                return true
            case .toggle(_, let isOn, shortcut, true, let set):
                set(!isOn)
                return true
            case .submenu(_, _, let items), .section(_, let items):
                if perform(shortcut, in: items) { return true }
            default: break
            }
        }
        return false
    }
}
