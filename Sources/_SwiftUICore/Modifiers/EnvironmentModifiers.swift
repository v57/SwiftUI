import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Observation

@MainActor
private final class EnvironmentWriteCache<Value> {
    var parentHead: EnvironmentValues.Node?
    var value: Value?
    var result: EnvironmentValues?
}

/// Builds `parent + write(value)`, returning the previous result (same identity) when neither the
/// parent environment nor the written value changed — so descendants see no change at all.
@MainActor
func makeWritingEnvironment<Value>(
    parent: Attribute<EnvironmentValues>,
    subgraph: Subgraph,
    value: @escaping @MainActor () -> Value,
    isWritten: @escaping @MainActor (EnvironmentValues, Value) -> Bool,
    write: @escaping (inout EnvironmentValues, Value) -> Void
) -> Attribute<EnvironmentValues> {
    let cache = EnvironmentWriteCache<Value>()
    return Attribute<EnvironmentValues>(subgraph) {
        let base = parent.value
        let newValue = value()
        if let result = cache.result, cache.parentHead === base.head, let old = cache.value, GraphComparison.isIdentical(old, newValue) {
            return result
        }
        var environment = base
        // A value that is there already isn't written: a view given the font around it has none of its own, and takes
        // the one of the place it is put in.
        if !isWritten(base, newValue) { write(&environment, newValue) }
        cache.parentHead = base.head
        cache.value = newValue
        cache.result = environment
        return environment
    }
}

/// A key path with the value to write there (compared field by field for cut-off).
struct _KeyedValue<Value> {
    let keyPath: WritableKeyPath<EnvironmentValues, Value>
    let value: Value

    @MainActor static func isWritten(in environment: EnvironmentValues, _ entry: Self) -> Bool {
        GraphComparison.isIdentical(environment[keyPath: entry.keyPath], entry.value)
    }
}

// The conformances are in an extension, so the type isn't main-actor isolated: `environment(_:_:)` is nonisolated.
public struct _EnvironmentKeyWritingModifier<Value> {
    public var keyPath: WritableKeyPath<EnvironmentValues, Value>
    public var value: Value

    public init(keyPath: WritableKeyPath<EnvironmentValues, Value>, value: Value) {
        self.keyPath = keyPath
        self.value = value
    }
}

extension _EnvironmentKeyWritingModifier: ViewModifier, EnvironmentModifier {
    public typealias Body = Never

    // The modifier is only read in rules: its value may depend on layout (e.g. a font sized
    // from a GeometryReader proxy), which doesn't exist while the graph is being built.
    static func makeEnvironment(modifier: _GraphValue<Self>, environment: Attribute<EnvironmentValues>, subgraph: Subgraph) -> Attribute<EnvironmentValues> {
        makeWritingEnvironment(parent: environment, subgraph: subgraph, value: { _KeyedValue(keyPath: modifier.value.keyPath, value: modifier.value.value) }, isWritten: _KeyedValue.isWritten(in:_:)) { environment, entry in
            environment[keyPath: entry.keyPath] = entry.value
        }
    }
}

public struct _EnvironmentTransformModifier<Value>: ViewModifier, EnvironmentModifier {
    let keyPath: WritableKeyPath<EnvironmentValues, Value>
    let transform: (inout Value) -> Void
    public typealias Body = Never

    static func makeEnvironment(modifier: _GraphValue<Self>, environment: Attribute<EnvironmentValues>, subgraph: Subgraph) -> Attribute<EnvironmentValues> {
        makeWritingEnvironment(parent: environment, subgraph: subgraph, value: {
            let current = modifier.value
            var value = environment.value[keyPath: current.keyPath]
            current.transform(&value)
            return _KeyedValue(keyPath: current.keyPath, value: value)
        }, isWritten: _KeyedValue.isWritten(in:_:)) { environment, entry in
            environment[keyPath: entry.keyPath] = entry.value
        }
    }
}

struct _EnvironmentObjectModifier<Object: AnyObject>: ViewModifier, EnvironmentModifier {
    let object: Object?
    typealias Body = Never

    static func makeEnvironment(modifier: _GraphValue<Self>, environment: Attribute<EnvironmentValues>, subgraph: Subgraph) -> Attribute<EnvironmentValues> {
        makeWritingEnvironment(parent: environment, subgraph: subgraph, value: { modifier.value.object }, isWritten: { $0[object: Object.self] === $1 }) { environment, object in
            environment[object: Object.self] = object
        }
    }
}

