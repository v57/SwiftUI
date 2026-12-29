#if os(iOS)
import UIKit
import _SwiftUICore

/// Base of every node view. Its layer's anchor is the top left corner, so the node's transforms are the same matrices as
/// on the other backends. Opacity and transforms are made of the view's own effect and the renderer's transition.
@MainActor
class NodeView: UIView {
    weak var node: RenderNode?
    private(set) weak var backend: UIKitBackend?

    /// Where the renderer's children go.
    var childContainer: UIView { self }
    /// A view of its own under its children's (a button's glass)
    var underlay: UIView? { nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.anchorPoint = .zero
        isExclusiveTouch = false
        insetsLayoutMarginsFromSafeArea = false
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Shows the content (`applyContent` keeps what the filters need).
    func apply(_ content: RenderContent, backend: UIKitBackend) {}

    final func show(_ content: RenderContent, backend: UIKitBackend) {
        self.backend = backend
        apply(content, backend: backend)
    }

    /// The frame in the parent's space, whatever the transform. The view itself lies on whole pixels.
    var nodeFrame: CGRect = .zero { didSet { if nodeFrame != oldValue { place() } } }

    /// How far the view's exact place on the screen is from the pixel it was put on: its children count it in, so each
    /// edge is rounded where it is on the screen, as SwiftUI does (two fills that share an edge share its pixel too,
    /// however deep each is).
    private(set) var pixelRemainder = CGPoint.zero

    /// Whether the size is rounded with the edges (a text's isn't: it would wrap).
    var roundsSize: Bool { true }

    private func place() {
        let scale = UIKitText.pixelScale
        func round(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let around = (superview as? NodeView)?.pixelRemainder ?? remainderAround
        let exact = nodeFrame.offsetBy(dx: around.x, dy: around.y)
        var origin = exact.origin, size = exact.size, remainder = CGPoint.zero
        var offset = CGSize.zero, isMoved = true
        switch effectGeometry {
        case .identity: break
        case let .anchored(moved, scale, rotation, _) where scale == CGSize(width: 1, height: 1) && rotation == 0: offset = moved
        case .anchored, .projection: isMoved = false
        }
        if isMoved {
            origin = CGPoint(x: round(exact.minX), y: round(exact.minY))
            let shown = CGPoint(x: exact.minX + offset.width, y: exact.minY + offset.height)
            let pixel = CGPoint(x: round(shown.x), y: round(shown.y))
            remainder = CGPoint(x: shown.x - pixel.x, y: shown.y - pixel.y)
            roundedOffset = offset == .zero ? nil : CGSize(width: pixel.x - origin.x, height: pixel.y - origin.y)
            if roundsSize, size.width.isFinite, size.height.isFinite {
                size = CGSize(width: max(0, round(shown.x + size.width) - pixel.x), height: max(0, round(shown.y + size.height) - pixel.y))
            }
        } else {
            roundedOffset = nil
        }
        if center != origin { center = origin }
        if bounds.size != size {
            bounds.size = size
            layoutContents()
        }
        if effectGeometry != .identity || !presentation.isIdentity { updateTransform() }
        guard remainder != pixelRemainder else { return }
        pixelRemainder = remainder
        placeChildren()
    }

    /// The remainder around a view outside its parent's hierarchy (a mask).
    var remainderAround = CGPoint.zero { didSet { if remainderAround != oldValue { place() } } }
    /// The offset effect's, between pixels
    private var roundedOffset: CGSize?

    func placeChildren() {
        for case let child as NodeView in childContainer.subviews where childContainer === self { child.place() }
    }

    /// Whether the view looks different while it is pressed (a menu's button presses what it is over).
    var showsPress: Bool { false }
    func showPressed(_ pressed: Bool) {}

    /// Lays out what the view holds itself for its new size (not the renderer's children).
    func layoutContents() {}

    // MARK: Opacity and transform

    var baseAlpha: CGFloat = 1 { didSet { if baseAlpha != oldValue { updateAlpha() } } }
    /// The view's own transform effect (`scaleEffect`, `rotationEffect`, `GeometryEffect`, …)
    var effectGeometry: EffectGeometry = .identity {
        didSet {
            guard effectGeometry != oldValue else { return }
            place()
            if effectGeometry == .identity, presentation.isIdentity { updateTransform() }
        }
    }
    private var presentation = RenderPresentation.identity

    enum EffectGeometry: Equatable {
        case identity
        /// Scale and rotation about a unit anchor, then the offset
        case anchored(offset: CGSize, scale: CGSize, rotationDegrees: Double, anchor: UnitPoint)
        case projection(ProjectionTransform)
    }

    func applyPresentation(_ presentation: RenderPresentation) {
        self.presentation = presentation
        updateAlpha()
        updateTransform()
    }

    private func updateAlpha() { alpha = baseAlpha * CGFloat(presentation.opacity) }

    private static func anchored(offset: CGSize, scale: CGSize, rotationDegrees: Double, anchor: UnitPoint, size: CGSize) -> CGAffineTransform {
        let x = anchor.x * size.width, y = anchor.y * size.height
        return CGAffineTransform(translationX: offset.width + x, y: offset.height + y)
            .rotated(by: CGFloat(rotationDegrees * .pi / 180))
            .scaledBy(x: scale.width, y: scale.height)
            .translatedBy(x: -x, y: -y)
    }

    private func updateTransform() {
        var transform = CATransform3DIdentity
        switch effectGeometry {
        case .identity: break
        case let .anchored(moved, scale, rotation, anchor):
            let offset = roundedOffset ?? moved
            transform = CATransform3DMakeAffineTransform(Self.anchored(offset: offset, scale: scale, rotationDegrees: rotation, anchor: anchor, size: bounds.size))
        case let .projection(matrix): transform = CATransform3D(matrix)
        }
        if !presentation.isIdentity {
            let moved = Self.anchored(offset: presentation.offset, scale: presentation.scale, rotationDegrees: presentation.rotationDegrees, anchor: presentation.anchor, size: bounds.size)
            transform = CATransform3DConcat(transform, CATransform3DMakeAffineTransform(moved))
        }
        layer.transform = transform
    }

    // MARK: Touches

    var canTakeTouches: Bool { !isHidden && isUserInteractionEnabled && alpha > 0.01 }

    /// Whether the view itself takes a touch no child took.
    /// The view around this one whose drag has taken over this one's touch
    weak var adopter: EffectNodeView?

    /// Gives a finger that has moved off its tap to the nearest drag around the view; false while it hasn't, or without one.
    func handOver(_ touch: UITouch, from start: CGPoint) -> Bool {
        let now = touch.location(in: nil)
        guard hypot(now.x - start.x, now.y - start.y) > 10 else { return false }
        var view = superview
        while let current = view, !(current is GraphHostingView) {
            if let effect = current as? EffectNodeView, effect.node?.actions.pointerTakesDrag == true {
                adopter = effect
                effect.adopt(touch, from: start)
                return true
            }
            view = current.superview
        }
        return false
    }

    func takesTouch(at point: CGPoint) -> Bool { false }

    /// Views may lie outside their parents (offsets, negative padding) and still take touches, unlike UIKit's.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard canTakeTouches else { return nil }
        return childHit(point, with: event) ?? (takesTouch(at: point) ? self : nil)
    }

    final func childHit(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let container = childContainer
        for child in container.subviews.reversed() {
            if let hit = child.hitTest(child.convert(point, from: self), with: event) { return hit }
        }
        return nil
    }

    /// A touch may start in a child outside the view's bounds.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { hitTest(point, with: event) != nil }

    /// A tap on a button or a tap target is its own: a tap recognizer around it (on the window, say) doesn't get it, as
    /// with UIKit's controls and SwiftUI's gestures.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard canActivate, recognizer.view !== self, let tap = recognizer as? UITapGestureRecognizer,
              tap.numberOfTapsRequired == 1, tap.numberOfTouchesRequired == 1, !tap.buttonMask.contains(.secondary)
        else { return super.gestureRecognizerShouldBegin(recognizer) }
        return false
    }

