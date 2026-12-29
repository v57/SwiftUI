#if os(iOS)
import UIKit
import _SwiftUICore

/// Holds the bar, the large title and the search field under it, in the navigation container's node.
final class NavigationBarView: UIView {
    fileprivate(set) weak var controller: NavigationBarController?

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        subviews.contains { $0.isUserInteractionEnabled && $0.frame.contains(point) }
    }
}

/// The native navigation bar over a navigation container: its title, back button and toolbar items. Apps that draw
/// their own bar hide it (`toolbar(.hidden, for: .navigationBar)`).
@MainActor
final class NavigationBarController: NSObject, UINavigationBarDelegate, NavigationBarHost {
    private weak var host: GraphHostingView?
    private var contents = NavigationBarContents()
    private var toolbar: WindowToolbar { contents.toolbar }
    private let barView = NavigationBarView()
    var view: AnyObject { barView }
    var heightChanged: (@MainActor () -> Void)?
    private var bar: UINavigationBar?
    private var edgeBar: ScrollEdgeBar?
    private let item = UINavigationItem()
    private var searchHost: GraphHostingView?
    private var hosted: [String: GraphHostingView] = [:]

    init(host: GraphHostingView?) {
        self.host = host
        super.init()
        barView.controller = self
        host?.navigationBars.add(self)
    }

    private static let backID = "navigation.back"
    private static let leading: Set<ToolbarItemPlacement> = [.navigation, .cancellationAction, .topBarLeading]

    func show(_ contents: NavigationBarContents) {
        let old = self.contents
        self.contents = contents
        rebuild()
        if contents.isBackgroundHidden != old.isBackgroundHidden { applyBackground() }
    }

    private var shownTitle: String? { toolbar.chrome.removesTitle || contents.title?.isEmpty == true ? nil : contents.title }
    private var isShown: Bool { !contents.isHidden && toolbar.chrome.hasNavigation && (!toolbar.isEmpty || shownTitle != nil) }

    // MARK: The large title

    /// It lies under the bar, over the content, and scrolls away with it; then the bar shows the title itself.
    private var largeTitle: UILabel?
    private let barContainer = PassthroughView()
    private var largeTitleClip: UIView?
    private weak var scroller: ScrollNodeView?
    private static let barHeight: CGFloat = 54, largeTitleHeight: CGFloat = 52

    private var wantsLargeTitle: Bool {
        guard toolbar.chrome.hasNavigation, shownTitle != nil else { return false }
        return ![.inline, .inlineLarge].contains(toolbar.chrome.titleDisplayMode ?? .automatic)
    }

    var showsLargeTitle: Bool { largeTitle != nil }

