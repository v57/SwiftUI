#if os(iOS)
import UIKit
import _SwiftUICore

/// Hosts a view graph in a UIView. Updates are coalesced and run once per run-loop turn, before Core Animation commits;
/// a new size is laid out at once. The root lies in the part of the view no bar or keyboard covers, and views that
/// ignore the safe area go out of it (`ViewGraph.setSafeArea`).
@MainActor
open class GraphHostingView: UIView {
    public private(set) var graph: ViewGraph!
    let backend: UIKitBackend
    private let root = RootView()
    /// The bars of the navigation containers in the view
    let navigationBars = NSHashTable<NavigationBarController>.weakObjects()
    /// Told about the window's configuration (status bar, colours)
    var onConfigurationChange: ((WindowConfiguration) -> Void)?
    /// Whether bars and the keyboard inset the content (off for rendering into an image).
    var tracksSafeArea = true { didSet { setNeedsLayout() } }
    var safeAreaRegions: SafeAreaRegions = .all { didSet { setNeedsLayout() } }
    /// Whether the view asks Auto Layout and UIKit for its content's size.
    var sizesToContent = false { didSet { invalidateIntrinsicContentSize() } }

    /// Holds the root's views, which may go out of it on every side.
    private final class RootView: NodeView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            for child in subviews.reversed() {
                if let hit = child.hitTest(child.convert(point, from: self), with: event) { return hit }
            }
            return nil
        }
    }

    public init(makeGraph: (any RenderBackend) -> ViewGraph) {
        backend = UIKitBackend(rootView: root)
        super.init(frame: .zero)
        addSubview(root)
        backend.host = self
        graph = makeGraph(backend)
        let dialogs = DialogPresenter(host: self)
        graph.setEnvironment {
            $0._controlDesign = .modern
            $0.toggleStyle = .switch
            $0._nativeDialogs = dialogs
        }
        graph.clock = { CACurrentMediaTime() }
        graph.onNeedsUpdate = { [weak self] in self?.scheduleUpdate() }
        graph.onNeedsAnimationFrame = { [weak self] in self?.startDisplayLink() }
        graph.hoverTracker.requestWakeUp = { [weak self] delay in self?.scheduleHoverWakeUp(after: delay) }
        graph.onWindowConfigurationChange = { [weak self] in self?.onConfigurationChange?($0) }
        let back = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(swipedBack))
        back.edges = .left
        back.delegate = backDelegate
        addGestureRecognizer(back)
        applyTraits()
        registerForTraitChanges(
            [UITraitUserInterfaceStyle.self, UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self, UITraitPreferredContentSizeCategory.self,
             UITraitDisplayScale.self, UITraitAccessibilityContrast.self, UITraitLegibilityWeight.self]
        ) { (view: GraphHostingView, _: UITraitCollection) in view.applyTraits() }
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered))
        addGestureRecognizer(hover)
        for name in [UIResponder.keyboardWillChangeFrameNotification, UIResponder.keyboardWillHideNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged), name: name, object: nil)
        }
        for name in [UIAccessibility.reduceMotionStatusDidChangeNotification, UIAccessibility.reduceTransparencyStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(accessibilityChanged), name: name, object: nil)
        }
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        displayLink?.invalidate()
        hoverTimer?.invalidate()
        repeatTimer?.invalidate()
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        graph?.tearDown()
    }

    // MARK: Environment

    private struct Traits: Equatable {
        var scheme: ColorScheme
        var width, height: UserInterfaceSizeClass?
        var textSize: DynamicTypeSize
        var scale: CGFloat
        var contrast: ColorSchemeContrast
        var weight: LegibilityWeight?
        var reducesMotion: Bool, reducesTransparency: Bool
    }
    private var traits: Traits?

    @objc private func accessibilityChanged() { applyTraits() }

    private func applyTraits() {
        let current = traitCollection
        func sizeClass(_ value: UIUserInterfaceSizeClass) -> UserInterfaceSizeClass? { value == .compact ? .compact : value == .regular ? .regular : nil }
        let new = Traits(
            scheme: current.userInterfaceStyle == .dark ? .dark : .light,
            width: sizeClass(current.horizontalSizeClass), height: sizeClass(current.verticalSizeClass),
            textSize: DynamicTypeSize(current.preferredContentSizeCategory) ?? .large, scale: current.displayScale > 0 ? current.displayScale : UIKitText.pixelScale,
            contrast: current.accessibilityContrast == .high ? .increased : .standard, weight: current.legibilityWeight == .bold ? .bold : .regular,
            reducesMotion: UIAccessibility.isReduceMotionEnabled, reducesTransparency: UIAccessibility.isReduceTransparencyEnabled)
        guard new != traits else { return }
        traits = new
        graph.setEnvironment {
            $0.colorScheme = new.scheme
            $0.horizontalSizeClass = new.width
            $0._windowWidthClass = new.width
            $0.verticalSizeClass = new.height
            $0.dynamicTypeSize = new.textSize
            $0.displayScale = new.scale
            $0.colorSchemeContrast = new.contrast
            $0.legibilityWeight = new.weight
            $0.accessibilityReduceMotion = new.reducesMotion
            $0.accessibilityReduceTransparency = new.reducesTransparency
        }
    }

    // MARK: Going back

    /// A swipe from the left edge goes back in the stack at the front, also where an app draws its own bar and button.
    private final class BackDelegate: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            (recognizer.view as? GraphHostingView)?.stackToGoBack != nil
        }
    }
    private let backDelegate = BackDelegate()

    private var stackToGoBack: NavigationBarController? {
        let bars = navigationBars.allObjects.filter(\.canGoBack)
        // One a sheet or the app's own overlay covers doesn't move.
        return bars.first { bar in
            guard let container = bar.container else { return false }
            let middle = convert(CGPoint(x: container.bounds.midX, y: container.bounds.midY), from: container)
            return hitTest(middle, with: nil)?.isDescendant(of: container) != false
        }
    }

    @objc private func swipedBack(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let moved = recognizer.translation(in: self).x, speed = recognizer.velocity(in: self).x
        guard moved > bounds.width / 3 || speed > 500 else { return }
        if stackToGoBack?.goBack() == true { graph.update() }
    }

    // MARK: Layout

    /// The frontmost scroll view of a container that goes on under a bar at an edge of it.
    func scrollView(at edge: Edge, of bar: UIView, in container: UIView) -> UIView? {
        let place = bar.convert(bar.bounds, to: root), isVertical = edge == .top || edge == .bottom
        func isUnder(_ frame: CGRect) -> Bool {
            guard frame.insetBy(dx: -1, dy: -1).intersects(place) else { return false }
            return switch edge {
            case .top: frame.maxY > place.maxY && frame.width > place.width / 2
            case .bottom: frame.minY < place.minY && frame.width > place.width / 2
            case .leading: frame.maxX > place.maxX && frame.height > place.height / 2
            case .trailing: frame.minX < place.minX && frame.height > place.height / 2
            }
        }
        func search(_ view: UIView) -> UIView? {
            for child in view.subviews.reversed() where child !== bar && !child.isHidden && child.alpha > 0.01 {
                // One of the app's own (`UIViewRepresentable`)
                if let scroll = child as? UIScrollView, !(view is ScrollNodeView), isUnder(scroll.convert(scroll.bounds, to: root)) { return scroll }
                if let scroll = child as? ScrollNodeView, isVertical ? scroll.scrollsVertically : scroll.scrollsHorizontally {
                    if isUnder(scroll.convert(scroll.bounds, to: root)) { return scroll }
                }
                if let found = search(child) { return found }
            }
            return nil
        }
        return search(container)
    }

    private var hasLaidOut = false
    /// What the screen shows over the keyboard
    var keyboardBar: UIView? { didSet { if keyboardBar !== oldValue { typedIn?.reloadInputViews() } } }
    weak var typedIn: UIView?

    /// The keyboard's frame on the screen
    private static var keyboardFrame: CGRect?
    var isKeyboardShown: Bool { Self.keyboardFrame != nil }

    open override func layoutSubviews() {
        super.layoutSubviews()
        applyLayout()
    }

    open override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        applyLayout()
    }

    func applyLayout() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        var insets = SafeAreaInsets()
        if tracksSafeArea {
            if safeAreaRegions.contains(.container) {
                let safe = safeAreaInsets
                insets.container = EdgeInsets(top: safe.top, leading: safe.left, bottom: safe.bottom, trailing: safe.right)
            }
            if safeAreaRegions.contains(.keyboard), let window, let frame = Self.keyboardFrame {
                let covered = bounds.maxY - convert(window.convert(frame, from: window.screen.coordinateSpace), from: window).minY
                if covered > insets.container.bottom { insets.keyboard = min(covered, bounds.height) }
            }
        }
        let all = insets.all
        let frame = CGRect(x: all.leading, y: all.top, width: max(0, bounds.width - all.leading - all.trailing), height: max(0, bounds.height - all.top - all.bottom))
        root.nodeFrame = frame
        graph.setSafeArea(insets)
        graph.setProposedSize(ProposedViewSize(frame.size))
        hasLaidOut = true
        updateScheduled = false
        graph.update()
    }

    @objc private func keyboardChanged(_ notification: Notification) {
        let info = notification.userInfo ?? [:]
        let frame = notification.name == UIResponder.keyboardWillHideNotification ? nil : info[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        Self.keyboardFrame = frame
        guard window != nil, hasLaidOut else { return }
        let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        guard duration > 0 else { return applyLayout() }
        withAnimation(.spring(duration: duration, bounce: 0)) { applyLayout() }
    }

    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { graph.sizeThatFits(proposal) }

    open override func sizeThatFits(_ size: CGSize) -> CGSize {
        func proposed(_ length: CGFloat) -> CGFloat? { length >= UIView.layoutFittingExpandedSize.width ? nil : length }
        return graph.sizeThatFits(ProposedViewSize(width: proposed(size.width), height: proposed(size.height)))
    }

    open override var intrinsicContentSize: CGSize {
        sizesToContent ? graph.sizeThatFits(.unspecified) : CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }

    open override func systemLayoutSizeFitting(_ target: CGSize, withHorizontalFittingPriority widthPriority: UILayoutPriority, verticalFittingPriority heightPriority: UILayoutPriority) -> CGSize {
        // As a table's or a collection's cell asks: the width it has, the height it needs.
        let size = graph.sizeThatFits(ProposedViewSize(width: widthPriority == .required ? target.width : nil, height: heightPriority == .required ? target.height : nil))
        return CGSize(width: widthPriority == .required ? target.width : size.width, height: heightPriority == .required ? target.height : size.height)
    }

    // MARK: Updates

    private var updateScheduled = false
    private var observer: CFRunLoopObserver?

    private func scheduleUpdate() {
        guard !updateScheduled else { return }
        updateScheduled = true
        if observer == nil {
            // Core Animation's own observer comes at 2,000,000.
            observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.beforeWaiting, .exit]).rawValue, true, 1_000_000) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.flush() }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// Runs a pending update now. Before the first layout there is nothing to show it in.
    func flush() {
        guard updateScheduled, hasLaidOut else { return }
        updateScheduled = false
        graph.update()
        if sizesToContent { invalidateIntrinsicContentSize() }
    }

    private var displayLink: CADisplayLink?

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: LinkTarget(self), selector: #selector(LinkTarget.fired))
        // 120 Hz where the screen has it
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    /// The link keeps its target: not the view.
    @MainActor private final class LinkTarget: NSObject {
        weak var view: GraphHostingView?
        init(_ view: GraphHostingView) { self.view = view }
        @objc func fired(_ link: CADisplayLink) {
            guard let view else { return link.invalidate() }
            view.graph.renderAnimationFrame()
            if !view.graph.hasActiveAnimations {
                link.invalidate()
                view.displayLink = nil
            }
        }
    }

    // MARK: Touches and pointer

    /// The gesture view the first finger is on: a second one near it pinches.
    weak var pinchTarget: EffectNodeView?
    private(set) var lastTouch: CGPoint?

    open override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01 else { return nil }
        if event?.type == .touches { lastTouch = point }
        if let pinchTarget, pinchTarget.hasOneFinger, event?.type == .touches, pinchTarget.bounds.contains(pinchTarget.convert(point, from: self)) { return pinchTarget }
        let inRoot = root.convert(point, from: self)
        let hit = root.hitTest(inRoot, with: event)
        if let hit { return hit }
        guard bounds.contains(point) else { return nil }
        // A clear host in a window over others (a menu's) lets the touches it has nothing for through, as Apple's does.
        return backgroundColor == nil || backgroundColor == .clear ? nil : self
    }

    open override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { hitTest(point, with: event) != nil }

    /// A touch outside every field and control puts nothing away: apps ask for it (`scrollDismissesKeyboard`).
    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed: graph.hoverTracker.pointerMoved(to: recognizer.location(in: root))
        default: graph.hoverTracker.pointerExited()
        }
    }

    private var hoverTimer: Timer?

    private func scheduleHoverWakeUp(after delay: Double) {
        hoverTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hoverTimer = nil
                self?.graph.hoverTracker.wake()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    func dismissTopPresentation() {
        _ = graph.dismissTopPresentation()
        graph.update()
    }

    // MARK: Keys

    open override var canBecomeFirstResponder: Bool { true }

    open override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        applyTraits()
        setNeedsLayout()
        // Keys come to the window's outermost host while nothing else has the focus.
        guard superview?.firstAncestor(GraphHostingView.self) == nil, FirstResponder.current == nil else { return }
        DispatchQueue.main.async { [weak self] in
            if let self, self.window?.isKeyWindow == true, FirstResponder.current == nil { self.becomeFirstResponder() }
        }
    }

    open override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handleKeys(presses, phase: .down) { super.pressesBegan(presses, with: event) }
    }

    open override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !handleKeys(presses, phase: .up) { super.pressesEnded(presses, with: event) }
    }

    open override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        stopRepeating()
        super.pressesCancelled(presses, with: event)
    }

    private var repeatTimer: Timer?
    private func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    /// Whether a handler, a command or a shortcut took one of the keys. From a text field only the keys that don't type
    /// or edit are asked for.
    func handleKeys(_ presses: Set<UIPress>, phase: KeyPress.Phases, inText: Bool = false) -> Bool {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            let modifiers = EventModifiers(key.modifierFlags)
            graph.handleModifierFlags(modifiers)
            guard let equivalent = UIKitKeys.equivalent(key) else { continue }
            if inText, modifiers.isDisjoint(with: [.command, .control]), ![.upArrow, .downArrow, .return, .escape, .tab].contains(equivalent) { continue }
            if !inText, let node = (press.responder as? UIView)?.firstAncestor(NodeView.self)?.node { graph.setFocusedNode(node) }
            stopRepeating()
            let characters = key.characters.hasPrefix("UIKeyInput") ? String(equivalent.character) : key.characters
            if handle(KeyPress(key: equivalent, characters: characters, modifiers: modifiers, phase: phase)) {
                handled = true
                guard phase == .down else { continue }
                // UIKit repeats keys only for text.
                let again = KeyPress(key: equivalent, characters: characters, modifiers: modifiers, phase: .repeat)
                repeatTimer = .scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.repeatTimer = .scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
                            MainActor.assumeIsolated { _ = self?.handle(again, shortcuts: false) }
                        }
                    }
                }
            }
        }
        return handled
    }

    private func handle(_ press: KeyPress, shortcuts: Bool = true) -> Bool {
        var handled = graph.handleKeyPress(press)
        if !handled, shortcuts, press.phase == .down {
            let shortcut = KeyboardShortcut(press.key, modifiers: press.modifiers)
            handled = graph.performKeyboardShortcut(shortcut) || UIKitKeys.performCommand(shortcut)
            if !handled, press.key == .escape { handled = graph.dismissTopPresentation() }
        }
        if handled { graph.update() }
        return handled
    }

    // MARK: Commands

    private static let commands: [Selector: String] = [
        #selector(UIResponderStandardEditActions.copy(_:)): "copy:", #selector(UIResponderStandardEditActions.cut(_:)): "cut:",
        #selector(UIResponderStandardEditActions.selectAll(_:)): "selectAll:", #selector(UIResponderStandardEditActions.delete(_:)): "delete:",
    ]

    open override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if let command = Self.commands[action] { return graph.canHandleCommand(command) }
        if action == #selector(UIResponderStandardEditActions.paste(_:)) { return UIPasteboard.general.numberOfItems > 0 }
        return super.canPerformAction(action, withSender: sender)
    }

    open override func copy(_ sender: Any?) { graph.handleCommand("copy:") }
    open override func cut(_ sender: Any?) { graph.handleCommand("cut:") }
    open override func selectAll(_ sender: Any?) { graph.handleCommand("selectAll:") }
    open override func delete(_ sender: Any?) { graph.handleCommand("delete:") }
    open override func paste(_ sender: Any?) {
        if graph.handlePaste(UIPasteboard.general.itemProviders, types: UIPasteboard.general.types) { graph.update() }
    }

    open override func accessibilityPerformEscape() -> Bool {
        if graph.dismissTopPresentation() || graph.performKeyboardShortcut(.cancelAction) || stackToGoBack?.goBack() == true {
            graph.update()
            return true
        }
        return false
    }
}

