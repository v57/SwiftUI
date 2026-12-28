#if os(iOS)
import UIKit
import _SwiftUICore

/// Holds the bar and the search field under it, between the root's views and its presentations.
final class NavigationBarView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { subviews.contains { $0.frame.contains(point) } }
}

/// The native navigation bar over a root with navigation: its title, back button and toolbar items. Apps that draw
/// their own bar hide it (`toolbar(.hidden, for: .navigationBar)`).
@MainActor
final class NavigationBarController: NSObject, UINavigationBarDelegate {
    private unowned let host: GraphHostingView
    private var toolbar = WindowToolbar()
    /// In the host's root view, whose origin is the safe area's
    let view = NavigationBarView()
    private var bar: UINavigationBar?
    private let item = UINavigationItem()
    private var searchHost: GraphHostingView?
    private var hosted: [String: GraphHostingView] = [:]
    private var backRecognizer: UIScreenEdgePanGestureRecognizer?

    var title: String? { didSet { if title != oldValue { item.title = title } } }
    var subtitle: String? { didSet { if subtitle != oldValue { refreshSubtitle() } } }
    var isHidden = false { didSet { if isHidden != oldValue { rebuild() } } }
    var isBackgroundHidden = false { didSet { if isBackgroundHidden != oldValue { applyBackground() } } }

    init(host: GraphHostingView) { self.host = host }

    private static let backID = "navigation.back"
    private static let leading: Set<ToolbarItemPlacement> = [.navigation, .cancellationAction, .topBarLeading]

    func show(_ toolbar: WindowToolbar) {
        self.toolbar = toolbar
        rebuild()
    }

    private var isShown: Bool { !isHidden && !toolbar.isEmpty }

    private func rebuild() {
        updateBackSwipe()
        guard isShown else {
            if let bar {
                bar.removeFromSuperview()
                searchHost?.removeFromSuperview()
                self.bar = nil
                searchHost = nil
                hosted = [:]
                host.setNeedsLayout()
            }
            return
        }
        if bar == nil {
            let bar = UINavigationBar()
            bar.delegate = self
            bar.setItems([item], animated: false)
            view.addSubview(bar)
            self.bar = bar
            applyBackground()
            host.setNeedsLayout()
        }
        let entries = toolbar.items.filter { $0.search == nil }
        let kept = Set(entries.map(\.id))
        hosted = hosted.filter { kept.contains($0.key) }
        var leading = entries.filter { Self.leading.contains($0.placement) }.map(barItem)
        if toolbar.chrome.hasSidebar, !toolbar.chrome.removesSidebarToggle, let toggle = toolbar.chrome.toggleSidebar {
            let button = UIBarButtonItem(primaryAction: UIAction(image: UIImage(systemName: "sidebar.leading")) { _ in toggle() })
            button.accessibilityLabel = "Toggle Sidebar"
            leading.insert(button, at: 0)
        }
        item.leftBarButtonItems = leading
        // UIKit lists them from the right.
        item.rightBarButtonItems = entries.filter { !Self.leading.contains($0.placement) && $0.placement != .principal }.map(barItem).reversed()
        item.titleView = entries.first { $0.placement == .principal }.map { contentView($0) }
        item.title = toolbar.chrome.removesTitle ? nil : title
        refreshSubtitle()
        showSearch(toolbar.items.first { $0.search != nil })
    }

    private func refreshSubtitle() {
        guard #available(iOS 26.0, *) else { return }
        item.subtitle = subtitle
    }

    private func applyBackground() {
        guard let bar else { return }
        let appearance = UINavigationBarAppearance()
        if isBackgroundHidden { appearance.configureWithTransparentBackground() } else { appearance.configureWithDefaultBackground() }
        bar.standardAppearance = appearance
        bar.scrollEdgeAppearance = appearance
        bar.compactAppearance = appearance
    }

    private func barItem(_ entry: ToolbarEntry) -> UIBarButtonItem {
        guard let button = entry.button else { return UIBarButtonItem(customView: contentView(entry)) }
        let action = UIAction(title: button.systemImage == nil ? button.title ?? "" : "", image: button.systemImage.flatMap { UIImage(systemName: $0) }) { [weak self] _ in
            button.action()
            self?.host.graph.update()
        }
        let item = UIBarButtonItem(primaryAction: action)
        item.isEnabled = button.isEnabled
        item.accessibilityLabel = button.title ?? button.help
        item.accessibilityHint = button.help
        if entry.placement == .confirmationAction { item.style = .done }
        return item
    }

    private func contentView(_ entry: ToolbarEntry) -> UIView {
        let content = AnyView(entry.content.environment(\.self, entry.environment))
        if let view = hosted[entry.id] {
            view.graph.setRootView(content)
            view.invalidateIntrinsicContentSize()
            return view
        }
        let view = GraphHostingView { ViewGraph(rootView: content, backend: $0) }
        view.tracksSafeArea = false
        view.sizesToContent = true
        hosted[entry.id] = view
        return view
    }

    private func showSearch(_ entry: ToolbarEntry?) {
        guard let entry else {
            if searchHost != nil {
                searchHost?.removeFromSuperview()
                searchHost = nil
                host.setNeedsLayout()
            }
            return
        }
        let content = AnyView(entry.content.environment(\.self, entry.environment).padding(.horizontal, 16))
        if let searchHost { return searchHost.graph.setRootView(content) }
        let view = GraphHostingView { ViewGraph(rootView: content, backend: $0) }
        view.tracksSafeArea = false
        view.backgroundColor = .clear
        self.view.addSubview(view)
        searchHost = view
        host.setNeedsLayout()
    }

    /// Lays the bar out at the top of the safe area; returns its height.
    func layout(width: CGFloat) -> CGFloat {
        guard let bar else { return 0 }
        let height = max(44, bar.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        bar.frame = CGRect(x: 0, y: 0, width: width, height: height)
        var bottom = height
        if let searchHost {
            let fits = max(36, searchHost.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
            searchHost.frame = CGRect(x: 0, y: bottom, width: width, height: fits + 8)
            bottom = searchHost.frame.maxY
        }
        view.frame = CGRect(x: 0, y: 0, width: width, height: bottom)
        return bottom
    }

    func position(for bar: any UIBarPositioning) -> UIBarPosition { .topAttached }

    // MARK: Going back

    private var back: (@MainActor () -> Void)? { toolbar.items.first { $0.id == Self.backID }?.button?.action }

    /// Presses the back button; false without one.
    func goBack() -> Bool {
        guard let back else { return false }
        back()
        return true
    }

    /// A swipe from the left edge goes back, unless the app draws its own bar.
    private func updateBackSwipe() {
        let wanted = back != nil && !isHidden
        guard wanted != (backRecognizer != nil) else { return }
        if let backRecognizer {
            host.removeGestureRecognizer(backRecognizer)
            self.backRecognizer = nil
        } else {
            let recognizer = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(swiped))
            recognizer.edges = .left
            host.addGestureRecognizer(recognizer)
            backRecognizer = recognizer
        }
    }

    @objc private func swiped(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let moved = recognizer.translation(in: host).x, speed = recognizer.velocity(in: host).x
        guard moved > host.bounds.width / 3 || speed > 500 else { return }
        if goBack() { host.graph.update() }
    }
}
#endif
