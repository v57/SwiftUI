import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Button styles

public enum ButtonStyleKind: Hashable, Sendable { case automatic, bordered, borderedProminent, borderless, plain, link }
public enum ToggleStyleKind: Hashable, Sendable {
    case automatic, checkbox, `switch`, button
    /// A radio button (radio group pickers).
    case radio
}
public enum ButtonRole: Hashable, Sendable { case cancel, destructive, close, confirm }

public struct ButtonStyleConfiguration {
    public struct Label: View {
        let content: AnyView
        public var body: some View { content }
    }

    public let role: ButtonRole?
    public let label: Label
    public let isPressed: Bool
}

public struct PrimitiveButtonStyleConfiguration {
    public typealias Label = ButtonStyleConfiguration.Label
    public let role: ButtonRole?
    public let label: Label
    let action: @MainActor () -> Void
    @MainActor @preconcurrency public func trigger() { action() }
}

/// A style that customizes a button's appearance; the system handles the interaction.
@MainActor @preconcurrency
public protocol ButtonStyle {
    associatedtype Body: View
    typealias Configuration = ButtonStyleConfiguration
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
}

/// A style that customizes appearance *and* interaction (calls `configuration.trigger()`).
@MainActor @preconcurrency
public protocol PrimitiveButtonStyle {
    associatedtype Body: View
    typealias Configuration = PrimitiveButtonStyleConfiguration
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    var _builtinKind: ButtonStyleKind? { get }
    /// The style's bezel is glass.
    var _isGlass: Bool { get }
}

extension PrimitiveButtonStyle {
    public var _builtinKind: ButtonStyleKind? { nil }
    public var _isGlass: Bool { false }
}

public struct DefaultButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public var _builtinKind: ButtonStyleKind? { .automatic }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct BorderedButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public var _builtinKind: ButtonStyleKind? { .bordered }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct BorderedProminentButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public var _builtinKind: ButtonStyleKind? { .borderedProminent }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct BorderlessButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public var _builtinKind: ButtonStyleKind? { .borderless }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct PlainButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public var _builtinKind: ButtonStyleKind? { .plain }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct LinkButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public var _builtinKind: ButtonStyleKind? { .link }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// A bordered button whose bezel is Liquid Glass (iOS 26; elsewhere the platform's bezel).
public struct GlassButtonStyle: PrimitiveButtonStyle {
    let glass: Glass
    public init() { glass = .regular }
    public init(_ glass: Glass) { self.glass = glass }
    public var _builtinKind: ButtonStyleKind? { .bordered }
    public var _isGlass: Bool { true }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct GlassProminentButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public var _builtinKind: ButtonStyleKind? { .borderedProminent }
    public var _isGlass: Bool { true }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

extension PrimitiveButtonStyle where Self == GlassButtonStyle {
    public static var glass: GlassButtonStyle { .init() }
    public static func glass(_ glass: Glass) -> GlassButtonStyle { .init(glass) }
}
extension PrimitiveButtonStyle where Self == GlassProminentButtonStyle { public static var glassProminent: GlassProminentButtonStyle { .init() } }
extension PrimitiveButtonStyle where Self == DefaultButtonStyle { public static var automatic: DefaultButtonStyle { .init() } }
extension PrimitiveButtonStyle where Self == BorderedButtonStyle { public static var bordered: BorderedButtonStyle { .init() } }
extension PrimitiveButtonStyle where Self == BorderedProminentButtonStyle { public static var borderedProminent: BorderedProminentButtonStyle { .init() } }
extension PrimitiveButtonStyle where Self == BorderlessButtonStyle { public static var borderless: BorderlessButtonStyle { .init() } }
extension PrimitiveButtonStyle where Self == PlainButtonStyle { public static var plain: PlainButtonStyle { .init() } }
extension PrimitiveButtonStyle where Self == LinkButtonStyle { public static var link: LinkButtonStyle { .init() } }

/// Type-erased custom button style stored in the environment.
@MainActor
struct AnyButtonStyleBox {
    let make: @MainActor (_ action: @escaping @MainActor () -> Void, _ label: AnyView, _ role: ButtonRole?) -> AnyView
    let identity: ObjectIdentifier
    /// The style value: a style whose properties change (e.g. `TabStyle(selected:)`) is a new style.
    nonisolated(unsafe) let style: Any
}

struct CustomButtonStyleKey: EnvironmentKey { static let defaultValue: AnyButtonStyleBox? = nil }

extension AnyButtonStyleBox: _GraphComparable {
    nonisolated static func _isIdentical(_ lhs: AnyButtonStyleBox, _ rhs: AnyButtonStyleBox) -> Bool {
        lhs.identity == rhs.identity && GraphComparison.compareAny(lhs.style, rhs.style)
    }
}

extension EnvironmentValues {
    var customButtonStyle: AnyButtonStyleBox? {
        get { self[CustomButtonStyleKey.self] }
        set { self[CustomButtonStyleKey.self] = newValue }
    }
}

extension View {
    public func buttonStyle<S: PrimitiveButtonStyle>(_ style: S) -> some View {
        transformEnvironment(\.self) { environment in
            if let kind = style._builtinKind {
                environment.buttonStyle = kind
                environment.customButtonStyle = nil
                #if os(iOS)
                environment._buttonIsGlass = style._isGlass
                #endif
            } else {
                environment.customButtonStyle = AnyButtonStyleBox(make: { action, label, role in
                    AnyView(style.makeBody(configuration: PrimitiveButtonStyleConfiguration(role: role, label: .init(content: label), action: action)))
                }, identity: ObjectIdentifier(S.self), style: style)
            }
        }
    }

    public func buttonStyle<S: ButtonStyle>(_ style: S) -> some View {
        environment(\.customButtonStyle, AnyButtonStyleBox(make: { action, label, role in
            AnyView(_PressableButton(style: style, action: action, label: label, role: role))
        }, identity: ObjectIdentifier(S.self), style: style))
    }
}

/// Custom `ButtonStyle` host: tracks press state and triggers the action.
struct _PressableButton<S: ButtonStyle>: View {
    let style: S
    let action: @MainActor () -> Void
    let label: AnyView
    let role: ButtonRole?
    @State private var isPressed = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.buttonDismissAction) private var dismissAfterAction
    @Environment(\.keyboardShortcut) private var keyboardShortcut

    var body: some View {
        style.makeBody(configuration: ButtonStyleConfiguration(role: role, label: .init(content: label), isPressed: isPressed))
            .modifier(_PressModifier(isPressed: $isPressed, keyboardShortcut: isEnabled ? keyboardShortcut : nil, action: {
                guard isEnabled else { return }
                action()
                dismissAfterAction?()
            }))
            ._accessibility { [isEnabled] in $0.isDisabled = !isEnabled }
    }
}

struct _PressModifier: PlatformEffectModifier {
    static var hasActions: Bool { true }
    let isPressed: Binding<Bool>
    var keyboardShortcut: KeyboardShortcut?
    let action: @MainActor () -> Void
    static var pathComponent: String { "pressable" }
    func effect(size: CGSize) -> DisplayEffect { .tapTarget }

    func actions(modifier: Attribute<Self>) -> RenderActions {
        var actions = RenderActions()
        actions.primary = { [weak modifier] in
            guard let modifier else { return }
            AnyAttribute.withoutDependencies { modifier.value.action() }
        }
        actions.pressed = { [weak modifier] pressed in
            guard let modifier else { return }
            AnyAttribute.withoutDependencies { modifier.value.isPressed.wrappedValue = pressed }
        }
        actions.keyboardShortcut = { [weak modifier] in
            AnyAttribute.withoutDependencies { modifier?.value.keyboardShortcut }
        }
        return actions
    }
}

// MARK: - Button

public struct Button<Label: View>: View {
    let action: @MainActor () -> Void
    let label: Label
    let role: ButtonRole?
    @Environment(\.customButtonStyle) private var customStyle
    #if os(iOS)
    @Environment(\._collectsMenu) private var collectsMenu
    #endif

    public init(action: @escaping @MainActor () -> Void, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
        self.role = nil
    }

    public init(role: ButtonRole?, action: @escaping @MainActor () -> Void, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
        self.role = role
    }

    public var body: some View {
        #if os(iOS)
        if collectsMenu {
            _MenuItemSource(role: role, action: action) { label }
        } else { shown }
        #else
        shown
        #endif
    }

    @ViewBuilder private var shown: some View {
        if let customStyle {
            customStyle.make(action, AnyView(label), role)
        } else {
            _PlatformButton(action: action, label: label, role: role)
        }
    }
}

extension Button where Label == Text {
    public init(_ titleKey: LocalizedStringKey, action: @escaping @MainActor () -> Void) {
        self.init(action: action) { Text(titleKey) }
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, action: @escaping @MainActor () -> Void) {
        self.init(action: action) { Text(title) }
    }

