#if os(Android)
import Foundation
import CSwiftUIAndroid
import SwiftUIPortability
import _SwiftUICore

/// Runs an `App` on Android. The activity owns the main loop: `App.main()` (called by the host
/// through the library's `main`) only registers the scenes; `dev.v57.swiftui.SwiftUIActivity` then
/// creates a host for the scene that opens at launch.
///
/// Every other window (`openWindow`, a `HostingWindow`) is an activity over the current one, which Back closes.
@MainActor
public enum AndroidAppRunner {
    static var scenes: [WindowDescription] = []

    private struct OpenWindow {
        weak var host: AndroidHost?
        var scene: Int
        var value: AnyHashable?
    }

    /// The app's windows, the front one last.
    private static var windows: [OpenWindow] = []
    /// What the activities being started show, by the number passed as their scene.
    private static var pending: [Int32: (scene: Int, value: AnyHashable?)] = [:]
    private static let firstPending: Int32 = 1000
    private static var nextPending = firstPending

    /// Before the app is made: the process gets the app's name instead of the system's `app_process64`, and Foundation
    /// its home folder.
    public static func prepareProcess() {
        if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String {
            ProcessInfo.processInfo.processName = name
        }
        // Foundation there ignores HOME: its home was "/", and so URL.documentsDirectory "/Documents". Only now: it takes
        // the main bundle, which the line above loaded, from this variable too.
        if let home = getenv("HOME") { setenv("CFFIXED_USER_HOME", home, 1) }
        DefaultsSaver.start()
    }

    public static func register(_ descriptions: [WindowDescription]) {
        scenes = descriptions
        AppRuntime.openWindow = { id, value in open(id: id, value: value) }
        AppRuntime.dismissWindow = { id, value in dismiss(id: id, value: value) }
        AppRuntime.presentWindow = { description, onClose in present(description, onClose: onClose) }
        AppRuntime.closePresentedWindow = { token in
            guard let token = token as? PresentedWindow else { return }
            close { $0.scene == token.scene }
        }
        listenForOpenedURLs()
        runBackgroundTasks()
        if ProcessInfo.processInfo.environment["SWIFTUI_PERF"] != nil || AndroidSystemProperties.get("debug.swiftui.perf") == "1" {
            AndroidPerf.enabled = true
        }
    }

    /// Links and documents opened in the app, and what other apps share with it (Opening.kt), go to `onOpenURL`: files as
    /// file URLs of the app's own copies, shared text as a `data:` URL.
    private static func listenForOpenedURLs() {
        let listener = AndroidServices.listen { message in
            let urls = message.fields.dropFirst().compactMap { field -> URL? in
                guard field.hasPrefix("text:") else { return URL(string: field) }
                return URL(string: "data:text/plain;charset=utf-8;base64," + Data(field.dropFirst(5).utf8).base64EncodedString())
            }
            DispatchQueue.main.async { AppRuntime.openWhenHandled(urls) }
        }
        AndroidServices.call("opening.listen", [String(listener)])
    }

    /// The turns `backgroundTask` handlers get (Background.kt): an identifier, and "stop" when its time is over.
    private static func runBackgroundTasks() {
        guard !AppRuntime.backgroundTasks.isEmpty else { return }
        let listener = AndroidServices.listen { message in
            let identifier = message[0], stops = message[1] == "stop"
            Task { @MainActor in
                runningTasks.removeValue(forKey: identifier)?.cancel()
                guard !stops, let perform = AppRuntime.backgroundTasks[identifier] else { return }
                runningTasks[identifier] = Task {
                    await perform(())
                    AndroidServices.call("background.finished", [identifier, "0"])
                }
            }
        }
        AndroidServices.call("background.listen", [String(listener)])
    }

    private static var runningTasks: [String: Task<Void, Never>] = [:]

    /// A window opened from code (`HostingWindow`): its description is a scene appended after the app's.
    final class PresentedWindow {
        let scene: Int
        let onClose: @MainActor () -> Void
        init(scene: Int, onClose: @escaping @MainActor () -> Void) {
            self.scene = scene
            self.onClose = onClose
        }
    }

