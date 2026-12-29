#if os(iOS)
import CoreImage.CIFilterBuiltins
import UIKit
import _SwiftUICore

/// The content of `.mask { … }`: its container's mask, never shown itself.
final class MaskSourceNodeView: NodeView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}

/// A blurred view. UIKit has no public blur for a layer's content, so this draws the content into an image, blurs that
/// and shows it in the content's place; the content stays in the hierarchy (it takes touches) behind an empty mask.
/// The image is made again when something inside changed. Views drawn elsewhere (video, materials) don't show in it.
final class BlurNodeView: NodeView {
    private let content = UIView()
    private let image = CALayer()
    private let hiding = CALayer()
    private var radius: CGFloat = 0
    private var isOpaqueBlur = false
    private var sharp: (image: CGImage, frame: CGRect)?

    override var childContainer: UIView { content }

    override init(frame: CGRect) {
        super.init(frame: frame)
        content.layer.anchorPoint = .zero
        addSubview(content)
        image.anchorPoint = .zero
        image.contentsGravity = .resize
        layer.addSublayer(image)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutContents() { content.bounds.size = bounds.size }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .effect(.blur(let radius, let isOpaque)) = content, radius != self.radius || isOpaque != isOpaqueBlur else { return }
        self.radius = radius
        isOpaqueBlur = isOpaque
        update()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return sharp = nil }
        Self.live.add(self)
        Self.pending.add(self)
        // Outside a commit (a container that shows its views itself)
        DispatchQueue.main.async { Self.drawPending() }
    }

    // MARK: Changes inside

    private static let live = NSHashTable<BlurNodeView>.weakObjects()
    private static let pending = NSHashTable<BlurNodeView>.weakObjects()

    /// A view got something new to show: the blurred ones around it are drawn again after the commit.
    static func changed(_ view: AnyObject) {
        guard live.count > 0 else { return }
        var current = view as? UIView
        while let view = current {
            if let blur = view as? BlurNodeView { pending.add(blur) }
            current = view.superview
        }
    }

    static func drawPending() {
        guard pending.count > 0 else { return }
        let views = pending.allObjects
        pending.removeAllObjects()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Inner ones first: their images are in the outer ones'
        for view in views.sorted(by: { $0.depth > $1.depth }) where view.window != nil {
            view.sharp = nil
            view.update()
        }
        CATransaction.commit()
    }

    private var depth: Int { sequence(first: self as UIView, next: \.superview).reduce(0) { count, _ in count + 1 } }

    // MARK: Drawing

    private static let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    private func update() {
        guard radius > 0.1 else {
            content.layer.mask = nil
            image.contents = nil
            sharp = nil
            return
        }
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        if sharp == nil { sharp = drawContent() }
        guard let sharp else { return }
        content.layer.mask = hiding
        let scale = CGFloat(sharp.image.width) / sharp.frame.width
        let source = CIImage(cgImage: sharp.image)
        let margin = isOpaqueBlur ? 0 : (radius * 3 * scale).rounded(.up)
        let blurred = (isOpaqueBlur ? source.clampedToExtent() : source).applyingGaussianBlur(sigma: Double(radius * scale))
        let extent = source.extent.insetBy(dx: -margin, dy: -margin)
        guard let result = Self.context.createCGImage(blurred, from: extent) else { return }
        image.contents = result
        image.frame = sharp.frame.insetBy(dx: -margin / scale, dy: -margin / scale)
    }

    private func drawContent() -> (image: CGImage, frame: CGRect)? {
        var frame = bounds
        if !isOpaqueBlur { for child in content.subviews where child.frame.width > 0 { frame = frame.union(child.frame) } }
        // What is outside the screen by more than its size isn't worth the memory.
        frame = frame.intersection(bounds.insetBy(dx: -bounds.width - 1000, dy: -bounds.height - 1000))
        // A strong blur needs few pixels.
        let scale = min(UIKitText.pixelScale, max(0.25, 8 / max(radius, 1)))
        let width = Int((frame.width * scale).rounded(.up)), height = Int((frame.height * scale).rounded(.up))
        guard width > 0, height > 0, width * height < 40_000_000, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -frame.minX, y: -frame.minY)
        content.layer.mask = nil
        content.layoutIfNeeded()
        content.layer.render(in: context)
        return context.makeImage().map { ($0, CGRect(x: frame.minX, y: frame.minY, width: CGFloat(width) / scale, height: CGFloat(height) / scale)) }
    }
}

