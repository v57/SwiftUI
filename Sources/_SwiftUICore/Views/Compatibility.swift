import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// API Apple has replaced and that apps and libraries written for earlier systems still use. Each is a line over what
// replaced it, so there is one behaviour.

extension View {
    // MARK: Changes

    /// The new value only. Two parameters are the current form.
    @_disfavoredOverload
    public func onChange<V: Equatable>(of value: V, perform action: @escaping @MainActor (_ newValue: V) -> Void) -> some View {
        onChange(of: value) { _, new in action(new) }
    }

    // MARK: Color and shape

    public func accentColor(_ color: Color?) -> some View { tint(color) }

    // MARK: Navigation

    public func navigationBarTitle(_ title: Text) -> some View { navigationTitle(title) }
    public func navigationBarTitle(_ key: LocalizedStringKey) -> some View { navigationTitle(key) }
    @_disfavoredOverload public func navigationBarTitle<S: StringProtocol>(_ title: S) -> some View { navigationTitle(title) }
    public func navigationBarTitle(_ title: Text, displayMode: NavigationBarItem.TitleDisplayMode) -> some View {
        navigationTitle(title).navigationBarTitleDisplayMode(displayMode)
    }
    public func navigationBarTitle(_ key: LocalizedStringKey, displayMode: NavigationBarItem.TitleDisplayMode) -> some View {
        navigationTitle(key).navigationBarTitleDisplayMode(displayMode)
    }
    @_disfavoredOverload public func navigationBarTitle<S: StringProtocol>(_ title: S, displayMode: NavigationBarItem.TitleDisplayMode) -> some View {
        navigationTitle(title).navigationBarTitleDisplayMode(displayMode)
    }
    public func navigationBarHidden(_ hidden: Bool) -> some View { toolbar(hidden ? .hidden : .automatic, for: .navigationBar) }
    public func navigationBarItems<L: View, T: View>(leading: L, trailing: T) -> some View {
        toolbar {
            ToolbarItem(placement: .topBarLeading) { leading }
            ToolbarItem(placement: .topBarTrailing) { trailing }
        }
    }
    public func navigationBarItems<L: View>(leading: L) -> some View { toolbar { ToolbarItem(placement: .topBarLeading) { leading } } }
    public func navigationBarItems<T: View>(trailing: T) -> some View { toolbar { ToolbarItem(placement: .topBarTrailing) { trailing } } }
    public func navigationViewStyle<S: NavigationViewStyle>(_ style: S) -> some View { environment(\._navigationViewIsStack, style._isStack) }
    public func statusBar(hidden: Bool) -> some View { statusBarHidden(hidden) }

    // MARK: Text input

    public func disableAutocorrection(_ disable: Bool?) -> some View { autocorrectionDisabled(disable ?? false) }

    // MARK: Accessibility

    public func accessibility(label: Text) -> some View { accessibilityLabel(label) }
    public func accessibility(value: Text) -> some View { accessibilityValue(value) }
    public func accessibility(hint: Text) -> some View { accessibilityHint(hint) }
    public func accessibility(hidden: Bool) -> some View { accessibilityHidden(hidden) }
    public func accessibility(identifier: String) -> some View { accessibilityIdentifier(identifier) }
    public func accessibility(inputLabels: [Text]) -> some View { accessibilityInputLabels(inputLabels) }
    public func accessibility(addTraits traits: AccessibilityTraits) -> some View { accessibilityAddTraits(traits) }
    public func accessibility(removeTraits traits: AccessibilityTraits) -> some View { accessibilityRemoveTraits(traits) }
    public func accessibility(sortPriority: Double) -> some View { accessibilitySortPriority(sortPriority) }
    public func accessibility(activationPoint: UnitPoint) -> some View { accessibilityActivationPoint(activationPoint) }
    public func accessibility(activationPoint: CGPoint) -> some View { accessibilityActivationPoint(activationPoint) }
}

// MARK: - NavigationView

/// How a `NavigationView` shows its views: one over the other, or in columns.
@MainActor @preconcurrency
public protocol NavigationViewStyle {
    var _isStack: Bool? { get }
}

public struct DefaultNavigationViewStyle: NavigationViewStyle { public init() {}; public var _isStack: Bool? { nil } }
public struct StackNavigationViewStyle: NavigationViewStyle { public init() {}; public var _isStack: Bool? { true } }
public struct ColumnNavigationViewStyle: NavigationViewStyle { public init() {}; public var _isStack: Bool? { false } }
public struct DoubleColumnNavigationViewStyle: NavigationViewStyle { public init() {}; public var _isStack: Bool? { false } }

extension NavigationViewStyle where Self == DefaultNavigationViewStyle { public static var automatic: DefaultNavigationViewStyle { .init() } }
extension NavigationViewStyle where Self == StackNavigationViewStyle { public static var stack: StackNavigationViewStyle { .init() } }
extension NavigationViewStyle where Self == ColumnNavigationViewStyle { public static var columns: ColumnNavigationViewStyle { .init() } }

private struct BackgroundMaterialKey: EnvironmentKey { static let defaultValue: Material? = nil }
private struct AccessibilityEnabledKey: EnvironmentKey { static let defaultValue = false }
private struct NavigationViewIsStackKey: EnvironmentKey { static let defaultValue: Bool? = nil }

extension EnvironmentValues {
    var _navigationViewIsStack: Bool? {
        get { self[NavigationViewIsStackKey.self] }
        set { self[NavigationViewIsStackKey.self] = newValue }
    }
}

