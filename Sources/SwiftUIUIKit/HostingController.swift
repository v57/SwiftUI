#if os(iOS)
import UIKit
import _SwiftUICore

/// A view controller showing a graph; the system's bars follow what its views ask for.
@MainActor
open class GraphHostingController: UIViewController {
    private let makeHost: () -> GraphHostingView
    public private(set) lazy var host: GraphHostingView = makeHost()
    /// Whether it's its window's root, whose colour scheme is the window's.
    var isWindowRoot = false
    private var configuration = WindowConfiguration()

    init(makeHost: @escaping () -> GraphHostingView) {
        self.makeHost = makeHost
        super.init(nibName: nil, bundle: nil)
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    open override func loadView() {
        host.onConfigurationChange = { [weak self] in self?.apply($0) }
        host.backgroundColor = .systemBackground
        view = host
        apply(host.graph.windowConfiguration)
    }

    private func apply(_ configuration: WindowConfiguration) {
        self.configuration = configuration
        let style: UIUserInterfaceStyle = switch configuration.preferredColorScheme {
        case .dark?: .dark
        case .light?: .light
        case nil: .unspecified
        }
        if isWindowRoot, let window = view.window {
            if window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
        } else if overrideUserInterfaceStyle != style {
            overrideUserInterfaceStyle = style
        }
        if let background = configuration.background { host.backgroundColor = UIColor(background) }
        setNeedsStatusBarAppearanceUpdate()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }

    open override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        apply(configuration)
    }

    open override var prefersStatusBarHidden: Bool { configuration.isStatusBarHidden == true }
    open override var prefersHomeIndicatorAutoHidden: Bool { configuration.areSystemOverlaysHidden == true }
}

public struct UIHostingControllerSizingOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let preferredContentSize = UIHostingControllerSizingOptions(rawValue: 1 << 0)
    public static let intrinsicContentSize = UIHostingControllerSizingOptions(rawValue: 1 << 1)
}

/// `UIHostingController` equivalent: a view controller whose view is a SwiftUI hierarchy.
@MainActor
open class UIHostingController<Content: View>: GraphHostingController {
    public var rootView: Content {
        didSet { host.graph.setRootView(rootView) }
    }

    public init(rootView: Content) {
        self.rootView = rootView
        super.init { GraphHostingView { ViewGraph(rootView: rootView, backend: $0) } }
    }

    public convenience init?(coder: NSCoder, rootView: Content) { self.init(rootView: rootView) }

    public required init?(coder: NSCoder) { fatalError("init(coder:) must be implemented in a subclass and call super.init(coder:rootView:)") }

    public var sizingOptions: UIHostingControllerSizingOptions = [] {
        didSet {
            host.sizesToContent = sizingOptions.contains(.intrinsicContentSize)
            updatePreferredSize()
        }
    }

    public var safeAreaRegions: SafeAreaRegions {
        get { host.safeAreaRegions }
        set { host.safeAreaRegions = newValue }
    }

    open func sizeThatFits(in size: CGSize) -> CGSize { host.sizeThatFits(ProposedViewSize(size)) }

    open override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredSize()
    }

    private func updatePreferredSize() {
        guard sizingOptions.contains(.preferredContentSize), isViewLoaded else { return }
        let size = host.sizeThatFits(.unspecified)
        if size != preferredContentSize { preferredContentSize = size }
    }
}
#endif
