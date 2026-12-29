#if os(iOS)
import UIKit
import UniformTypeIdentifiers
@_exported import _SwiftUICore

/// UIKit render backend: one UIView per platform render node, in the tree the renderer keeps. Text is measured and drawn
/// with the same attributed strings, so layout and rendering always agree.
@MainActor
public final class UIKitBackend: RenderBackend {
    /// The view the root is laid out in: inside the window's safe area (`GraphHostingView`).
    public let rootView: UIView
    public var rootHandle: AnyObject { rootView }
    public var tracksSafeArea: Bool { true }
    weak var host: GraphHostingView?
    public func makeNavigationBar() -> (any NavigationBarHost)? { NavigationBarController(host: host) }

    public init(rootView: UIView) {
        Self.install
        self.rootView = rootView
    }

    /// What core asks the platform for, set once.
    private static let install: Void = {
        UIKitText.install()
        UIKitTextAttributeBridge.install()
    }()

    // MARK: Rendering

    public func makeView(for node: RenderNode) -> AnyObject {
        let view: NodeView
        switch node.content {
        case .text: view = TextNodeView()
        case .color: view = ColorNodeView()
        case .shape: view = ShapeNodeView()
        case .image: view = ImageNodeView()
        case .button: view = ButtonNodeView()
        case .toggle: view = ToggleNodeView()
        case .textField: view = TextFieldNodeView()
        case .slider: view = SliderNodeView()
        case .scrollView: view = ScrollNodeView()
        case .effect(.maskSource): view = MaskSourceNodeView()
        case .effect(.blur): view = BlurNodeView()
        case .effect(.popover): view = PopoverNodeView()
        case .effect(.menu(opensOnTap: true, _)): view = MenuNodeView()
        case .effect, .empty: view = EffectNodeView()
        case .datePicker: view = DatePickerNodeView()
        case .colorWell: view = ColorWellNodeView()
        case .drawing: view = CanvasNodeView()
        case .platformView: view = RepresentableHostView()
        case .stepper: view = StepperNodeView()
        case .activityIndicator: view = ActivityNodeView()
        case .tabBar: view = TabBarNodeView()
        }
        view.node = node
        view.nodeFrame = node.frame
        view.show(node.content, backend: self)
        node.actions.attached?(view)
        return view
    }

    public func updateContent(of view: AnyObject, node: RenderNode) {
        (view as! NodeView).show(node.content, backend: self)
        BlurNodeView.changed(view)
    }

    public func setFrame(of view: AnyObject, node: RenderNode) {
        (view as! NodeView).nodeFrame = node.frame
        BlurNodeView.changed(view)
    }

    public func setPresentation(of view: AnyObject, node: RenderNode) {
        (view as! NodeView).applyPresentation(node.presentation)
        BlurNodeView.changed(view)
    }

    public func updateAccessibility(of view: AnyObject, node: RenderNode) {
        (view as! NodeView).applyAccessibility(node.accessibility)
    }

    public func setChildren(of view: AnyObject, node: RenderNode, to children: [AnyObject]) {
        defer { BlurNodeView.changed(view) }
        let container = (view as? NodeView)?.childContainer ?? view as! UIView
        var views = children.map { $0 as! UIView }
        if let effect = view as? EffectNodeView, case .effect(.mask) = node.content {
            // The mask's content stays out of the visible hierarchy: UIKit draws it as the view's mask.
            let source = views.last { $0 is MaskSourceNodeView }
            views.removeAll { $0 is MaskSourceNodeView }
            if effect.mask !== source { effect.mask = source }
            (source as? NodeView)?.remainderAround = effect.pixelRemainder
        }
        if let underlay = (view as? NodeView)?.underlay { views.insert(underlay, at: 0) }
        let current = container.subviews
        if current.count == views.count, zip(current, views).allSatisfy({ $0 === $1 }) { return }
        let kept = Set(views.map(ObjectIdentifier.init))
        for child in current where !kept.contains(ObjectIdentifier(child)) { child.removeFromSuperview() }
        for (index, child) in views.enumerated() {
            let subviews = container.subviews
            if index < subviews.count, subviews[index] === child { continue }
            container.insertSubview(child, at: index)
        }
    }