/// What `fontWeight(_:)`, `bold()`, `italic()` and the like ask for. Beside the environment's font, not in it: they hold
/// whatever font a view closer to the text sets.
struct _FontOverrides: Equatable, Sendable {
    var weight: Font.Weight?
    var isItalic = false
    var design: Font.Design?
    var width: Font.Width?
    var monospacedDigits = false

    func applied(to font: Font) -> Font {
        var font = font
        if let weight { font = font.weight(weight) }
        if isItalic { font = font.italic() }
        if let design { font.design = design }
        if let width { font = font.width(width) }
        if monospacedDigits { font = font.monospacedDigit() }
        return font
    }

    /// The font of text that names none.
    func font(_ inherited: Font?) -> Font {
        // A weight on the default font makes it an explicit `.body`, with that style's leading.
        applied(to: inherited ?? (weight != nil || isItalic || width != nil || monospacedDigits ? .body : .defaultFont))
    }
}

private struct FontOverridesKey: EnvironmentKey { static let defaultValue = _FontOverrides() }

extension EnvironmentValues {
    var _fontOverrides: _FontOverrides {
        get { self[FontOverridesKey.self] }
        set { self[FontOverridesKey.self] = newValue }
    }
}

extension View {
    // Nonisolated as Apple's: views are built from nonisolated code too (a value type's helper).
    public nonisolated func environment<V>(_ keyPath: WritableKeyPath<EnvironmentValues, V>, _ value: V) -> some View {
        modifier(_EnvironmentKeyWritingModifier(keyPath: keyPath, value: value))
    }

    public func transformEnvironment<V>(_ keyPath: WritableKeyPath<EnvironmentValues, V>, transform: @escaping (inout V) -> Void) -> some View {
        modifier(_EnvironmentTransformModifier(keyPath: keyPath, transform: transform))
    }

    /// Injects an `@Observable` object, read with `@Environment(Model.self)`.
    public func environment<T: AnyObject & Observable>(_ object: T?) -> some View {
        modifier(_EnvironmentObjectModifier(object: object))
    }

    /// Injects an `ObservableObject`, read with `@EnvironmentObject`.
    public func environmentObject<T: ObservableObject>(_ object: T) -> some View {
        modifier(_EnvironmentObjectModifier(object: object))
    }

    public func font(_ font: Font?) -> some View {
        environment(\.font, font)
    }

    public func fontWeight(_ weight: Font.Weight?) -> some View {
        transformEnvironment(\._fontOverrides) { $0.weight = weight }
    }

    public func bold(_ isActive: Bool = true) -> some View {
        transformEnvironment(\._fontOverrides) { $0.weight = isActive ? .bold : nil }
    }

    public func italic(_ isActive: Bool = true) -> some View {
        transformEnvironment(\._fontOverrides) { $0.isItalic = isActive }
    }

    public func foregroundStyle<S: ShapeStyle>(_ style: S) -> some View {
        transformEnvironment(\.foregroundStyle) { current in current = _InheritedForegroundStyle.storing(style, over: current) }
    }

    public func foregroundStyle<S1: ShapeStyle, S2: ShapeStyle>(_ primary: S1, _ secondary: S2) -> some View {
        transformEnvironment(\.foregroundStyle) { $0 = AnyShapeStyle(_ForegroundLevels([AnyShapeStyle(primary), AnyShapeStyle(secondary)], over: $0)) }
    }

    public func foregroundStyle<S1: ShapeStyle, S2: ShapeStyle, S3: ShapeStyle>(_ primary: S1, _ secondary: S2, _ tertiary: S3) -> some View {
        transformEnvironment(\.foregroundStyle) {
            $0 = AnyShapeStyle(_ForegroundLevels([AnyShapeStyle(primary), AnyShapeStyle(secondary), AnyShapeStyle(tertiary)], over: $0))
        }
    }

    public func foregroundColor(_ color: Color?) -> some View {
        environment(\.foregroundStyle, color.map { AnyShapeStyle($0) })
    }

    public func tint(_ tint: Color?) -> some View {
        environment(\.tint, tint)
    }

    /// Any style as the tint, by the color it has here (a gradient's average).
    public func tint<S: ShapeStyle>(_ tint: S?) -> some View {
        transformEnvironment(\.self) { environment in
            environment.tint = tint.map { $0 as? Color ?? Color($0._resolvePaint(in: environment).color) }
        }
    }

    public func lineLimit(_ number: Int?) -> some View {
        environment(\.lineLimit, number)
    }

    public func lineLimit(_ limit: ClosedRange<Int>) -> some View {
        environment(\.lineLimit, limit.upperBound).environment(\.minimumLineLimit, limit.lowerBound)
    }

