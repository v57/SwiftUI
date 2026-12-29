import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Modifiers that are platform hints or iOS/visionOS-oriented on macOS are accepted without effect;
// the ones with visible behavior on macOS (inspector, onOpenURL, backgroundStyle, ...) are
// implemented.

public enum SymbolVariableValueMode: Sendable { case color, draw }
public enum SymbolColorRenderingMode: Sendable { case flat, gradient }
public enum ContentMarginPlacement: Sendable { case automatic, scrollContent, scrollIndicators }
public enum HoverEffect: Sendable { case automatic, highlight, lift }
public enum BadgeProminence: Sendable { case standard, increased, decreased }
/// The shape of bordered buttons' bezels.
public struct ButtonBorderShape: Hashable, Sendable {
    public enum _Kind: Hashable, Sendable { case automatic, capsule, circle, roundedRectangle(CGFloat?) }
    public let _kind: _Kind
    public static let automatic = ButtonBorderShape(_kind: .automatic)
    public static let capsule = ButtonBorderShape(_kind: .capsule)
    public static let circle = ButtonBorderShape(_kind: .circle)
    public static let roundedRectangle = ButtonBorderShape(_kind: .roundedRectangle(nil))
    public static func roundedRectangle(radius: CGFloat) -> ButtonBorderShape { ButtonBorderShape(_kind: .roundedRectangle(radius)) }
}

/// How buttons size themselves (`.flexible` fills the proposed width).
public struct ButtonSizing: Hashable, Sendable {
    let value: Int
    public static let automatic = ButtonSizing(value: 0)
    public static let flexible = ButtonSizing(value: 1)
    public static let fitted = ButtonSizing(value: 2)
}

struct ButtonBorderShapeKey: EnvironmentKey { static let defaultValue = ButtonBorderShape.automatic }
struct ButtonSizingKey: EnvironmentKey { static let defaultValue = ButtonSizing.automatic }

extension EnvironmentValues {
    public var buttonBorderShape: ButtonBorderShape {
        get { self[ButtonBorderShapeKey.self] }
        set { self[ButtonBorderShapeKey.self] = newValue }
    }
    var _buttonSizing: ButtonSizing {
        get { self[ButtonSizingKey.self] }
        set { self[ButtonSizingKey.self] = newValue }
    }
}
public enum ButtonRepeatBehavior: Sendable { case automatic, enabled, disabled }
public enum SpringLoadingBehavior: Sendable { case automatic, enabled, disabled }
public enum TextScale: Sendable { case `default`, secondary }
public enum Prominence: Sendable { case standard, increased }
public enum ScrollEdgeEffectStyle: Sendable { case automatic, hard, soft }

/// How content that scrolls under a bar fades there (`scrollEdgeEffectStyle`, `scrollEdgeEffectHidden`); drawn by the
/// platforms that have it (iOS 26).
public struct ScrollEdgeEffects: Equatable, Sendable {
    public var hidden: Edge.Set = []
    public var soft: Edge.Set = []
    public var hard: Edge.Set = []
    public init() {}
}
public enum InspectorPlacement: Sendable { case automatic }

extension View {
    public func typesettingLanguage(_ language: Locale.Language, isEnabled: Bool = true) -> some View { self }
    public func toolbarTitleMenu<C: View>(@ViewBuilder content: () -> C) -> some View { self }
    public func labelsVisibility(_ visibility: Visibility) -> some View { environment(\.labelsHidden, visibility == .hidden) }
    public func allowsTightening(_ flag: Bool) -> some View { environment(\.allowsTightening, flag) }
    public func invalidatableContent(_ invalidatable: Bool = true) -> some View { self }
    /// Which external events (URLs, activities) this window prefers to handle (one window per app
    /// here: events go to the registered handlers).
    public func handlesExternalEvents(preferring: Set<String>, allowing: Set<String>) -> some View { self }

    /// Advertises an `NSUserActivity` (Handoff, Spotlight) while the view is shown and active;
    /// `update` fills it in and runs again when the view updates.
    public func userActivity(_ activityType: String, isActive: Bool = true, _ update: @escaping (NSUserActivity) -> Void) -> some View {
        modifier(_UserActivityModifier(activityType: activityType, isActive: isActive, update: update))
    }

