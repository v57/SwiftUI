#if os(iOS)
import UIKit
import UniformTypeIdentifiers
import _SwiftUICore

// UIKit's and Core Graphics' types in SwiftUI's, and back.

extension Image {
    public init(uiImage: UIImage) { self.init(_platformImage: PlatformImage(object: uiImage, size: uiImage.size)) }

    public init(_ cgImage: CGImage, scale: CGFloat, orientation: Image.Orientation = .up, label: Text) {
        self = Image(uiImage: UIImage(cgImage: cgImage, scale: scale, orientation: UIImage.Orientation(orientation)))._labeled(label)
    }

    public init(decorative cgImage: CGImage, scale: CGFloat, orientation: Image.Orientation = .up) {
        self = Image(uiImage: UIImage(cgImage: cgImage, scale: scale, orientation: UIImage.Orientation(orientation)))._labeled(nil)
    }
}

extension UIImage.Orientation {
    public init(_ orientation: Image.Orientation) {
        self = switch orientation {
        case .up: .up
        case .upMirrored: .upMirrored
        case .down: .down
        case .downMirrored: .downMirrored
        case .left: .left
        case .leftMirrored: .leftMirrored
        case .right: .right
        case .rightMirrored: .rightMirrored
        }
    }
}

extension Color {
    @_disfavoredOverload
    public init(_ color: UIColor) { self.init(uiColor: color) }

    /// A color from a UIKit color; dynamic ones keep their light and dark values.
    public init(uiColor: UIColor) {
        func resolve(_ style: UIUserInterfaceStyle) -> Color.Resolved {
            Color.Resolved(uiColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)))
        }
        self.init(_light: resolve(.light), dark: resolve(.dark))
    }
}

extension UIColor {
    /// A UIKit color for a SwiftUI color, light and dark.
    public convenience init(_ color: Color) {
        func resolve(_ scheme: ColorScheme) -> Color.Resolved {
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            return color.resolve(in: environment)
        }
        let light = resolve(.light), dark = resolve(.dark)
        if light == dark { self.init(light) } else { self.init { UIColor($0.userInterfaceStyle == .dark ? dark : light) } }
    }
}

extension Font {
    /// A font from a UIKit font (by name and size).
    public init(_ font: UIFont) {
        let descriptor = font.fontDescriptor
        guard font.fontName.hasPrefix(".") else {
            self = .custom(font.fontName, fixedSize: font.pointSize)
            return
        }
        // The system's fonts have no name to ask for.
        let traits = descriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
        let weight = (traits?[.weight] as? NSNumber).map(Self.weight) ?? .regular
        self = .system(size: font.pointSize, weight: weight, design: descriptor.symbolicTraits.contains(.traitMonoSpace) ? .monospaced : .default)
        if descriptor.symbolicTraits.contains(.traitItalic) { self = self.italic() }
    }

    private static func weight(_ value: NSNumber) -> Font.Weight {
        let all: [Font.Weight] = [.ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black]
        return all.min { abs($0.value - value.doubleValue) < abs($1.value - value.doubleValue) } ?? .regular
    }

    public init(_ font: CTFont) { self.init(font as UIFont) }
}

/// Reads UIKit's attributed-string keys for `Text(AttributedString)`.
enum UIKitTextAttributeBridge {
    static func install() {
        TextAttributes.platformBridge = { substring in
            var styles: [TextAttributes.PlatformStyle] = []
            guard let run = substring.runs.first else { return styles }
            typealias UI = AttributeScopes.UIKitAttributes
            typealias Own = SwiftUITextAttributes
            if run[Own.UnderlineStyleAttribute.self] != nil || run[UI.UnderlineStyleAttribute.self] != nil { styles.append(.underline) }
            if run[Own.StrikethroughStyleAttribute.self] != nil || run[UI.StrikethroughStyleAttribute.self] != nil { styles.append(.strikethrough) }
            if let tracking = run[Own.TrackingAttribute.self] ?? run[Own.KerningAttribute.self] ?? run[UI.TrackingAttribute.self] ?? run[UI.KernAttribute.self] { styles.append(.tracking(tracking)) }
            if let offset = run[Own.BaselineOffsetAttribute.self] ?? run[UI.BaselineOffsetAttribute.self] { styles.append(.baselineOffset(offset)) }
            return styles
        }
    }
}