    public init(_ titleKey: LocalizedStringKey, role: ButtonRole?, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { Text(titleKey) }
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, role: ButtonRole?, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { Text(title) }
    }
}

extension Button where Label == _SwiftUICore.Label<Text, Image> {
    public init(_ titleKey: LocalizedStringKey, systemImage: String, action: @escaping @MainActor () -> Void) {
        self.init(action: action) { _SwiftUICore.Label(titleKey, systemImage: systemImage) }
    }

    public init(_ titleKey: LocalizedStringKey, systemImage: String, role: ButtonRole?, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { _SwiftUICore.Label(titleKey, systemImage: systemImage) }
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, systemImage: String, action: @escaping @MainActor () -> Void) {
        self.init(action: action) { _SwiftUICore.Label(title, systemImage: systemImage) }
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, systemImage: String, role: ButtonRole?, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { _SwiftUICore.Label(title, systemImage: systemImage) }
    }
}

extension ButtonStyleKind {
    /// iOS buttons have no bezel unless they ask for one.
    fileprivate var onPlatform: ButtonStyleKind {
        #if os(iOS)
        self == .automatic ? .borderless : self
        #else
        self
        #endif
    }
}

/// The platform push button (bezel + label children).
public struct _PlatformButton<Label: View>: View {
    let action: @MainActor () -> Void
    let label: Label
    let role: ButtonRole?

    public var body: Never { primitiveBody(Self.self) }

    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "Button")
        let environment = inputs.environment
        let style = Attribute<ButtonStyleKind>(inputs.subgraph, isEqual: { $0 == $1 }) { environment.value.buttonStyle.onPlatform }
        let content = makeObservedAttribute(inputs.subgraph, of: RenderContent.self, isEqual: { $0 == $1 }) {
            let env = environment.value
            let isDestructive = view.attribute.value.role == .destructive
            #if os(iOS)
            // A bordered button is gray, whatever it does, unless it has a tint.
            let tint = env.tint?.resolve(in: env) ?? (isDestructive && style.value == .borderedProminent ? Color.red.resolve(in: env) : nil)
            #else
            let tint = isDestructive ? Color.red.resolve(in: env) : env.tint?.resolve(in: env)
            #endif
            // In inactive windows, accent-colored prominent buttons draw as plain bordered ones.
            var drawnStyle = style.value
            if drawnStyle == .borderedProminent, tint == nil, !env.appearsActive { drawnStyle = .bordered }
            var button = ResolvedButton(style: drawnStyle, isEnabled: env.isEnabled, tint: tint, repeats: env._buttonRepeats, borderShape: env.buttonBorderShape, isOn: env._toggleButtonIsOn)
            #if os(iOS)
            button.isGlass = env._buttonIsGlass && (style.value == .bordered || style.value == .borderedProminent)
            button.fillsRow = env._fillsRow || env.buttonStyle == .automatic && env.listContext != nil
            #endif
            return .button(button)
        }
        var actions = RenderActions()
        let viewAttribute = view.attribute
        actions.primary = { [weak viewAttribute] in
            guard let viewAttribute else { return }
            let env = AnyAttribute.withoutDependencies { environment.value }
            guard env.isEnabled, env.allowsHitTesting else { return }
            AnyAttribute.withoutDependencies { viewAttribute.value.action() }
            env.buttonDismissAction?()
        }
        actions.keyboardShortcut = {
            let env = AnyAttribute.withoutDependencies { environment.value }
            return env.isEnabled ? env.keyboardShortcut : nil
        }
        let render = inputs.makePlatformNode(content: content, actions: actions)
        let services = inputs.services
        let tracer = inputs.tracer
        let geometry = inputs.geometry

        let labelGeometry = inputs.makeChildGeometry()
        var labelInputs = inputs.child(geometry: labelGeometry, render: render)
        labelInputs.stackAxis = nil
        labelInputs.environment = Attribute<EnvironmentValues>(inputs.subgraph) {
            var env = environment.value
            let role = viewAttribute.value.role
            #if os(iOS)
            // A label in a circle is its icon.
            if env.buttonBorderShape == .circle, env.labelStyleBox == nil, !env._buttonIsGlass, [.bordered, .borderedProminent].contains(env.buttonStyle.onPlatform) {
                env.labelStyleBox = AnyLabelStyleBox(IconOnlyLabelStyle())
            }
            // The app's own foreground style is the button's, whatever its style and role are, disabled too.
            if env.foregroundStyle != nil {
                if env.font == nil, let font = Font.controlFont(env.controlSize) { env.font = font }
                return env
            }
            #endif
            switch env.buttonStyle.onPlatform {
            case .borderedProminent:
                if env.appearsActive || env.tint != nil || role == .destructive { env.foregroundStyle = AnyShapeStyle(Color.white) }
            case .link: env.foregroundStyle = AnyShapeStyle(env.tint ?? .link)
            #if os(iOS)
            case .bordered:
                if role != .destructive || env._buttonIsGlass { env.foregroundStyle = AnyShapeStyle(env.tint ?? (env._buttonIsGlass ? .primary : .accentColor)) }
            #endif
            case .borderless:
                if env.foregroundStyle == nil, role != .destructive { env.foregroundStyle = AnyShapeStyle(env.tint ?? .accentColor) }
            default: break
            }
            #if os(iOS)
            // A tint is a destructive button's color too.
            if role == .destructive, env.buttonStyle != .borderedProminent, !env._buttonIsGlass { env.foregroundStyle = AnyShapeStyle(env.tint ?? .red) }
            // Disabled, a button is gray, whatever its tint is.
            if !env.isEnabled, env.buttonStyle != .plain { env.foregroundStyle = AnyShapeStyle(Color.disabledLabel) }
            #else
            if role == .destructive, env.buttonStyle != .borderedProminent { env.foregroundStyle = AnyShapeStyle(Color.red) }
            #endif
            if env.font == nil, let font = Font.controlFont(env.controlSize) { env.font = font }
            return env
        }
        let label = Label._makeView(view: view.project(inputs) { $0.label }, inputs: labelInputs)
        let labelLayout = label.layout
        let path = inputs.path
        let controlSize = Attribute<ControlSize>(inputs.subgraph, isEqual: { $0 == $1 }) { environment.value.controlSize }
        let inForm = Attribute<Bool>(inputs.subgraph, isEqual: { $0 == $1 }) { environment.value.isInForm }
        let shapeAndSizing = Attribute<(Bool, Bool)>(inputs.subgraph, isEqual: { $0 == $1 }) {
            (environment.value.buttonBorderShape == .circle, environment.value._buttonSizing == .flexible)
        }
        let layout = inputs.makeLayoutAttribute {
            let computer = ButtonComputer(metrics: services.controlMetrics(.button(style.value)).scaled(for: controlSize.value, inForm: inForm.value), child: labelLayout.value, path: path, tracer: tracer)
            (computer.isCircle, computer.isFlexible) = shapeAndSizing.value
            return computer
        }
        labelGeometry.setRule {
            (layout.value as! ButtonComputer).placeChild(in: geometry.value, child: labelLayout.value)
        }
        return _ViewOutputs(layout: layout, preferences: label.preferences)
    }
}

extension ControlMetrics {
    /// Bordered controls at a control size, measured on macOS SwiftUI.
    /// Modern design: mini 13pt tall with 8pt insets, small 20/10, regular 24/12, large 28/14,
    /// extra large 36/18. Classic: mini 13/5, small 16/6, regular 20/8, large 28/8 (extra large
    /// like regular). Grouped form rows use 20/8 buttons in both.
    func scaled(for size: ControlSize, inForm: Bool = false) -> ControlMetrics {
        guard minSize.height > 0 else { return self }
        var copy = self
        func set(_ height: CGFloat, _ inset: CGFloat) {
            copy.minSize.height = height
            let vertical = max(0, (height - 16) / 2)
            copy.contentInsets = EdgeInsets(top: vertical, leading: inset, bottom: vertical, trailing: inset)
        }
        if let table = sizeTable {
            if let variant = table[size] {
                copy.minSize.height = variant.height
                let vertical = variant.verticalInset ?? max(0, contentInsets.top * variant.height / max(minSize.height, 1)).rounded()
                copy.contentInsets = EdgeInsets(top: vertical, leading: variant.horizontalInset, bottom: vertical, trailing: variant.horizontalInset)
            }
            return copy
        }
        if design == .modern {
            switch size {
            case .mini: set(13, 8)
            case .small: set(20, 10)
            case .regular: break
            case .large: set(28, 14)
            case .extraLarge: set(36, 18)
            }
        } else {
            switch size {
            case .mini: copy.minSize.height = 13; copy.contentInsets = EdgeInsets(top: 1, leading: 5, bottom: 1, trailing: 5)
            case .small: copy.minSize.height = 16; copy.contentInsets = EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6)
            case .large: copy.minSize.height = 28; copy.contentInsets = EdgeInsets(top: 6, leading: contentInsets.leading, bottom: 6, trailing: contentInsets.trailing)
            case .regular, .extraLarge: break
            }
        }
        return copy
    }
}