    /// Handles a user activity of `activityType` continued from another device or Spotlight.
    public func onContinueUserActivity(_ activityType: String, perform action: @escaping (NSUserActivity) -> Void) -> some View {
        modifier(_ContinueActivityModifier(activityType: activityType, action: action))
    }
    public func hoverEffect(_ effect: HoverEffect = .automatic, isEnabled: Bool = true) -> some View { self }
    public func hoverEffectDisabled(_ disabled: Bool = true) -> some View { self }
    public func indexViewStyle<S>(_ style: S) -> some View { self }
    public func buttonBorderShape(_ shape: ButtonBorderShape) -> some View { environment(\.buttonBorderShape, shape) }
    public func buttonSizing(_ sizing: ButtonSizing) -> some View { environment(\._buttonSizing, sizing) }
    /// Held buttons repeat their action (`.enabled`).
    public func buttonRepeatBehavior(_ behavior: ButtonRepeatBehavior) -> some View {
        environment(\._buttonRepeats, behavior == .enabled)
    }
    public func springLoadingBehavior(_ behavior: SpringLoadingBehavior) -> some View { self }
    public func textScale(_ scale: TextScale, isEnabled: Bool = true) -> some View { self }
    /// Radio-group pickers lay their options out in a row.
    public func horizontalRadioGroupLayout() -> some View { environment(\._horizontalRadioGroup, true) }
    /// Scroll edge effects are the platform's (none on the AppKit backend).
    public func scrollEdgeEffectStyle(_ style: ScrollEdgeEffectStyle?, for edges: Edge.Set) -> some View {
        transformEnvironment(\.scrollConfiguration) {
            if style == .soft { $0.edgeEffects.soft.formUnion(edges) } else { $0.edgeEffects.soft.subtract(edges) }
            if style == .hard { $0.edgeEffects.hard.formUnion(edges) } else { $0.edgeEffects.hard.subtract(edges) }
        }
    }
    public func scrollEdgeEffectHidden(_ hidden: Bool = true, for edges: Edge.Set = .all) -> some View {
        transformEnvironment(\.scrollConfiguration) { if hidden { $0.edgeEffects.hidden.formUnion(edges) } else { $0.edgeEffects.hidden.subtract(edges) } }
    }
    public func backgroundExtensionEffect() -> some View { self }
    public func flipsForRightToLeftLayoutDirection(_ enabled: Bool) -> some View { self }
    public func symbolVariableValueMode(_ mode: SymbolVariableValueMode?) -> some View { self }
    public func symbolColorRenderingMode(_ mode: SymbolColorRenderingMode?) -> some View { self }

    /// The style `.background` / `BackgroundStyle` resolves to inside this view.
    public func backgroundStyle<S: ShapeStyle>(_ style: S) -> some View {
        environment(\.backgroundStyle, AnyShapeStyle(style))
    }

    /// A trailing inspector column (macOS shows it beside the content).
    public func inspector<V: View>(isPresented: Binding<Bool>, @ViewBuilder content: () -> V) -> some View {
        modifier(_InspectorModifier(isPresented: isPresented, inspector: content()))
    }

    /// The inspector column's width (applied to the inspector's content).
    public func inspectorColumnWidth(_ width: CGFloat) -> some View {
        preference(key: InspectorWidthKey.self, value: width)
    }

    public func inspectorColumnWidth(min: CGFloat? = nil, ideal: CGFloat, max: CGFloat? = nil) -> some View {
        preference(key: InspectorWidthKey.self, value: ideal)
    }

    /// An async refresh action for the content (`\.refresh`; lists offer it to the user).
    public func refreshable(action: @escaping @Sendable () async -> Void) -> some View {
        environment(\.refresh, RefreshAction(action: action))
    }

    /// Sizes the view relative to its container (approximated by filling the offered space).
    public func containerRelativeFrame(_ axes: Axis.Set, alignment: Alignment = .center) -> some View {
        frame(maxWidth: axes.contains(.horizontal) ? .infinity : nil, maxHeight: axes.contains(.vertical) ? .infinity : nil, alignment: alignment)
    }