/// Declared here (a module importing UIKit) so they come before the SDK's SwiftUI attribute keys, which UIKit makes
/// visible but apps with this SwiftUI don't link.
public enum SwiftUITextAttributes {
    public enum TrackingAttribute: AttributedStringKey { public typealias Value = CGFloat; public static let name = "SwiftUI.Tracking" }
    public enum KerningAttribute: AttributedStringKey { public typealias Value = CGFloat; public static let name = "SwiftUI.Kerning" }
    public enum BaselineOffsetAttribute: AttributedStringKey { public typealias Value = CGFloat; public static let name = "SwiftUI.BaselineOffset" }
    public enum UnderlineStyleAttribute: AttributedStringKey { public typealias Value = Text.LineStyle; public static let name = "SwiftUI.UnderlineStyle" }
    public enum StrikethroughStyleAttribute: AttributedStringKey { public typealias Value = Text.LineStyle; public static let name = "SwiftUI.StrikethroughStyle" }
}

extension AttributeScopes {
    public struct SwiftUIUIKitAttributes: AttributeScope {
        public let font: TextAttributes.FontAttribute
        public let foregroundColor: TextAttributes.ForegroundColorAttribute
        public let backgroundColor: TextAttributes.BackgroundColorAttribute
        public let tracking: SwiftUITextAttributes.TrackingAttribute
        public let kern: SwiftUITextAttributes.KerningAttribute
        public let baselineOffset: SwiftUITextAttributes.BaselineOffsetAttribute
        public let underlineStyle: SwiftUITextAttributes.UnderlineStyleAttribute
        public let strikethroughStyle: SwiftUITextAttributes.StrikethroughStyleAttribute
        public let swiftUI: SwiftUIAttributes
    }
}

// One per attribute, not generic: the SDK's SwiftUI scope, which UIKit makes visible, has the same names, and only a more
// specific subscript comes before its generic one.
extension AttributeDynamicLookup {
    public subscript(dynamicMember keyPath: KeyPath<AttributeScopes.SwiftUIUIKitAttributes, TextAttributes.FontAttribute>) -> TextAttributes.FontAttribute { self[TextAttributes.FontAttribute.self] }
    public subscript(dynamicMember keyPath: KeyPath<AttributeScopes.SwiftUIUIKitAttributes, TextAttributes.ForegroundColorAttribute>) -> TextAttributes.ForegroundColorAttribute { self[TextAttributes.ForegroundColorAttribute.self] }
    public subscript(dynamicMember keyPath: KeyPath<AttributeScopes.SwiftUIUIKitAttributes, TextAttributes.BackgroundColorAttribute>) -> TextAttributes.BackgroundColorAttribute { self[TextAttributes.BackgroundColorAttribute.self] }
    public subscript(dynamicMember keyPath: KeyPath<AttributeScopes.SwiftUIUIKitAttributes, SwiftUITextAttributes.TrackingAttribute>) -> SwiftUITextAttributes.TrackingAttribute { self[SwiftUITextAttributes.TrackingAttribute.self] }
    public subscript(dynamicMember keyPath: KeyPath<AttributeScopes.SwiftUIUIKitAttributes, SwiftUITextAttributes.KerningAttribute>) -> SwiftUITextAttributes.KerningAttribute { self[SwiftUITextAttributes.KerningAttribute.self] }
    public subscript(dynamicMember keyPath: KeyPath<AttributeScopes.SwiftUIUIKitAttributes, SwiftUITextAttributes.BaselineOffsetAttribute>) -> SwiftUITextAttributes.BaselineOffsetAttribute { self[SwiftUITextAttributes.BaselineOffsetAttribute.self] }
    public subscript(dynamicMember keyPath: KeyPath<AttributeScopes.SwiftUIUIKitAttributes, SwiftUITextAttributes.UnderlineStyleAttribute>) -> SwiftUITextAttributes.UnderlineStyleAttribute { self[SwiftUITextAttributes.UnderlineStyleAttribute.self] }
    public subscript(dynamicMember keyPath: KeyPath<AttributeScopes.SwiftUIUIKitAttributes, SwiftUITextAttributes.StrikethroughStyleAttribute>) -> SwiftUITextAttributes.StrikethroughStyleAttribute { self[SwiftUITextAttributes.StrikethroughStyleAttribute.self] }
}