    private func showLargeTitle() {
        guard isShown, wantsLargeTitle else {
            if largeTitle != nil { heightChanged?() }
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
            barView.insertSubview(clip, at: 0)
            (largeTitle, largeTitleClip) = (label, clip)
            heightChanged?()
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
        guard let host else { return }
        if scroller?.window == nil { scroller = container.flatMap { host.scrollView(at: .top, of: barView, in: $0) } as? ScrollNodeView }
        let offset = scroller?.scrolledOffset.y ?? 0
        let side = max(16, host.layoutMargins.left - host.safeAreaInsets.left)
        let size = largeTitle.sizeThatFits(CGSize(width: barView.bounds.width - 2 * side, height: .greatestFiniteMagnitude))
        largeTitle.frame = CGRect(x: side, y: (Self.largeTitleHeight - size.height) / 2 - 2 - offset, width: min(size.width, barView.bounds.width - 2 * side), height: size.height)
        // Pulled down it stays whole; scrolled up it goes under the bar.
        clip.frame = CGRect(x: 0, y: Self.barHeight, width: barView.bounds.width, height: Self.largeTitleHeight - min(0, offset))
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
        showBottom()
        guard isShown else {
            if let bar {
                bar.removeFromSuperview()
                barContainer.removeFromSuperview()
                searchHost?.removeFromSuperview()
                self.bar = nil
                edgeBar = nil
                searchHost = nil
                showLargeTitle()
                hosted = [:]
                heightChanged?()
            }
            return
        }
        if bar == nil {
            let bar = UINavigationBar()
            bar.delegate = self
            bar.setItems([item], animated: false)
            barContainer.addSubview(bar)
            barView.addSubview(barContainer)
            edgeBar = ScrollEdgeBar(view: barContainer, edge: .top)
            self.bar = bar
            applyBackground()
            heightChanged?()
        }
        let entries = toolbar.items.filter { $0.search == nil && !Self.isAtBottom($0) && $0.placement != .keyboard && !($0.id == Self.backID && toolbar.chrome.hidesBackButton) }
        let kept = Set(toolbar.items.map(\.id))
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
        showSearch(searchIsAtBottom ? nil : toolbar.items.first { $0.search != nil })
    }

    private func refreshSubtitle() {
        guard #available(iOS 26.0, *) else { return }
        item.subtitle = contents.subtitle
    }

    private func applyBackground() {
        guard let bar else { return }
        let appearance = UINavigationBarAppearance()
        if contents.isBackgroundHidden { appearance.configureWithTransparentBackground() } else { appearance.configureWithDefaultBackground() }
        bar.standardAppearance = appearance
        bar.scrollEdgeAppearance = appearance
        bar.compactAppearance = appearance
    }

    // MARK: The bottom bar

    private let bottomBarView = NavigationBarView()
    var bottomView: AnyObject { bottomBarView }
    private var bottomBar: UIToolbar?
    private var bottomEdgeBar: ScrollEdgeBar?
    private var bottomSearchHost: GraphHostingView?

    private static func isAtBottom(_ entry: ToolbarEntry) -> Bool { entry.placement == .bottomBar || entry.placement == .status }
    private var bottomEntries: [ToolbarEntry] { contents.isBottomHidden ? [] : toolbar.items.filter { $0.search == nil && Self.isAtBottom($0) } }
    /// On a phone the search field is at the bottom, where nothing else is and the app doesn't want it under the title.
    private var searchIsAtBottom: Bool {
        guard #available(iOS 26.0, *), let search = toolbar.items.first(where: { $0.search != nil })?.search else { return false }
        return !search.isInDrawer && host?.traitCollection.horizontalSizeClass == .compact && bottomEntries.isEmpty && !contents.isBottomHidden
    }

    private func showBottom() {
        let entries = bottomEntries, wasShown = bottomBar != nil || bottomSearchHost != nil
        if entries.isEmpty {
            bottomBar?.removeFromSuperview()
            bottomBar = nil
        } else {
            let bar = bottomBar ?? UIToolbar()
            if bottomBar == nil {
                bottomBar = bar
                bottomBarView.addSubview(bar)
            }
            func space() -> UIBarButtonItem { UIBarButtonItem(systemItem: .flexibleSpace) }
            var items: [UIBarButtonItem] = []
            let status = entries.filter { $0.placement == .status }, others = entries.filter { $0.placement == .bottomBar }
            if others.contains(where: { $0.space == .flexible }) || others.count == 1 && status.isEmpty {
                items = others.map(barItem)
            } else {
                // Items without room of the app's between them are spread along the bar, the status in the middle.
                let half = status.isEmpty ? others.count : (others.count + 1) / 2
                let groups = others.prefix(half).map { [$0] } + (status.isEmpty ? [] : [status]) + others.dropFirst(half).map { [$0] }
                if others.isEmpty { items.append(space()) }
                for (index, group) in groups.enumerated() {
                    if index > 0 { items.append(space()) }
                    items += group.map(barItem)
                }
                if others.isEmpty || !status.isEmpty && others.count == 1 { items.append(space()) }
            }
            bar.setItems(items, animated: false)
        }
        if searchIsAtBottom, let entry = toolbar.items.first(where: { $0.search != nil }) {
            let content = AnyView(entry.content.environment(\.self, entry.environment).padding(.horizontal, 28))
            if let bottomSearchHost { bottomSearchHost.graph.setRootView(content) } else {
                let view = GraphHostingView { ViewGraph(rootView: content, backend: $0) }
                view.tracksSafeArea = false
                view.backgroundColor = .clear
                bottomBarView.addSubview(view)
                bottomSearchHost = view
            }
        } else {
            bottomSearchHost?.removeFromSuperview()
            bottomSearchHost = nil
        }
        let isShown = bottomBar != nil || bottomSearchHost != nil
        guard isShown != wasShown else { return }
        // The field's own glass is enough over what scrolls under it.
        bottomEdgeBar = bottomBar != nil ? ScrollEdgeBar(view: bottomBarView, edge: .bottom) : nil
        heightChanged?()
    }

    func layoutBottom(width: CGFloat) -> CGFloat {
        guard bottomBar != nil || bottomSearchHost != nil else { return 0 }
        let room: CGFloat = 52
        // Measured: the buttons reach a little into the room of the home indicator.
        let center = room - (host.map { $0.safeAreaInsets.bottom > 0 && !$0.isKeyboardShown } == true ? 18 : 26)
        if let bottomBar {
            let height = max(44, bottomBar.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            // At a rounded screen's bottom the items are further in than the window's margins, which the bar keeps by itself.
            let side: CGFloat = max(16, (host?.layoutMargins.left ?? 0) - (host?.safeAreaInsets.left ?? 0)) + ((host?.safeAreaInsets.bottom ?? 0) > 0 ? 12 : 0)
            bottomBar.frame = CGRect(x: side, y: center - height / 2, width: width - 2 * side, height: height)
        }
        bottomSearchHost?.frame = CGRect(x: 0, y: center - 24, width: width, height: 48)
        bottomBarView.bounds.size = CGSize(width: width, height: room)
        return room
    }

    private func barItem(_ entry: ToolbarEntry) -> UIBarButtonItem {
        switch entry.space {
        case .flexible?: return UIBarButtonItem(systemItem: .flexibleSpace)
        case .fixed?:
            let item = UIBarButtonItem(systemItem: .fixedSpace)
            item.width = 8
            return item
        case nil: break
        }
        guard let button = entry.button else { return UIBarButtonItem(customView: contentView(entry)) }
        let action = UIAction(title: button.systemImage == nil ? button.title ?? "" : "", image: button.systemImage.flatMap { UIImage(systemName: $0) }) { [weak self] _ in
            button.action()
            self?.host?.graph.update()
        }
        let item = UIBarButtonItem(primaryAction: action)
        item.isEnabled = button.isEnabled
        item.accessibilityLabel = button.title ?? button.help
        item.accessibilityHint = button.help
        if entry.placement == .confirmationAction { item.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)], for: .normal) }
        return item
    }

    private func contentView(_ entry: ToolbarEntry) -> UIView {
        // Words in a bar are a little heavier than on the page.
        var environment = entry.environment
        if environment.font == nil { environment.font = .body.weight(.medium) }
        let content = AnyView(entry.content.environment(\.self, environment))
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
                heightChanged?()
            }
            return
        }
        let content = AnyView(entry.content.environment(\.self, entry.environment).padding(.horizontal, 16))
        if let searchHost { return searchHost.graph.setRootView(content) }
        let view = GraphHostingView { ViewGraph(rootView: content, backend: $0) }
        view.tracksSafeArea = false
        view.backgroundColor = .clear
        barView.addSubview(view)
        searchHost = view
        heightChanged?()
    }

    /// Lays the bar out at the top of the safe area; returns its height.
    func layout(width: CGFloat) -> CGFloat {
        guard let bar else { return 0 }
        // Measured: the bar's items take 44 points of its 54.
        let height = max(44, bar.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        // A bar keeps its items out of the window's margins, wherever it is itself: away from the window's edges they
        // would lie at its own. Inside the margins it adds nothing.
        let side = max(16, (host?.layoutMargins.left ?? 0) - (host?.safeAreaInsets.left ?? 0))
        barContainer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        bar.frame = barContainer.bounds.insetBy(dx: side, dy: 0)
        var bottom = max(Self.barHeight, height)
        if largeTitle != nil { bottom += Self.largeTitleHeight }
        if let searchHost {
            let fits = max(44, searchHost.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
            searchHost.frame = CGRect(x: 0, y: bottom, width: width, height: max(54, fits + 8))
            bottom = searchHost.frame.maxY
        }
        barView.bounds.size = CGSize(width: width, height: bottom)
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

    /// The navigation container's view, around the bar's node
    var container: UIView? { barView.superview?.superview }

    var canGoBack: Bool { back != nil && barView.window != nil }
}
/// Touches on it go on to what is under it; its subviews take theirs.
final class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
#endif