    private static var presented: [Int: PresentedWindow] = [:]

    private static func present(_ description: WindowDescription, onClose: @escaping @MainActor () -> Void) -> AnyObject? {
        scenes.append(description)
        let token = PresentedWindow(scene: scenes.count - 1, onClose: onClose)
        guard start(token.scene, value: nil) else {
            scenes.removeLast()
            return nil
        }
        presented[token.scene] = token
        return token
    }

    private static func start(_ scene: Int, value: AnyHashable?) -> Bool {
        windows.removeAll { $0.host == nil }
        guard let front = windows.last?.host else {
            AndroidLog.warning("No window is open to start another one from")
            return false
        }
        let number = nextPending
        nextPending += 1
        pending[number] = (scene, value)
        _ = AndroidPlatform.call(front.view, .openWindow, "\(number)")
        return true
    }

    private static func sceneIndex(id: String?, value: AnyHashable?) -> Int? {
        if let id { return scenes.firstIndex { $0.id == id } }
        if let value {
            return scenes.firstIndex { scene in scene.valueType.map { type(of: value.base) == $0 } ?? false }
        }
        return scenes.firstIndex(where: \.opensAtLaunch)
    }

    private static func open(id: String?, value: AnyHashable?) {
        guard let index = sceneIndex(id: id, value: value) else {
            AndroidLog.warning("openWindow: no scene for id \(id ?? "nil") / value \(value.map { "\($0)" } ?? "nil")")
            return
        }
        windows.removeAll { $0.host == nil }
        // The window in front already shows it.
        if let front = windows.last, front.scene == index, scenes[index].isSingle || front.value == value { return }
        _ = start(index, value: value)
    }

    private static func dismiss(id: String?, value: AnyHashable?) {
        guard let index = sceneIndex(id: id, value: value) else { return }
        close { $0.scene == index && (value == nil || $0.value == value) }
    }

    private static func close(where matches: (OpenWindow) -> Bool) {
        for window in windows where matches(window) {
            if let host = window.host { _ = AndroidPlatform.call(host.view, .closeWindow, nil) }
        }
    }

    /// The front window's host.
    static var frontHost: AndroidHost? { windows.last { $0.host != nil }?.host }

    static func hostWillClose(_ host: AndroidHost) {
        guard let index = windows.firstIndex(where: { $0.host === host }) else { return }
        let window = windows.remove(at: index)
        presented.removeValue(forKey: window.scene)?.onClose()
    }

    /// The host of a new activity: a window being opened, a scene by its index, or the first scene that opens at launch.
    static func makeHost(view: sui_ref, density: CGFloat, scene number: Int32) -> AndroidHost? {
        let window: (scene: Int, value: AnyHashable?)?
        if number >= firstPending {
            window = pending.removeValue(forKey: number)
        } else if number >= 0, Int(number) < scenes.count {
            window = (Int(number), nil)
        } else if number == -2 {
            // An activity of its own for one scene (AutofillActivity). Without that scene, not another one in its place.
            guard let id = AndroidServices.call("window.scene")?[0], let index = scenes.firstIndex(where: { $0.id == id }) else { return nil }
            window = (index, nil)
        } else {
            window = nil
        }
        guard let shown = window ?? (scenes.firstIndex(where: \.opensAtLaunch) ?? scenes.indices.first).map({ ($0, nil) }) else { return nil }
        let description = scenes[shown.scene]
        let host = AndroidHost(view: view, density: density) { backend in description.makeGraphForValue(backend, shown.value) }
        windows.append(OpenWindow(host: host, scene: shown.scene, value: shown.value))
        return host
    }
}

/// Saves the defaults every couple of seconds (swift-corelibs-foundation writes them only on `synchronize()`, which
/// writes only what changed, and posts no change notification). Leaving the app saves them too.
@MainActor
enum DefaultsSaver {
    private static var timer: DispatchSourceTimer?

    static func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
        timer.setEventHandler { UserDefaults.standard.synchronize() }
        timer.resume()
        self.timer = timer
    }
}

