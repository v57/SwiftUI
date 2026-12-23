#if os(Android)
import Foundation
import CSwiftUIAndroid
import SwiftUIPortability
@_exported import _SwiftUICore

/// The Swift side of one Android view (the backend's view handle). The Kotlin view lives in
/// `HostView.views[id]`; releasing the handle destroys it.
@MainActor
final class AndroidView {
    let id: Int32
    let kind: ViewKind
    weak var node: RenderNode?
    /// Last children sent (skips unchanged `setChildren`).
    var children: [Int32] = []
    let releaseQueue: ReleaseQueue

    init(id: Int32, kind: ViewKind, releaseQueue: ReleaseQueue) {
        self.id = id
        self.kind = kind
        self.releaseQueue = releaseQueue
    }

    nonisolated deinit {
        releaseQueue.append(id)
    }
}

/// View ids whose handles were released (deinit isn't main-actor isolated); destroyed with the
/// next batch.
final class ReleaseQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [Int32] = []

    func append(_ id: Int32) {
        lock.lock(); ids.append(id); lock.unlock()
    }

    func take() -> [Int32] {
        lock.lock(); defer { lock.unlock() }
        let taken = ids
        ids.removeAll()
        return taken
    }
}

/// An image decoded by the host (`decodeImage`), referenced by id; released with the handle.
final class AndroidBitmap {
    let id: Int32
    init(id: Int32) { self.id = id }

    /// Bitmaps made from `CGImage`s (the CoreGraphics stand-in's), by image.
    private nonisolated(unsafe) static var converted: [ObjectIdentifier: (image: Weak, bitmap: AndroidBitmap)] = [:]
    private final class Weak { weak var object: AnyObject?; init(_ object: AnyObject) { self.object = object } }

    /// The host bitmap of a platform image's object: a decoded bitmap, or a `CGImage` sent to the host the first time
    /// it is drawn: its pixels as they are when they're BGRA already (video frames, many a second), otherwise as PNG.
    static func bitmap(for object: AnyObject) -> AndroidBitmap? {
        if let bitmap = object as? AndroidBitmap { return bitmap }
        guard let image = object as? CGImage else { return nil }
        let key = ObjectIdentifier(image)
        if let entry = converted[key], entry.image.object === image { return entry.bitmap }
        converted = converted.filter { $0.value.image.object != nil }
        var id = image._withBGRABytes({ bytes, bytesPerRow, opaque in
            sui_pixel_image(bytes.baseAddress, Int32(image.width), Int32(image.height), Int32(bytesPerRow), opaque)
        }) ?? -1
        if id < 0 {
            var size: (Int32, Int32) = (0, 0)
            id = image._pngData().withUnsafeBytes { buffer in
                withUnsafeMutablePointer(to: &size) { pointer in
                    pointer.withMemoryRebound(to: Int32.self, capacity: 2) { sui_decode_image(buffer.baseAddress, Int32(buffer.count), $0) }
                }
            }
        }
        guard id >= 0 else { return nil }
        let bitmap = AndroidBitmap(id: id)
        converted[key] = (Weak(image), bitmap)
        return bitmap
    }

    deinit {
        let id = self.id
        DispatchQueue.main.async { sui_release_image(id) }
    }
}

/// A native Android view embedded with a representable, referenced by id.
final class AndroidPlatformView: Sendable {
    let id: Int32
    init(id: Int32) { self.id = id }
}

/// Android render backend: one `android.view.View` per platform render node, positioned
/// absolutely by SwiftUI's layout (dp = pt). Changes are encoded into a command buffer and
/// applied by the Kotlin host once per commit; text is measured with `StaticLayout` (the same
/// engine that draws it).
@MainActor
public final class AndroidBackend: RenderBackend {
    let hostView: sui_ref
    let density: CGFloat
    private var commands = ByteWriter(capacity: 16 * 1024)
    let fileDialogs = AndroidFileDialogs()
    private let releaseQueue = ReleaseQueue()
    private var nextID: Int32 = 1
    private let root: AndroidView
    /// Views by id, for routing events back to their nodes.
    private var views: [Int32: WeakView] = [:]

