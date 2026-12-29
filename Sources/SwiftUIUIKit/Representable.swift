#if os(iOS)
import UIKit
import _SwiftUICore

/// Holds a representable's view, as large as the node. A view controller's view goes in once a window's there, under the
/// controller around it.
final class RepresentableHostView: NodeView {
    private var hosted: UIView?
    private var controller: UIViewController? { hosted?.next as? UIViewController }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .platformView(let token) = content, let view = token.object as? UIView, hosted !== view else { return }
        detach()
        hosted = view
        if controller == nil { place(view) } else if window != nil { attach() }
    }

    private func place(_ view: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = true
        if view.transform.isIdentity { view.frame = bounds }
        addSubview(view)
    }

    private func attach() {
        guard let view = hosted, let controller, view.superview !== self, let parent = superview?.firstViewController else { return }
        if controller.parent !== parent {
            controller.willMove(toParent: nil)
            controller.removeFromParent()
            parent.addChild(controller)
        }
        place(view)
        controller.didMove(toParent: parent)
    }

    private func detach() {
        guard let view = hosted, view.superview === self else { return }
        let controller = controller
        controller?.willMove(toParent: nil)
        view.removeFromSuperview()
        controller?.removeFromParent()
        hosted = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        ScrollEdgeBar.connectSoon()
        if window != nil {
            attach()
        } else if let controller, controller.parent != nil, superview == nil {
            controller.willMove(toParent: nil)
            hosted?.removeFromSuperview()
            controller.removeFromParent()
        }
    }

    override func layoutContents() {
        guard let hosted, hosted.superview === self else { return }
        // A transform of the view's own makes its frame meaningless.
        if hosted.transform.isIdentity { hosted.frame = bounds } else {
            hosted.bounds.size = bounds.size
            hosted.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutContents()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard canTakeTouches, let hosted, hosted.superview === self else { return nil }
        return hosted.hitTest(hosted.convert(point, from: self), with: event)
    }

    override func setDefaultAccessibility() { isAccessibilityElement = false }
}

/// SwiftUI's default sizing of UIKit views: the proposal where they stretch, else their own size within it.
@MainActor
private func measure(_ view: UIView, _ proposal: ProposedViewSize) -> CGSize {
    let intrinsic = view.intrinsicContentSize
    func length(_ own: CGFloat, _ proposed: CGFloat?, _ axis: NSLayoutConstraint.Axis) -> CGFloat {
        let proposed = proposed.flatMap { $0.isFinite ? $0 : nil }
        guard own != UIView.noIntrinsicMetric else { return proposed ?? 10 }
        guard let proposed else { return own }
        // Views that hug loosely grow, those that resist compression loosely shrink.
        if proposed > own { return view.contentHuggingPriority(for: axis) < .defaultLow ? proposed : own }
        return view.contentCompressionResistancePriority(for: axis) < .defaultHigh ? proposed : own
    }
    var size = CGSize(width: length(intrinsic.width, proposal.width, .horizontal), height: length(intrinsic.height, proposal.height, .vertical))
    // A label of several lines is as high as its width makes it.
    if let label = view as? UILabel, label.numberOfLines != 1, let width = proposal.width, width.isFinite, width < intrinsic.width {
        size = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    }
    return size
}

// MARK: - UIViewRepresentable

@MainActor @preconcurrency
public struct UIViewRepresentableContext<Representable: UIViewRepresentable> {
    public let coordinator: Representable.Coordinator
    public var transaction: Transaction
    public var environment: EnvironmentValues

    public func animate(changes: () -> Void, completion: (() -> Void)? = nil) {
        guard transaction.animation != nil else {
            changes()
            completion?()
            return
        }
        UIView.animate(withDuration: transaction.animation!._effectiveDuration, delay: 0, options: .allowUserInteraction, animations: { changes() }) { _ in completion?() }
    }
}

/// Mirrors `SwiftUI.UIViewRepresentable`.
@MainActor @preconcurrency
public protocol UIViewRepresentable: View where Body == Never {
    associatedtype UIViewType: UIView
    associatedtype Coordinator = Void
    typealias Context = UIViewRepresentableContext<Self>
    typealias LayoutOptions = Void

    func makeUIView(context: Context) -> UIViewType
    func updateUIView(_ uiView: UIViewType, context: Context)
    static func dismantleUIView(_ uiView: UIViewType, coordinator: Coordinator)
    func makeCoordinator() -> Coordinator
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIViewType, context: Context) -> CGSize?
}

extension UIViewRepresentable where Coordinator == Void {
    public func makeCoordinator() {}
}

