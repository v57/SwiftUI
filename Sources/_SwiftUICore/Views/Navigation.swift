import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Titles & toolbars (preferences)

/// The window subtitle (`navigationSubtitle`).
public struct NavigationSubtitleKey: PreferenceKey {
    public static var defaultValue: String? { nil }
    public static func reduce(value: inout String?, nextValue: () -> String?) {
        if let next = nextValue() { value = next }
    }
}

public struct NavigationTitleKey: PreferenceKey {
    public static var defaultValue: Text? { nil }
    public static func reduce(value: inout Text?, nextValue: () -> Text?) {
        if let next = nextValue() { value = next }
    }
}

public struct ColumnWidthKey: PreferenceKey {
    public static var defaultValue: CGFloat? { nil }
    public static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}

public enum NavigationBarItem { public enum TitleDisplayMode: Sendable { case automatic, inline, large } }

extension View {
    public func navigationTitle(_ title: Text) -> some View { preference(key: NavigationTitleKey.self, value: title) }
    @_disfavoredOverload public func navigationTitle<S: StringProtocol>(_ title: S) -> some View { preference(key: NavigationTitleKey.self, value: Text(title)) }
    public func navigationTitle(_ titleKey: LocalizedStringKey) -> some View { preference(key: NavigationTitleKey.self, value: Text(titleKey)) }
    @_disfavoredOverload public func navigationSubtitle<S: StringProtocol>(_ subtitle: S) -> some View { preference(key: NavigationSubtitleKey.self, value: String(subtitle)) }
    public func navigationSubtitle(_ subtitle: Text) -> some View { preference(key: NavigationSubtitleKey.self, value: subtitle.plainString) }
    public func navigationSubtitle(_ subtitleKey: LocalizedStringKey) -> some View { preference(key: NavigationSubtitleKey.self, value: subtitleKey.key) }
    public func navigationBarTitleDisplayMode(_ mode: NavigationBarItem.TitleDisplayMode) -> some View {
        toolbarTitleDisplayMode(mode == .inline ? .inline : mode == .large ? .large : .automatic)
    }
    public func navigationBarBackButtonHidden(_ hidden: Bool = true) -> some View {
        transformPreference(NavigationChromeKey.self) { if hidden { $0.hidesBackButton = true } }
    }

    /// On iOS a column doesn't see a width set inside `toolbar(removing:)`, `searchable` or `navigationDestination(for:)`
    /// (measured): it has to be written outside them.
    func _hidesColumnWidth() -> some View {
        #if os(iOS)
        transformPreference(ColumnWidthKey.self) { $0 = nil }
        #else
        self
        #endif
    }

    public func navigationSplitViewColumnWidth(_ width: CGFloat) -> some View {
        preference(key: ColumnWidthKey.self, value: width)
    }

    public func navigationSplitViewColumnWidth(min: CGFloat? = nil, ideal: CGFloat, max: CGFloat? = nil) -> some View {
        preference(key: ColumnWidthKey.self, value: ideal)
    }
}

// MARK: - NavigationPath / NavigationStack

public struct NavigationPath: Equatable {
    var elements: [AnyHashable] = []
    public init() {}
    public init<S: Sequence>(_ elements: S) where S.Element: Hashable { self.elements = elements.map { AnyHashable($0) } }
    public var count: Int { elements.count }
    public var isEmpty: Bool { elements.isEmpty }
    public mutating func append<V: Hashable>(_ value: V) { elements.append(AnyHashable(value)) }
    public mutating func removeLast(_ k: Int = 1) { elements.removeLast(Swift.min(k, elements.count)) }
}

/// Destination builders registered by `.navigationDestination(for:)`, keyed by value type.
@MainActor
final class NavigationDestinations {
    var builders: [ObjectIdentifier: Attribute<(Any) -> AnyView>] = [:]
    var direct: [AnyHashable: AnyView] = [:]

    func view(for value: AnyHashable) -> AnyView? {
        if let direct = direct[value] { return direct }
        let base = value.base
        let key = ObjectIdentifier(type(of: base))
        return builders[key]?.value(base)
    }
}

@MainActor
struct NavigationContext {
    let push: @MainActor (AnyHashable) -> Void
    let pushView: @MainActor (AnyView) -> AnyHashable
    /// Pops the given path element and everything above it (no-op once it is gone).
    let pop: @MainActor (AnyHashable) -> Void
    let destinations: NavigationDestinations
}