    struct WeakView { weak var view: AndroidView? }

    public var rootHandle: AnyObject { root }

    init(hostView: sui_ref, density: CGFloat) {
        self.hostView = hostView
        self.density = density
        root = AndroidView(id: 0, kind: .container, releaseQueue: releaseQueue)
        views[0] = WeakView(view: root)
        AndroidText.install()
        AndroidPaths.install()
    }

    func node(for id: Int32) -> RenderNode? { views[id]?.view?.node }

    // MARK: Rendering

    public func makeView(for node: RenderNode) -> AnyObject {
        let kind = ViewKind(node.content)
        let view = AndroidView(id: nextID, kind: kind, releaseQueue: releaseQueue)
        nextID &+= 1
        view.node = node
        views[view.id] = WeakView(view: view)
        commands.u8(Op.create.rawValue)
        commands.i32(view.id)
        commands.u8(kind.rawValue)
        encodeContent(of: view, node: node)
        encodeFrame(of: view, node: node)
        if !node.presentation.isIdentity { setPresentation(of: view, node: node) }
        return view
    }

    public func updateContent(of view: AnyObject, node: RenderNode) {
        encodeContent(of: view as! AndroidView, node: node)
    }

    private func encodeContent(of view: AndroidView, node: RenderNode) {
        commands.u8(Op.content.rawValue)
        commands.i32(view.id)
        commands.u8(view.kind.rawValue)
        commands.content(node.content, actions: node.actions)
    }

    public func setFrame(of view: AnyObject, node: RenderNode) {
        encodeFrame(of: view as! AndroidView, node: node)
    }

    private func encodeFrame(of view: AndroidView, node: RenderNode) {
        let frame = node.frame
        commands.u8(Op.frame.rawValue)
        commands.i32(view.id)
        commands.f32(frame.minX); commands.f32(frame.minY); commands.f32(frame.width); commands.f32(frame.height)
    }

    public func setChildren(of view: AnyObject, node: RenderNode, to children: [AnyObject]) {
        let view = view as! AndroidView
        let ids = children.map { ($0 as! AndroidView).id }
        guard ids != view.children else { return }
        view.children = ids
        commands.u8(Op.children.rawValue)
        commands.i32(view.id)
        commands.i32(ids.count)
        for id in ids { commands.i32(id) }
    }

    public func setPresentation(of view: AnyObject, node: RenderNode) {
        let view = view as! AndroidView
        let p = node.presentation
        commands.u8(Op.presentation.rawValue)
        commands.i32(view.id)
        commands.f32(p.opacity)
        commands.f32(p.scale.width); commands.f32(p.scale.height)
        commands.f32(p.anchor.x); commands.f32(p.anchor.y)
        commands.f32(p.offset.width); commands.f32(p.offset.height)
        commands.f32(p.rotationDegrees)
    }

    public func updateAccessibility(of view: AnyObject, node: RenderNode) {
        guard let properties = node.accessibility else { return }
        let view = view as! AndroidView
        commands.u8(Op.accessibility.rawValue)
        commands.i32(view.id)
        commands.bool(properties.isHidden)
        commands.string(properties.label)
        commands.string(properties.value)
        commands.string(properties.hint)
        commands.string(properties.identifier)
        commands.i32(Int32(truncatingIfNeeded: properties.traits.rawValue))
        commands.bool(properties.headingLevel != nil || properties.traits.contains(.isHeader))
        let children: UInt8 = switch properties.children {
        case nil: 0
        case .ignore: 1
        case .contain: 2
        case .combine: 3
        }
        commands.u8(children)
        commands.u8(properties.isOn.map { $0 ? 2 : 1 } ?? 0)
        commands.bool(properties.isDisabled)
        // Performed by their place in the list (AndroidHost.Event.accessibilityAction).
        commands.i32(Int32(properties.actions.count))
        for action in properties.actions {
            let (kind, name): (UInt8, String?) = switch action.kind {
            case .standard(.default): (1, nil)
            case .standard(.escape): (2, nil)
            case .standard(.delete): (3, "Delete")
            case .standard(.showMenu): (4, nil)
            case .standard(.magicTap): (0, nil)
            case .adjust(.increment), .scroll(.bottom), .scroll(.trailing): (5, nil)
            case .adjust(.decrement), .scroll(.top), .scroll(.leading): (6, nil)
            case .zoom(.zoomIn): (3, "Zoom In")
            case .zoom(.zoomOut): (3, "Zoom Out")
            case .named(let name): (3, name)
            }
            commands.u8(kind)
            commands.string(name)
        }
    }