@MainActor
enum FirstResponder {
    private static weak var found: UIResponder?

    static var current: UIResponder? {
        found = nil
        UIKitApplication.shared?.sendAction(#selector(UIResponder.reportFirstResponder), to: nil, from: nil, for: nil)
        return found
    }

    fileprivate static func report(_ responder: UIResponder) { found = responder }
}

extension UIResponder {
    @objc fileprivate func reportFirstResponder() { FirstResponder.report(self) }
}

@MainActor
enum UIKitKeys {
    static func equivalent(_ key: UIKey) -> KeyEquivalent? {
        switch key.keyCode {
        case .keyboardReturnOrEnter, .keypadEnter, .keyboardReturn: return .return
        case .keyboardEscape: return .escape
        case .keyboardDeleteOrBackspace: return .delete
        case .keyboardDeleteForward: return .deleteForward
        case .keyboardTab: return .tab
        case .keyboardSpacebar: return .space
        case .keyboardUpArrow: return .upArrow
        case .keyboardDownArrow: return .downArrow
        case .keyboardLeftArrow: return .leftArrow
        case .keyboardRightArrow: return .rightArrow
        case .keyboardHome: return .home
        case .keyboardEnd: return .end
        case .keyboardPageUp: return .pageUp
        case .keyboardPageDown: return .pageDown
        default: return key.charactersIgnoringModifiers.lowercased().first.map { KeyEquivalent($0) }
        }
    }