enum AndroidSystemProperties {
    static func get(_ name: String) -> String? {
        var buffer = [CChar](repeating: 0, count: 92) // PROP_VALUE_MAX
        let length = __system_property_get(name, &buffer)
        return length > 0 ? String(cString: buffer) : nil
    }
}

// MARK: - Kotlin → Swift (see CSwiftUIAndroid.h)

@MainActor
private func host(_ handle: Int64) -> AndroidHost? {
    guard let pointer = UnsafeRawPointer(bitPattern: Int(handle)) else { return nil }
    return Unmanaged<AndroidHost>.fromOpaque(pointer).takeUnretainedValue()
}

@_cdecl("swiftui_create_host")
public func swiftui_create_host(_ view: sui_ref?, _ density: Float, _ scene: Int32) -> Int64 {
    nonisolated(unsafe) let view = view
    return MainActor.assumeIsolated {
        guard let view, let host = AndroidAppRunner.makeHost(view: view, density: CGFloat(density), scene: scene) else {
            AndroidLog.error("No scene to show (did the library's App.main() run?)")
            return 0
        }
        return Int64(Int(bitPattern: Unmanaged.passRetained(host).toOpaque()))
    }
}

@_cdecl("swiftui_destroy_host")
public func swiftui_destroy_host(_ handle: Int64) {
    MainActor.assumeIsolated {
        guard let pointer = UnsafeRawPointer(bitPattern: Int(handle)) else { return }
        let host = Unmanaged<AndroidHost>.fromOpaque(pointer)
        host.takeUnretainedValue().tearDown()
        host.release()
    }
}

@_cdecl("swiftui_set_size")
public func swiftui_set_size(_ handle: Int64, _ width: Float, _ height: Float) {
    MainActor.assumeIsolated {
        host(handle)?.setSize(CGSize(width: CGFloat(width), height: CGFloat(height)))
        AndroidMainLoop.serviceTimers()
    }
}

@_cdecl("swiftui_set_insets")
public func swiftui_set_insets(_ handle: Int64, _ top: Float, _ left: Float, _ bottom: Float, _ right: Float) {
    // The host view lays the content out inside the insets; nothing to do in the graph yet.
}

@_cdecl("swiftui_set_environment")
public func swiftui_set_environment(_ handle: Int64, _ key: Int32, _ value: Int32) {
    MainActor.assumeIsolated { host(handle)?.setEnvironment(key: key, value: value) }
}

@_cdecl("swiftui_event")
public func swiftui_event(_ handle: Int64, _ node: Int32, _ type: Int32, _ a: Double, _ b: Double, _ c: Double, _ text: UnsafePointer<CChar>?) {
    let string = text.map { String(cString: $0) }
    MainActor.assumeIsolated {
        host(handle)?.handle(node: node, type: type, a: a, b: b, c: c, text: string)
        AndroidMainLoop.serviceTimers()
    }
}

@_cdecl("swiftui_frame")
public func swiftui_frame(_ handle: Int64, _ seconds: Double) {
    MainActor.assumeIsolated {
        host(handle)?.frame()
        AndroidMainLoop.serviceTimers()
    }
}

@_cdecl("swiftui_back")
public func swiftui_back(_ handle: Int64) -> Bool {
    MainActor.assumeIsolated { host(handle)?.back() ?? false }
}

@_cdecl("swiftui_key")
public func swiftui_key(_ handle: Int64, _ code: Int32, _ characters: UnsafePointer<CChar>?, _ modifiers: Int32, _ phase: Int32) -> Bool {
    let string = characters.map { String(cString: $0) } ?? ""
    return MainActor.assumeIsolated {
        let phases: KeyPress.Phases = phase == 2 ? .up : phase == 1 ? .repeat : .down
        let handled = host(handle)?.key(code: code, characters: string, modifiers: modifiers, phase: phases) ?? false
        AndroidMainLoop.serviceTimers()
        return handled
    }
}

@_cdecl("swiftui_timer_fired")
public func swiftui_timer_fired() {
    MainActor.assumeIsolated { AndroidMainLoop.serviceTimers() }
}
#endif