    // MARK: Colour filters

    /// The filters of the effects around the view.
    private(set) var colorFilter: ColorFilterChain?
    /// The filters its children get.
    var childColorFilter: ColorFilterChain? { colorFilter }
    /// Until an effect has a filter, views moving about look for none.
    static var usesColorFilters = false

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if let around = (superview as? NodeView)?.pixelRemainder, around != .zero || pixelRemainder != .zero { place() }
        guard Self.usesColorFilters, let superview else { return }
        inheritColorFilter(superview.firstAncestor(NodeView.self)?.childColorFilter)
    }

    private func inheritColorFilter(_ filter: ColorFilterChain?) {
        if filter != colorFilter {
            colorFilter = filter
            if let node, let backend { apply(node.content, backend: backend) }
        }
        passColorFilterOn()
    }

    final func passColorFilterOn() {
        for case let child as NodeView in childContainer.subviews { child.inheritColorFilter(childColorFilter) }
        if let mask = mask as? NodeView { mask.inheritColorFilter(childColorFilter) }
    }

    // MARK: Accessibility

    /// Properties from accessibility modifiers on the view (nil: the view's own).
    private var ownAccessibility: AccessibilityProperties?
    /// Those and the ones of modifiers around it, as the element last got them.
    private(set) var accessibilityProperties: AccessibilityProperties?
    /// Whether the view is an element without modifiers.
    private var isElementByItself = false
    private var readsAccessibility = false

    /// The view that stands for this node (a wrapped control, if any).
    var accessibilityTarget: UIView { self }
    /// Whether modifiers on the view are about it, not the elements in it.
    var isAccessibilityContainer: Bool { false }

    /// What the view is to VoiceOver without modifiers.
    func setDefaultAccessibility() { isAccessibilityElement = false }

    final func applyAccessibility(_ properties: AccessibilityProperties?) {
        ownAccessibility = properties
        accessibilityElementsHidden = properties?.isHidden ?? false
        updateAccessibility()
    }

    /// The view's content changed, so what it is without modifiers may have. Those around it are looked at when asked for
    /// (`isAccessibilityElement`).
    final func updateAccessibility() { setAccessibility(ownAccessibility) }

    /// Like SwiftUI's, a modifier around several elements says it of each: no element is made of them unless
    /// `accessibilityElement(children:)` does, and that takes the modifiers around it for itself.
    private func aroundAccessibility(_ own: AccessibilityProperties?) -> AccessibilityProperties? {
        var properties = own
        if own?.children == nil, isAccessibilityContainer { return own }
        var view = superview
        while let current = view {
            if current is GraphHostingView { break }
            if let node = current as? NodeView {
                if node.isElementByItself || node.isAccessibilityContainer { break }
                if let outer = node.ownAccessibility {
                    if outer.children != nil { break }
                    properties = (properties ?? AccessibilityProperties()).inside(outer)
                }
            }
            view = current.superview
        }
        return properties
    }

    private func setAccessibility(_ properties: AccessibilityProperties?) {
        let last = accessibilityProperties
        accessibilityProperties = properties
        let target = accessibilityTarget
        if target === self {
            setDefaultAccessibility()
            isElementByItself = super.isAccessibilityElement
            accessibilityContainerType = .none
        }
        guard let properties else {
            if target !== self, last != nil { Self.describe(target, by: AccessibilityProperties(), last: last) }
            return
        }
        if target === self {
            let isContainer = properties.children == .contain || properties.children == nil && isAccessibilityContainer
            // A text or a picture has no elements to contain.
            if isContainer, !isElementByItself {
                super.isAccessibilityElement = false
                accessibilityContainerType = .semanticGroup
            } else if properties.children != nil, properties.children != .contain {
                super.isAccessibilityElement = true
            }
        }
        Self.describe(target, by: properties, last: last)
    }

    /// Tells UIKit what modifiers say of an element.
    private static func describe(_ target: UIView, by properties: AccessibilityProperties, last: AccessibilityProperties?) {
        let isNode = target is NodeView
        if properties.label != nil || last?.label != nil && !isNode { target.accessibilityLabel = properties.label }
        if let isOn = properties.isOn { target.accessibilityValue = isOn ? "1" : "0" } else if properties.value != nil || last?.value != nil { target.accessibilityValue = properties.value }
        if properties.hint != nil || last?.hint != nil { target.accessibilityHint = properties.hint }
        if properties.identifier != nil || last?.identifier != nil { target.accessibilityIdentifier = properties.identifier }
        if !properties.inputLabels.isEmpty { target.accessibilityUserInputLabels = properties.inputLabels }
        if let responds = properties.respondsToUserInteraction { target.accessibilityRespondsToUserInteraction = responds }
        let before = target.accessibilityTraits
        var native = before
        for (trait, value) in Self.traits {
            if properties.addedTraits.contains(trait) { native.insert(value) }
            else if properties.removedTraits.contains(trait) || last?.addedTraits.contains(trait) == true && !isNode { native.remove(value) }
        }
        if properties.isOn != nil || properties.traits.contains(.isToggle) { native.insert(.toggleButton) }
        if properties.headingLevel != nil { native.insert(.header) }
        if properties.isDisabled { native.insert(.notEnabled) }
        if properties.actions.contains(where: { if case .adjust = $0.kind { true } else { false } }) { native.insert(.adjustable) }
        if isNode, properties.actions.contains(where: { $0.kind == .standard(.default) }) { native.insert(.button) }
        if native != before { target.accessibilityTraits = native }
        target.accessibilityViewIsModal = properties.traits.contains(.isModal)
        let custom = properties.actions.compactMap { handler -> UIAccessibilityCustomAction? in
            let name: String
            switch handler.kind {
            case .named(let title): name = title
            case .standard(.delete): name = "Delete"
            case .zoom(let direction): name = direction == .zoomIn ? "Zoom In" : "Zoom Out"
            default: return nil
            }
            let perform = handler.perform
            return UIAccessibilityCustomAction(name: name) { _ in MainActor.assumeIsolated { perform() }; return true }
        }
        if !custom.isEmpty || last?.actions.isEmpty == false { target.accessibilityCustomActions = custom.isEmpty ? nil : custom }
    }

    private static let traits: [(AccessibilityTraits, UIAccessibilityTraits)] = [
        (.isButton, .button), (.isLink, .link), (.isHeader, .header), (.isSelected, .selected), (.isImage, .image),
        (.isStaticText, .staticText), (.isSearchField, .searchField), (.updatesFrequently, .updatesFrequently),
        (.isSummaryElement, .summaryElement), (.isKeyboardKey, .keyboardKey), (.playsSound, .playsSound),
        (.startsMediaSession, .startsMediaSession), (.allowsDirectInteraction, .allowsDirectInteraction), (.causesPageTurn, .causesPageTurn),
    ]

    /// The elements an element is made of (a button's label, a combined stack), of which only it is heard.
    private var elementsInside: [NodeView] {
        guard super.isAccessibilityElement, accessibilityProperties?.children != .ignore else { return [] }
        var found: [NodeView] = []
        func visit(_ view: UIView) {
            for child in view.subviews where !child.isHidden && !child.accessibilityElementsHidden && child.alpha > 0 {
                if let node = child as? NodeView, node.isAccessibilityElement { found.append(node) } else { visit(child) }
            }
        }
        visit(self)
        return found
    }

    /// The buttons and links in a combined element: it does what the first does, and names the others' actions.
    private func controls(of elements: [NodeView]) -> [NodeView] {
        guard !isElementByItself else { return [] }
        return elements.filter { $0.canActivate || !$0.accessibilityTraits.isDisjoint(with: [.button, .link, .toggleButton]) }
    }

    /// The words of an element made of others: of several buttons those of the first, pictures' only where there are no others.
    private func words(of elements: [NodeView]) -> (parts: [String], image: NodeView?) {
        let others = controls(of: elements).dropFirst()
        var parts: [String] = [], images: [NodeView] = []
        for node in elements where !others.contains(node) {
            guard let text = node.accessibilityLabel, !text.isEmpty else { continue }
            if node is ImageNodeView, node.accessibilityProperties?.label == nil { images.append(node) } else { parts.append(text) }
        }
        if parts.isEmpty { return (images.compactMap(\.accessibilityLabel), images.count == 1 ? images[0] : nil) }
        return (parts, nil)
    }

    /// Whether the view has elements in it (also ones hidden from VoiceOver: what modifiers say is about those).
    private var hasElementsInside: Bool {
        func visit(_ view: UIView) -> Bool {
            view.subviews.contains { child in
                if child.isHidden { return false }
                if child.accessibilityElementsHidden || child.isAccessibilityElement { return true }
                if let node = child as? NodeView, node.accessibilityContainerType == .semanticGroup { return true }
                return visit(child)
            }
        }
        return visit(self)
    }

    override var isAccessibilityElement: Bool {
        get {
            // UIKit asks each view this before anything else and before what is in it: modifiers around the view may have
            // changed since the last time.
            if !readsAccessibility {
                readsAccessibility = true
                defer { readsAccessibility = false }
                let properties = aroundAccessibility(ownAccessibility)
                if properties != accessibilityProperties { setAccessibility(properties) }
            }
            if ownAccessibility?.isHidden == true { return false }
            if super.isAccessibilityElement { return true }
            guard accessibilityTarget === self, let own = ownAccessibility, own.children == nil, own.describesElement, !isAccessibilityContainer else { return false }
            return !hasElementsInside
        }
        set { super.isAccessibilityElement = newValue }
    }

    /// Whether `activate` does something.
    var canActivate: Bool { false }

    override var accessibilityTraits: UIAccessibilityTraits {
        get {
            let own = super.accessibilityTraits
            guard accessibilityProperties?.children == .combine, !isElementByItself else { return own }
            let inside = elementsInside
            if let first = controls(of: inside).first { return own.union(first.accessibilityTraits).subtracting(.staticText) }
            let words = inside.filter { !($0 is ImageNodeView) }
            return (words.isEmpty ? inside : words).reduce(own) { $0.union($1.accessibilityTraits) }
        }
        set { super.accessibilityTraits = newValue }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            let own = super.accessibilityCustomActions, inside = elementsInside
            guard !inside.isEmpty else { return own }
            let actions = controls(of: inside).compactMap { node in
                node.accessibilityLabel.map { label in
                    UIAccessibilityCustomAction(name: label) { [weak node] _ in MainActor.assumeIsolated { node?.accessibilityActivate() ?? false } }
                }
            } + inside.flatMap { $0.accessibilityCustomActions ?? [] }
            return actions.isEmpty ? own : (own ?? []) + actions
        }
        set { super.accessibilityCustomActions = newValue }
    }

    /// An element without a label reads what is in it. A label on what isn't an element is about those in it.
    override var accessibilityLabel: String? {
        get {
            guard super.isAccessibilityElement else {
                return accessibilityContainerType != .none || isAccessibilityElement ? super.accessibilityLabel : nil
            }
            if let label = super.accessibilityLabel, !label.isEmpty { return label }
            let parts = words(of: elementsInside).parts
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
        set { super.accessibilityLabel = newValue }
    }

    override var accessibilityIdentifier: String? {
        get { super.accessibilityIdentifier ?? words(of: elementsInside).image?.accessibilityIdentifier }
        set { super.accessibilityIdentifier = newValue }
    }

    final func performAccessibilityAction(_ kind: AccessibilityActionHandler.Kind) -> Bool {
        guard let handler = accessibilityProperties?.actions.first(where: { $0.kind == kind }) else { return false }
        handler.perform()
        return true
    }

    /// Does what a tap does; false when a tap does nothing.
    func activate() -> Bool { false }

    override func accessibilityActivate() -> Bool {
        performAccessibilityAction(.standard(.default)) || activate() || controls(of: elementsInside).first?.accessibilityActivate() == true
    }
    override func accessibilityIncrement() { _ = performAccessibilityAction(.adjust(.increment)) }
    override func accessibilityDecrement() { _ = performAccessibilityAction(.adjust(.decrement)) }
    override func accessibilityPerformEscape() -> Bool { performAccessibilityAction(.standard(.escape)) }
    override func accessibilityPerformMagicTap() -> Bool { performAccessibilityAction(.standard(.magicTap)) }

    override var accessibilityActivationPoint: CGPoint {
        get {
            guard let point = accessibilityProperties?.activationPoint else { return super.accessibilityActivationPoint }
            return UIAccessibility.convertToScreenCoordinates(CGRect(x: bounds.width * point.x, y: bounds.height * point.y, width: 0, height: 0), in: self).origin
        }
        set { super.accessibilityActivationPoint = newValue }
    }
}