extension Font {
    /// The label font of controls at a control size when no font is set (`nil`: the default font).
    /// The platform's label fonts per control size (set by backends; nil uses macOS's).
    nonisolated(unsafe) public static var platformControlFont: ((ControlSize) -> Font?)?

    static func controlFont(_ size: ControlSize) -> Font? {
        if let platform = platformControlFont { return platform(size) }
        return switch size {
        case .mini: .system(size: 9)
        case .small: .system(size: 11)
        default: nil
        }
    }
}

final class ButtonComputer: UnaryLayoutComputer {
    let metrics: ControlMetrics
    /// Circular bezels are square; flexible buttons take the proposed width.
    var isCircle = false
    var isFlexible = false

    init(metrics: ControlMetrics, child: LayoutComputer, path: ViewPath, tracer: UpdateTracer) {
        self.metrics = metrics
        super.init(child: child, path: path, tracer: tracer)
    }

    private var insets: EdgeInsets {
        var insets = metrics.contentInsets
        if metrics.fitsLabel, isCircle { (insets.leading, insets.trailing) = (insets.top, insets.bottom) }
        return insets
    }

    override func computeSize(_ proposal: ProposedViewSize) -> CGSize {
        let insets = self.insets
        let inner = ProposedViewSize(
            width: proposal.width.map { max(0, $0 - insets.horizontal) },
            height: proposal.height.map { max(0, $0 - insets.vertical) }
        )
        let label = child.sizeThatFits(inner)
        if metrics.fitsLabel {
            // A circle takes no more room than the label either: it is drawn as wide as the shorter side.
            var size = CGSize(width: label.width + (isCircle ? insets.vertical : insets.horizontal), height: label.height + insets.vertical)
            if isFlexible, let width = proposal.width, width.isFinite { size.width = max(size.width, width) }
            return size
        }
        var size = CGSize(
            width: max(metrics.minSize.width, label.width + insets.horizontal),
            height: max(metrics.minSize.height, label.height + insets.vertical)
        )
        if isCircle, metrics.minSize.height > 0 {
            let side = max(size.height, label.width + insets.vertical)
            size = CGSize(width: side, height: side)
        }
        if isFlexible, let width = proposal.width, width.isFinite { size.width = max(size.width, width) }
        return size
    }

    /// Bezel-less buttons (no metrics) space like their label; bordered ones like controls.
    override var computedSpacing: ViewSpacing { metrics.minSize.height == 0 && metrics.contentInsets == EdgeInsets() ? child.spacing : .default }

    override func explicitAlignment(_ key: AlignmentKey, in size: CGSize) -> CGFloat? {
        guard key.axis == .vertical else { return nil }
        let inner = CGSize(width: max(0, size.width - metrics.contentInsets.horizontal), height: max(0, size.height - metrics.contentInsets.vertical))
        let labelSize = child.sizeThatFits(ProposedViewSize(inner))
        let top = metrics.contentInsets.top + (inner.height - labelSize.height) / 2
        return child.explicitAlignment(key, in: labelSize).map { $0 + top }
    }

    override func placeChild(in geometry: ViewGeometry, child: LayoutComputer) -> ViewGeometry {
        let insets = self.insets
        let inner = CGSize(width: max(0, geometry.size.width - insets.horizontal), height: max(0, geometry.size.height - insets.vertical))
        let size = child.sizeThatFits(ProposedViewSize(inner))
        let innerGeometry = ViewGeometry(origin: CGPoint(x: geometry.origin.x + insets.leading, y: geometry.origin.y + insets.top), size: inner, proposal: ProposedViewSize(inner))
        return innerGeometry.aligning(childSize: size, child: child, container: dimensions(size: inner), alignment: .center, proposal: ProposedViewSize(inner))
    }

    override func hasSameParameters(as other: LayoutComputer) -> Bool { (other as? ButtonComputer)?.metrics == metrics }
}

// MARK: - Toggle

public struct ToggleStyleConfiguration {
    public struct Label: View {
        let content: AnyView
        public var body: some View { content }
    }

    public let label: Label
    @Binding public var isOn: Bool
    public var isMixed = false
}

@MainActor @preconcurrency
public protocol ToggleStyle {
    associatedtype Body: View
    typealias Configuration = ToggleStyleConfiguration
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
    var _builtinKind: ToggleStyleKind? { get }
}

extension ToggleStyle {
    public var _builtinKind: ToggleStyleKind? { nil }
}