struct NavigationContextKey: EnvironmentKey { static let defaultValue: NavigationContext? = nil }

extension NavigationContext: _GraphComparable {
    nonisolated static func _isIdentical(_ lhs: NavigationContext, _ rhs: NavigationContext) -> Bool {
        _onMainActor { lhs.destinations === rhs.destinations }
    }
}

extension EnvironmentValues {
    var navigationContext: NavigationContext? {
        get { self[NavigationContextKey.self] }
        set { self[NavigationContextKey.self] = newValue }
    }
}

struct _DirectDestinationID: Hashable { let id: Int }

public struct NavigationStack<Root: View>: View {
    let root: Root
    let externalPath: Binding<[AnyHashable]>?
    @State private var internalPath: [AnyHashable] = []
    @State private var destinations = NavigationDestinations()
    @State private var directCounter = 0

    public init(@ViewBuilder root: () -> Root) {
        self.root = root()
        self.externalPath = nil
    }

    public init<Data: MutableCollection & RandomAccessCollection & RangeReplaceableCollection>(path: Binding<Data>, @ViewBuilder root: () -> Root) where Data.Element: Hashable {
        self.root = root()
        self.externalPath = Binding(
            get: { path.wrappedValue.map { AnyHashable($0) } },
            set: { newValue in path.wrappedValue = Data(newValue.compactMap { $0.base as? Data.Element }) }
        )
    }

    public init(path: Binding<NavigationPath>, @ViewBuilder root: () -> Root) {
        self.root = root()
        self.externalPath = Binding(get: { path.wrappedValue.elements }, set: { path.wrappedValue.elements = $0 })
    }

    /// Screens pushed as views over the app's own path, which holds only its values.
    private struct ViewLevel: Equatable {
        /// How many of the path's values are under it
        let depth: Int
        let id: AnyHashable
    }
    @State private var viewLevels: [ViewLevel] = []

    private var path: Binding<[AnyHashable]> {
        guard let externalPath else { return $internalPath }
        let viewLevels = $viewLevels
        return Binding(get: {
            let values = externalPath.wrappedValue
            var all: [AnyHashable] = [], next = 0
            for level in viewLevels.wrappedValue where level.depth <= values.count {
                all += values[next..<level.depth]
                next = level.depth
                all.append(level.id)
            }
            return all + values[next...]
        }, set: { all in
            var values: [AnyHashable] = [], levels: [ViewLevel] = []
            for element in all {
                if element.base is _DirectDestinationID { levels.append(ViewLevel(depth: values.count, id: element)) } else { values.append(element) }
            }
            if levels != viewLevels.wrappedValue { viewLevels.wrappedValue = levels }
            if values != externalPath.wrappedValue { externalPath.wrappedValue = values }
        })
    }