    public func containerRelativeFrame(_ axes: Axis.Set, count: Int, span: Int = 1, spacing: CGFloat, alignment: Alignment = .center) -> some View {
        containerRelativeFrame(axes, alignment: alignment)
    }

    public func containerRelativeFrame(_ axes: Axis.Set, alignment: Alignment = .center, _ length: @escaping (CGFloat, Axis) -> CGFloat) -> some View {
        containerRelativeFrame(axes, alignment: alignment)
    }

    /// URLs opened in the app (Finder, `open`, custom schemes) while this view is in a window.
    public func onOpenURL(perform action: @escaping @MainActor (URL) -> Void) -> some View {
        modifier(_OpenURLHandlerModifier(action: action))
    }
}

struct _SplitDividerLine: View {
    var body: some View { Rectangle().fill(Color.splitDivider).frame(width: 1) }
}

struct BackgroundStyleKey: EnvironmentKey { static let defaultValue: AnyShapeStyle? = nil }

extension EnvironmentValues {
    public var backgroundStyle: AnyShapeStyle? {
        get { self[BackgroundStyleKey.self] }
        set { self[BackgroundStyleKey.self] = newValue }
    }
}

/// Registers an `onOpenURL` handler while the view is on screen.
struct _OpenURLHandlerModifier: ViewModifier {
    let action: @MainActor (URL) -> Void
    @State private var token = _OpenURLToken()

    func body(content: Content) -> some View {
        token.action = action
        let token = self.token
        return content
            .onAppear {
                token.appearances += 1
                if token.appearances == 1 { AppRuntime.urlHandlers.append(token) }
            }
            .onDisappear {
                // Replaced content appears before what it replaces is gone.
                token.appearances -= 1
                if token.appearances <= 0 { AppRuntime.urlHandlers.removeAll { $0 === token } }
            }
    }
}

@MainActor
final class _OpenURLToken {
    var appearances = 0
    var action: (@MainActor (URL) -> Void)?
}

extension AppRuntime {
    /// Live `onOpenURL` handlers (the backend delivers opened URLs to them).
    static var urlHandlers: [_OpenURLToken] = []

    /// Delivers URLs opened in the app; returns false if no view handles them.
    @discardableResult
    public static func handleOpenURLs(_ urls: [URL]) -> Bool {
        guard !urlHandlers.isEmpty else { return false }
        for url in urls { for handler in urlHandlers { handler.action?(url) } }
        return true
    }

    /// Files and folders on the command line (`app <path>…`, or file URLs as a Linux .desktop file's `%U` passes them)
    /// go to the windows' `onOpenURL` handlers once they are up, as the Mac's open events do (the GTK and WinUI
    /// backends call this at launch). Options (`-name`, `--name`) and the argument after one are not paths.
    public static func openLaunchFiles(_ arguments: [String] = Array(CommandLine.arguments.dropFirst())) {
        let urls = arguments.indices.compactMap { index -> URL? in
            let argument = arguments[index]
            guard !argument.hasPrefix("-"), index == 0 || !arguments[index - 1].hasPrefix("-") else { return nil }
            if argument.hasPrefix("file://") { return URL(string: argument) }
            guard FileManager.default.fileExists(atPath: argument) else { return nil }
            return URL(fileURLWithPath: argument).standardizedFileURL
        }
        openWhenHandled(urls)
    }

    /// Delivers URLs that may come before a window is up (the one that started the app).
    public static func openWhenHandled(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        deliverWhenHandled(urls, attempts: 100)
    }

    /// Until a window's views are up and have registered their handlers (every 50 ms, up to `attempts` times).
    private static func deliverWhenHandled(_ urls: [URL], attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempts == 100 ? 0 : 0.05)) {
            MainActor.assumeIsolated {
                if handleOpenURLs(urls) { return }
                if attempts > 1 { deliverWhenHandled(urls, attempts: attempts - 1) } else { print("[SwiftUI] No view opens links: \(urls.count) dropped") }
            }
        }
    }
}

struct HorizontalRadioGroupKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var _horizontalRadioGroup: Bool {
        get { self[HorizontalRadioGroupKey.self] }
        set { self[HorizontalRadioGroupKey.self] = newValue }
    }
}