extension CATransform3D {
    /// The z = 0 plane transform of a projection (z passes through unchanged).
    init(_ m: ProjectionTransform) {
        self = CATransform3DIdentity
        m11 = m.m11; m12 = m.m12; m14 = m.m13
        m21 = m.m21; m22 = m.m22; m24 = m.m23
        m41 = m.m31; m42 = m.m32; m44 = m.m33
    }
}

// MARK: - Drawing

final class ColorNodeView: NodeView {
    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .color(let color) = content else { return }
        layer.backgroundColor = UIColor(colorFilter?.apply(color) ?? color).cgColor
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}

final class ShapeNodeView: NodeView {
    override class var layerClass: AnyClass { CAShapeLayer.self }
    private var shapeLayer: CAShapeLayer { layer as! CAShapeLayer }
    private var gradientLayer: CAGradientLayer?
    private let gradientMask = CAShapeLayer()
    private var backdrop: BackdropView?
    private var shape: ResolvedShape?

    /// The shape's path scaled from the size it was built for to the current bounds.
    private func scaledPath(_ shape: ResolvedShape) -> CGPath {
        let path = shape.path.cgPath
        guard shape.pathSize.width > 0, shape.pathSize.height > 0, bounds.size != shape.pathSize else { return path }
        var transform = CGAffineTransform(scaleX: bounds.width / shape.pathSize.width, y: bounds.height / shape.pathSize.height)
        return path.copy(using: &transform) ?? path
    }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .shape(var shape) = content else { return }
        if let filter = colorFilter { shape = filter.apply(shape) }
        self.shape = shape
        shapeLayer.shadowOpacity = shape.shadow == nil ? 0 : 1
        if let shadow = shape.shadow {
            shapeLayer.shadowColor = UIColor(shadow.color).cgColor
            shapeLayer.shadowRadius = shadow.radius
            shapeLayer.shadowOffset = shadow.offset
        }
        shapeLayer.fillColor = shape.gradient == nil ? shape.fill.map { UIColor($0).cgColor } : nil
        shapeLayer.strokeColor = shape.gradient == nil ? shape.stroke.map { UIColor($0).cgColor } : nil
        shapeLayer.apply(shape)
        if let gradient = shape.gradient {
            let gradientLayer = self.gradientLayer ?? CAGradientLayer()
            if self.gradientLayer == nil {
                layer.addSublayer(gradientLayer)
                self.gradientLayer = gradientLayer
            }
            UIKitGradients.configure(gradientLayer, gradient, size: bounds.size)
            let isStroke = shape.strokeStyle != nil
            gradientMask.fillColor = isStroke ? nil : UIColor.black.cgColor
            gradientMask.strokeColor = isStroke ? UIColor.black.cgColor : nil
            gradientMask.apply(shape)
            gradientLayer.mask = gradientMask
        } else {
            gradientLayer?.removeFromSuperlayer()
            gradientLayer = nil
        }
        if let value = shape.backdrop {
            let view = backdrop ?? BackdropView()
            if backdrop == nil {
                insertSubview(view, at: 0)
                backdrop = view
            }
            view.show(value)
        } else if backdrop != nil {
            backdrop?.removeFromSuperview()
            backdrop = nil
        }
        layoutContents()
    }

    override func layoutContents() {
        guard let shape else { return }
        let path = scaledPath(shape)
        backdrop?.lay(in: bounds, path: path)
        shapeLayer.path = path
        guard let gradientLayer else { return }
        gradientLayer.frame = bounds
        gradientMask.frame = bounds
        gradientMask.path = path
        if let gradient = shape.gradient { UIKitGradients.configure(gradientLayer, gradient, size: bounds.size) }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}

