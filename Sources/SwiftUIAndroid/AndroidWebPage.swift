#if os(Android)
import CSwiftUIAndroid
import Foundation
import _SwiftUICore

/// A page in the system's web view (`android.webkit.WebView`), which `AndroidWebView` shows. For the kits (Platform's
/// `PlatformWebPage`); apps use those.
@MainActor
public final class AndroidWebPage {
    public struct State: Sendable {
        public var url: String
        public var title: String
        public var progress: Double
        public var isLoading: Bool
        public var canGoBack: Bool
        public var canGoForward: Bool
    }

    public var onState: ((State) -> Void)?
    /// The page itself failed to load, and why.
    public var onFailure: ((String) -> Void)?
    /// Whether a navigation the page starts goes ahead: its address, whether it is the main frame's, whether a link was
    /// tapped.
    public var decide: ((_ url: String, _ isMainFrame: Bool, _ isLink: Bool) -> Bool)?

    /// What a script gave `prompt("dev.v57.bridge", message)`, and the address of its frame.
    public var onMessage: ((_ url: String, _ message: String) -> Void)?

    fileprivate let view: AndroidPlatformView
    private var id: Int32 { view.id }
    private var requests: [Int32: (String) -> Void] = [:]
    private var lastRequest: Int32 = 0

    private struct Reference { weak var page: AndroidWebPage? }
    private static var pages: [Int32: Reference] = [:]

    public init() {
        view = AndroidPlatformView(id: sui_web_create())
        Self.pages[view.id] = Reference(page: self)
    }

    deinit {
        let id = view.id
        DispatchQueue.main.async {
            sui_web_command(id, 5)
            MainActor.assumeIsolated { AndroidWebPage.pages[id] = nil }
        }
    }

    /// False where the device has no web view (it can be switched off in the settings).
    public var isAvailable: Bool { id >= 0 }

    public func load(_ url: URL) { sui_web_open(id, url.absoluteString, nil) }
    public func load(html: String, baseURL: URL?) { sui_web_open(id, baseURL?.absoluteString ?? "", html) }
    public func reload() { sui_web_command(id, 1) }
    public func stopLoading() { sui_web_command(id, 2) }
    public func goBack() { sui_web_command(id, 3) }
    public func goForward() { sui_web_command(id, 4) }

    /// Runs `script` in the main frame; its value comes back as JSON (`null` for a script that failed, too).
    public func evaluate(_ script: String, completion: @escaping (_ json: String) -> Void) {
        guard isAvailable else { return completion("null") }
        lastRequest &+= 1
        requests[lastRequest] = completion
        sui_web_evaluate(id, lastRequest, script)
    }

    fileprivate static func handle(id: Int32, kind: Int32, value: Int32, text: String) {
        guard let page = pages[id]?.page else { return }
        switch kind {
        case 1:
            let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let bits = value >> 8
            page.onState?(State(
                url: lines.first.map(String.init) ?? "", title: lines.count > 1 ? String(lines[1]) : "",
                progress: Double(value & 0xFF) / 100, isLoading: bits & 1 != 0, canGoBack: bits & 2 != 0, canGoForward: bits & 4 != 0))
        case 2: page.onFailure?(text)
        case 4:
            let parts = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            page.onMessage?(String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
        case 3: page.requests.removeValue(forKey: value)?(text)
        default: break
        }
    }

    fileprivate static func decide(id: Int32, url: String, isMainFrame: Bool, isLink: Bool) -> Bool {
        pages[id]?.page?.decide?(url, isMainFrame, isLink) ?? true
    }
}

/// An `AndroidWebPage`'s view, at the size it is given.
public struct AndroidWebView: View {
    let page: AndroidWebPage

    public init(page: AndroidWebPage) { self.page = page }

    public var body: some View { AndroidNativeView(view: page.view) }
}

@_cdecl("swiftui_web_event")
public func swiftui_web_event(id: Int32, kind: Int32, value: Int32, text: UnsafePointer<CChar>?) {
    let text = text.map { String(cString: $0) } ?? ""
    MainActor.assumeIsolated { AndroidWebPage.handle(id: id, kind: kind, value: value, text: text) }
}

@_cdecl("swiftui_web_decide")
public func swiftui_web_decide(id: Int32, url: UnsafePointer<CChar>?, isMainFrame: Bool, isLink: Bool) -> Bool {
    let url = url.map { String(cString: $0) } ?? ""
    return MainActor.assumeIsolated { AndroidWebPage.decide(id: id, url: url, isMainFrame: isMainFrame, isLink: isLink) }
}
#endif