    public var body: some View {
        let path = self.path
        let depth = path.wrappedValue.count
        let destinations = self.destinations
        let context = NavigationContext(
            push: { path.wrappedValue.append($0) },
            pushView: { view in
                directCounter += 1
                let id = AnyHashable(_DirectDestinationID(id: directCounter))
                destinations.direct[id] = view
                path.wrappedValue.append(id)
                return id
            },
            pop: { id in
                guard let index = path.wrappedValue.firstIndex(of: id) else { return }
                path.wrappedValue.removeLast(path.wrappedValue.count - index)
            },
            destinations: destinations
        )
        // macOS: titles go to the window title and toolbar items (plus a back button) to the
        // window toolbar; only the visible level contributes. Like SwiftUI, a stack without
        // toolbar items keeps the plain title bar, and each level centers its content.
        ZStack {
            level(0, content: AnyView(root), depth: depth)
            ForEach(Array(path.wrappedValue.enumerated()), id: \.offset) { index, value in
                level(index + 1, content: destinations.view(for: value) ?? AnyView(Text("No destination for \(String(describing: value.base))")), depth: depth)
                    .environment(\.dismiss, DismissAction { if path.wrappedValue.count > index { path.wrappedValue.removeLast(path.wrappedValue.count - index) } })
                    .environment(\.isPresented, true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transformPreference(ToolbarItemsKey.self) { items in
            guard depth > 0 else { return }
            let back = ToolbarButton(systemImage: "chevron.backward", help: "Back", action: { path.wrappedValue.removeLast() })
            items.insert(ToolbarEntry(id: "navigation.back", placement: .navigation, content: AnyView(EmptyView()), environment: EnvironmentValues(), button: back), at: 0)
        }
        #if os(iOS)
        .transformPreference(NavigationChromeKey.self) { $0.hasNavigation = true }
        .modifier(_NavigationBar())
        #endif
        .environment(\.navigationContext, context)
        .onChange(of: externalPath?.wrappedValue.count) { _, count in
            // The app went back under them.
            if let count, viewLevels.contains(where: { $0.depth > count }) { viewLevels.removeAll { $0.depth > count } }
        }
    }

    private func level(_ index: Int, content: AnyView, depth: Int) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(index == depth ? 1 : 0)
            .allowsHitTesting(index == depth)
            .modifier(_NavigationLevel(isTop: index == depth))
            #if os(iOS)
            .modifier(_EditModeScope())
            .modifier(_ScreenPresenceScope(isTop: index == depth))
            #endif
            .transition(.opacity)
    }
}

public struct NavigationLink<Label: View, Destination: View>: View {
    let label: Label
    let value: AnyHashable?
    let destination: Destination?
    @Environment(\.navigationContext) private var context
    @Environment(\.listContext) private var listContext

    public init(@ViewBuilder destination: () -> Destination, @ViewBuilder label: () -> Label) {
        self.label = label()
        self.destination = destination()
        self.value = nil
    }

    public init(destination: Destination, @ViewBuilder label: () -> Label) {
        self.label = label()
        self.destination = destination
        self.value = nil
    }

    private func activate() {
        if let value { context?.push(value) } else if let destination { _ = context?.pushView(AnyView(destination)) }
    }

    public var body: some View {
        if listContext != nil {
            // A list row (macOS list rows show no disclosure chevron).
            Button { activate() } label: {
                HStack {
                    label
                    Spacer(minLength: 0)
                    #if os(iOS)
                    if listContext?.style.isSidebar == false { _RowChevron().padding(.leading, 8) }
                    #endif
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            #if os(iOS)
            .environment(\._fillsRow, true)
            #endif
        } else {
            // Outside lists, a navigation link is a regular button.
            Button { activate() } label: { label }
        }
    }
}

extension NavigationLink where Destination == Never {
    public init<P: Hashable>(value: P?, @ViewBuilder label: () -> Label) {
        self.label = label()
        self.value = value.map { AnyHashable($0) }
        self.destination = nil
    }
}

extension NavigationLink where Label == Text, Destination == Never {
    @_disfavoredOverload public init<S: StringProtocol, P: Hashable>(_ title: S, value: P?) {
        self.init(value: value) { Text(title) }
    }
}

extension NavigationLink where Label == Text {
    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, @ViewBuilder destination: () -> Destination) {
        self.init(destination: destination) { Text(title) }
    }
}

public struct _NavigationDestinationModifier<D: Hashable, Destination: View>: ViewModifier {
    let destination: (D) -> Destination
    public typealias Body = Never

    public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        let environment = inputs.environment
        let builder = Attribute<(Any) -> AnyView>(inputs.subgraph, isEqual: GraphComparison.never) {
            let make = modifier.attribute.value.destination
            return { value in AnyView(make(value as! D)) }
        }
        if let context = AnyAttribute.withoutDependencies({ environment.value.navigationContext }) {
            context.destinations.builders[ObjectIdentifier(D.self)] = builder
        }
        return body(inputs)
    }
}

extension View {
    public func navigationDestination<D: Hashable, C: View>(for data: D.Type, @ViewBuilder destination: @escaping (D) -> C) -> some View {
        modifier(_NavigationDestinationModifier(destination: destination))._hidesColumnWidth()
    }

    public func navigationDestination<V: View>(isPresented: Binding<Bool>, @ViewBuilder destination: () -> V) -> some View {
        let content = destination()
        let item = Binding<Bool?>(get: { isPresented.wrappedValue ? true : nil }, set: { isPresented.wrappedValue = $0 != nil })
        return modifier(_PresentedDestinationModifier(item: item, destination: { _ in content }))
    }

    public func navigationDestination<D: Hashable, C: View>(item: Binding<D?>, @ViewBuilder destination: @escaping (D) -> C) -> some View {
        modifier(_PresentedDestinationModifier(item: item, destination: destination))
    }
}

/// `navigationDestination(isPresented:)` / `(item:)`: pushes onto the enclosing stack while the
/// binding is set, pops when it is cleared, and clears it when the pushed level is popped.
struct _PresentedDestinationModifier<D: Hashable, C: View>: ViewModifier {
    let item: Binding<D?>
    let destination: (D) -> C
    @Environment(\.navigationContext) private var context
    @State private var pushed: AnyHashable?

    func body(content: Content) -> some View {
        let item = self.item
        let destination = self.destination
        content
            .onChange(of: item.wrappedValue != nil, initial: true) { _, presented in
                guard let context else { return }
                if presented, pushed == nil {
                    pushed = context.pushView(AnyView(_PresentedDestination(item: item, destination: destination)))
                } else if !presented, let id = pushed {
                    pushed = nil
                    context.pop(id)
                }
            }
            .sheet(isPresented: Binding(get: { context == nil && item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })) {
                _PresentedDestination(item: item, destination: destination)
            }
    }
}

struct _PresentedDestination<D: Hashable, C: View>: View {
    let item: Binding<D?>
    let destination: (D) -> C

    var body: some View {
        let item = self.item
        if let value = item.wrappedValue {
            destination(value).onDisappear { item.wrappedValue = nil }
        }
    }
}

// MARK: - NavigationSplitView

/// `automatic` equals `doubleColumn`, as in Apple's: `isAutomatic` tells them apart (and is what a mirror and the coder
/// show).
public struct NavigationSplitViewVisibility: Hashable, Codable, Sendable {
    enum Kind: Int, Codable, Sendable { case detailOnly, doubleColumn, all }
    /// The four apart, for a `switch`.
    enum Choice { case automatic, all, doubleColumn, detailOnly }
    let kind: Kind
    let isAutomatic: Bool

    public static let automatic = NavigationSplitViewVisibility(kind: .doubleColumn, isAutomatic: true)
    public static let all = NavigationSplitViewVisibility(kind: .all, isAutomatic: false)
    public static let doubleColumn = NavigationSplitViewVisibility(kind: .doubleColumn, isAutomatic: false)
    public static let detailOnly = NavigationSplitViewVisibility(kind: .detailOnly, isAutomatic: false)

    var choice: Choice {
        if isAutomatic { return .automatic }
        return switch kind {
        case .detailOnly: .detailOnly
        case .doubleColumn: .doubleColumn
        case .all: .all
        }
    }

    public static func == (a: Self, b: Self) -> Bool { a.kind == b.kind }
    public func hash(into hasher: inout Hasher) { hasher.combine(kind) }
}

public struct NavigationSplitView<Sidebar: View, Content: View, Detail: View>: View {
    let sidebar: Sidebar
    let content: Content?
    let detail: Detail
    let columnVisibility: Binding<NavigationSplitViewVisibility>?
    let compactColumn: Binding<NavigationSplitViewColumn>?
    @State private var sidebarWidth: CGFloat = 144  // SwiftUI's default sidebar column width on macOS
    @State private var contentWidth: CGFloat = 200  // SwiftUI's default content column width
    #if os(iOS)
    @State private var internalVisibility = NavigationSplitViewVisibility.all
    #else
    @State private var internalVisibility = NavigationSplitViewVisibility.automatic
    #endif
    @State private var internalCompactColumn = NavigationSplitViewColumn.sidebar

    init(
        columns: Binding<NavigationSplitViewVisibility>?, compact: Binding<NavigationSplitViewColumn>?, sidebar: Sidebar,
        content: Content?, detail: Detail
    ) {
        self.sidebar = sidebar
        self.content = content
        self.detail = detail
        self.columnVisibility = columns
        self.compactColumn = compact
    }

    public init(@ViewBuilder sidebar: () -> Sidebar, @ViewBuilder content: () -> Content, @ViewBuilder detail: () -> Detail) {
        self.init(columns: nil, compact: nil, sidebar: sidebar(), content: content(), detail: detail())
    }

    public init(columnVisibility: Binding<NavigationSplitViewVisibility>, @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder content: () -> Content, @ViewBuilder detail: () -> Detail) {
        self.init(columns: columnVisibility, compact: nil, sidebar: sidebar(), content: content(), detail: detail())
    }

    /// The compact column is the one that shows while the split view is collapsed into a stack: in a window with a
    /// compact width (a phone's), never on the desktop.
    public init(
        columnVisibility: Binding<NavigationSplitViewVisibility>, preferredCompactColumn: Binding<NavigationSplitViewColumn>,
        @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder content: () -> Content, @ViewBuilder detail: () -> Detail
    ) {
        self.init(columns: columnVisibility, compact: preferredCompactColumn, sidebar: sidebar(), content: content(), detail: detail())
    }

    public init(
        preferredCompactColumn: Binding<NavigationSplitViewColumn>, @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder content: () -> Content, @ViewBuilder detail: () -> Detail
    ) {
        self.init(columns: nil, compact: preferredCompactColumn, sidebar: sidebar(), content: content(), detail: detail())
    }

    private var visibility: Binding<NavigationSplitViewVisibility> { columnVisibility ?? $internalVisibility }
    @Environment(\._controlDesign) private var design
    @Environment(\.horizontalSizeClass) private var widthClass

    public var body: some View {
        #if os(iOS)
        if widthClass == .compact { collapsed } else {
            _TouchSplitColumns(sidebar: sidebar, content: content, detail: detail, visibility: visibility)
        }
        #else
        if widthClass == .compact { collapsed } else { columns }
        #endif
    }

    /// One column at a time, as in a stack: the sidebar, over it the content (with three columns) and the detail, each
    /// with a way back to the one below. What isn't pushed doesn't exist, as on iOS.
    private var collapsed: some View {
        let column = compactColumn ?? $internalCompactColumn
        let shown = column.wrappedValue
        return ZStack {
            compactLevel(sidebar.environment(\.isSidebarColumn, true), isTop: shown == .sidebar)
                .environment(\._showNextColumn) { [hasContent = content != nil] in column.wrappedValue = hasContent ? .content : .detail }
            if let content, shown != .sidebar {
                compactLevel(content, isTop: shown == .content)
                    .environment(\._showNextColumn) { column.wrappedValue = .detail }
                    .modifier(_CompactColumnBack { column.wrappedValue = .sidebar })
            }
            if shown == .detail {
                compactLevel(ZStack { detail }, isTop: true)
                    .modifier(_CompactColumnBack { [hasContent = content != nil] in column.wrappedValue = hasContent ? .content : .sidebar })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.default, value: shown)
        #if os(iOS)
        .transformPreference(NavigationChromeKey.self) { $0.hasNavigation = true }
        .modifier(_NavigationBar())
        #endif
    }

    private func compactLevel<Column: View>(_ column: Column, isTop: Bool) -> some View {
        column
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background)
            .allowsHitTesting(isTop)
            .accessibilityHidden(!isTop)
            .modifier(_NavigationLevel(isTop: isTop))
            #if os(iOS)
            .modifier(_ScreenPresenceScope(isTop: isTop))
            #endif
            .transition(.move(edge: .trailing))
    }

    #if !os(iOS)
    private var columns: some View {
        let visibility = self.visibility
        let showsSidebar = visibility.wrappedValue != .detailOnly
        return HStack(spacing: 0) {
            if showsSidebar {
                sidebar
                    .environment(\.isSidebarColumn, true)
                    .frame(width: sidebarWidth)
                    .frame(maxHeight: .infinity)
                    .background(design == .classic ? Color.classicSidebar : Color.sidebarBackground)
                    .onPreferenceChange(ColumnWidthKey.self) { if let width = $0 { sidebarWidth = width } }
                    // The sidebar's title is not the window's; its toolbar items sit over the sidebar.
                    .transformPreference(NavigationTitleKey.self) { $0 = nil }
                    .transformPreference(ToolbarItemsKey.self) { items in
                        for index in items.indices { items[index].isSidebarItem = true }
                    }
                    .transition(.move(edge: .leading))
                _SplitDivider()
            }
            if let content {
                // Like SwiftUI, column content is centered in its column.
                // With three columns, the window title is the content column's (else the scene's).
                content
                    .frame(width: contentWidth)
                    .frame(maxHeight: .infinity)
                    .onPreferenceChange(ColumnWidthKey.self) { if let width = $0 { contentWidth = width } }
                _SplitDivider()
            }
            // The column stays when its content is empty.
            ZStack { detail }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transformPreference(NavigationTitleKey.self) { if content != nil { $0 = nil } }
        }
        .transformPreference(NavigationChromeKey.self) { chrome in
            chrome.hasSidebar = true
            chrome.hasNavigation = true
            chrome.wantsToolbar = true
            chrome.sidebarWidth = showsSidebar ? sidebarWidth : 0
            chrome.isSidebarVisible = showsSidebar
            chrome.toggleSidebar = toggleSidebar
        }
    }

    private var toggleSidebar: @MainActor () -> Void {
        let visibility = self.visibility
        return {
            withAnimation(.default) {
                visibility.wrappedValue = visibility.wrappedValue == .detailOnly ? .all : .detailOnly
            }
        }
    }
    #endif
}

/// A screen of a stack: only the one on top has its title and items in the bar.
struct _NavigationLevel: ViewModifier {
    let isTop: Bool

    func body(content: Content) -> some View {
        content
            .transformPreference(NavigationTitleKey.self) { if !isTop { $0 = nil } }
            .transformPreference(ToolbarItemsKey.self) { if !isTop { $0 = [] } }
            #if os(iOS)
            .transformPreference(NavigationChromeKey.self) { if !isTop { ($0.titleDisplayMode, $0.hidesBackButton, $0.removesTitle) = (nil, false, false) } }
            .transformPreference(WindowConfigurationKey.self) { if !isTop { ($0.isToolbarHidden, $0.isToolbarBackgroundHidden, $0.isBottomBarHidden, $0.isTabBarHidden) = (nil, nil, nil, nil) } }
            #endif
    }
}

private struct ShowNextColumnKey: EnvironmentKey { static let defaultValue: (@MainActor () -> Void)? = nil }
extension EnvironmentValues {
    /// Shows the column after this one of a collapsed split view.
    var _showNextColumn: (@MainActor () -> Void)? {
        get { self[ShowNextColumnKey.self] }
        set { self[ShowNextColumnKey.self] = newValue }
    }
}

/// The way back from a pushed column of a collapsed split view: `dismiss`, and the toolbar's Back button unless a stack
/// in the column has one of its own.
struct _CompactColumnBack: ViewModifier {
    let back: @MainActor () -> Void

    func body(content: Content) -> some View {
        let back = self.back
        content
            .environment(\.dismiss, DismissAction { back() })
            .environment(\.isPresented, true)
            .transformPreference(ToolbarItemsKey.self) { items in
                guard !items.contains(where: { $0.id == "navigation.back" }) else { return }
                let button = ToolbarButton(systemImage: "chevron.backward", help: "Back", action: { back() })
                items.insert(ToolbarEntry(id: "navigation.back", placement: .navigation, content: AnyView(EmptyView()), environment: EnvironmentValues(), button: button), at: 0)
            }
    }
}

/// NSSplitView's thin divider (black in dark mode).
struct _SplitDivider: View {
    var body: some View {
        Rectangle().fill(Color.splitDivider).frame(width: 1)
    }
}

extension NavigationSplitView where Content == EmptyView {
    public init(@ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail) {
        self.init(columns: nil, compact: nil, sidebar: sidebar(), content: nil, detail: detail())
    }

    public init(columnVisibility: Binding<NavigationSplitViewVisibility>, @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail) {
        self.init(columns: columnVisibility, compact: nil, sidebar: sidebar(), content: nil, detail: detail())
    }

    public init(columnVisibility: Binding<NavigationSplitViewVisibility>, preferredCompactColumn: Binding<NavigationSplitViewColumn>, @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail) {
        self.init(columns: columnVisibility, compact: preferredCompactColumn, sidebar: sidebar(), content: nil, detail: detail())
    }

    public init(preferredCompactColumn: Binding<NavigationSplitViewColumn>, @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail) {
        self.init(columns: nil, compact: preferredCompactColumn, sidebar: sidebar(), content: nil, detail: detail())
    }
}

/// A column of a `NavigationSplitView` (`preferredCompactColumn`).
public struct NavigationSplitViewColumn: Hashable, Sendable {
    let id: Int
    public static let sidebar = NavigationSplitViewColumn(id: 0)
    public static let content = NavigationSplitViewColumn(id: 1)
    public static let detail = NavigationSplitViewColumn(id: 2)
}