    public func lineLimit(_ limit: PartialRangeFrom<Int>) -> some View {
        environment(\.lineLimit, nil).environment(\.minimumLineLimit, limit.lowerBound)
    }

    public func lineLimit(_ limit: PartialRangeThrough<Int>) -> some View {
        environment(\.lineLimit, limit.upperBound).environment(\.minimumLineLimit, nil)
    }

    public func lineLimit(_ limit: Int, reservesSpace: Bool) -> some View {
        environment(\.lineLimit, limit).environment(\.minimumLineLimit, reservesSpace ? limit : nil)
    }

    public func multilineTextAlignment(_ alignment: TextAlignment) -> some View {
        environment(\.multilineTextAlignment, alignment)
    }

    public func disabled(_ disabled: Bool) -> some View {
        transformEnvironment(\.isEnabled) { enabled in enabled = enabled && !disabled }
    }

    /// The scheme of the window this view is in, as Apple's: the host applies it to the whole window (title bar,
    /// controls) where it can (`WindowConfiguration.preferredColorScheme`); the views inside take it at once.
    public func preferredColorScheme(_ colorScheme: ColorScheme?) -> some View {
        transformEnvironment(\.colorScheme) { scheme in if let colorScheme { scheme = colorScheme } }
            ._windowConfiguration { if let colorScheme { $0.preferredColorScheme = colorScheme } }
    }
}

public enum TruncationMode: Hashable, Sendable { case head, tail, middle }

extension Text {
    public typealias TruncationMode = _SwiftUICore.TruncationMode
}

struct TruncationModeKey: EnvironmentKey { static let defaultValue = TruncationMode.tail }
struct MinimumScaleFactorKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
struct LineSpacingKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
struct AllowsTighteningKey: EnvironmentKey { static let defaultValue = false }
struct TextCaseKey: EnvironmentKey { static let defaultValue: Text.Case? = nil }
struct TextTrackingKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
struct TextBaselineOffsetKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }

extension EnvironmentValues {
    public var truncationMode: TruncationMode {
        get { self[TruncationModeKey.self] }
        set { self[TruncationModeKey.self] = newValue }
    }
    public var minimumScaleFactor: CGFloat {
        get { self[MinimumScaleFactorKey.self] }
        set { self[MinimumScaleFactorKey.self] = newValue }
    }
    public var lineSpacing: CGFloat {
        get { self[LineSpacingKey.self] }
        set { self[LineSpacingKey.self] = newValue }
    }
    public var allowsTightening: Bool {
        get { self[AllowsTighteningKey.self] }
        set { self[AllowsTighteningKey.self] = newValue }
    }
    public var textCase: Text.Case? {
        get { self[TextCaseKey.self] }
        set { self[TextCaseKey.self] = newValue }
    }
    var _textTracking: CGFloat? {
        get { self[TextTrackingKey.self] }
        set { self[TextTrackingKey.self] = newValue }
    }
    var _textBaselineOffset: CGFloat? {
        get { self[TextBaselineOffsetKey.self] }
        set { self[TextBaselineOffsetKey.self] = newValue }
    }
}

extension View {
    public func truncationMode(_ mode: TruncationMode) -> some View { environment(\.truncationMode, mode) }
    public func minimumScaleFactor(_ factor: CGFloat) -> some View { environment(\.minimumScaleFactor, factor) }
    public func lineSpacing(_ spacing: CGFloat) -> some View { environment(\.lineSpacing, spacing) }
    public func kerning(_ kerning: CGFloat) -> some View { environment(\._textTracking, kerning) }
    public func tracking(_ tracking: CGFloat) -> some View { environment(\._textTracking, tracking) }
    public func baselineOffset(_ offset: CGFloat) -> some View { environment(\._textBaselineOffset, offset) }
    public func textCase(_ textCase: Text.Case?) -> some View { environment(\.textCase, textCase) }
    public func textSelection<S: TextSelectability>(_ selectability: S) -> some View {
        environment(\.isTextSelectable, S.allowsSelection)
    }
    public func symbolRenderingMode(_ mode: SymbolRenderingMode?) -> some View { environment(\.symbolRenderingMode, mode) }
    public func symbolVariant(_ variant: SymbolVariants) -> some View { environment(\.symbolVariants, variant) }
    /// Android: hides the system's bars, which come back for a moment with a swipe from the edge.
    public func statusBarHidden(_ hidden: Bool = true) -> some View { _windowConfiguration { $0.isStatusBarHidden = hidden } }
    public func persistentSystemOverlays(_ visibility: Visibility) -> some View {
        _windowConfiguration { if visibility != .automatic { $0.areSystemOverlaysHidden = visibility == .hidden } }
    }
}