/// A container with a display effect, and the touch target of gestures: tap targets, pointer handlers, press states,
/// menus, drags and drops.
final class EffectNodeView: NodeView {
    private var isTapTarget = false
    private var filter: ColorFilter?
    private lazy var clipLayer = CAShapeLayer()
    /// `contentShape`: the area that takes touches
    private var hitShape: CGPath?
    private var isFocusable = false
    private var edgeBar: ScrollEdgeBar?
    private var wantsFocus = false
    private var row: ListRowShape?
    private var rowHighlight: CALayer?

    private var actions: RenderActions? { node?.actions }
    var sheetDrag: (@MainActor (SheetDrag) -> SheetDrag.Answer)? { actions?.sheetDrag }
    private var takesPointer: Bool { isTapTarget || actions?.pointer != nil || actions?.pressed != nil || actions?.primary != nil }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .effect(let effect) = content else {
            updateInteractions()
            return
        }
        var alpha: CGFloat = 1, geometry = EffectGeometry.identity, filter: ColorFilter?, shadow: ResolvedShadow?
        var clip: CGPath?, blend: BlendMode = .normal, focusable = false, edgeBar: Edge?
        isTapTarget = false
        hitShape = nil
        row = nil
        switch effect {
        case .opacity(let value): alpha = CGFloat(value)
        case .clip(let path): clip = path.cgPath
        case .tapTarget: isTapTarget = true
        case .mask, .maskSource, .group, .pointer, .blur, .popover, .menu: break
        case let .transform(offset, scale, rotation, anchor):
            geometry = .anchored(offset: offset, scale: scale, rotationDegrees: rotation, anchor: anchor)
        case .projection(let matrix): geometry = .projection(matrix)
        case .shadow(let value): shadow = value
        case let .focusable(wants, _):
            focusable = true
            updateFocus(wants)
        case .colorFilter(let value): filter = value
        case .blendMode(let mode): blend = mode
        case .contentShape(let path): hitShape = path.cgPath
        case .scrollEdgeBar(let edge): edgeBar = edge
        case .listRow(let shape): row = shape
        }
        if edgeBar != self.edgeBar?.edge { self.edgeBar = edgeBar.map { ScrollEdgeBar(view: self, edge: $0) } }
        baseAlpha = alpha
        effectGeometry = geometry
        isFocusable = focusable
        applyClip(clip)
        layer.shadowOpacity = shadow == nil ? 0 : 1
        if let shadow {
            layer.shadowColor = UIColor(colorFilter?.apply(shadow.color) ?? shadow.color).cgColor
            layer.shadowRadius = shadow.radius
            layer.shadowOffset = shadow.offset
        }
        let compositing = Self.compositingFilter(blend)
        if (layer.compositingFilter as? String) != compositing { layer.compositingFilter = compositing }
        if filter != self.filter {
            self.filter = filter
            Self.usesColorFilters = true
            passColorFilterOn()
        }
        if case .effect(.mask) = content {} else if mask != nil { mask = nil }
        updateInteractions()
        updateAccessibility()
    }

    private var clipPath: CGPath?

    override func layoutContents() {
        super.layoutContents()
        if clipPath != nil { applyClip(clipPath) }
    }

    override func placeChildren() {
        super.placeChildren()
        (mask as? NodeView)?.remainderAround = pixelRemainder
    }

    private func applyClip(_ path: CGPath?) {
        clipPath = path
        guard let path else {
            if clipsToBounds { clipsToBounds = false }
            if layer.mask != nil, mask == nil { layer.mask = nil }
            return
        }
        // A plain rectangle needs no mask, which would be drawn off screen on every frame.
        var rect = CGRect.zero
        if path.isRect(&rect), rect.equalTo(bounds) || rect.equalTo(CGRect(origin: .zero, size: nodeFrame.size)) {
            clipsToBounds = true
            layer.mask = nil
        } else {
            clipsToBounds = false
            // To the pixels the view was put on
            var fit = CGAffineTransform(scaleX: nodeFrame.width > 0 ? bounds.width / nodeFrame.width : 1, y: nodeFrame.height > 0 ? bounds.height / nodeFrame.height : 1)
            clipLayer.path = fit.isIdentity ? path : path.copy(using: &fit) ?? path
            if layer.mask !== clipLayer { layer.mask = clipLayer }
        }
    }

    override var childColorFilter: ColorFilterChain? {
        guard let filter else { return colorFilter }
        return ColorFilterChain(filters: [filter] + (colorFilter?.filters ?? []))
    }

    private static func compositingFilter(_ mode: BlendMode) -> String? {
        switch mode {
        case .normal: nil
        case .multiply: "multiplyBlendMode"
        case .screen: "screenBlendMode"
        case .overlay: "overlayBlendMode"
        case .darken: "darkenBlendMode"
        case .lighten: "lightenBlendMode"
        case .colorDodge: "colorDodgeBlendMode"
        case .colorBurn: "colorBurnBlendMode"
        case .softLight: "softLightBlendMode"
        case .hardLight: "hardLightBlendMode"
        case .difference: "differenceBlendMode"
        case .exclusion: "exclusionBlendMode"
        case .hue: "hueBlendMode"
        case .saturation: "saturationBlendMode"
        case .color: "colorBlendMode"
        case .luminosity: "luminosityBlendMode"
        case .sourceAtop: "sourceAtop"
        case .destinationOver: "destOver"
        case .destinationOut: "destOut"
        case .plusDarker: "plusD"
        case .plusLighter: "plusL"
        }
    }

    // MARK: Focus

    override var canBecomeFirstResponder: Bool { isFocusable }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if let node { graphHost?.graph.setFocusedNode(node) }
        actions?.focusChanged?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        if isFocusable { actions?.focusChanged?(false) }
        return true
    }

    private func updateFocus(_ wants: Bool) {
        guard wants != wantsFocus else { return }
        wantsFocus = wants
        DispatchQueue.main.async { [weak self] in
            guard let self, self.wantsFocus == wants, self.window != nil else { return }
            if wants, !self.isFirstResponder { _ = self.becomeFirstResponder() } else if !wants, self.isFirstResponder { _ = self.resignFirstResponder() }
        }
    }

    // MARK: Hit testing

    /// Whether the content shape of this view, or of one directly inside, holds the point (nil: none has one).
    private func contentShapeContains(_ point: CGPoint) -> Bool? {
        if let hitShape { return hitShape.contains(point) }
        var current: UIView = self
        while current.subviews.count == 1, let child = current.subviews.first as? EffectNodeView {
            if let shape = child.hitShape { return shape.contains(child.convert(point, from: self)) }
            current = child
        }
        return nil
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard canTakeTouches else { return nil }
        let inside = contentShapeContains(point)
        if inside == false { return nil }
        if let hit = childHit(point, with: event) { return hit }
        if row != nil, bounds.contains(point) {
            if let button = rowMenu { return button }
            if let button = rowButton { return button }
        }
        let takes = takesPointer || contextMenu != nil || isFocusable || actions?.secondaryClick != nil || actions?.dragItem != nil || actions?.drop != nil || actions?.horizontalPan != nil || actions?.heldDrag != nil
        return takes && (inside ?? bounds.contains(point)) ? self : nil
    }

    // MARK: List rows

    /// The button that fills this row.
    private var rowButton: ButtonNodeView? {
        func find(_ view: UIView) -> ButtonNodeView? {
            for child in view.subviews {
                if let button = child as? ButtonNodeView { if button.fillsRow { return button } else { continue } }
                if let found = find(child) { return found }
            }
            return nil
        }
        return find(self)
    }

    var isListRow: Bool { row != nil }
    /// The list row the view is in, or is, when it fills it.
    var listRow: EffectNodeView? {
        var view: UIView? = self
        while let current = view {
            if let effect = current as? EffectNodeView, effect.isListRow { return effect }
            view = current.superview
        }
        return nil
    }
    /// The row's outline, all corners round
    var rowPath: CGPath? { row.map { UIBezierPath(roundedRect: bounds, cornerRadius: $0.radius).cgPath } }

    /// A picker's or a menu's button that fills this row
    private var rowMenu: MenuButton? {
        func find(_ view: UIView) -> MenuButton? {
            for child in view.subviews {
                if let menu = child as? MenuNodeView { if menu.fillsRow { return menu.button(covering: self) } else { continue } }
                if let found = find(child) { return found }
            }
            return nil
        }
        return find(self)
    }

    /// The row lights up under a finger that presses it.
    func setRowPressed(_ pressed: Bool) {
        guard let row, pressed != (rowHighlight != nil) else { return }
        guard pressed else {
            rowHighlight?.removeFromSuperlayer()
            rowHighlight = nil
            return
        }
        let highlight = CALayer()
        highlight.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.14) : UIColor(white: 0, alpha: 0.1) }.resolvedColor(with: traitCollection).cgColor
        highlight.frame = bounds
        highlight.cornerCurve = .continuous
        highlight.cornerRadius = row.radius
        highlight.maskedCorners = [row.top ? [.layerMinXMinYCorner, .layerMaxXMinYCorner] : [], row.bottom ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner] : []]
        layer.addSublayer(highlight)
        rowHighlight = highlight
    }

    private var swipeRecognizer: UIPanGestureRecognizer?

    @objc private func swiped(_ recognizer: UIPanGestureRecognizer) {
        let phase: HorizontalPan.Phase
        switch recognizer.state {
        case .began: phase = .began
        case .changed: phase = .changed
        case .ended, .cancelled, .failed: phase = .ended
        default: return
        }
        actions?.horizontalPan?(HorizontalPan(phase: phase, translation: recognizer.translation(in: self).x, velocity: recognizer.velocity(in: self).x, width: bounds.width))
    }

    private var dragHold: UILongPressGestureRecognizer?
    private var dragStart: CGFloat = 0

    @objc private func heldAndMoved(_ recognizer: UILongPressGestureRecognizer) {
        guard let drag = actions?.heldDrag else { return }
        let y = recognizer.location(in: nil).y
        switch recognizer.state {
        case .began:
            dragStart = y
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            drag(.began(recognizer.location(in: self).y - bounds.midY))
        case .changed: drag(.moved(y - dragStart))
        case .ended, .cancelled, .failed: drag(.ended)
        default: break
        }
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === swipeRecognizer, let pan = swipeRecognizer else { return super.gestureRecognizerShouldBegin(recognizer) }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y) * 1.5
    }

    // MARK: Touches

    /// The first finger leads; when it lifts before the second, the touch goes on from where it was.
    private var fingers: [UITouch] = []
    var hasOneFinger: Bool { fingers.count == 1 && fingers[0].phase != .ended && fingers[0].phase != .cancelled }
    private var lead = CGPoint.zero
    private var touchStart = CGPoint.zero
    private var pinch: Pinch?
    private var isPressed = false

    /// Two fingers since the second came down.
    private struct Pinch {
        let start: CGPoint
        let spread: CGFloat
        var angle: Double
        var turned = 0.0

        init(_ a: CGPoint, _ b: CGPoint) {
            start = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            spread = max(1, hypot(b.x - a.x, b.y - a.y))
            angle = Self.angle(a, b)
        }

        private static func angle(_ a: CGPoint, _ b: CGPoint) -> Double { atan2(b.y - a.y, b.x - a.x) * 180 / .pi }

        mutating func read(_ a: CGPoint, _ b: CGPoint) -> PointerEvent.Pinch {
            let now = Self.angle(a, b)
            // The short way round, added up, so more than half a turn counts on.
            turned += (now - angle + 540).truncatingRemainder(dividingBy: 360) - 180
            angle = now
            return .init(magnification: hypot(b.x - a.x, b.y - a.y) / spread, degrees: turned, startLocation: start)
        }
    }

    private func location(_ touch: UITouch) -> CGPoint {
        let point = touch.location(in: self)
        return CGPoint(x: point.x + lead.x, y: point.y + lead.y)
    }

    private func send(_ phase: PointerEvent.Phase, _ touch: UITouch, pinch: PointerEvent.Pinch? = nil) {
        actions?.pointer?(PointerEvent(phase: phase, location: location(touch), timestamp: touch.timestamp, pinch: pinch))
    }

    /// A finger that went down on a button or a tap target inside and then moved: this view's drag takes it over.
    func adopt(_ touch: UITouch, from start: CGPoint) {
        fingers = [touch]
        lead = .zero
        actions?.pointer?(PointerEvent(phase: .began, location: convert(start, from: nil), timestamp: touch.timestamp))
        send(.moved, touch)
    }

    override var showsPress: Bool { actions?.pressed != nil }
    override func showPressed(_ pressed: Bool) { setPressed(pressed) }

    private func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        actions?.pressed?(pressed)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if isFocusable, !isFirstResponder { _ = becomeFirstResponder() }
        guard takesPointer else { return super.touchesBegan(touches, with: event) }
        for touch in touches where fingers.count < 2 {
            fingers.append(touch)
            if fingers.count == 1 {
                lead = .zero
                touchStart = touch.location(in: nil)
                graphHost?.pinchTarget = actions?.pointer == nil ? nil : self
                setPressed(true)
                send(.began, touch)
            } else if actions?.pointer != nil {
                pinch = Pinch(fingers[0].location(in: self), fingers[1].location(in: self))
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let adopter { return adopter.touchesMoved(touches, with: event) }
        guard let first = fingers.first else { return super.touchesMoved(touches, with: event) }
        if actions?.pointerTakesDrag != true, handOver(first, from: touchStart) {
            fingers = []
            pinch = nil
            send(.cancelled, first)
            setPressed(false)
            return
        }
        let read = fingers.count == 2 ? pinch?.read(fingers[0].location(in: self), fingers[1].location(in: self)) : nil
        send(.moved, first, pinch: read)
        setPressed(isInside(first))
    }

    /// A finger may leave the view a little and still press it, as UIKit's buttons.
    private func isInside(_ touch: UITouch) -> Bool {
        let slop: CGFloat = touch.type == .indirectPointer ? 0 : 40
        return bounds.insetBy(dx: -slop, dy: -slop).contains(location(touch))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let adopter {
            self.adopter = nil
            return adopter.touchesEnded(touches, with: event)
        }
        guard !fingers.isEmpty else { return super.touchesEnded(touches, with: event) }
        for touch in touches {
            guard let index = fingers.firstIndex(of: touch) else { continue }
            if fingers.count == 2 {
                if index == 0 {
                    let from = fingers[0].location(in: self), to = fingers[1].location(in: self)
                    lead = CGPoint(x: lead.x + from.x - to.x, y: lead.y + from.y - to.y)
                }
                fingers.remove(at: index)
                pinch = nil
                // One finger again: this ends the pinch.
                send(.moved, fingers[0])
            } else {
                let pressed = isInside(touch)
                fingers = []
                send(.ended, touch)
                setPressed(false)
                if pressed { actions?.primary?() }
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let adopter {
            self.adopter = nil
            return adopter.touchesCancelled(touches, with: event)
        }
        guard let first = fingers.first else { return super.touchesCancelled(touches, with: event) }
        guard touches.contains(first) || fingers.count == 1 else { return }
        fingers = []
        pinch = nil
        send(.cancelled, first)
        setPressed(false)
    }

    /// Does what a tap in the middle does.
    override func activate() -> Bool {
        guard let actions else { return false }
        if let primary = actions.primary {
            primary()
            return true
        }
        guard actions.pointerTakesTap, let pointer = actions.pointer else { return false }
        let point = CGPoint(x: bounds.midX, y: bounds.midY), time = CACurrentMediaTime()
        actions.pressed?(true)
        pointer(PointerEvent(phase: .began, location: point, timestamp: time))
        pointer(PointerEvent(phase: .ended, location: point, timestamp: time + 0.05))
        actions.pressed?(false)
        return true
    }

    override var canActivate: Bool { actions?.primary != nil || actions?.pointerTakesTap == true }

    override func setDefaultAccessibility() {
        // A styled button is one element, named by its label. A tap gesture around other elements leaves them to be found.
        let isButton = actions?.primary != nil && actions?.pressed != nil
        isAccessibilityElement = isButton
        accessibilityLabel = nil
        accessibilityTraits = isButton ? .button : .none
    }

    // MARK: Menus, drags and drops

    private var holdRecognizer: UILongPressGestureRecognizer?
    private var clickRecognizer: UITapGestureRecognizer?
    private var dragInteraction: UIDragInteraction?
    private var dropInteraction: UIDropInteraction?
    private var openedMenu = false
    private var contextMenu: ContextMenu?

    private func updateMenu() {
        let holds = if case .effect(.menu(_, true))? = node?.content { true } else { false }
        guard holds != (contextMenu != nil) else { return }
        if let contextMenu { removeInteraction(contextMenu.interaction) }
        contextMenu = holds ? ContextMenu(view: self) : nil
    }

    /// The shape lifted out of the page with a context menu
    var previewPath: CGPath? { hitShape }

    private func updateInteractions() {
        updateMenu()
        isMultipleTouchEnabled = actions?.pointer != nil
        let drags = actions?.dragItem != nil
        if (actions?.horizontalPan != nil) != (swipeRecognizer != nil) {
            if let swipeRecognizer {
                removeGestureRecognizer(swipeRecognizer)
                self.swipeRecognizer = nil
            } else {
                let pan = UIPanGestureRecognizer(target: self, action: #selector(swiped))
                pan.delegate = self
                pan.maximumNumberOfTouches = 1
                addGestureRecognizer(pan)
                swipeRecognizer = pan
            }
        }
        if (actions?.heldDrag != nil) != (dragHold != nil) {
            if let dragHold {
                removeGestureRecognizer(dragHold)
                self.dragHold = nil
            } else {
                let hold = UILongPressGestureRecognizer(target: self, action: #selector(heldAndMoved))
                addGestureRecognizer(hold)
                dragHold = hold
            }
        }
        if (actions?.secondaryClick != nil) != (holdRecognizer != nil) {
            if let holdRecognizer, let clickRecognizer {
                removeGestureRecognizer(holdRecognizer)
                removeGestureRecognizer(clickRecognizer)
                self.holdRecognizer = nil
                self.clickRecognizer = nil
            } else {
                let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
                hold.delegate = self
                let click = UITapGestureRecognizer(target: self, action: #selector(secondaryClicked))
                click.buttonMaskRequired = .secondary
                click.allowedTouchTypes = [UITouch.TouchType.indirectPointer.rawValue as NSNumber]
                addGestureRecognizer(hold)
                addGestureRecognizer(click)
                holdRecognizer = hold
                clickRecognizer = click
            }
        }
        // Where the view drags too, holding on opens the menu and moving drags.
        holdRecognizer?.minimumPressDuration = drags ? 0.75 : 0.45
        if drags != (dragInteraction != nil) {
            if let dragInteraction {
                removeInteraction(dragInteraction)
                self.dragInteraction = nil
            } else {
                let interaction = UIDragInteraction(delegate: self)
                interaction.isEnabled = true
                addInteraction(interaction)
                dragInteraction = interaction
            }
        }
        if (actions?.drop != nil) != (dropInteraction != nil) {
            if let dropInteraction {
                removeInteraction(dropInteraction)
                self.dropInteraction = nil
            } else {
                let interaction = UIDropInteraction(delegate: self)
                addInteraction(interaction)
                dropInteraction = interaction
            }
        }
    }

    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let open = actions?.secondaryClick else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        openedMenu = true
        open(recognizer.location(in: self))
    }

    @objc private func secondaryClicked(_ recognizer: UITapGestureRecognizer) {
        actions?.secondaryClick?(recognizer.location(in: self))
    }
}

extension EffectNodeView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // The drag's own hold runs beside the menu's.
        recognizer === holdRecognizer && dragInteraction != nil && other.view === self
    }
}

extension EffectNodeView: UIDragInteractionDelegate {
    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
        guard let provider = actions?.dragItem?() as? NSItemProvider else { return [] }
        return [UIDragItem(itemProvider: provider)]
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: any UIDragSession) {
        // Moving on from an open menu closes it.
        if openedMenu { graphHost?.dismissTopPresentation() }
        openedMenu = false
        DragSessions.update(.active)
    }

    func dragInteraction(_ interaction: UIDragInteraction, session: any UIDragSession, didEndWith operation: UIDropOperation) {
        DragSessions.update(.ended(operation == .move ? .move : operation == .copy ? .copy : .cancel))
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionAllowsMoveOperation session: any UIDragSession) -> Bool { true }
}

extension EffectNodeView: UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        guard let actions, actions.drop != nil else { return false }
        return session.hasItemsConforming(toTypeIdentifiers: actions.dropTypes)
    }

    private func note(_ session: any UIDropSession) {
        DragSessions.items = session.items.map(\.itemProvider)
        DragSessions.location = session.location(in: self)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnter session: any UIDropSession) {
        note(session)
        actions?.dropTargeted?(true)
        actions?.dropUpdated?(session.location(in: self))
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        note(session)
        actions?.dropUpdated?(session.location(in: self))
        return UIDropProposal(operation: session.localDragSession != nil && session.allowsMoveOperation ? .move : .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession) {
        note(session)
        actions?.dropTargeted?(false)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        note(session)
        actions?.dropTargeted?(false)
        _ = actions?.drop?(session.items.map(\.itemProvider), session.location(in: self))
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession) { DragSessions.items = [] }
}
#endif