public struct DefaultToggleStyle: ToggleStyle {
    public init() {}
    public var _builtinKind: ToggleStyleKind? { .automatic }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct SwitchToggleStyle: ToggleStyle {
    var tint: Color?
    public init() {}
    public init(tint: Color) { self.tint = tint }
    public var _builtinKind: ToggleStyleKind? { .switch }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct CheckboxToggleStyle: ToggleStyle {
    public init() {}
    public var _builtinKind: ToggleStyleKind? { .checkbox }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

public struct ButtonToggleStyle: ToggleStyle {
    public init() {}
    public var _builtinKind: ToggleStyleKind? { .button }
    public func makeBody(configuration: Configuration) -> some View { configuration.label }
}

extension ToggleStyle where Self == DefaultToggleStyle { public static var automatic: DefaultToggleStyle { .init() } }
extension ToggleStyle where Self == SwitchToggleStyle { public static var `switch`: SwitchToggleStyle { .init() } }
extension ToggleStyle where Self == CheckboxToggleStyle { public static var checkbox: CheckboxToggleStyle { .init() } }
extension ToggleStyle where Self == ButtonToggleStyle { public static var button: ButtonToggleStyle { .init() } }

@MainActor
struct AnyToggleStyleBox {
    let make: @MainActor (ToggleStyleConfiguration) -> AnyView
    let identity: ObjectIdentifier
    /// The style value: a style whose properties change (e.g. `TabStyle(selected:)`) is a new style.
    nonisolated(unsafe) let style: Any
}

extension AnyToggleStyleBox: _GraphComparable {
    nonisolated static func _isIdentical(_ lhs: AnyToggleStyleBox, _ rhs: AnyToggleStyleBox) -> Bool {
        lhs.identity == rhs.identity && GraphComparison.compareAny(lhs.style, rhs.style)
    }
}

private struct SwitchTintKey: EnvironmentKey { static let defaultValue: Color? = nil }
struct CustomToggleStyleKey: EnvironmentKey { static let defaultValue: AnyToggleStyleBox? = nil }

extension EnvironmentValues {
    /// `SwitchToggleStyle(tint:)`'s.
    var _switchTint: Color? {
        get { self[SwitchTintKey.self] }
        set { self[SwitchTintKey.self] = newValue }
    }

    var customToggleStyle: AnyToggleStyleBox? {
        get { self[CustomToggleStyleKey.self] }
        set { self[CustomToggleStyleKey.self] = newValue }
    }
}

extension View {
    public func toggleStyle<S: ToggleStyle>(_ style: S) -> some View {
        transformEnvironment(\.self) { environment in
            if let kind = style._builtinKind {
                environment.toggleStyle = kind
                environment.customToggleStyle = nil
                environment._switchTint = (style as? SwitchToggleStyle)?.tint
            } else {
                environment.customToggleStyle = AnyToggleStyleBox(make: { AnyView(style.makeBody(configuration: $0)) }, identity: ObjectIdentifier(S.self), style: style)
            }
        }
    }
}

@MainActor private func switchTint(_ environment: EnvironmentValues) -> Color.Resolved? {
    #if os(iOS)
    (environment._switchTint ?? environment.tint)?.resolve(in: environment)
    #else
    environment._switchTint?.resolve(in: environment)
    #endif
}

public struct Toggle<Label: View>: View {
    let isOn: Binding<Bool>
    let label: Label
    /// `sources:` toggles: some but not all sources are on.
    var isMixed: (() -> Bool)? = nil
    @Environment(\.customToggleStyle) private var customStyle
    @Environment(\.toggleStyle) private var kind
    @Environment(\.labelsHidden) private var labelsHidden
    @Environment(\.isInForm) private var isInForm
    @Environment(\.controlSize) private var controlSize
    @Environment(\.font) private var font

    public init(isOn: Binding<Bool>, @ViewBuilder label: () -> Label) {
        self.isOn = isOn
        self.label = label()
    }

    /// One toggle for several values: on when all are on, mixed when some are; setting it sets all.
    public init<C: RandomAccessCollection>(sources: C, isOn: KeyPath<C.Element, Binding<Bool>>, @ViewBuilder label: () -> Label) {
        let bindings = sources.map { $0[keyPath: isOn] }
        self.isOn = Binding(get: { !bindings.isEmpty && bindings.allSatisfy(\.wrappedValue) }, set: { value in bindings.forEach { $0.wrappedValue = value } })
        self.label = label()
        self.isMixed = { bindings.contains(where: \.wrappedValue) && !bindings.allSatisfy(\.wrappedValue) }
    }

    #if os(iOS)
    @Environment(\._collectsMenu) private var collectsMenu
    #endif

    public var body: some View {
        #if os(iOS)
        if collectsMenu {
            _MenuItemSource(isOn: isOn.wrappedValue, isMixed: isMixed?() ?? false, action: { isOn.wrappedValue.toggle() }) { label }
        } else { shown }
        #else
        shown
        #endif
    }

    @ViewBuilder private var shown: some View {
        if let customStyle {
            customStyle.make(ToggleStyleConfiguration(label: .init(content: AnyView(label)), isOn: isOn, isMixed: isMixed?() ?? false))
        } else if kind == .button {
            #if os(iOS)
            _TouchToggleButton(isOn: isOn, label: label)
            #else
            // A bordered button drawn selected while on (measured: a darker bezel, not the accent).
            Button { isOn.wrappedValue.toggle() } label: { label }
                .environment(\.buttonStyle, .bordered)
                .environment(\._toggleButtonIsOn, isOn.wrappedValue)
            #endif
        } else {
            #if os(iOS)
            let control = _ToggleControl(isOn: isOn)._named(after: label).environment(\.toggleStyle, .switch)
            if labelsHidden { control } else { _FormLabeledRow { _TouchLabel(content: label) } control: { control.frame(height: isInForm ? 20.33 : nil) }.modifier(_ControlSpacingLayout()) }
            #else
            plainToggle
            #endif
        }
    }

    @ViewBuilder private var plainToggle: some View {
        if isInForm && (kind == .switch || kind == .automatic) {
            // Grouped form row: a mini switch trailing.
            if labelsHidden {
                _ToggleControl(isOn: isOn)._named(after: label).environment(\.toggleStyle, .switch).controlSize(.mini)
            } else {
                _FormLabeledRow { label } control: {
                    _ToggleControl(isOn: isOn)._named(after: label).environment(\.toggleStyle, .switch).controlSize(.mini)
                }
            }
        } else if kind == .switch {
            // Outside forms a switch hugs its label (measured on macOS SwiftUI).
            HStack(spacing: 8) {
                if !labelsHidden { label }
                _ToggleControl(isOn: isOn)._named(after: label)
            }
        } else {
            HStack(spacing: controlSize == .small || controlSize == .mini ? 4 : 5) {
                _ToggleControl(isOn: isOn, isMixed: isMixed?() ?? false)._named(after: label)
                if !labelsHidden { label.font(font ?? Font.controlFont(controlSize)) }
            }
        }
    }
}

extension Toggle where Label == Text {
    public init(_ titleKey: LocalizedStringKey, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { Text(titleKey) }
    }

    public init<C: RandomAccessCollection>(_ titleKey: LocalizedStringKey, sources: C, isOn: KeyPath<C.Element, Binding<Bool>>) {
        self.init(sources: sources, isOn: isOn) { Text(titleKey) }
    }

    @_disfavoredOverload public init<S: StringProtocol, C: RandomAccessCollection>(_ title: S, sources: C, isOn: KeyPath<C.Element, Binding<Bool>>) {
        self.init(sources: sources, isOn: isOn) { Text(title) }
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { Text(title) }
    }
}

extension Toggle where Label == _SwiftUICore.Label<Text, Image> {
    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, systemImage: String, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { _SwiftUICore.Label(title, systemImage: systemImage) }
    }
}

/// The platform checkbox / switch.
public struct _ToggleControl: View {
    let isOn: Binding<Bool>
    var isMixed = false
    public var body: Never { primitiveBody(Self.self) }

    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "ToggleControl")
        let environment = inputs.environment
        let content = makeObservedAttribute(inputs.subgraph, of: RenderContent.self, isEqual: { $0 == $1 }) {
            let env = environment.value
            let style: ToggleStyleKind = env.toggleStyle == .switch ? .switch : .checkbox
            let control = view.attribute.value
            return .toggle(ResolvedToggle(isOn: control.isOn.wrappedValue, style: style, isEnabled: env.isEnabled, isMixed: control.isMixed, controlSize: env.controlSize, tint: switchTint(env)))
        }
        let viewAttribute = view.attribute
        var actions = RenderActions()
        actions.setBool = { [weak viewAttribute] value in
            guard let viewAttribute else { return }
            AnyAttribute.withoutDependencies { viewAttribute.value.isOn.wrappedValue = value }
        }
        inputs.makePlatformNode(content: content, actions: actions)
        let services = inputs.services
        let tracer = inputs.tracer
        let path = inputs.path
        let layout = inputs.makeLayoutAttribute {
            let env = environment.value
            let kind: ControlKind = env.toggleStyle == .switch ? .switch : .checkbox
            let metrics = services.controlMetrics(kind)
            var size = metrics.minSize
            if kind == .checkbox, env.controlSize == .small || env.controlSize == .mini {
                size = CGSize(width: max(0, size.width - 2), height: max(0, size.height - 2))
            }
            // Mini switches (grouped forms) are 26 × 16, as SwiftUI draws them (unless the backend
            // has its own compact size).
            if kind == .switch, env.controlSize == .mini {
                size = metrics.compactSize ?? CGSize(width: 26, height: env._controlDesign == .modern ? 16.5 : 16)
            }
            return FixedLayoutComputer(size: size, path: path, tracer: tracer)
        }
        return _ViewOutputs(layout: layout)
    }
}

/// The platform radio button of a radio group picker item (14 × 14, like SwiftUI's).
struct _RadioControl: View {
    let isSelected: Bool
    let select: @MainActor () -> Void
    var body: Never { primitiveBody(Self.self) }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "RadioControl")
        let environment = inputs.environment
        let content = makeObservedAttribute(inputs.subgraph, of: RenderContent.self, isEqual: { $0 == $1 }) {
            let env = environment.value
            return .toggle(ResolvedToggle(isOn: view.attribute.value.isSelected, style: .radio, isEnabled: env.isEnabled, controlSize: env.controlSize))
        }
        let viewAttribute = view.attribute
        var actions = RenderActions()
        actions.setBool = { [weak viewAttribute] value in
            guard let viewAttribute, value else { return }
            AnyAttribute.withoutDependencies { viewAttribute.value.select() }
        }
        inputs.makePlatformNode(content: content, actions: actions)
        let layout = inputs.makeLayoutAttribute { [path = inputs.path, tracer = inputs.tracer, services = inputs.services] in
            // 14 × 14 like SwiftUI's, unless the backend has its own radio button size.
            FixedLayoutComputer(size: services.controlMetrics(.checkbox).radioSize ?? CGSize(width: 14, height: 14), path: path, tracer: tracer)
        }
        return _ViewOutputs(layout: layout)
    }
}

final class FixedLayoutComputer: LayoutComputer {
    let size: CGSize
    init(size: CGSize, path: ViewPath, tracer: UpdateTracer) {
        self.size = size
        super.init(path: path, tracer: tracer)
    }
    override func computeSize(_ proposal: ProposedViewSize) -> CGSize { size }
    override func isEquivalent(to other: LayoutComputer) -> Bool { (other as? FixedLayoutComputer)?.size == size }
}

/// Fixed height; width takes the proposal (ideal width when unspecified). Multi-line editors take
/// the proposal in both axes.
final class ControlLayoutComputer: LayoutComputer {
    let metrics: ControlMetrics
    let flexibleHeight: Bool
    init(metrics: ControlMetrics, flexibleHeight: Bool = false, path: ViewPath, tracer: UpdateTracer) {
        self.metrics = metrics
        self.flexibleHeight = flexibleHeight
        super.init(path: path, tracer: tracer)
    }
    override func computeSize(_ proposal: ProposedViewSize) -> CGSize {
        // Without bound too: a stack that asks for its largest width learns that it takes what is left over.
        let width = max(metrics.minSize.width, proposal.width ?? metrics.idealWidth)
        // An editor takes any height it is offered, one line's too (`minSize` is its ideal height), as Apple's does.
        var height = flexibleHeight ? max(0, proposal.height ?? metrics.minSize.height) : metrics.minSize.height
        // An editor grows without bound, as a color does: a stack that asks for its largest height (an infinite
        // proposal) gets it, so the editor takes the stack's room left over instead of its minimum, centered.
        if !height.isFinite && !flexibleHeight { height = metrics.minSize.height }
        return CGSize(width: width, height: height)
    }
    override func isEquivalent(to other: LayoutComputer) -> Bool {
        guard let other = other as? ControlLayoutComputer else { return false }
        return other.metrics == metrics && other.flexibleHeight == flexibleHeight
    }
}

// MARK: - Text fields

public enum TextFieldStyleKind: Hashable, Sendable { case automatic, roundedBorder, plain, squareBorder }