    public func didCommit() { flush() }

    /// Sends the pending commands to the host (one JNI call).
    func flush() {
        let released = releaseQueue.take()
        for id in released {
            views[id] = nil
            commands.u8(Op.destroy.rawValue)
            commands.i32(id)
        }
        guard !commands.isEmpty else { return }
        AndroidPerf.measure(.apply) {
            commands.withBytes { buffer in
                sui_host_apply(hostView, buffer.baseAddress, Int32(buffer.count))
            }
        }
        commands.reset()
    }

    // MARK: Metrics

    private var textCache: [TextCacheKey: SIMD4<Float>] = [:]

    struct TextCacheKey: Hashable {
        let text: ResolvedText
        let width: Float
    }

    /// width, height, first baseline, line height (dp).
    private func textMetrics(_ text: ResolvedText, width: CGFloat?) -> SIMD4<Float> {
        let maxWidth = width.flatMap { $0.isFinite ? Float($0) : nil } ?? -1
        var key = text
        // Colors don't change the layout.
        key.color = Color.Resolved(red: 0, green: 0, blue: 0)
        key.contentTransition = .interpolate
        let cacheKey = TextCacheKey(text: key, width: maxWidth)
        if let cached = textCache[cacheKey] { return cached }
        if textCache.count > 4096 { textCache.removeAll(keepingCapacity: true) }
        var spec = ByteWriter(capacity: 256)
        spec.text(text)
        var out: (Float, Float, Float, Float) = (0, 0, 0, 0)
        AndroidPerf.measure(.measureText) {
            spec.withBytes { buffer in
                withUnsafeMutablePointer(to: &out) { pointer in
                    pointer.withMemoryRebound(to: Float.self, capacity: 4) { floats in
                        sui_measure_text(buffer.baseAddress, Int32(buffer.count), maxWidth, floats)
                    }
                }
            }
        }
        let result = SIMD4<Float>(out.0, out.1, out.2, out.3)
        textCache[cacheKey] = result
        return result
    }

    public func measureText(_ text: ResolvedText, proposal: ProposedViewSize) -> CGSize {
        let metrics = textMetrics(text, width: proposal.width)
        var height = CGFloat(metrics.y)
        if let minimumLines = text.minimumLines, minimumLines > 1 {
            height = max(height, CGFloat(minimumLines) * CGFloat(metrics.w))
        }
        return CGSize(width: ceilToPixel(CGFloat(metrics.x)), height: ceilToPixel(height))
    }

    public func unroundedTextWidth(_ text: ResolvedText) -> CGFloat {
        CGFloat(textMetrics(text, width: nil).x)
    }

    public func firstBaseline(of text: ResolvedText) -> CGFloat {
        CGFloat(textMetrics(text, width: nil).z)
    }

    func ceilToPixel(_ value: CGFloat) -> CGFloat {
        (value * density - 0.001).rounded(.up) / density
    }

    public func imageSize(_ image: ResolvedImage) -> CGSize {
        switch image.source {
        case .system:
            // Material Symbols are square glyphs on a 24-unit grid.
            let side = SymbolFont.glyphSize(image).rounded()
            return CGSize(width: side, height: side)
        case .named(let name):
            return AndroidImages.size(named: name, host: hostView) ?? CGSize(width: image.pointSize, height: image.pointSize)
        case .platform(let platform):
            return platform.size
        }
    }

    public func controlMetrics(_ control: ControlKind) -> ControlMetrics {
        AndroidControls.metrics(control, host: hostView)
    }

    // MARK: Platform services

    public func openURL(_ url: URL) {
        _ = AndroidPlatform.call(hostView, .openURL, url.absoluteString)
    }