extension UIViewRepresentable {
    public static func dismantleUIView(_ uiView: UIViewType, coordinator: Coordinator) {}
    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIViewType, context: Context) -> CGSize? { nil }
    public var body: Never { fatalError("UIViewRepresentable has no body") }

    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _makePlatformViewHost(view: view, inputs: inputs, make: { value, environment, transaction in
            let coordinator = value.makeCoordinator()
            let context = Context(coordinator: coordinator, transaction: transaction, environment: environment)
            return UIViewProvider<Self>(view: value.makeUIView(context: context), coordinator: coordinator, representable: value, context: context)
        }, update: { provider, value, environment, transaction in
            let provider = provider as! UIViewProvider<Self>
            let context = Context(coordinator: provider.coordinator, transaction: transaction, environment: environment)
            provider.representable = value
            provider.context = context
            provider.view.apply(environment)
            value.updateUIView(provider.view, context: context)
        })
    }

    public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs {
        _ViewListOutputs.unaryElement(view: view, inputs: inputs)
    }
}

extension UIView {
    /// What SwiftUI hands to embedded views: the tint, a colour scheme of the views around, and whether they're enabled.
    fileprivate func apply(_ environment: EnvironmentValues) {
        if let control = self as? UIControl, !environment.isEnabled { control.isEnabled = false }
        let style: UIUserInterfaceStyle = environment.colorScheme == .dark ? .dark : .light
        let wanted: UIUserInterfaceStyle = traitCollectionAbove?.userInterfaceStyle == style ? .unspecified : style
        if window != nil, overrideUserInterfaceStyle != wanted { overrideUserInterfaceStyle = wanted }
    }

    private var traitCollectionAbove: UITraitCollection? { superview?.traitCollection }
}

@MainActor
final class UIViewProvider<R: UIViewRepresentable>: _PlatformViewProvider {
    let view: R.UIViewType
    let coordinator: R.Coordinator
    var representable: R
    var context: R.Context

    init(view: R.UIViewType, coordinator: R.Coordinator, representable: R, context: R.Context) {
        self.view = view
        self.coordinator = coordinator
        self.representable = representable
        self.context = context
    }

    var platformView: AnyObject { view }

    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        representable.sizeThatFits(proposal, uiView: view, context: context) ?? measure(view, proposal)
    }

    func dismantle() { R.dismantleUIView(view, coordinator: coordinator) }
}

// MARK: - UIViewControllerRepresentable

@MainActor @preconcurrency
public struct UIViewControllerRepresentableContext<Representable: UIViewControllerRepresentable> {
    public let coordinator: Representable.Coordinator
    public var transaction: Transaction
    public var environment: EnvironmentValues
}

/// Mirrors `SwiftUI.UIViewControllerRepresentable`.
@MainActor @preconcurrency
public protocol UIViewControllerRepresentable: View where Body == Never {
    associatedtype UIViewControllerType: UIViewController
    associatedtype Coordinator = Void
    typealias Context = UIViewControllerRepresentableContext<Self>

    func makeUIViewController(context: Context) -> UIViewControllerType
    func updateUIViewController(_ uiViewController: UIViewControllerType, context: Context)
    static func dismantleUIViewController(_ uiViewController: UIViewControllerType, coordinator: Coordinator)
    func makeCoordinator() -> Coordinator
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: UIViewControllerType, context: Context) -> CGSize?
}

extension UIViewControllerRepresentable where Coordinator == Void {
    public func makeCoordinator() {}
}

extension UIViewControllerRepresentable {
    public static func dismantleUIViewController(_ uiViewController: UIViewControllerType, coordinator: Coordinator) {}
    public func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: UIViewControllerType, context: Context) -> CGSize? { nil }
    public var body: Never { fatalError("UIViewControllerRepresentable has no body") }

    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _makePlatformViewHost(view: view, inputs: inputs, make: { value, environment, transaction in
            let coordinator = value.makeCoordinator()
            let context = Context(coordinator: coordinator, transaction: transaction, environment: environment)
            return UIViewControllerProvider<Self>(controller: value.makeUIViewController(context: context), coordinator: coordinator, representable: value, context: context)
        }, update: { provider, value, environment, transaction in
            let provider = provider as! UIViewControllerProvider<Self>
            let context = Context(coordinator: provider.coordinator, transaction: transaction, environment: environment)
            provider.representable = value
            provider.context = context
            value.updateUIViewController(provider.controller, context: context)
        })
    }

    public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs {
        _ViewListOutputs.unaryElement(view: view, inputs: inputs)
    }
}

@MainActor
final class UIViewControllerProvider<R: UIViewControllerRepresentable>: _PlatformViewProvider {
    let controller: R.UIViewControllerType
    let coordinator: R.Coordinator
    var representable: R
    var context: R.Context

    init(controller: R.UIViewControllerType, coordinator: R.Coordinator, representable: R, context: R.Context) {
        self.controller = controller
        self.coordinator = coordinator
        self.representable = representable
        self.context = context
    }

    var platformView: AnyObject { controller.view }

    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        if let size = representable.sizeThatFits(proposal, uiViewController: controller, context: context) { return size }
        let preferred = controller.preferredContentSize
        if preferred != .zero { return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? preferred.width, height: proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? preferred.height) }
        return measure(controller.view, proposal)
    }

    func dismantle() { R.dismantleUIViewController(controller, coordinator: coordinator) }
}