struct ButtonRepeatsKey: EnvironmentKey { static let defaultValue = false }
struct ToggleButtonIsOnKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var _buttonRepeats: Bool {
        get { self[ButtonRepeatsKey.self] }
        set { self[ButtonRepeatsKey.self] = newValue }
    }
    /// The button is a `.button`-style toggle that is on (drawn selected).
    var _toggleButtonIsOn: Bool {
        get { self[ToggleButtonIsOnKey.self] }
        set { self[ToggleButtonIsOnKey.self] = newValue }
    }
}

struct InspectorWidthKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

/// The inspector column: 270pt unless its content sets `inspectorColumnWidth`.
struct _InspectorModifier<Inspector: View>: ViewModifier {
    let isPresented: Binding<Bool>
    let inspector: Inspector
    @State private var width: CGFloat?

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if isPresented.wrappedValue {
                _SplitDividerLine()
                inspector
                    .onPreferenceChange(InspectorWidthKey.self) { width = $0 }
                    .frame(width: width ?? 270)
                    .frame(maxHeight: .infinity, alignment: .top)
                    #if os(iOS)
                    .environment(\._isOnGround, true)
                    #endif
                    .transition(.move(edge: .trailing))
            }
        }
    }
}

/// Refreshes content (`refreshable`); call it as a function: `await refresh?()`.
public struct RefreshAction: @unchecked Sendable {
    let action: @Sendable () async -> Void
    public func callAsFunction() async { await action() }
}

struct RefreshActionKey: EnvironmentKey { static let defaultValue: RefreshAction? = nil }

extension EnvironmentValues {
    public var refresh: RefreshAction? {
        get { self[RefreshActionKey.self] }
        set { self[RefreshActionKey.self] = newValue }
    }
}

// MARK: - User activities (Handoff)

@MainActor
final class _UserActivityBox {
    var activity: NSUserActivity?
}

struct _UserActivityModifier: ViewModifier {
    let activityType: String
    let isActive: Bool
    let update: (NSUserActivity) -> Void
    @State private var box = _UserActivityBox()

    func body(content: Content) -> some View {
        let box = self.box
        return content
            .onAppear { refresh(box) }
            .onChange(of: isActive) { refresh(box) }
            .onChange(of: activityType) { refresh(box) }
            .onDisappear {
                box.activity?.invalidate()
                box.activity = nil
            }
    }

    private func refresh(_ box: _UserActivityBox) {
        guard isActive else {
            box.activity?.resignCurrent()
            return
        }
        let activity = box.activity?.activityType == activityType ? box.activity! : NSUserActivity(activityType: activityType)
        box.activity = activity
        update(activity)
        activity.needsSave = true
        activity.becomeCurrent()
    }
}

@MainActor
final class _ActivityHandler {
    let activityType: String
    var action: (NSUserActivity) -> Void
    init(activityType: String, action: @escaping (NSUserActivity) -> Void) {
        self.activityType = activityType
        self.action = action
    }
}

struct _ContinueActivityModifier: ViewModifier {
    let activityType: String
    let action: (NSUserActivity) -> Void
    @State private var handler: _ActivityHandler?

    func body(content: Content) -> some View {
        handler?.action = action
        return content
            .onAppear {
                let handler = _ActivityHandler(activityType: activityType, action: action)
                self.handler = handler
                AppRuntime.activityHandlers.append(handler)
            }
            .onDisappear {
                AppRuntime.activityHandlers.removeAll { $0 === handler }
            }
    }
}

extension AppRuntime {
    /// Live `onContinueUserActivity` handlers.
    static var activityHandlers: [_ActivityHandler] = []

    /// Delivers a continued user activity; returns false if no view handles its type.
    /// Whether a view handles continued activities of this type.
    public static func handlesUserActivity(type: String) -> Bool {
        activityHandlers.contains { $0.activityType == type }
    }

    @discardableResult
    public static func continueUserActivity(_ activity: NSUserActivity) -> Bool {
        let matching = activityHandlers.filter { $0.activityType == activity.activityType }
        for handler in matching { handler.action(activity) }
        return !matching.isEmpty
    }
}
