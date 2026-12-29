#if os(iOS)
import UIKit
import _SwiftUICore

/// Holds the bar, the large title and the search field under it, in the outermost navigation container's node.
final class NavigationBarView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        subviews.contains { $0.isUserInteractionEnabled && $0.frame.contains(point) }
    }
}

/// The native navigation bar over a root with navigation: its title, back button and toolbar items. Apps that draw
/// their own bar hide it (`toolbar(.hidden, for: .navigationBar)`).
@MainActor
final class NavigationBarController: NSObject, UINavigationBarDelegate {
    private unowned let host: GraphHostingView
    private var toolbar = WindowToolbar()
    let view: NavigationBarView
    private var bar: UINavigationBar?
    private let item = UINavigationItem()
    private var searchHost: GraphHostingView?
    private var hosted: [String: GraphHostingView] = [:]
    private var backRecognizer: UIScreenEdgePanGestureRecognizer?

    var title: String? { didSet { if title != oldValue { rebuild() } } }
    var subtitle: String? { didSet { if subtitle != oldValue { refreshSubtitle() } } }
    var isHidden = false { didSet { if isHidden != oldValue { rebuild() } } }
    var isBackgroundHidden = false { didSet { if isBackgroundHidden != oldValue { applyBackground() } } }

    init(host: GraphHostingView, view: NavigationBarView) {
        self.host = host
        self.view = view
    }

    private static let backID = "navigation.back"
    private static let leading: Set<ToolbarItemPlacement> = [.navigation, .cancellationAction, .topBarLeading]

    func show(_ toolbar: WindowToolbar) {
        self.toolbar = toolbar
        rebuild()
    }

    private var shownTitle: String? { toolbar.chrome.removesTitle || title?.isEmpty == true ? nil : title }
    private var isShown: Bool { !isHidden && toolbar.chrome.hasNavigation && (!toolbar.isEmpty || shownTitle != nil) }

    // MARK: The large title

    /// It lies under the bar, over the content, and scrolls away with it; then the bar shows the title itself.
    private var largeTitle: UILabel?
    private var largeTitleClip: UIView?
    private weak var scroller: ScrollNodeView?
    private static let barHeight: CGFloat = 54, largeTitleHeight: CGFloat = 52

    private var wantsLargeTitle: Bool {
        guard toolbar.chrome.hasNavigation, shownTitle != nil, !toolbar.items.contains(where: { $0.placement == .principal }) else { return false }
        return ![.inline, .inlineLarge].contains(toolbar.chrome.titleDisplayMode ?? .automatic)
    }

    private func showLargeTitle() {
        guard isShown, wantsLargeTitle else {
            if largeTitle != nil { host.setNeedsLayout() }
            largeTitleClip?.removeFromSuperview()
            (largeTitle, largeTitleClip) = (nil, nil)
            return
        }
        if largeTitle == nil {
            let clip = UIView(), label = UILabel()
            clip.clipsToBounds = true
            clip.isUserInteractionEnabled = false
            label.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: .systemFont(ofSize: 34, weight: .bold), maximumPointSize: 53)
            label.accessibilityTraits = .header
            clip.addSubview(label)
            view.insertSubview(clip, at: 0)
            (largeTitle, largeTitleClip) = (label, clip)
            host.setNeedsLayout()
        }
        largeTitle?.text = shownTitle
        // The screen under the title may be another one.
        scroller = nil
        DispatchQueue.main.async { [weak self] in self?.placeLargeTitle() }
        placeLargeTitle()
    }

    /// A scroll view moved: the title goes along with the one under it.
    func scrolled(_ view: ScrollNodeView) {
        guard largeTitle != nil else { return }
        if scroller == nil { placeLargeTitle() } else if scroller === view { placeLargeTitle() }
    }

    private func placeLargeTitle() {
        guard let largeTitle, let clip = largeTitleClip else { return }
        if scroller?.window == nil { scroller = host.scrollViewUnderBar() }
        let offset = scroller?.scrolledOffset.y ?? 0
        let side = max(16, host.layoutMargins.left - host.safeAreaInsets.left)
        let size = largeTitle.sizeThatFits(CGSize(width: view.bounds.width - 2 * side, height: .greatestFiniteMagnitude))
        largeTitle.frame = CGRect(x: side, y: (Self.largeTitleHeight - size.height) / 2 - 2 - offset, width: min(size.width, view.bounds.width - 2 * side), height: size.height)
        // Pulled down it stays whole; scrolled up it goes under the bar.
        clip.frame = CGRect(x: 0, y: Self.barHeight, width: view.bounds.width, height: Self.largeTitleHeight - min(0, offset))
        let isGone = offset > Self.largeTitleHeight * 0.7
        let inBar = isGone ? shownTitle : nil
        guard item.title != inBar else { return }
        if let bar, bar.window != nil {
            let fade = CATransition()
            fade.duration = 0.2
            bar.layer.add(fade, forKey: "title")
        }
        item.title = inBar
    }

    private func rebuild() {
        updateBackSwipe()
        guard isShown else {
            if let bar {
                bar.removeFromSuperview()
                searchHost?.removeFromSuperview()
                self.bar = nil
                searchHost = nil
                showLargeTitle()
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
        if wantsLargeTitle { showLargeTitle() } else {
            showLargeTitle()
            item.title = shownTitle
        }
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
        // Measured: the bar's items take 44 points of its 54.
        let height = max(44, bar.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        bar.frame = CGRect(x: 0, y: 0, width: width, height: height)
        var bottom = max(Self.barHeight, height)
        if largeTitle != nil { bottom += Self.largeTitleHeight }
        if let searchHost {
            let fits = max(36, searchHost.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
            searchHost.frame = CGRect(x: 0, y: bottom, width: width, height: fits + 8)
            bottom = searchHost.frame.maxY
        }
        view.bounds.size = CGSize(width: width, height: bottom)
        placeLargeTitle()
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