extension CAShapeLayer {
    fileprivate func apply(_ shape: ResolvedShape) {
        fillRule = .nonZero
        lineWidth = shape.lineWidth
        let style = shape.strokeStyle
        lineCap = style?.lineCap == .round ? .round : style?.lineCap == .square ? .square : .butt
        lineJoin = style?.lineJoin == .round ? .round : style?.lineJoin == .bevel ? .bevel : .miter
        lineDashPattern = style.flatMap { $0.dash.isEmpty ? nil : $0.dash.map { NSNumber(value: Double($0)) } }
        lineDashPhase = style?.dashPhase ?? 0
        miterLimit = style?.miterLimit ?? 10
    }
}

/// A material or glass.
final class BackdropView: UIVisualEffectView {
    private var value: ResolvedBackdrop?
    private let shapeMask = CAShapeLayer()

    init() {
        super.init(effect: nil)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ value: ResolvedBackdrop) {
        guard value != self.value else { return }
        let old = self.value
        self.value = value
        overrideUserInterfaceStyle = value.isDark ? .dark : .light
        guard old?.kind != value.kind || old?.tint != value.tint || old?.isInteractive != value.isInteractive else { return }
        effect = Self.effect(value)
    }

    private static func effect(_ value: ResolvedBackdrop) -> UIVisualEffect {
        let style: UIBlurEffect.Style = switch value.kind {
        case .ultraThin: .systemUltraThinMaterial
        case .thin: .systemThinMaterial
        case .regular, .glass, .clearGlass: .systemMaterial
        case .thick: .systemThickMaterial
        case .bar: .systemChromeMaterial
        }
        if #available(iOS 26.0, *), value.kind == .glass || value.kind == .clearGlass {
            let glass = UIGlassEffect(style: value.kind == .clearGlass ? .clear : .regular)
            glass.tintColor = value.tint.map { UIColor($0) }
            glass.isInteractive = value.isInteractive
            return glass
        }
        return UIBlurEffect(style: style)
    }

    func layAsBezel(in bounds: CGRect, radius: CGFloat) {
        value?.corners = RectangleCornerRadii(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius)
        lay(in: bounds, path: UIBezierPath(rect: bounds).cgPath)
    }

    func lay(in bounds: CGRect, path: CGPath) {
        if frame != bounds { frame = bounds }
        guard let corners = value?.corners else {
            shapeMask.path = path
            if layer.mask !== shapeMask { layer.mask = shapeMask }
            return
        }
        if layer.mask != nil { layer.mask = nil }
        if #available(iOS 26.0, *) {
            clipsToBounds = !(effect is UIGlassEffect)
            cornerConfiguration = .corners(topLeftRadius: .fixed(corners.topLeading), topRightRadius: .fixed(corners.topTrailing),
                                           bottomLeftRadius: .fixed(corners.bottomLeading), bottomRightRadius: .fixed(corners.bottomTrailing))
        } else {
            let radius = max(corners.topLeading, corners.topTrailing, corners.bottomLeading, corners.bottomTrailing)
            layer.cornerCurve = .continuous
            layer.cornerRadius = radius
            var masked: CACornerMask = []
            if corners.topLeading > 0 { masked.insert(.layerMinXMinYCorner) }
            if corners.topTrailing > 0 { masked.insert(.layerMaxXMinYCorner) }
            if corners.bottomLeading > 0 { masked.insert(.layerMinXMaxYCorner) }
            if corners.bottomTrailing > 0 { masked.insert(.layerMaxXMaxYCorner) }
            layer.maskedCorners = masked
            clipsToBounds = true
        }
    }
}

