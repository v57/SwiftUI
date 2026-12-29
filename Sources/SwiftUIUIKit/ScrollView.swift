#if os(iOS)
import UIKit
import _SwiftUICore

/// UIScrollView that hands the taps nothing in it takes to a gesture around it.
private final class NodeScrollView: UIScrollView {
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        outer?.touchesBegan(touches, with: event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        outer?.touchesMoved(touches, with: event)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        outer?.touchesEnded(touches, with: event)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        outer?.touchesCancelled(touches, with: event)
    }

    private var outer: UIView? { superview?.superview }

    /// A drag gesture in it that follows the finger keeps it, whatever way it goes, as in SwiftUI's own scroll views
    /// (measured on iOS 27: a simultaneous gesture too, and one after a hold only once held).
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === panGestureRecognizer, recognizer.numberOfTouches == 1 else { return super.gestureRecognizerShouldBegin(recognizer) }
        let moved = panGestureRecognizer.translation(in: self), now = recognizer.location(in: self)
        let distance = max(10, hypot(moved.x, moved.y))
        var view = hitTest(CGPoint(x: now.x - moved.x, y: now.y - moved.y), with: nil)
        while let current = view, current !== self {
            if let drag = (current as? NodeView)?.node?.actions.dragDistance?(), drag <= distance { return false }
            view = current.superview
        }
        return super.gestureRecognizerShouldBegin(recognizer)
    }

    /// Buttons in it give way to a scroll, UIKit's own controls too, but sliders and switches keep their drags.
    override func touchesShouldCancel(in view: UIView) -> Bool {
        !(view is UISlider || view is UISwitch) || super.touchesShouldCancel(in: view)
    }
}

final class ScrollNodeView: NodeView, UIScrollViewDelegate {
    private let scrollView = NodeScrollView()
    private let content = ContentView()
    private var model: ResolvedScrollView?
    private var lastRequest = 0
    private var lastFlash = 0
    private var appliedInitialAnchor = false
    private var reportedOffset = CGPoint.zero
    /// An offset asked for before the content was long enough
    private var isApplying = false

    /// The scrolled content: takes touches wherever its views are.
    private final class ContentView: NodeView {}