@MainActor @preconcurrency public protocol TextFieldStyle {}
public struct DefaultTextFieldStyle: TextFieldStyle { public init() {} }
public struct RoundedBorderTextFieldStyle: TextFieldStyle { public init() {} }
public struct PlainTextFieldStyle: TextFieldStyle { public init() {} }
public struct SquareBorderTextFieldStyle: TextFieldStyle { public init() {} }
extension TextFieldStyle where Self == DefaultTextFieldStyle { public static var automatic: DefaultTextFieldStyle { .init() } }
extension TextFieldStyle where Self == RoundedBorderTextFieldStyle { public static var roundedBorder: RoundedBorderTextFieldStyle { .init() } }
extension TextFieldStyle where Self == PlainTextFieldStyle { public static var plain: PlainTextFieldStyle { .init() } }
extension TextFieldStyle where Self == SquareBorderTextFieldStyle { public static var squareBorder: SquareBorderTextFieldStyle { .init() } }

extension View {
    public func textFieldStyle<S: TextFieldStyle>(_ style: S) -> some View {
        let kind: TextFieldStyleKind
        switch style {
        case is RoundedBorderTextFieldStyle: kind = .roundedBorder
        case is PlainTextFieldStyle: kind = .plain
        case is SquareBorderTextFieldStyle: kind = .squareBorder
        default: kind = .automatic
        }
        return environment(\.textFieldStyle, kind)
    }
}

/// Shared platform text input (single line, secure or multi-line).
struct _TextInput: View {
    enum Kind: Hashable { case field, secure, editor, verticalField }
    let text: Binding<String>
    let prompt: String
    let kind: Kind
    /// The prompt, for a colour of its own
    var promptText: Text? = nil
    var selection: Binding<TextSelection?>? = nil
    /// A `TextEditor` of an attributed string (`text` is its characters).
    var styledText: Binding<AttributedString>? = nil
    /// The selection of a `TextEditor` of an attributed string (an `AttributedTextSelection`).
    var styledSelection: AnyStyledSelection? = nil

    var body: Never { primitiveBody(Self.self) }

    /// The foreground colors of `text`'s runs, by Unicode scalar offsets.
    static func foregroundRuns(of text: AttributedString, in environment: EnvironmentValues) -> [ResolvedTextField.ForegroundRun] {
        var runs: [ResolvedTextField.ForegroundRun] = []
        var offset = 0
        for run in text.runs {
            let count = text.unicodeScalars[run.range].count
            defer { offset += count }
            guard count > 0, let color = run[TextAttributes.ForegroundColorAttribute.self] else { continue }
            runs.append(ResolvedTextField.ForegroundRun(range: offset..<(offset + count), color: color.resolve(in: environment)))
        }
        return runs
    }

    /// The colors of `runs` (by UTF-16 offsets, in any order), by Unicode scalar offsets.
    static func foregroundRuns(of runs: [TextEditorRun], in text: String, environment: EnvironmentValues) -> [ResolvedTextField.ForegroundRun] {
        let colored = runs.filter { $0.color != nil }
        guard !colored.isEmpty else { return [] }
        // Most texts have no scalar of two UTF-16 units.
        var pairs: [Int] = []
        var offset = 0
        for unit in text.utf16 {
            if UTF16.isTrailSurrogate(unit) { pairs.append(offset) }
            offset += 1
        }
        func scalars(_ offset: Int) -> Int {
            var low = 0, high = pairs.count
            while low < high {
                let middle = (low + high) / 2
                if pairs[middle] < offset { low = middle + 1 } else { high = middle }
            }
            return offset - low
        }
        var colors: [Color: Color.Resolved] = [:]
        return colored.map { run in
            let color = run.color!
            let resolved = colors[color] ?? color.resolve(in: environment)
            colors[color] = resolved
            return ResolvedTextField.ForegroundRun(range: scalars(run.range.lowerBound)..<scalars(run.range.upperBound), color: resolved)
        }
    }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let kind = AnyAttribute.withoutDependencies { view.attribute.value.kind }
        let inputs = inputs.with(path: kind == .editor ? "TextEditor" : kind == .secure ? "SecureField" : "TextField")
        let environment = inputs.environment
        let focus = FocusRequest.Memory()
        let highlighted = TextEditorHighlighting.Memory()
        let content = makeObservedAttribute(inputs.subgraph, of: RenderContent.self, isEqual: { $0 == $1 }) {
            let env = environment.value
            let field = view.attribute.value
            var resolved = ResolvedTextField(
                text: field.text.wrappedValue, placeholder: field.prompt, isEnabled: env.isEnabled,
                font: env._fontOverrides.applied(to: env.font ?? .body).resolve(env.dynamicTypeSize), isSecure: field.kind == .secure, isMultiline: field.kind == .editor,
                style: field.kind == .editor ? (env.textEditorStyle == .plain ? .plain : .automatic) : env.textFieldStyle, wantsFocus: env.focusRequest?.isWanted(focus) ?? false,
                color: ForegroundStyle()._resolveColor(in: env), wraps: field.kind == .verticalField,
                isFindEnabled: !env.findDisabled, showsFindNavigator: env.findNavigatorPresented?.wrappedValue ?? false,
                isAutocorrectionDisabled: env.autocorrectionDisabled, contentType: env._textContentType,
                writingTools: env.writingToolsBehavior, showsFormattingControls: env.textInputFormattingControlVisibility == .visible,
                alignment: env.multilineTextAlignment
            )
            resolved.placeholderColor = field.promptText?.ownColor(in: env)
            #if !canImport(ObjectiveC)
            resolved.keyboardType = env.keyboardType.rawValue
            switch env.textInputAutocapitalization?.kind {
            case .never?: resolved.autocapitalization = 0
            case .words?: resolved.autocapitalization = 1
            case .sentences?: resolved.autocapitalization = 2
            case .characters?: resolved.autocapitalization = 3
            case nil: break
            }
            #elseif os(iOS)
            resolved.keyboardType = env._keyboardType
            resolved.autocapitalization = env._autocapitalization
            resolved.returnKey = env._returnKey
            #endif
            if let styled = field.styledText {
                resolved.foregroundRuns = foregroundRuns(of: styled.wrappedValue, in: env)
            } else if field.kind == .editor, let highlighting = env.textEditorHighlighting {
                let runs = highlighted.runs(of: resolved.text, by: highlighting)
                resolved.foregroundRuns = foregroundRuns(of: runs.filter { $0.preview == nil }, in: resolved.text, environment: env)
                resolved.styleRuns = runs.filter(\.isStyled).map { run in
                    ResolvedTextField.StyleRun(
                        range: run.range, background: run.background?.resolve(in: env), isBold: run.isBold, isItalic: run.isItalic,
                        isStruckThrough: run.isStruckThrough, isMonospaced: run.isMonospaced, scale: run.scale,
                        preview: run.preview, color: run.preview == nil ? nil : run.color?.resolve(in: env), shows: run.shows,
                        block: run.shows == .always ? nil : run.block ?? resolved.text.utf16Lines(run.range))
                }
            }
            if field.kind == .editor { resolved.lineSpacing = env.lineSpacing }
            resolved.showsLineNumbers = field.kind == .editor && env.textEditorLineNumbers == .visible
            resolved.tracksSelection = field.selection != nil || field.styledSelection != nil
            if let styled = field.styledText, let selection = field.styledSelection {
                resolved.selection = selection.utf16Range(styled.wrappedValue)
            } else if let selection = field.selection?.wrappedValue, case .selection(let range) = selection.indices {
                let text = field.text.wrappedValue
                if let lower = range.lowerBound.samePosition(in: text.utf16), let upper = range.upperBound.samePosition(in: text.utf16) {
                    let start = text.utf16.distance(from: text.utf16.startIndex, to: lower)
                    resolved.selection = start..<(start + text.utf16.distance(from: lower, to: upper))
                }
            }
            return .textField(resolved)
        }
        let viewAttribute = view.attribute
        var actions = RenderActions()
        actions.setText = { [weak viewAttribute] value in
            guard let viewAttribute else { return }
            AnyAttribute.withoutDependencies { viewAttribute.value.text.wrappedValue = value }
        }
        actions.currentText = { [weak viewAttribute] in
            guard let viewAttribute else { return nil }
            return AnyAttribute.withoutDependencies { viewAttribute.value.text.wrappedValue }
        }
        actions.setSelection = { [weak viewAttribute] offsets in
            guard let viewAttribute else { return }
            AnyAttribute.withoutDependencies {
                let field = viewAttribute.value
                if let styled = field.styledText, let selection = field.styledSelection {
                    return selection.set(offsets, styled.wrappedValue)
                }
                guard let selection = field.selection else { return }
                let utf16 = field.text.wrappedValue.utf16
                let count = utf16.count
                let lower = utf16.index(utf16.startIndex, offsetBy: min(max(0, offsets.lowerBound), count))
                let upper = utf16.index(utf16.startIndex, offsetBy: min(max(0, offsets.upperBound), count))
                let range = lower..<upper
                if case .selection(let current)? = selection.wrappedValue?.indices, current == range { return }
                selection.wrappedValue = TextSelection(range: range)
            }
        }
        actions.submit = {
            AnyAttribute.withoutDependencies {
                let env = environment.value
                env.submitAction?(env.submitTrigger)
            }
        }
        actions.focusChanged = { focused in
            AnyAttribute.withoutDependencies { environment.value.focusRequest?.setFocused(focused, focus) }
        }
        #if os(iOS)
        if inputs.collectsMenu {
            let made = actions
            return inputs.menuItems {
                guard case .textField(let field) = content.value else { return [] }
                var item = NativeMenuItem(.field)
                item.field = field
                item.actions = made
                item.isEnabled = field.isEnabled
                return [item]
            }
        }
        #endif
        inputs.makePlatformNode(content: content, actions: actions)
        let services = inputs.services
        let tracer = inputs.tracer
        let path = inputs.path
        return _ViewOutputs(layout: inputs.makeLayoutAttribute {
            let env = environment.value
            var metrics = services.controlMetrics(.textField(env.textFieldStyle))
            let font = env._fontOverrides.applied(to: env.font ?? .body).resolve(env.dynamicTypeSize)
            let black = Color.Resolved(red: 0, green: 0, blue: 0, opacity: 1)
            let line = ResolvedText(string: "X", font: font, color: black, lineLimit: 1, alignment: .leading, strikethrough: false, underline: false)
            let lineHeight = services.measureText(line, proposal: .unspecified).height
            if kind == .verticalField {
                // The rendered content carries the (observed) current text.
                guard case .textField(let field) = content.value else { return ControlLayoutComputer(metrics: metrics, path: path, tracer: tracer) }
                let text = ResolvedText(string: field.text.isEmpty ? field.placeholder : field.text, font: font, color: black, lineLimit: env.lineLimit, alignment: .leading, strikethrough: false, underline: false)
                return VerticalTextFieldLayoutComputer(
                    metrics: metrics, text: text, lineHeight: lineHeight,
                    minimumLines: env.minimumLineLimit ?? 1, services: services, path: path, tracer: tracer)
            }
            if kind == .editor {
                metrics.minSize.height = 40
                return ControlLayoutComputer(metrics: metrics, flexibleHeight: true, path: path, tracer: tracer)
            }
            // macOS SwiftUI: one text line plus the style's insets (rounded borders are a fixed
            // 22pt); the ideal width is the prompt's plus the insets, whole points when bezeled.
            #if os(iOS)
            // A text field is a little higher than its line.
            let fieldLine = lineHeight.rounded(.up) + 1
            #else
            let fieldLine = lineHeight
            #endif
            metrics.minSize.height = metrics.fixedHeight ?? max(metrics.minSize.height, fieldLine + metrics.contentInsets.vertical)
            let prompt = view.attribute.value.prompt
            if kind == .secure {
                metrics.idealWidth = 0
            } else if !prompt.isEmpty {
                let promptText = ResolvedText(string: prompt, font: font, color: black, lineLimit: 1, alignment: .leading, strikethrough: false, underline: false)
                let width = services.unroundedTextWidth(promptText) + metrics.contentInsets.horizontal
                let bezeled = env.textFieldStyle == .automatic || env.textFieldStyle == .squareBorder
                metrics.idealWidth = bezeled ? width.rounded() : width
            }
            return ControlLayoutComputer(metrics: metrics, path: path, tracer: tracer)
        })
    }
}