/// Replays Canvas drawing commands with Core Graphics.
final class CanvasNodeView: NodeView {
    private var commands: [DrawCommand] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .drawing(let commands) = content else { return }
        self.commands = commands
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        func color(_ paint: ResolvedPaint) -> CGColor { UIColor(colorFilter?.apply(paint.colorValue) ?? paint.colorValue).cgColor }
        for command in commands {
            switch command {
            case let .fill(path, paint):
                context.addPath(path.cgPath)
                context.setFillColor(color(paint))
                context.fillPath()
            case let .stroke(path, paint, style):
                context.addPath(path.cgPath)
                context.setStrokeColor(color(paint))
                context.setLineWidth(style.lineWidth)
                context.setLineCap(style.lineCap == .round ? .round : style.lineCap == .square ? .square : .butt)
                context.setLineJoin(style.lineJoin == .round ? .round : style.lineJoin == .bevel ? .bevel : .miter)
                context.setLineDash(phase: style.dash.isEmpty ? 0 : style.dashPhase, lengths: style.dash)
                context.strokePath()
            case let .text(text, point, anchor):
                let string = UIKitText.attributedString(colorFilter?.apply(text) ?? text)
                let size = string.size()
                string.draw(at: CGPoint(x: point.x - size.width * anchor.x, y: point.y - size.height * anchor.y))
            }
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}
#endif