    override var childContainer: UIView { content }
    override var isAccessibilityContainer: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delegate = self
        scrollView.backgroundColor = .clear
        scrollView.addSubview(content)
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .scrollView(let model) = content else { return }
        self.model = model
        isApplying = true
        defer {
            isApplying = false
            report()
        }
        let hidden: Set<ScrollIndicatorVisibility> = [.hidden, .never]
        scrollView.showsVerticalScrollIndicator = model.axes.contains(.vertical) && model.showsIndicators && !hidden.contains(model.verticalIndicator)
        scrollView.showsHorizontalScrollIndicator = model.axes.contains(.horizontal) && model.showsIndicators && !hidden.contains(model.horizontalIndicator)
        scrollView.isScrollEnabled = model.isScrollEnabled
        scrollView.clipsToBounds = model.clipsContent
        scrollView.keyboardDismissMode = model.dismissesKeyboard ? .interactive : .none
        applyEdgeEffects(model.edgeEffects)
        layoutScrolled()
        if model.scrollRequestID != lastRequest, let target = model.requestedOffset {
            lastRequest = model.scrollRequestID
            // Stops a throw first, which would take the offset back.
            if scrollView.isDecelerating { scrollView.setContentOffset(scrollView.contentOffset, animated: false) }
            if node?.contentAnimation != nil, window != nil, UIView.areAnimationsEnabled {
                scrollView.setContentOffset(target, animated: true)
            } else {
                scrollView.contentOffset = target
                reportedOffset = target
            }
        } else if !appliedInitialAnchor, let anchor = model.initialAnchor, bounds.width > 0, bounds.height > 0, model.contentSize.width > 0, model.contentSize.height > 0 {
            // `defaultScrollAnchor`: starts there once the content has a size.
            appliedInitialAnchor = true
            scrollView.contentOffset = CGPoint(x: limit.x * anchor.x, y: limit.y * anchor.y)
        }
        if model.flashCount != lastFlash {
            lastFlash = model.flashCount
            if lastFlash > 0 { scrollView.flashScrollIndicators() }
        }
    }

    private var edgeEffects: ScrollEdgeEffects?

    private func applyEdgeEffects(_ effects: ScrollEdgeEffects) {
        guard effects != edgeEffects, #available(iOS 26.0, *) else { return }
        edgeEffects = effects
        showEdgeEffects(effects)
    }

    var isUnderWords = false {
        didSet { if isUnderWords != oldValue, #available(iOS 26.0, *), let edgeEffects { showEdgeEffects(edgeEffects) } }
    }

    @available(iOS 26.0, *)
    private func showEdgeEffects(_ effects: ScrollEdgeEffects) {
        let leftToRight = effectiveUserInterfaceLayoutDirection == .leftToRight
        for (edge, effect) in [
            (Edge.Set.top, scrollView.topEdgeEffect), (.bottom, scrollView.bottomEdgeEffect),
            (.leading, leftToRight ? scrollView.leftEdgeEffect : scrollView.rightEdgeEffect), (.trailing, leftToRight ? scrollView.rightEdgeEffect : scrollView.leftEdgeEffect),
        ] {
            effect.isHidden = effects.hidden.contains(edge) || edge == .top && isAtTop
            effect.style = effects.hard.contains(edge) ? .hard : effects.soft.contains(edge) ? .soft : edge == .top && isUnderWords ? .hard : .automatic
        }
    }

    /// Nothing is under a bar at the top then: a bar with only words would show its edge all the same.
    private var isAtTop = true

    private func updateTopEffect() {
        guard #available(iOS 26.0, *), isAtTop != (scrollView.contentOffset.y <= 0.5) else { return }
        isAtTop.toggle()
        let isHidden = isAtTop || edgeEffects?.hidden.contains(.top) == true
        UIView.animate(withDuration: 0.2) { self.scrollView.topEdgeEffect.isHidden = isHidden }
    }

    var nativeScrollView: UIScrollView { scrollView }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        ScrollEdgeBar.connectSoon()
    }

    private var limit: CGPoint {
        CGPoint(x: max(0, scrollView.contentSize.width - bounds.width), y: max(0, scrollView.contentSize.height - bounds.height))
    }

    private func bounces(_ axis: Axis.Set, _ behavior: ScrollBounceBehavior, _ length: CGFloat, _ viewport: CGFloat) -> Bool {
        guard let model, model.axes.contains(axis) else { return false }
        return behavior != .basedOnSize || length > viewport + 0.5
    }

    private func layoutScrolled() {
        guard let model else { return }
        if scrollView.frame != bounds { scrollView.frame = bounds }
        let size = CGSize(
            width: model.axes.contains(.horizontal) ? model.contentSize.width + model.contentOrigin.x : bounds.width,
            height: model.axes.contains(.vertical) ? model.contentSize.height + model.contentOrigin.y : bounds.height)
        content.nodeFrame = CGRect(origin: .zero, size: size)
        if scrollView.contentSize != size { scrollView.contentSize = size }
        let vertical = bounces(.vertical, model.verticalBounce, size.height, bounds.height)
        let horizontal = bounces(.horizontal, model.horizontalBounce, size.width, bounds.width)
        scrollView.alwaysBounceVertical = vertical
        scrollView.alwaysBounceHorizontal = horizontal && (!model.axes.contains(.vertical) || size.width > bounds.width + 0.5)
        scrollView.bounces = vertical || horizontal
        // Shorter content: back to its end, as UIKit does only for a scroll of its own.
        guard !scrollView.isTracking, !scrollView.isDecelerating else { return }
        let offset = scrollView.contentOffset
        let clamped = CGPoint(x: min(max(0, offset.x), limit.x), y: min(max(0, offset.y), limit.y))
        if clamped != offset { scrollView.contentOffset = clamped }
    }

    override func layoutContents() {
        isApplying = true
        layoutScrolled()
        isApplying = false
        report()
    }

    private func report() {
        updateTopEffect()
        let offset = scrollView.contentOffset
        guard offset != reportedOffset else { return }
        reportedOffset = offset
        node?.actions.scrolled?(offset)
        for bar in graphHost?.navigationBars.allObjects ?? [] { bar.scrolled(self) }
    }

    var scrolledOffset: CGPoint { scrollView.contentOffset }
    var scrollsVertically: Bool { model?.axes.contains(.vertical) == true }
    var scrollsHorizontally: Bool { model?.axes.contains(.horizontal) == true }

    /// Scrolls just enough to show a part of the view (its coordinates).
    func reveal(_ rect: CGRect) {
        guard scrollView.isScrollEnabled else { return }
        scrollView.scrollRectToVisible(scrollView.convert(rect, from: self), animated: true)
    }

    // MARK: UIScrollViewDelegate

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if !isApplying {
            moveSheet()
            report()
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        let isAtTop = scrollView.contentOffset.y <= 0 && model?.axes.contains(.vertical) == true
        sheet = isAtTop ? sheetAround.map { ($0, scrollView.panGestureRecognizer.translation(in: nil).y, 0) } : nil
        node?.actions.scrollPhase?(.interacting)
    }

    // MARK: In a sheet

    /// The card a drag from the top moves instead, the finger's place then, and how far the card went
    private var sheet: (card: EffectNodeView, start: CGFloat, distance: CGFloat)?

    private var sheetAround: EffectNodeView? {
        var view = superview
        while let current = view {
            if let effect = current as? EffectNodeView, effect.sheetDrag != nil { return effect }
            view = current.superview
        }
        return nil
    }

    private func moveSheet() {
        guard let sheet, scrollView.isTracking, scrollView.isDragging else { return }
        let moved = scrollView.panGestureRecognizer.translation(in: nil).y - sheet.start
        let distance = sheet.card.sheetDrag?(.moved(moved)).distance ?? 0
        self.sheet?.distance = distance
        let rest = CGPoint(x: scrollView.contentOffset.x, y: max(0, distance - moved))
        if scrollView.contentOffset != rest { scrollView.contentOffset = rest }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        if let sheet {
            self.sheet = nil
            if sheet.distance != 0 {
                // UIKit's velocity is the content's, in points a millisecond.
                _ = sheet.card.sheetDrag?(.ended(sheet.distance, velocity: -velocity.y * 1000))
                if scrollView.contentOffset.y <= 0 { targetContentOffset.pointee.y = 0 }
            }
        }
        guard model?.snaps == true, let target = node?.actions.scrollSnapTarget?(targetContentOffset.pointee) else { return }
        targetContentOffset.pointee = target
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        node?.actions.scrollPhase?(decelerate ? .decelerating : .idle)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { node?.actions.scrollPhase?(.idle) }

    /// A tap on the status bar scrolls the outermost vertical scroll view up.
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        model?.axes.contains(.vertical) == true && superview?.firstAncestor(ScrollNodeView.self) == nil
    }

    // MARK: Touches

    /// Content that isn't clipped takes touches outside the scroll view too.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard canTakeTouches else { return nil }
        let inside = bounds.contains(point)
        guard inside || model?.clipsContent == false else { return nil }
        if let hit = content.hitTest(content.convert(point, from: self), with: event) { return hit }
        // Its indicators
        return inside ? scrollView.hitTest(scrollView.convert(point, from: self), with: event) ?? scrollView : nil
    }
}
#endif