// MARK: - ImageRenderer

/// Renders a view into an image (laid out at `proposedSize`, rasterized at `scale`).
@MainActor
public final class ImageRenderer<Content: View>: ObservableObject {
    public var content: Content
    public var label: String?
    public var proposedSize: ProposedViewSize = .unspecified
    public var scale: CGFloat = 1
    public var isOpaque = false
    public var colorMode: ColorRenderingMode = .nonLinear

    public init(content view: Content) { content = view }

    private func withHost<T>(_ body: (GraphHostingView, CGSize) -> T) -> T? {
        let content = content
        let host = GraphHostingView { ViewGraph(rootView: content, backend: $0) }
        host.tracksSafeArea = false
        let fitting = host.sizeThatFits(proposedSize)
        guard fitting.width > 0, fitting.height > 0 else { return nil }
        host.frame = CGRect(origin: .zero, size: fitting)
        host.layoutIfNeeded()
        host.graph.update()
        return body(host, fitting)
    }

    /// The rendered image (nil when the view has no size).
    public var uiImage: UIImage? {
        withHost { host, size in
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = isOpaque
            return UIGraphicsImageRenderer(size: size, format: format).image { host.layer.render(in: $0.cgContext) }
        }
    }

    public var cgImage: CGImage? { uiImage?.cgImage }

    /// Draws the view into a context the caller provides (e.g. a PDF's).
    public func render(rasterizationScale: CGFloat = 1, renderer: (CGSize, (CGContext) -> Void) -> Void) {
        _ = withHost { host, size in
            renderer(size) { context in
                context.saveGState()
                // Core Graphics counts up from the bottom, layers down from the top.
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
                host.layer.render(in: context)
                context.restoreGState()
            }
        }
    }
}

// MARK: - Files

/// Open and save panels for `fileImporter` and `fileExporter`.
@MainActor
enum UIKitFileDialogs {
    private final class Delegate: NSObject, UIDocumentPickerDelegate {
        let completion: @MainActor ([URL]?) -> Void
        init(_ completion: @escaping @MainActor ([URL]?) -> Void) { self.completion = completion }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }

        private func finish(_ urls: [URL]?) {
            UIKitFileDialogs.current = nil
            completion(urls)
        }
    }

    /// The picker keeps no delegate.
    private static var current: Delegate?

    static func present(_ request: FileDialogRequest, from presenter: UIViewController, completion: @escaping @MainActor ([URL]?) -> Void) {
        let picker: UIDocumentPickerViewController
        var types = request.contentTypes.compactMap { UTType($0) }
        switch request.kind {
        case .open:
            if request.canChooseDirectories, !types.contains(.folder) { types.append(.folder) }
            picker = UIDocumentPickerViewController(forOpeningContentTypes: types.isEmpty ? [.item] : types)
            picker.allowsMultipleSelection = request.allowsMultipleSelection
        case .save:
            // The picker moves a file that is there already: an empty one, for the app to write where it lands.
            var name = request.defaultFilename ?? "Untitled"
            if (name as NSString).pathExtension.isEmpty, let suffix = types.first?.preferredFilenameExtension { name += "." + suffix }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let url = folder.appendingPathComponent(name)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data().write(to: url)
            } catch {
                return completion(nil)
            }
            picker = UIDocumentPickerViewController(forExporting: [url], asCopy: false)
        }
        picker.shouldShowFileExtensions = request.options.showsFileExtensions ?? true
        picker.directoryURL = request.options.defaultDirectory
        let delegate = Delegate(completion)
        current = delegate
        picker.delegate = delegate
        presenter.present(picker, animated: true)
    }
}
#endif