    public func replaceChildren(of view: AnyObject, node: RenderNode, range: Range<Int>, with children: [AnyObject], all: [AnyObject]) {
        if case .effect(.mask) = node.content { return setChildren(of: view, node: node, to: all) }
        defer { BlurNodeView.changed(view) }
        let container = (view as? NodeView)?.childContainer ?? view as! UIView
        let current = container.subviews
        // Only when the view still holds the list the renderer last gave it.
        guard (view as? NodeView)?.underlay == nil, current.count - range.count + children.count == all.count, range.upperBound <= current.count else {
            return setChildren(of: view, node: node, to: all)
        }
        let inserted = Set(children.map(ObjectIdentifier.init))
        for child in current[range] where !inserted.contains(ObjectIdentifier(child)) { child.removeFromSuperview() }
        var previous: UIView? = range.lowerBound > 0 ? current[range.lowerBound - 1] : nil
        for case let child as UIView in children {
            if let previous { container.insertSubview(child, aboveSubview: previous) } else { container.insertSubview(child, at: 0) }
            previous = child
        }
    }

    // One Core Animation transaction without implicit animations per commit or animation frame.
    private var commitDepth = 0

    public func willCommit() {
        if commitDepth == 0 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }
        commitDepth += 1
    }

    public func didCommit() {
        BlurNodeView.drawPending()
        guard commitDepth > 0 else { return }
        commitDepth -= 1
        if commitDepth == 0 { CATransaction.commit() }
    }

    // MARK: Text metrics

    /// Measured text sizes by text and width: views built again and identical labels skip CoreText.
    private struct MeasureKey: Hashable {
        let text: ResolvedText
        let width: CGFloat
    }
    private var measured: [MeasureKey: CGSize] = [:]
    private static let measuredLimit = 4096

    public func measureText(_ text: ResolvedText, proposal: ProposedViewSize) -> CGSize {
        // Infinite proposals (stack flexibility probes) mean "unconstrained".
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? .greatestFiniteMagnitude
        let key = MeasureKey(text: text, width: width)
        if let size = measured[key] { return size }
        let size = UIKitText.measure(text, width: width)
        if measured.count >= Self.measuredLimit { measured.removeAll(keepingCapacity: true) }
        measured[key] = size
        return size
    }

    public func textLines(_ text: ResolvedText, width: CGFloat) -> [TextLine] {
        let string = UIKitText.attributedString(text)
        let storage = NSTextStorage(attributedString: string)
        let layout = NSLayoutManager(), container = NSTextContainer(size: CGSize(width: width + 0.01, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = text.lineLimit ?? 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        var lines: [TextLine] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, used, _, glyphs, _ in
            let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            guard let characters = Range(range) else { return }
            let baseline = rect.minY + layout.location(forGlyphAt: glyphs.location).y
            // A line's text ends before its break, which would draw as a line of its own.
            let trailing = (string.string as NSString).substring(with: range).reversed().prefix { $0.isNewline }.reduce(0) { $0 + $1.utf16.count }
            lines.append(TextLine(range: characters.lowerBound..<(characters.upperBound - trailing), frame: used, baseline: baseline))
        }
        return withExtendedLifetime(storage) { lines }
    }

    public func unroundedTextWidth(_ text: ResolvedText) -> CGFloat {
        let unlimited = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        return UIKitText.attributedString(text).boundingRect(with: unlimited, options: [.usesLineFragmentOrigin], context: nil).width
    }

    public func firstBaseline(of text: ResolvedText) -> CGFloat {
        // Raised runs (`baselineOffset`) make the line taller above the baseline.
        let raise = max(0, text.baselineOffset, text.runs.map(\.baselineOffset).max() ?? 0)
        return (UIKitText.font(text.font).ascender * UIKitText.pixelScale).rounded() / UIKitText.pixelScale + raise
    }

    /// The AppKit backend's measured formula. A text is as far from the one above as its style's leading says; a font of
    /// a given size has none.
    public func textSpacing(_ font: Font.Resolved) -> TextSpacing? {
        let uiFont = UIKitText.font(font)
        // In whole pixels: thirds of a point on an iPhone, halves on an iPad (as on the Mac)
        let pixels = UIScreen.main.scale == 3 ? max(0, ((font.size - 5.5) / 2.8 + 1e-9).rounded(.down)) / 3 : max(0, ((font.size - 8.5) / 4.25 + 1 + 1e-9).rounded(.down)) / 2
        let above = 1 - uiFont.descender + pixels
        return TextSpacing(above: above, below: above + uiFont.ascender - uiFont.capHeight, leading: font.textStyle.map(Self.leading) ?? 0)
    }

    private static func leading(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle, .title: 2.0 / 3
        case .title3: 4.0 / 3
        case .subheadline: 7.0 / 3
        case .footnote: 8.0 / 3
        case .caption2: 0
        default: 2
        }
    }

    public func imageSize(_ image: ResolvedImage) -> CGSize {
        UIKitImages.image(image)?.size ?? CGSize(width: image.pointSize, height: image.pointSize)
    }

    public func capHeight(_ font: Font.Resolved) -> CGFloat { UIKitText.font(font).capHeight }

    /// The symbol's own capitals are in whole pixels, as in SwiftUI.
    public func symbolLine(_ image: ResolvedImage) -> (baseline: CGFloat, center: CGFloat)? {
        guard let symbol = UIKitImages.image(image), let offset = symbol.baselineOffsetFromBottom else { return nil }
        let scale = UIKitText.pixelScale
        let baseline = ((symbol.size.height - offset) * scale).rounded() / scale
        let capitals = (UIFont.systemFont(ofSize: image.pointSize, weight: UIFont.Weight(CGFloat(image.weight.value))).capHeight * scale).rounded() / scale
        return (baseline, baseline - capitals / 2)
    }

    // MARK: Control metrics

    public func controlMetrics(_ control: ControlKind) -> ControlMetrics {
        var metrics = UIKitControls.metrics(control)
        metrics.design = .modern
        return metrics
    }

    // MARK: Platform services

    public func openURL(_ url: URL) {
        if let application = UIKitApplication.shared { return application.open(url) }
        // An app extension has no application: its context opens the URL, where its kind may.
        rootView.firstViewController?.extensionContext?.open(url)
    }

    public func revealFile(_ url: URL) {
        // The Files app shows a file's folder for this scheme.
        var components = URLComponents(url: url.deletingLastPathComponent(), resolvingAgainstBaseURL: false)
        components?.scheme = "shareddocuments"
        if let url = components?.url { openURL(url) }
    }

    public func readPasteboard() -> [NSItemProvider] { UIPasteboard.general.itemProviders }

    public func readPasteboardString() -> String? { UIPasteboard.general.hasStrings ? UIPasteboard.general.string : nil }

    public func writeToPasteboard(_ items: [Any]) {
        UIPasteboard.general.itemProviders = items.map(Self.itemProvider)
    }

    static func itemProvider(_ item: Any) -> NSItemProvider {
        switch item {
        case let provider as NSItemProvider: provider
        case let string as String: NSItemProvider(object: string as NSString)
        case let url as URL: NSItemProvider(object: url as NSURL)
        case let writing as NSItemProviderWriting: NSItemProvider(object: writing)
        default: NSItemProvider(object: String(describing: item) as NSString)
        }
    }

    public func decodeImage(_ data: Data, scale: CGFloat) -> PlatformImage? {
        // Pixel-based size divided by the requested scale (like SwiftUI's AsyncImage).
        UIImage(data: data, scale: max(scale, 0.01)).map { PlatformImage(object: $0, size: $0.size) }
    }

    public func decodeImage(_ data: Data, maxPixelSize: Int?) async -> PlatformImage? {
        await Task.detached(priority: .userInitiated) { () -> PlatformImage? in
            guard let maxPixelSize else {
                return UIImage(data: data, scale: 1).map { PlatformImage(object: $0.preparingForDisplay() ?? $0, size: $0.size) }
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return PlatformImage(object: UIImage(cgImage: image), size: CGSize(width: image.width, height: image.height))
        }.value
    }

    public func performHapticFeedback(_ feedback: SensoryFeedback) {
        switch feedback.kind {
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error: UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .selection, .alignment, .levelChange: UISelectionFeedbackGenerator().selectionChanged()
        default: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    public func share(_ items: [Any]) {
        guard let presenter = rootView.topViewController else { return }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // An iPad shows it as a popover at the control that was just touched.
        let host = rootView.firstAncestor(GraphHostingView.self)
        let point = host?.lastTouch ?? CGPoint(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY)
        sheet.popoverPresentationController?.sourceView = host ?? presenter.view
        sheet.popoverPresentationController?.sourceRect = CGRect(origin: point, size: CGSize(width: 1, height: 1))
        presenter.present(sheet, animated: true)
    }

    public func presentFileDialog(_ request: FileDialogRequest, completion: @escaping @MainActor ([URL]?) -> Void) {
        guard let presenter = rootView.topViewController else { return completion(nil) }
        UIKitFileDialogs.present(request, from: presenter, completion: completion)
    }
}

/// `UIApplication.shared`, which app extensions may not name: nil there.
@MainActor
enum UIKitApplication {
    static let shared: UIApplication? = {
        guard Bundle.main.bundleURL.pathExtension != "appex" else { return nil }
        return UIApplication.value(forKey: "sharedApplication") as? UIApplication
    }()
}

// MARK: - Controls

@MainActor
enum UIKitControls {
    static let switchSize = UISwitch().intrinsicContentSize
    private static let sliderHeight: CGFloat = 31
    private static let fieldHeight: CGFloat = 34

    /// UIKit's button heights (`UIButton.Configuration.Size`).
    private static let buttonSizes: [ControlSize: ControlMetrics.SizeVariant] = [
        .mini: .init(height: 28, horizontalInset: 10, verticalInset: 5), .small: .init(height: 28, horizontalInset: 10, verticalInset: 5),
        .regular: .init(height: 34, horizontalInset: 12, verticalInset: 7), .large: .init(height: 50, horizontalInset: 20, verticalInset: 15),
        .extraLarge: .init(height: 50, horizontalInset: 20, verticalInset: 15),
    ]

    static func metrics(_ control: ControlKind) -> ControlMetrics {
        switch control {
        case .button(let style):
            switch style {
            case .plain, .borderless, .link: return ControlMetrics()
            default:
                var metrics = ControlMetrics(contentInsets: EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12), minSize: CGSize(width: 0, height: 34))
                metrics.sizeTable = buttonSizes
                metrics.fitsLabel = true
                return metrics
            }
        case .checkbox:
            var metrics = ControlMetrics(minSize: CGSize(width: 24, height: 24))
            metrics.radioSize = CGSize(width: 24, height: 24)
            return metrics
        case .switch:
            var metrics = ControlMetrics(minSize: switchSize)
            // UISwitch has one size.
            metrics.compactSize = switchSize
            return metrics
        case .textField(let style):
            switch style {
            case .automatic, .plain: return ControlMetrics(idealWidth: 120)
            case .roundedBorder, .squareBorder:
                return ControlMetrics(contentInsets: EdgeInsets(top: 0, leading: 7, bottom: 0, trailing: 7), idealWidth: 120, fixedHeight: fieldHeight)
            }
        case .slider: return ControlMetrics(minSize: CGSize(width: 0, height: sliderHeight))
        case let .datePicker(date, time, style):
            let size = pickerSize(date: date, time: time, style: style)
            // A calendar fills the width it gets.
            if style == .graphical, date { return ControlMetrics(minSize: CGSize(width: 280, height: time ? 416.67 : 374.67), idealWidth: 320) }
            return ControlMetrics(minSize: size)
        }
    }

    private struct PickerKey: Hashable {
        let date: Bool, time: Bool, style: DatePickerStyleKind
    }
    private static var pickerSizes: [PickerKey: CGSize] = [:]

    private static func pickerSize(date: Bool, time: Bool, style: DatePickerStyleKind) -> CGSize {
        let key = PickerKey(date: date, time: time, style: style)
        if let size = pickerSizes[key] { return size }
        let picker = UIDatePicker()
        picker.datePickerMode = date && time ? .dateAndTime : date ? .date : .time
        picker.preferredDatePickerStyle = DatePickerNodeView.nativeStyle(style)
        let size = picker.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        pickerSizes[key] = size
        return size
    }
}

// MARK: - Conversions

extension UIColor {
    convenience init(_ color: Color.Resolved) {
        self.init(red: CGFloat(color.red), green: CGFloat(color.green), blue: CGFloat(color.blue), alpha: CGFloat(color.opacity))
    }
}

extension UIView {
    /// The view controller the view belongs to.
    var firstViewController: UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }

    /// The controller to present from: the one in front in the view's window.
    var topViewController: UIViewController? {
        var controller = window?.rootViewController ?? firstViewController
        while let presented = controller?.presentedViewController, !presented.isBeingDismissed { controller = presented }
        return controller
    }

    /// The host the view is drawn by, also from a popover's content.
    var graphHost: GraphHostingView? { firstAncestor(GraphHostingView.self) ?? firstAncestor(NodeView.self)?.backend?.host }

    func firstAncestor<T: UIView>(_ type: T.Type) -> T? {
        var view: UIView? = self
        while let current = view {
            if let found = current as? T { return found }
            view = current.superview
        }
        return nil
    }
}
#endif