/// A text field that wraps and grows vertically, between the `lineLimit` range bounds.
final class VerticalTextFieldLayoutComputer: LayoutComputer {
    let metrics: ControlMetrics
    let text: ResolvedText
    let lineHeight: CGFloat
    let minimumLines: Int
    let services: PlatformServices
    init(metrics: ControlMetrics, text: ResolvedText, lineHeight: CGFloat, minimumLines: Int, services: PlatformServices, path: ViewPath, tracer: UpdateTracer) {
        self.metrics = metrics
        self.text = text
        self.lineHeight = lineHeight
        self.minimumLines = minimumLines
        self.services = services
        super.init(path: path, tracer: tracer)
    }
    override func computeSize(_ proposal: ProposedViewSize) -> CGSize {
        // Without bound too: a stack that asks for its largest width learns that it takes what is left over.
        let width = max(metrics.minSize.width, proposal.width ?? metrics.idealWidth)
        // The bezel adds the same insets as for a single-line field.
        let insets = CGSize(width: metrics.contentInsets.horizontal, height: metrics.contentInsets.vertical)
        let measured = services.measureText(text, proposal: ProposedViewSize(width: max(0, width - insets.width), height: nil)).height
        let height = max(measured, CGFloat(minimumLines) * lineHeight)
        return CGSize(width: width, height: max(metrics.minSize.height, (height + insets.height).rounded(.up)))
    }
    override func isEquivalent(to other: LayoutComputer) -> Bool {
        guard let other = other as? VerticalTextFieldLayoutComputer else { return false }
        return other.metrics == metrics && other.text == text && other.lineHeight == lineHeight && other.minimumLines == minimumLines
    }
}

#if os(iOS)
/// A form's fields show their titles as placeholders (macOS sets them beside the field).
let _usesFormLabels = false
#else
let _usesFormLabels = true
#endif

public struct TextField<Label: View>: View {
    let text: Binding<String>
    /// The title (`TextField("Name", ...)`): the placeholder, or the row label in forms.
    var title: Text?
    var labelView: AnyView?
    var promptText: Text?
    var axis: Axis = .horizontal
    @Environment(\.isInForm) private var isInForm
    @Environment(\.labelsHidden) private var labelsHidden
    @Environment(\.textInputSuggestions) private var suggestions
    @Environment(\.focusRequest) private var externalFocus
    @FocusState private var isEditing: Bool

    init(text: Binding<String>, title: Text?, label: AnyView? = nil, prompt: Text?, axis: Axis = .horizontal) {
        self.text = text
        self.title = title
        self.labelView = label
        self.promptText = prompt
        self.axis = axis
    }

    /// `init(_:text:onEditingChanged:onCommit:)`'s.
    var events: _FieldEvents?

    /// Placeholder outside forms: the prompt, else the title.
    var prompt: String { promptText?.plainString ?? title?.plainString ?? "" }

    public init(text: Binding<String>, prompt: Text? = nil, @ViewBuilder label: () -> Label) {
        self.init(text: text, title: nil, label: AnyView(label()), prompt: prompt)
    }

    public init(text: Binding<String>, prompt: Text? = nil, axis: Axis, @ViewBuilder label: () -> Label) {
        self.init(text: text, title: nil, label: AnyView(label()), prompt: prompt, axis: axis)
    }

    public init<F: ParseableFormatStyle>(value: Binding<F.FormatInput>, format: F, prompt: Text? = nil, @ViewBuilder label: () -> Label) where F.FormatOutput == String {
        self.init(text: Self.formatted(value, format), title: nil, label: AnyView(label()), prompt: prompt)
    }

    static func formatted<F: ParseableFormatStyle>(_ value: Binding<F.FormatInput>, _ format: F) -> Binding<String> where F.FormatOutput == String {
        Binding(get: { format.format(value.wrappedValue) }, set: { if let parsed = try? format.parseStrategy.parse($0) { value.wrappedValue = parsed } })
    }

    /// The field with `textInputSuggestions` (tracking its own focus unless `focused` is set).
    private func input(_ prompt: String) -> some View {
        let editing = $isEditing
        return _TextInput(text: text, prompt: prompt, kind: axis == .vertical ? .verticalField : .field, promptText: promptText)
            .modifier(_OptionalFocus(binding: suggestions != nil && externalFocus == nil ? editing : nil))
            .modifier(_SuggestionsPopover(suggestions: suggestions, isEditing: isEditing || (externalFocus?.isFocused() ?? false), text: text) { editing.wrappedValue = false })
    }

    public var body: some View {
        if _usesFormLabels && isInForm && !labelsHidden {
            // Grouped form row: the title labels the row; the borderless field's text is trailing.
            _FormLabeledRow {
                if let labelView { labelView } else if let title { title }
            } control: {
                input(promptText?.plainString ?? "")
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
            }
        } else if suggestions != nil {
            input(prompt)
        } else if let events {
            _TextInput(text: text, prompt: prompt, kind: .field, promptText: promptText).modifier(events.modifier($isEditing))
        } else {
            _TextInput(text: text, prompt: prompt, kind: axis == .vertical ? .verticalField : .field, promptText: promptText)
        }
    }
}

extension TextField where Label == Text {
    public init(_ titleKey: LocalizedStringKey, text: Binding<String>) {
        self.init(text: text, title: Text(titleKey), prompt: nil)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, text: Binding<String>) {
        self.init(text: text, title: Text(title), prompt: nil)
    }

    public init(_ titleKey: LocalizedStringKey, text: Binding<String>, prompt: Text?) {
        self.init(text: text, title: Text(titleKey), prompt: prompt)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, text: Binding<String>, prompt: Text?) {
        self.init(text: text, title: Text(title), prompt: prompt)
    }