// MARK: - UIGestureRecognizerRepresentable

@MainActor @preconcurrency
public struct UIGestureRecognizerRepresentableCoordinateSpaceConverter {
    let recognizer: () -> UIGestureRecognizer?

    /// Where the gesture is in the view it's on.
    public var localLocation: CGPoint {
        guard let recognizer = recognizer() else { return .zero }
        return recognizer.location(in: recognizer.view)
    }

    public var localTranslation: CGPoint? { (recognizer() as? UIPanGestureRecognizer).map { $0.translation(in: $0.view) } }
    public var localVelocity: CGPoint? { (recognizer() as? UIPanGestureRecognizer).map { $0.velocity(in: $0.view) } }

    public func location(in space: some CoordinateSpaceProtocol) -> CGPoint {
        guard let recognizer = recognizer() else { return .zero }
        guard case .local = space.coordinateSpace else { return recognizer.location(in: recognizer.view?.firstAncestor(GraphHostingView.self)) }
        return localLocation
    }

    public func convert(globalPoint point: CGPoint) -> CGPoint { recognizer()?.view?.convert(point, from: nil) ?? point }
    public func convert(localPoint point: CGPoint) -> CGPoint { recognizer()?.view?.convert(point, to: nil) ?? point }
}

@MainActor @preconcurrency
public struct UIGestureRecognizerRepresentableContext<Representable: UIGestureRecognizerRepresentable> {
    public let coordinator: Representable.Coordinator
    public let converter: UIGestureRecognizerRepresentableCoordinateSpaceConverter
    public var transaction = Transaction()
    public var environment = EnvironmentValues()
}

/// Mirrors `SwiftUI.UIGestureRecognizerRepresentable`: a UIKit gesture recognizer on a view (`gesture(_:)`).
@MainActor @preconcurrency
public protocol UIGestureRecognizerRepresentable {
    associatedtype UIGestureRecognizerType: UIGestureRecognizer
    associatedtype Coordinator = Void
    typealias Context = UIGestureRecognizerRepresentableContext<Self>
    typealias CoordinateSpaceConverter = UIGestureRecognizerRepresentableCoordinateSpaceConverter

    func makeUIGestureRecognizer(context: Context) -> UIGestureRecognizerType
    func updateUIGestureRecognizer(_ recognizer: UIGestureRecognizerType, context: Context)
    func handleUIGestureRecognizerAction(_ recognizer: UIGestureRecognizerType, context: Context)
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator
}

extension UIGestureRecognizerRepresentable {
    public func updateUIGestureRecognizer(_ recognizer: UIGestureRecognizerType, context: Context) {}
    public func handleUIGestureRecognizerAction(_ recognizer: UIGestureRecognizerType, context: Context) {}
}

extension UIGestureRecognizerRepresentable where Coordinator == Void {
    public func makeCoordinator(converter: CoordinateSpaceConverter) {}
}

/// Keeps the recognizer, its coordinator and the latest value.
@MainActor
private final class GestureHolder<R: UIGestureRecognizerRepresentable>: NSObject {
    var value: R?
    var environment = EnvironmentValues()
    private var coordinator: R.Coordinator?
    private(set) var recognizer: R.UIGestureRecognizerType?

    private var converter: R.CoordinateSpaceConverter { .init { [weak self] in self?.recognizer } }
    private var context: R.Context { .init(coordinator: coordinator!, converter: converter, environment: environment) }

    func attach(to view: UIView) {
        guard let value else { return }
        if let recognizer {
            if recognizer.view !== view { view.addGestureRecognizer(recognizer) }
            return
        }
        coordinator = value.makeCoordinator(converter: converter)
        let made = value.makeUIGestureRecognizer(context: context)
        recognizer = made
        made.addTarget(self, action: #selector(fired))
        view.addGestureRecognizer(made)
        value.updateUIGestureRecognizer(made, context: context)
    }

    func update(_ value: R, _ environment: EnvironmentValues) {
        self.value = value
        self.environment = environment
        if let recognizer { value.updateUIGestureRecognizer(recognizer, context: context) }
    }

    @objc private func fired() {
        if let recognizer { value?.handleUIGestureRecognizerAction(recognizer, context: context) }
    }
}

private struct RecognizerModifier<R: UIGestureRecognizerRepresentable>: ViewModifier {
    let value: R
    @State private var holder = GestureHolder<R>()
    @Environment(\.self) private var environment

    func body(content: Content) -> some View {
        holder.update(value, environment)
        return content._platformAttachment { [holder] view in if let view = view as? UIView { holder.attach(to: view) } }
    }
}

extension View {
    public func gesture(_ representable: some UIGestureRecognizerRepresentable) -> some View { modifier(RecognizerModifier(value: representable)) }
    public func simultaneousGesture(_ representable: some UIGestureRecognizerRepresentable) -> some View { gesture(representable) }
    public func highPriorityGesture(_ representable: some UIGestureRecognizerRepresentable) -> some View { gesture(representable) }
}
#endif
