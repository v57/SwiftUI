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
    private var items: [String: HostedBarItem] = [:]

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
        let step = contents.toolbar.chrome.depth - old.toolbar.chrome.depth
        let leaving = step != 0 && isShown && barView.window != nil && UIView.areAnimationsEnabled ? leavingTitle() : nil
        rebuild()
        if step != 0 { slideTitles(from: leaving, isPush: step > 0) }
        if contents.isBackgroundHidden != old.isBackgroundHidden { applyBackground() }
        if contents.isWide != old.isWide || contents.isInWideWindow != old.isInWideWindow { heightChanged?() }
    }

    private var shownTitle: String? { toolbar.chrome.removesTitle || contents.title?.isEmpty == true ? nil : contents.title }
    /// The title and the items make room for the results while the phone's screen is searched.
    private var isSearching: Bool { toolbar.items.contains { $0.search?.isEditing == true } && host?.traitCollection.horizontalSizeClass == .compact }
    private var isShown: Bool { !(isSearching && searchIsAtBottom) && !contents.isHidden && toolbar.chrome.hasNavigation && (hasItems || shownTitle != nil) }
    /// A sidebar whose button the app took out leaves nothing in the bar.
    private var hasItems: Bool { !toolbar.items.isEmpty || toolbar.chrome.wantsToolbar || toolbar.chrome.hasSidebar && !toolbar.chrome.removesSidebarToggle }

    // MARK: The large title

    /// It lies under the bar, over the content, and scrolls away with it; then the bar shows the title itself.
    private var largeTitle: UILabel?
    private let barContainer = BarContainer()
    private var largeTitleClip: UIView?
    private weak var scroller: ScrollNodeView?
    private static let barHeight: CGFloat = 54, largeTitleHeight: CGFloat = 52

    private var wantsLargeTitle: Bool {
        guard toolbar.chrome.hasNavigation, shownTitle != nil, !isSearching else { return false }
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

    /// The large title of the page that goes, in its place over the bar's own.
    private func leavingTitle() -> UILabel? {
        guard let largeTitle, let clip = largeTitleClip, largeTitle.frame.maxY > 0 else { return nil }
        let title = UILabel(frame: largeTitle.frame.offsetBy(dx: 0, dy: clip.frame.minY))
        (title.text, title.font, title.textColor) = (largeTitle.text, largeTitle.font, largeTitle.textColor)
        title.isAccessibilityElement = false
        return title
    }

    /// The titles go with their pages (`_SlidingPage`); the rest of the bar fades over.
    private func slideTitles(from leaving: UILabel?, isPush: Bool) {
        guard isShown, let bar, bar.window != nil, UIView.areAnimationsEnabled else { return }
        let width = barView.bounds.width, response = 0.3
        let far = CGAffineTransform(translationX: width, y: 0), near = CGAffineTransform(translationX: -0.3 * width, y: 0)
        let timing = UISpringTimingParameters(mass: 1, stiffness: pow(2 * .pi / response, 2), damping: 4 * .pi / response, initialVelocity: .zero)
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
        let title = largeTitle
        title?.transform = isPush ? far : near
        if let leaving {
            barView.insertSubview(leaving, at: 0)
            animator.addCompletion { _ in leaving.removeFromSuperview() }
        }
        animator.addAnimations {
            title?.transform = .identity
            leaving?.transform = isPush ? near : far
        }
        animator.startAnimation()
        let fade = CATransition()
        fade.duration = 0.25
        bar.layer.add(fade, forKey: "title")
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
        let side: CGFloat = contents.isInWideWindow ? contents.isWide ? 20 : 16 : max(16, host.layoutMargins.left - host.safeAreaInsets.left)
        let size = largeTitle.sizeThatFits(CGSize(width: barView.bounds.width - 2 * side, height: .greatestFiniteMagnitude))
        let frame = CGRect(x: side, y: (Self.largeTitleHeight - size.height) / 2 - 2 - offset, width: min(size.width, barView.bounds.width - 2 * side), height: size.height)
        // Not `frame`: it may be sliding in.
        largeTitle.bounds.size = frame.size
        largeTitle.center = CGPoint(x: frame.midX, y: frame.midY)
        // Pulled down it stays whole; scrolled up it goes under the bar.
        clip.frame = CGRect(x: 0, y: Self.barHeight, width: barView.bounds.width, height: Self.largeTitleHeight - min(0, offset))
        let isGone = offset > Self.largeTitleHeight * 0.7
        let inBar = isGone && !contents.sharesRow ? shownTitle : nil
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
        showKeyboardBar()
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
                items = items.filter { id, _ in (bottomEntries + keyboardEntries).contains { $0.id == id } }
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
        items = items.filter { kept.contains($0.key) }
        var leading = barItems(entries.filter { Self.leading.contains($0.placement) })
        // UIKit lists them from the right.
        var trailing = Array(barItems(entries.filter { !Self.leading.contains($0.placement) && $0.placement != .principal }).reversed())
        if toolbar.chrome.hasSidebar, !toolbar.chrome.removesSidebarToggle, let toggle = toolbar.chrome.toggleSidebar {
            let button = UIBarButtonItem(primaryAction: UIAction(image: UIImage(systemName: "sidebar.leading")) { _ in toggle() })
            if #available(iOS 26.0, *) { button.sharesBackground = false }
            // In the sidebar's own bar it hides it, at the edge to the columns; in the first column's it shows it.
            if toolbar.chrome.isSidebarVisible {
                button.accessibilityLabel = "Hide Sidebar"
                trailing.insert(button, at: 0)
            } else {
                button.accessibilityLabel = "Show Sidebar"
                leading.insert(button, at: 0)
            }
        }
        if searchIsInBar, let entry = searchEntry { trailing.insert(searchItem(entry), at: 0) } else { barSearch = nil }
        item.leftBarButtonItems = leading
        item.rightBarButtonItems = trailing
        item.titleView = entries.first { $0.placement == .principal }.map { contentView($0) }
        if wantsLargeTitle { showLargeTitle() } else {
            showLargeTitle()
            item.title = contents.sharesRow ? nil : shownTitle
        }
        if isSearching != barContainer.isHidden { heightChanged?() }
        edgeBar?.hasWords = !wantsLargeTitle && shownTitle != nil
        refreshSubtitle()
        showSearch(searchIsAtBottom || searchIsInBar ? nil : searchEntry)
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

    private var searchEntry: ToolbarEntry? { toolbar.items.first { $0.search != nil } }
    /// Where there is room the field is the bar's last item.
    private var searchIsInBar: Bool { contents.isWide && searchEntry?.search?.isInDrawer == false }
    private var barSearch: (item: UIBarButtonItem, view: GraphHostingView)?

    private func searchItem(_ entry: ToolbarEntry) -> UIBarButtonItem {
        let content = AnyView(entry.content.environment(\.self, entry.environment).frame(width: 240, height: 44))
        if let barSearch {
            barSearch.view.graph.setRootView(content)
            return barSearch.item
        }
        let view = GraphHostingView { ViewGraph(rootView: content, backend: $0) }
        view.tracksSafeArea = false
        view.sizesToContent = true
        view.backgroundColor = .clear
        let item = UIBarButtonItem(customView: view)
        if #available(iOS 26.0, *) { item.hidesSharedBackground = true }
        barSearch = (item, view)
        return item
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
            let content = AnyView(entry.content.environment(\.self, entry.environment).padding(.horizontal, isSearching ? 8 : 28))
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

    // MARK: Over the keyboard

    private var keyboardBar: KeyboardBar?
    private var keyboardEntries: [ToolbarEntry] { toolbar.items.filter { $0.search == nil && $0.placement == .keyboard } }

    /// `ToolbarItemPlacement.keyboard`: while a text field is typed in.
    private func showKeyboardBar() {
        let entries = keyboardEntries
        if entries.isEmpty {
            guard let bar = keyboardBar else { return }
            keyboardBar = nil
            if host?.keyboardBar === bar { host?.keyboardBar = nil }
            return
        }
        let bar = keyboardBar ?? KeyboardBar()
        keyboardBar = bar
        bar.toolbar.setItems(barItems(entries), animated: false)
        host?.keyboardBar = bar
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

    /// The items of one side of the bar: words beside others share their capsule only as a view.
    private func barItems(_ entries: [ToolbarEntry]) -> [UIBarButtonItem] {
        let isGroup = entries.filter { $0.space == nil && $0.button?.standsAlone != true && $0.button?.isProminent != true && $0.id != Self.backID }.count > 1
        return entries.map { barItem($0, isGroup: isGroup) }
    }

    private func barItem(_ entry: ToolbarEntry) -> UIBarButtonItem { barItem(entry, isGroup: false) }

    private func hostedItem(_ entry: ToolbarEntry, isGroup: Bool) -> UIBarButtonItem {
        if let shown = items[entry.id] {
            shown.prefersView = isGroup
            shown.update(entry)
            return shown.item
        }
        let made = HostedBarItem(entry, host: host, store: barView)
        made.prefersView = isGroup
        made.kindChanged = { [weak self] in self?.rebuild() }
        items[entry.id] = made
        return made.item
    }

    private func barItem(_ entry: ToolbarEntry, isGroup: Bool) -> UIBarButtonItem {
        let item = madeItem(entry, isGroup: isGroup)
        if #available(iOS 26.0, *), entry.hidesGlass { item.hidesSharedBackground = true }
        return item
    }

    private func madeItem(_ entry: ToolbarEntry, isGroup: Bool) -> UIBarButtonItem {
        switch entry.space {
        case .flexible?: return UIBarButtonItem(systemItem: .flexibleSpace)
        case .fixed?:
            let item = UIBarButtonItem(systemItem: .fixedSpace)
            item.width = 8
            return item
        case nil: break
        }
        guard let button = entry.button, !isGroup || button.systemImage != nil || button.standsAlone || button.isProminent else { return hostedItem(entry, isGroup: isGroup) }
        let action = UIAction(title: button.systemImage == nil ? button.title ?? "" : "", image: button.systemImage.flatMap { UIImage(systemName: $0) }) { [weak self] _ in
            button.action()
            self?.host?.graph.update()
        }
        let item = UIBarButtonItem(primaryAction: action)
        item.isEnabled = button.isEnabled
        item.accessibilityLabel = button.title ?? button.help
        item.accessibilityHint = button.help
        if #available(iOS 26.0, *) {
            if button.isProminent { item.style = .prominent }
            if button.standsAlone { item.sharesBackground = false }
        }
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
        setPresenter(view, entry)
        hosted[entry.id] = view
        return view
    }

    /// What the view presents goes over the page.
    private func setPresenter(_ view: GraphHostingView, _ entry: ToolbarEntry) {
        guard let host else { return }
        view.graph.presenter = GraphPresenter(graph: host.graph, environment: entry.environment) { [weak view, weak host] in
            guard let view, let host, view.window != nil else { return .zero }
            return view.convert(.zero, to: host.backend.rootView)
        }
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
        let side = contents.isInWideWindow ? 0 : max(16, (host?.layoutMargins.left ?? 0) - (host?.safeAreaInsets.left ?? 0))
        barContainer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        bar.frame = barContainer.bounds.insetBy(dx: side, dy: 0)
        barContainer.isHidden = isSearching
        var bottom = isSearching ? 0 : max(Self.barHeight, height)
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

/// Around the bar: touches between its items go to what the bar is in, as a drag of a sheet by its bar does.
private final class BarContainer: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        var view: UIView? = hit
        while let current = view, current !== self {
            // The title is a control too, which does nothing.
            if (current as? UIControl)?.allControlEvents.isEmpty == false || current is UIButton || current is NodeView || current is GraphHostingView { return hit }
            view = current.superview
        }
        return self
    }
}

/// The toolbar over the keyboard, only its items' glass
final class KeyboardBar: UIView {
    let toolbar = UIToolbar()

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 52))
        autoresizingMask = .flexibleWidth
        addSubview(toolbar)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        toolbar.frame = bounds.insetBy(dx: 0, dy: 4)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self || hit === toolbar ? nil : hit
    }
}

/// Touches on it go on to what is under it; its subviews take theirs.
final class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
#endif