    public init(_ titleKey: LocalizedStringKey, text: Binding<String>, axis: Axis) {
        self.init(text: text, title: Text(titleKey), prompt: nil, axis: axis)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, text: Binding<String>, axis: Axis) {
        self.init(text: text, title: Text(title), prompt: nil, axis: axis)
    }

    public init(_ titleKey: LocalizedStringKey, text: Binding<String>, prompt: Text?, axis: Axis) {
        self.init(text: text, title: Text(titleKey), prompt: prompt, axis: axis)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, text: Binding<String>, prompt: Text?, axis: Axis) {
        self.init(text: text, title: Text(title), prompt: prompt, axis: axis)
    }

    public init<F: ParseableFormatStyle>(_ titleKey: LocalizedStringKey, value: Binding<F.FormatInput>, format: F, prompt: Text? = nil) where F.FormatOutput == String {
        self.init(text: Self.formatted(value, format), title: Text(titleKey), prompt: prompt)
    }

    @_disfavoredOverload public init<S: StringProtocol, F: ParseableFormatStyle>(_ title: S, value: Binding<F.FormatInput>, format: F, prompt: Text? = nil) where F.FormatOutput == String {
        self.init(text: Self.formatted(value, format), title: Text(title), prompt: prompt)
    }

    /// A field editing a value through a `Formatter`.
    public init<V>(_ titleKey: LocalizedStringKey, value: Binding<V>, formatter: Formatter, prompt: Text? = nil) {
        self.init(text: Self.formatterBinding(value, formatter), title: Text(titleKey), prompt: prompt)
    }

    @_disfavoredOverload public init<S: StringProtocol, V>(_ title: S, value: Binding<V>, formatter: Formatter, prompt: Text? = nil) {
        self.init(text: Self.formatterBinding(value, formatter), title: Text(title), prompt: prompt)
    }

    static func formatterBinding<V>(_ value: Binding<V>, _ formatter: Formatter) -> Binding<String> {
        Binding(get: { formatter.string(for: value.wrappedValue) ?? "" }, set: { string in
            #if canImport(ObjectiveC)
            var object: AnyObject?
            if formatter.getObjectValue(&object, for: string, errorDescription: nil), let typed = object as? V { value.wrappedValue = typed }
            #else
            // swift-corelibs-foundation doesn't expose `getObjectValue`; parse what its formatters
            // produce.
            if let typed = (formatter as? NumberFormatter)?.number(from: string).flatMap({ number -> V? in
                (number as? V) ?? (number.doubleValue as? V) ?? (number.intValue as? V) ?? (Float(number.doubleValue) as? V)
            }) ?? (formatter as? DateFormatter)?.date(from: string) as? V {
                value.wrappedValue = typed
            }
            #endif
        })
    }
}

public struct SecureField<Label: View>: View {
    let text: Binding<String>
    var title: Text?
    var labelView: AnyView?
    var promptText: Text?
    var events: _FieldEvents?
    @FocusState private var isEditing: Bool
    @Environment(\.isInForm) private var isInForm
    @Environment(\.labelsHidden) private var labelsHidden

    init(text: Binding<String>, title: Text?, label: AnyView? = nil, prompt: Text?) {
        self.text = text
        self.title = title
        self.labelView = label
        self.promptText = prompt
    }

    var prompt: String { promptText?.plainString ?? title?.plainString ?? "" }

    public init(text: Binding<String>, prompt: Text? = nil, @ViewBuilder label: () -> Label) {
        self.init(text: text, title: nil, label: AnyView(label()), prompt: prompt)
    }

    public var body: some View {
        if _usesFormLabels && isInForm && !labelsHidden {
            _FormLabeledRow {
                if let labelView { labelView } else if let title { title }
            } control: {
                _TextInput(text: text, prompt: promptText?.plainString ?? "", kind: .secure, promptText: promptText)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
            }
        } else {
            let field = _TextInput(text: text, prompt: prompt, kind: .secure, promptText: promptText)
            if let events { field.modifier(events.modifier($isEditing)) } else { field }
        }
    }
}

extension SecureField where Label == Text {
    public init(_ titleKey: LocalizedStringKey, text: Binding<String>) {
        self.init(text: text, title: Text(titleKey), prompt: nil)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, text: Binding<String>) {
        self.init(text: text, title: Text(title), prompt: nil)
    }

    public init(_ titleKey: LocalizedStringKey, text: Binding<String>, prompt: Text?) {
        self.init(text: text, title: Text(titleKey), prompt: prompt)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, text: Binding<String>, prompt: Text?) {
        self.init(text: text, title: Text(title), prompt: prompt)
    }
}

/// A grouped form row (macOS 26): the label leading; the control trailing, offered at most 55%
/// of the row's width (flexible controls such as sliders and fields take all of it).
struct _FormLabeledRow<Label: View, Control: View>: View {
    @ViewBuilder let label: Label
    @ViewBuilder let control: Control

    var body: some View {
        _FormRowLayout {
            label
            control
        }
    }
}

struct _FormRowLayout: Layout {
    #if os(iOS)
    static let controlFraction: CGFloat = 0.75
    #else
    static let controlFraction: CGFloat = 0.55
    #endif
    static let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? (subviews[0].sizeThatFits(.unspecified).width + Self.spacing + subviews[1].sizeThatFits(.unspecified).width)
        let (labelSize, controlSize) = sizes(width: width, subviews)
        #if os(iOS)
        // The control keeps its size, however narrow the row.
        return CGSize(width: max(width, controlSize.width + Self.spacing), height: max(labelSize.height, controlSize.height))
        #endif
        return CGSize(width: width, height: max(labelSize.height, controlSize.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let (labelSize, controlSize) = sizes(width: bounds.width, subviews)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(labelSize))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(controlSize))
    }

    private func sizes(width: CGFloat, _ subviews: Subviews) -> (CGSize, CGSize) {
        let control = subviews[1].sizeThatFits(ProposedViewSize(width: (width * Self.controlFraction).rounded(), height: nil))
        let label = subviews[0].sizeThatFits(ProposedViewSize(width: max(0, width - control.width - Self.spacing), height: nil))
        return (label, control)
    }
}

/// A `TextEditor`'s `AttributedTextSelection` binding as UTF-16 offsets of its text (the type needs macOS 15).
struct AnyStyledSelection {
    let utf16Range: (AttributedString) -> Range<Int>
    let set: (Range<Int>, AttributedString) -> Void
}

public struct TextEditor: View {
    let text: Binding<String>
    var selection: Binding<TextSelection?>?
    var styledText: Binding<AttributedString>?
    var styledSelection: AnyStyledSelection?
    public init(text: Binding<String>) { self.text = text }
    /// A text editor whose selection (and caret) the binding follows and sets.
    public init(text: Binding<String>, selection: Binding<TextSelection?>) {
        self.text = text
        self.selection = selection
    }
    /// A text editor of an attributed string: its runs' foreground colors are drawn (other attributes aren't). An
    /// edit keeps the attributes of the text around it; inserted text has none.
    public init(text: Binding<AttributedString>) {
        styledText = text
        self.text = Binding(
            get: { String(text.wrappedValue.characters) },
            set: { text.wrappedValue = TextEditor.replacingCharacters(of: text.wrappedValue, with: $0) })
    }
    /// A text editor of an attributed string whose selection (and caret) the binding follows and sets.
    @available(macOS 15.0, iOS 18.0, *)
    public init(text: Binding<AttributedString>, selection: Binding<AttributedTextSelection>) {
        self.init(text: text)
        styledSelection = AnyStyledSelection(
            utf16Range: { selection.wrappedValue.utf16Range(in: $0) },
            set: { range, text in
                guard selection.wrappedValue.utf16Range(in: text) != range else { return }
                selection.wrappedValue = AttributedTextSelection(utf16: range, in: text)
            })
    }
    public var body: some View {
        _TextInput(text: text, prompt: "", kind: .editor, selection: selection, styledText: styledText, styledSelection: styledSelection)
    }

    /// `old` with its characters replaced by `new`'s: the unchanged start and end keep their attributes.
    static func replacingCharacters(of old: AttributedString, with new: String) -> AttributedString {
        let oldCharacters = old.characters
        var prefix = 0
        var oldIndex = oldCharacters.startIndex, newIndex = new.startIndex
        while oldIndex < oldCharacters.endIndex, newIndex < new.endIndex, oldCharacters[oldIndex] == new[newIndex] {
            oldCharacters.formIndex(after: &oldIndex)
            new.formIndex(after: &newIndex)
            prefix += 1
        }
        var oldEnd = oldCharacters.endIndex, newEnd = new.endIndex
        while oldEnd > oldIndex, newEnd > newIndex {
            let o = oldCharacters.index(before: oldEnd), n = new.index(before: newEnd)
            guard oldCharacters[o] == new[n] else { break }
            oldEnd = o
            newEnd = n
        }
        var result = old
        result.replaceSubrange(oldIndex..<oldEnd, with: AttributedString(String(new[newIndex..<newEnd])))
        return result
    }
}