    public func revealFile(_ url: URL) {
        _ = AndroidPlatform.call(hostView, .reveal, url.absoluteString)
    }

    public func presentFileDialog(_ request: FileDialogRequest, completion: @escaping @MainActor ([URL]?) -> Void) {
        fileDialogs.present(request, host: hostView, completion: completion)
    }

    public func performHapticFeedback(_ feedback: SensoryFeedback) {
        _ = AndroidPlatform.call(hostView, .haptic, "\(feedback.kind)")
    }

    public func share(_ items: [Any]) {
        let text = items.map { item -> String in
            if let url = item as? URL { return url.absoluteString }
            return "\(item)"
        }.joined(separator: "\n")
        _ = AndroidPlatform.call(hostView, .share, text)
    }

    public func writeToPasteboard(_ items: [Any]) {
        let text = items.compactMap { item -> String? in
            if let string = item as? String { return string }
            if let url = item as? URL { return url.absoluteString }
            return nil
        }.joined(separator: "\n")
        _ = AndroidPlatform.call(hostView, .copy, text)
    }

    public func decodeImage(_ data: Data, scale: CGFloat) -> PlatformImage? {
        var size: (Int32, Int32) = (0, 0)
        let id = data.withUnsafeBytes { buffer in
            withUnsafeMutablePointer(to: &size) { pointer in
                pointer.withMemoryRebound(to: Int32.self, capacity: 2) { sui_decode_image(buffer.baseAddress, Int32(buffer.count), $0) }
            }
        }
        guard id >= 0 else { return nil }
        // Pixel size divided by the requested scale (like SwiftUI's AsyncImage).
        let scale = max(scale, 0.01)
        return PlatformImage(object: AndroidBitmap(id: id), size: CGSize(width: CGFloat(size.0) / scale, height: CGFloat(size.1) / scale))
    }

    public func decodeImage(_ data: Data, maxPixelSize: Int?) async -> PlatformImage? {
        let answer = await Task.detached(priority: .userInitiated) {
            AndroidServices.call("pictures.bitmap", [String(maxPixelSize ?? 0)], bytes: data)
        }.value
        guard let answer, let id = Int32(answer[0]), let width = Double(answer[1]), let height = Double(answer[2]) else { return nil }
        return PlatformImage(object: AndroidBitmap(id: id), size: CGSize(width: width, height: height))
    }

    public func readPasteboard() -> [NSItemProvider] {
        guard let text = AndroidPlatform.call(hostView, .paste, nil) else { return [] }
        return [NSItemProvider(object: text)]
    }
}

/// Synchronous host calls (`HostView.platform(op, argument)`).
enum AndroidPlatform {
    enum Op: Int32 {
        case openURL = 1, haptic, share, copy, paste, controlMetrics, imageSize, showKeyboard, hideKeyboard, setTitle, setToolbar
        case openWindow, closeWindow
        /// The app bar hidden or not, the window's background (light, dark: "r,g,b") and its colour scheme ("dark",
        /// "light", or empty for the system's), a line each.
        case configureWindow
        /// Non-nil when the picker opened (AndroidFileDialogs).
        case fileDialog
        case reveal
        /// The keyboard without a text field (AndroidKeyboard): "1" or "0".
        case typing
        /// "node,x,y": the answer to a scroll view's `scrollRest`.
        case scrollTo
        /// "node", then what other apps get of the drag, a line each ("text:…", "url:…", "file:///…").
        case startDrag
    }

    @MainActor
    static func call(_ host: sui_ref, _ op: Op, _ argument: String?) -> String? {
        let result: UnsafeMutablePointer<CChar>?
        if let argument {
            result = argument.withCString { sui_host_platform(host, op.rawValue, $0) }
        } else {
            result = sui_host_platform(host, op.rawValue, nil)
        }
        guard let result else { return nil }
        defer { free(result) }
        return String(cString: result)
    }
}

/// Logcat (tag SwiftUI).
public enum AndroidLog {
    public static func info(_ message: String) { sui_log(4, message) }
    public static func warning(_ message: String) { sui_log(5, message) }
    public static func error(_ message: String) { sui_log(6, message) }
}
#endif