public enum SymbolRenderingMode: Hashable, Sendable { case monochrome, multicolor, hierarchical, palette }

struct SymbolRenderingModeKey: EnvironmentKey { static let defaultValue: SymbolRenderingMode? = nil }

extension EnvironmentValues {
    public var symbolRenderingMode: SymbolRenderingMode? {
        get { self[SymbolRenderingModeKey.self] }
        set { self[SymbolRenderingModeKey.self] = newValue }
    }
}
struct SymbolVariantsKey: EnvironmentKey { static let defaultValue = SymbolVariants.none }

extension EnvironmentValues {
    public var symbolVariants: SymbolVariants {
        get { self[SymbolVariantsKey.self] }
        set { self[SymbolVariantsKey.self] = newValue }
    }
}

public struct SymbolVariants: Hashable, Sendable {
    let names: [String]
    public static let none = SymbolVariants(names: [])
    public static let fill = SymbolVariants(names: ["fill"])
    public static let circle = SymbolVariants(names: ["circle"])
    public static let square = SymbolVariants(names: ["square"])
    public static let rectangle = SymbolVariants(names: ["rectangle"])
    public static let slash = SymbolVariants(names: ["slash"])
    public var fill: SymbolVariants { SymbolVariants(names: names + ["fill"]) }
    public var circle: SymbolVariants { SymbolVariants(names: names + ["circle"]) }
    public var square: SymbolVariants { SymbolVariants(names: names + ["square"]) }
    public var rectangle: SymbolVariants { SymbolVariants(names: names + ["rectangle"]) }
    public var slash: SymbolVariants { SymbolVariants(names: names + ["slash"]) }
    public func contains(_ other: SymbolVariants) -> Bool { other.names.allSatisfy(names.contains) }
}
public struct SafeAreaRegions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let container = SafeAreaRegions(rawValue: 1)
    public static let keyboard = SafeAreaRegions(rawValue: 2)
    public static let all: SafeAreaRegions = [.container, .keyboard]
}

public protocol TextSelectability { static var allowsSelection: Bool { get } }
public struct EnabledTextSelectability: TextSelectability { public static var allowsSelection: Bool { true } }
public struct DisabledTextSelectability: TextSelectability { public static var allowsSelection: Bool { false } }
extension TextSelectability where Self == EnabledTextSelectability { public static var enabled: EnabledTextSelectability { .init() } }
extension TextSelectability where Self == DisabledTextSelectability { public static var disabled: DisabledTextSelectability { .init() } }

struct TextSelectableKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// `.textSelection(.enabled)`: text can be selected and copied.
    public var isTextSelectable: Bool {
        get { self[TextSelectableKey.self] }
        set { self[TextSelectableKey.self] = newValue }
    }
}

// MARK: - Appearance environment

/// Sidebar icon size (System Settings › Appearance).
public enum SidebarRowSize: Hashable, Sendable, CaseIterable { case small, medium, large }
public enum BackgroundProminence: Hashable, Sendable { case standard, increased }

struct SidebarRowSizeKey: EnvironmentKey { static let defaultValue = SidebarRowSize.medium }
struct BackgroundProminenceKey: EnvironmentKey { static let defaultValue = BackgroundProminence.standard }
struct AppearsActiveKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    public var sidebarRowSize: SidebarRowSize {
        get { self[SidebarRowSizeKey.self] }
        set { self[SidebarRowSizeKey.self] = newValue }
    }
    public var backgroundProminence: BackgroundProminence {
        get { self[BackgroundProminenceKey.self] }
        set { self[BackgroundProminenceKey.self] = newValue }
    }
    /// Whether the window is key (backends update it).
    public var appearsActive: Bool {
        get { self[AppearsActiveKey.self] }
        set { self[AppearsActiveKey.self] = newValue }
    }
}

extension View {
    /// Deprecated form of `.environment(\.colorScheme, ...)`.
    public func colorScheme(_ colorScheme: ColorScheme) -> some View {
        environment(\.colorScheme, colorScheme)
    }
}

/// Whether controls draw active (key window) or inactive.
public enum ControlActiveState: Hashable, Sendable { case key, active, inactive }

extension EnvironmentValues {
    public var controlActiveState: ControlActiveState {
        get { appearsActive ? .key : .inactive }
        set { appearsActive = newValue != .inactive }
    }
}