/// `NavigationStack`'s and `NavigationSplitView`'s forerunner: the first view leads, the second fills the space beside it
/// until a link replaces it, where there is room for two.
public struct NavigationView<Content: View>: View {
    let content: Content
    @Environment(\._navigationViewIsStack) private var isStack
    @Environment(\.horizontalSizeClass) private var width

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        let hasColumns = isStack.map { !$0 } ?? true
        Group(subviews: content) { views in
            if hasColumns, width != .compact {
                NavigationSplitView { ForEach(views.prefix(1)) { $0 } } detail: {
                    NavigationStack { ForEach(views.dropFirst().prefix(1)) { $0 } }
                }
            } else {
                NavigationStack { ForEach(views.prefix(1)) { $0 } }
            }
        }
    }
}

extension NavigationLink {
    /// Whether a split view shows the destination in its detail: where it goes is the split view's to say here.
    public func isDetailLink(_ isDetailLink: Bool) -> some View { self }
}

// MARK: - Presentation

/// Whether a view is presented, and a way to end it (`dismiss` and `isPresented` are the current form).
public struct PresentationMode {
    public private(set) var isPresented: Bool
    public mutating func dismiss() { isPresented = false }
    init(isPresented: Bool) { self.isPresented = isPresented }
}

extension EnvironmentValues {
    public var presentationMode: Binding<PresentationMode> {
        let dismiss = dismiss, isPresented = isPresented
        return Binding(
            get: { PresentationMode(isPresented: isPresented) },
            set: { mode in if isPresented, !mode.isPresented { dismiss() } })
    }

    /// A screen reader or another assistive technology is in use.
    public var accessibilityEnabled: Bool {
        get { self[AccessibilityEnabledKey.self] }
        set { self[AccessibilityEnabledKey.self] = newValue }
    }

    /// The material the view is on, told by the app: ours draw the same words on each.
    public var backgroundMaterial: Material? {
        get { self[BackgroundMaterialKey.self] }
        set { self[BackgroundMaterialKey.self] = newValue }
    }

    public var disableAutocorrection: Bool? {
        get { autocorrectionDisabled }
        set { autocorrectionDisabled = newValue ?? false }
    }

    public var sizeCategory: ContentSizeCategory {
        get { ContentSizeCategory(dynamicTypeSize) }
        set { dynamicTypeSize = newValue._size }
    }
}

// MARK: - Effects as modifiers

/// The modifiers behind `scaleEffect` and `rotationEffect`, for `ViewModifier.animation(_:)`.
public struct _ScaleEffect: ViewModifier {
    public var scale: CGSize
    public var anchor: UnitPoint
    public init(scale: CGSize, anchor: UnitPoint = .center) {
        self.scale = scale
        self.anchor = anchor
    }
    public func body(content: Content) -> some View { content.scaleEffect(scale, anchor: anchor) }
}

public struct _RotationEffect: ViewModifier {
    public var angle: Angle
    public var anchor: UnitPoint
    public init(angle: Angle, anchor: UnitPoint = .center) {
        self.angle = angle
        self.anchor = anchor
    }
    public func body(content: Content) -> some View { content.rotationEffect(angle, anchor: anchor) }
}

// MARK: - Text sizes

/// `DynamicTypeSize`'s forerunner.
public enum ContentSizeCategory: Hashable, CaseIterable, Sendable {
    case extraSmall, small, medium, large, extraLarge, extraExtraLarge, extraExtraExtraLarge
    case accessibilityMedium, accessibilityLarge, accessibilityExtraLarge, accessibilityExtraExtraLarge, accessibilityExtraExtraExtraLarge

    public init(_ size: DynamicTypeSize) { self = Self.allCases[DynamicTypeSize.allCases.firstIndex(of: size) ?? 3] }
    var _size: DynamicTypeSize { DynamicTypeSize.allCases[Self.allCases.firstIndex(of: self) ?? 3] }

    public var isAccessibilityCategory: Bool { self >= .accessibilityMedium }
    public static func < (a: Self, b: Self) -> Bool { a._size < b._size }
    public static func <= (a: Self, b: Self) -> Bool { a._size <= b._size }
    public static func > (a: Self, b: Self) -> Bool { a._size > b._size }
    public static func >= (a: Self, b: Self) -> Bool { a._size >= b._size }
}

extension DynamicTypeSize {
    public init?(_ category: ContentSizeCategory) { self = category._size }
}

// MARK: - Previews

/// Views for Xcode's canvas. The canvas shows Apple's SwiftUI only; the types are here so files with previews compile.
@MainActor @preconcurrency
public protocol PreviewProvider {
    associatedtype Previews: View
    @ViewBuilder static var previews: Previews { get }
    static var platform: PreviewPlatform? { get }
}

extension PreviewProvider { public static var platform: PreviewPlatform? { nil } }

public enum PreviewPlatform: Sendable { case iOS, macOS, tvOS, watchOS }

public struct PreviewDevice: RawRepresentable, ExpressibleByStringLiteral, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral: String) { rawValue = stringLiteral }
}

public enum PreviewLayout: Sendable {
    case device, sizeThatFits
    case fixed(width: CGFloat, height: CGFloat)
}

public struct InterfaceOrientation: Hashable, CaseIterable, Identifiable, Sendable {
    let name: String
    public var id: String { name }
    public static let portrait = InterfaceOrientation(name: "portrait")
    public static let portraitUpsideDown = InterfaceOrientation(name: "portraitUpsideDown")
    public static let landscapeLeft = InterfaceOrientation(name: "landscapeLeft")
    public static let landscapeRight = InterfaceOrientation(name: "landscapeRight")
    public static let allCases: [InterfaceOrientation] = [.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight]
}

extension View {
    public func previewDevice(_ device: PreviewDevice?) -> some View { self }
    public func previewLayout(_ layout: PreviewLayout) -> some View { self }
    public func previewDisplayName(_ name: String?) -> some View { self }
    public func previewInterfaceOrientation(_ orientation: InterfaceOrientation) -> some View { self }
}