    /// Runs the menu command (`.commands`) with the shortcut.
    static func performCommand(_ shortcut: KeyboardShortcut) -> Bool {
        func perform(_ items: [MenuItem]) -> Bool {
            for item in items {
                switch item {
                case let .button(_, _, own, isEnabled, _, action) where own == shortcut && isEnabled:
                    action()
                    return true
                case let .toggle(_, isOn, own, isEnabled, set) where own == shortcut && isEnabled:
                    set(!isOn)
                    return true
                case let .submenu(_, _, items), let .section(_, items):
                    if perform(items) { return true }
                default: break
                }
            }
            return false
        }
        for entry in AppRuntime.commandEntries() {
            switch entry {
            case let .menu(_, items), let .group(_, _, items): if perform(items()) { return true }
            case .standard: break
            }
        }
        return false
    }
}

extension EventModifiers {
    init(_ flags: UIKeyModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.alternate) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
    }
}

extension DynamicTypeSize {
    public init?(_ category: UIContentSizeCategory) {
        switch category {
        case .extraSmall: self = .xSmall
        case .small: self = .small
        case .medium: self = .medium
        case .large: self = .large
        case .extraLarge: self = .xLarge
        case .extraExtraLarge: self = .xxLarge
        case .extraExtraExtraLarge: self = .xxxLarge
        case .accessibilityMedium: self = .accessibility1
        case .accessibilityLarge: self = .accessibility2
        case .accessibilityExtraLarge: self = .accessibility3
        case .accessibilityExtraExtraLarge: self = .accessibility4
        case .accessibilityExtraExtraExtraLarge: self = .accessibility5
        default: return nil
        }
    }
}
#endif