// MARK: - Slider

public struct Slider<Label: View>: View {
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double?
    let label: Label?
    let minimumLabel: AnyView?
    let maximumLabel: AnyView?
    var onEditingChanged: (Bool) -> Void = { _ in }
    @Environment(\.labelsHidden) private var labelsHidden

    @Environment(\.isInForm) private var isInForm

    public var body: some View {
        #if os(iOS)
        // The label is for the screen reader.
        HStack(spacing: 8) {
            if let minimumLabel { minimumLabel }
            _SliderControl(value: value, range: range, step: step, onEditingChanged: onEditingChanged)._named(after: label)
            if let maximumLabel { maximumLabel }
        }
        #else
        labeledBody
        #endif
    }

    @ViewBuilder private var labeledBody: some View {
        if isInForm, let label, !labelsHidden {
            _FormLabeledRow { label } control: {
                HStack(spacing: 6) {
                    if let minimumLabel { minimumLabel }
                    _SliderControl(value: value, range: range, step: step, onEditingChanged: onEditingChanged)._named(after: label)
                    if let maximumLabel { maximumLabel }
                }
            }
        } else {
            HStack(spacing: 6) {
                if let label, !labelsHidden { label }
                if let minimumLabel { minimumLabel }
                _SliderControl(value: value, range: range, step: step, onEditingChanged: onEditingChanged)._named(after: label)
                if let maximumLabel { maximumLabel }
            }
        }
    }
}

extension Slider {
    public init<V: BinaryFloatingPoint>(value: Binding<V>, in bounds: ClosedRange<V> = 0...1, step: V.Stride? = nil, @ViewBuilder label: () -> Label, onEditingChanged: @escaping (Bool) -> Void = { _ in }) where V.Stride: BinaryFloatingPoint {
        self.onEditingChanged = onEditingChanged
        self.value = Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = V($0) })
        self.range = Double(bounds.lowerBound)...Double(bounds.upperBound)
        self.step = step.map { Double($0) }
        self.label = label()
        self.minimumLabel = nil
        self.maximumLabel = nil
    }

    public init<V: BinaryFloatingPoint, Min: View, Max: View>(value: Binding<V>, in bounds: ClosedRange<V> = 0...1, step: V.Stride? = nil, @ViewBuilder label: () -> Label, @ViewBuilder minimumValueLabel: () -> Min, @ViewBuilder maximumValueLabel: () -> Max, onEditingChanged: @escaping (Bool) -> Void = { _ in }) where V.Stride: BinaryFloatingPoint {
        self.onEditingChanged = onEditingChanged
        self.value = Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = V($0) })
        self.range = Double(bounds.lowerBound)...Double(bounds.upperBound)
        self.step = step.map { Double($0) }
        self.label = label()
        self.minimumLabel = AnyView(minimumValueLabel())
        self.maximumLabel = AnyView(maximumValueLabel())
    }
}

extension Slider where Label == EmptyView {
    public init<V: BinaryFloatingPoint>(value: Binding<V>, in bounds: ClosedRange<V> = 0...1, step: V.Stride? = nil, onEditingChanged: @escaping (Bool) -> Void = { _ in }) where V.Stride: BinaryFloatingPoint {
        self.onEditingChanged = onEditingChanged
        self.value = Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = V($0) })
        self.range = Double(bounds.lowerBound)...Double(bounds.upperBound)
        self.step = step.map { Double($0) }
        self.label = nil
        self.minimumLabel = nil
        self.maximumLabel = nil
    }
}

struct _SliderControl: View {
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double?
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: Never { primitiveBody(Self.self) }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "Slider")
        let environment = inputs.environment
        let content = makeObservedAttribute(inputs.subgraph, of: RenderContent.self, isEqual: { $0 == $1 }) {
            let slider = view.attribute.value
            var resolved = ResolvedSlider(value: slider.value.wrappedValue, range: slider.range, isEnabled: environment.value.isEnabled)
            resolved.controlSize = environment.value.controlSize
            resolved.showsThumb = environment.value._sliderThumbVisibility != .hidden
            return .slider(resolved)
        }
        let viewAttribute = view.attribute
        var actions = RenderActions()
        actions.setDouble = { [weak viewAttribute] newValue in
            guard let viewAttribute else { return }
            AnyAttribute.withoutDependencies {
                let slider = viewAttribute.value
                var value = newValue
                if let step = slider.step, step > 0 {
                    value = (((value - slider.range.lowerBound) / step).rounded() * step) + slider.range.lowerBound
                }
                slider.value.wrappedValue = min(max(value, slider.range.lowerBound), slider.range.upperBound)
            }
        }
        actions.editingChanged = { [weak viewAttribute] editing in
            guard let viewAttribute else { return }
            AnyAttribute.withoutDependencies { viewAttribute.value.onEditingChanged(editing) }
        }
        inputs.makePlatformNode(content: content, actions: actions)
        let services = inputs.services
        let tracer = inputs.tracer
        let path = inputs.path
        return _ViewOutputs(layout: inputs.makeLayoutAttribute {
            var metrics = services.controlMetrics(.slider)
            // SwiftUI's slider heights — classic: regular 20, small 16, mini 12, 19 in grouped
            // form rows; modern: regular 16, small 14, mini 12.
            #if !os(iOS)
            let modern = environment.value._controlDesign == .modern
            switch environment.value.controlSize {
            case .small: metrics.minSize.height = modern ? 14 : 16
            case .mini: metrics.minSize.height = 12
            default: metrics.minSize.height = modern ? 16 : environment.value.isInForm ? 19 : 20
            }
            #endif
            return ControlLayoutComputer(metrics: metrics, path: path, tracer: tracer)
        })
    }
}

struct SliderThumbVisibilityKey: EnvironmentKey { static let defaultValue = Visibility.automatic }

extension EnvironmentValues {
    var _sliderThumbVisibility: Visibility {
        get { self[SliderThumbVisibilityKey.self] }
        set { self[SliderThumbVisibilityKey.self] = newValue }
    }
}

extension View {
    /// Whether sliders show their thumb (a hidden thumb leaves a progress-like track).
    public func sliderThumbVisibility(_ visibility: Visibility) -> some View {
        environment(\._sliderThumbVisibility, visibility)
    }
}

extension String {
    /// The lines `range` (UTF-16 offsets) is on, without the last one's end.
    fileprivate func utf16Lines(_ range: Range<Int>) -> Range<Int> {
        let units = utf16
        var lower = units.index(units.startIndex, offsetBy: range.lowerBound), start = range.lowerBound
        while start > 0 {
            let before = units.index(before: lower)
            if units[before] == 0x0A { break }
            lower = before
            start -= 1
        }
        var upper = units.index(lower, offsetBy: max(range.upperBound - 1 - start, 0)), end = max(range.upperBound - 1, start)
        while upper < units.endIndex, units[upper] != 0x0A {
            upper = units.index(after: upper)
            end += 1
        }
        return start..<end
    }
}

// MARK: - Editing callbacks

/// What the fields' older initialisers report.
struct _FieldEvents {
    var editingChanged: (Bool) -> Void = { _ in }
    let commit: () -> Void

    @MainActor func modifier(_ isEditing: FocusState<Bool>.Binding) -> some ViewModifier { _FieldEventsModifier(events: self, isEditing: isEditing) }
}

private struct _FieldEventsModifier: ViewModifier {
    let events: _FieldEvents
    let isEditing: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        content.focused(isEditing)
            .onChange(of: isEditing.wrappedValue) { _, isEditing in events.editingChanged(isEditing) }
            .onSubmit { events.commit() }
    }
}

extension TextField where Label == Text {
    public init(_ titleKey: LocalizedStringKey, text: Binding<String>, onEditingChanged: @escaping (Bool) -> Void = { _ in }, onCommit: @escaping () -> Void) {
        self.init(titleKey, text: text)
        events = _FieldEvents(editingChanged: onEditingChanged, commit: onCommit)
    }

    public init(_ titleKey: LocalizedStringKey, text: Binding<String>, onEditingChanged: @escaping (Bool) -> Void) {
        self.init(titleKey, text: text, onEditingChanged: onEditingChanged, onCommit: {})
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, text: Binding<String>, onEditingChanged: @escaping (Bool) -> Void = { _ in }, onCommit: @escaping () -> Void) {
        self.init(title, text: text)
        events = _FieldEvents(editingChanged: onEditingChanged, commit: onCommit)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, text: Binding<String>, onEditingChanged: @escaping (Bool) -> Void) {
        self.init(title, text: text, onEditingChanged: onEditingChanged, onCommit: {})
    }
}

extension SecureField where Label == Text {
    public init(_ titleKey: LocalizedStringKey, text: Binding<String>, onCommit: @escaping () -> Void) {
        self.init(titleKey, text: text)
        events = _FieldEvents(commit: onCommit)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, text: Binding<String>, onCommit: @escaping () -> Void) {
        self.init(title, text: text)
        events = _FieldEvents(commit: onCommit)
    }
}
