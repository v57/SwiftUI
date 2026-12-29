#if os(iOS)
import Foundation
import CoreGraphics

// Tab views as on iOS: the system's bar over the bottom edge (a pill along the top in a regular width), or pages that a
// finger swipes through. A tab that was opened stays alive under the others.

public struct ResolvedTabBar: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var title: String
        public var systemImage: String?
        /// An image of the app's
        public var image: String?
        public var badge: String?
        public var isSearch = false
    }
    public var items: [Item]
    public var selected: Int?
    public var tint: Color.Resolved?
}

struct _TouchTabView<Content: View>: View {
    let content: Content
    /// The chosen tab; nil: the tab view keeps it itself.
    let selection: (get: @MainActor () -> AnyHashable, set: @MainActor (AnyHashable) -> Void)?
    let style: TabViewStyleKind
    @State private var ownSelection: AnyHashable?
    @State private var opened: Set<AnyHashable> = []
    @State private var isBarHidden = false
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\._isOnScreen) private var isOnScreen

    struct Entry { let tag: AnyHashable; let view: Subview }

    var body: some View {
        Group(subviews: content) { subviews in
            // Without tags tabs go by their position.
            let entries = subviews.enumerated().map { Entry(tag: $1.element.traits.value(TagTraitKey.self) ?? AnyHashable($0), view: $1) }
            let wanted = selection?.get() ?? ownSelection
            let selected = entries.first { selectionMatches(wanted, $0.tag) } ?? entries.first
            if case .page(let display) = style {
                _TouchPages(entries: entries.map { ($0.tag, $0.view) }, selected: selected?.tag, select: select, display: display)
            } else {
                tabs(entries, selected: selected?.tag)
            }
        }
    }

    private func select(_ tag: AnyHashable) {
        if let selection { selection.set(tag) } else { ownSelection = tag }
    }

    @ViewBuilder private func tabs(_ entries: [Entry], selected: AnyHashable?) -> some View {
        let isTop = widthClass == .regular
        let pages = ZStack {
            ForEach(entries.filter { $0.tag == selected || opened.contains($0.tag) }, id: \.tag) { entry in
                let isSelected = entry.tag == selected
                entry.view
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(isSelected ? 1 : 0)
                    .allowsHitTesting(isSelected)
                    .accessibilityHidden(!isSelected)
                    .modifier(_NavigationLevel(isTop: isSelected))
                    .transformPreference(WindowConfigurationKey.self) { if !isSelected { $0.isTabBarHidden = nil } }
                    .environment(\._isOnScreen, isOnScreen && isSelected)
            }
        }
        .onChange(of: selected, initial: true) { _, tag in if let tag { opened.insert(tag) } }
        .onPreferenceChange(WindowConfigurationKey.self) { isBarHidden = $0.isTabBarHidden == true }
        .transformPreference(WindowConfigurationKey.self) { $0.isTabBarHidden = nil }
        let bar = _TabBarControl(items: entries.map { Self.item($0.view.element.traits) }, tags: entries.map(\.tag), selected: selected, select: select)
        // One view whether the bar shows or not, and where: the tabs keep what they have open.
        pages
            .modifier(_BarRow(height: isTop && !isBarHidden ? _TopTabBar.height : 0))
            .safeAreaInset(edge: isTop ? .top : .bottom, spacing: 0) {
                if isBarHidden {
                } else if isTop {
                    _TopTabBar(bar: bar)
                } else {
                    Color.clear.frame(height: 49).background { bar.ignoresSafeArea(edges: .bottom) }
                }
            }
    }

    private static func item(_ traits: ViewTraits) -> ResolvedTabBar.Item {
        var item = ResolvedTabBar.Item(title: "")
        if let label = traits.value(TabItemTraitKey.self) {
            (item.title, item.systemImage) = MenuItems.title(of: label)
            if item.systemImage == nil { item.image = _imageName(of: label) }
        }
        item.badge = traits.value(ListBadgeTraitKey.self)?.plainString
        item.isSearch = traits.value(TabRoleTraitKey.self) == .search
        if item.isSearch, item.title.isEmpty { item.title = "Search" }
        return item
    }
}

/// The name of an app's image in a tab's label.
@MainActor private func _imageName(of label: any View) -> String? {
    if let any = label as? AnyView { return _imageName(of: any.storage.anyView) }
    if let image = label as? Image, case .named(let name) = image.source { return name }
    if let both = label as? Label<Text, Image> { return _imageName(of: both.icon) }
    if let tuple = label as? _ChildrenReadable { return tuple._children.lazy.compactMap { _imageName(of: $0) }.first }
    return nil
}

struct TabRoleTraitKey: _ViewTraitKey { static var defaultValue: TabRole? { nil } }

/// UIKit's tab bar.
struct _TabBarControl: View {
    let items: [ResolvedTabBar.Item]
    let tags: [AnyHashable]
    let selected: AnyHashable?
    let select: @MainActor (AnyHashable) -> Void
    var body: Never { primitiveBody(Self.self) }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "TabBar")
        let environment = inputs.environment
        let content = makeObservedAttribute(inputs.subgraph, of: RenderContent.self, isEqual: { $0 == $1 }) {
            let bar = view.attribute.value
            return .tabBar(ResolvedTabBar(items: bar.items, selected: bar.tags.firstIndex { $0 == bar.selected }, tint: environment.value.tint?.resolve(in: environment.value)))
        }
        let viewAttribute = view.attribute
        var actions = RenderActions()
        actions.setDouble = { [weak viewAttribute] index in
            guard let viewAttribute else { return }
            let bar = AnyAttribute.withoutDependencies { viewAttribute.value }
            if bar.tags.indices.contains(Int(index)) { bar.select(bar.tags[Int(index)]) }
        }
        inputs.makePlatformNode(content: content, actions: actions)
        let tracer = inputs.tracer, path = inputs.path
        return _ViewOutputs(layout: inputs.makeLayoutAttribute {
            ControlLayoutComputer(metrics: ControlMetrics(minSize: CGSize(width: 0, height: 49)), flexibleHeight: true, path: path, tracer: tracer)
        })
    }
}

/// In a regular width the tabs' names are in a pill along the top.
struct _TopTabBar: View {
    static let height: CGFloat = 54
    let bar: _TabBarControl

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(bar.items.enumerated()), id: \.offset) { index, item in
                let isSelected = bar.tags[index] == bar.selected
                Button { bar.select(bar.tags[index]) } label: {
                    Group {
                        if let image = item.systemImage, item.isSearch || item.title.isEmpty { Image(systemName: image) } else { Text(item.title) }
                    }
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .background { if isSelected { Capsule().fill(Color.segmentTrack) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .glassEffect(.regular, in: Capsule())
        .frame(maxWidth: .infinity)
        .frame(height: Self.height, alignment: .top)
    }
}

/// Bars inside go up into the row of the tabs.
private struct _BarRow: ViewModifier {
    let height: CGFloat
    typealias Body = Never

    static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        var inputs = inputs
        let modifier = modifier.attribute
        inputs.barRow = Attribute<CGFloat>(inputs.subgraph, isEqual: { $0 == $1 }) { modifier.value.height }
        return body(inputs)
    }
}

// MARK: - Pages

public enum PageIndexDisplay: Hashable, Sendable { case automatic, always, never }

/// `tabViewStyle(.page)`: pages side by side, dots for them at the bottom.
struct _TouchPages: View {
    let entries: [(tag: AnyHashable, view: Subview)]
    let selected: AnyHashable?
    let select: @MainActor (AnyHashable) -> Void
    let display: PageIndexDisplay
    /// The page on the screen, which the selection follows and leads
    @State private var shown: AnyHashable?
    @State private var isMoving = false
    @Environment(\._pageIndexBackground) private var background

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(entries, id: \.tag) { entry in
                            entry.view.frame(width: size.width, height: size.height).clipped().accessibilityHidden(entry.tag != selected)
                        }
                    }
                }
                .scrollTargetBehavior(.paging)
                .onScrollPhaseChange { _, phase in isMoving = phase == .interacting || phase == .decelerating || phase == .tracking }
                .onScrollGeometryChange(for: Int.self, of: { $0.containerSize.width > 0 ? Int(($0.contentOffset.x / $0.containerSize.width).rounded()) : 0 }) { _, index in
                    // Moves the app asks for go past the pages between.
                    guard isMoving, entries.indices.contains(index), entries[index].tag != shown else { return }
                    shown = entries[index].tag
                    select(entries[index].tag)
                }
                .onChange(of: selected) { _, tag in
                    guard let tag, tag != shown else { return }
                    shown = tag
                    withAnimation(.easeInOut(duration: 0.3)) { reader.scrollTo(tag, anchor: .leading) }
                }
                .onAppear {
                    shown = selected
                    if let selected, selected != entries.first?.tag { reader.scrollTo(selected, anchor: .leading) }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if display != .never, entries.count > 1 || display == .always { dots }
        }
    }

    private var dots: some View {
        HStack(spacing: 10) {
            ForEach(entries, id: \.tag) { entry in
                Circle().fill(Color.white.opacity(entry.tag == selected ? 1 : 0.3)).frame(width: 7.5, height: 7.5)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background { if background == .always || background == .interactive { Capsule().fill(Color.segmentTrack) } }
        .padding(.bottom, 11)
        .accessibilityElement()
        .accessibilityLabel("Page \((entries.firstIndex { $0.tag == selected } ?? 0) + 1) of \(entries.count)")
    }
}

public struct PageTabViewStyle: TabViewStyle {
    public struct IndexDisplayMode: Sendable {
        let display: PageIndexDisplay
        public static let automatic = IndexDisplayMode(display: .automatic)
        public static let always = IndexDisplayMode(display: .always)
        public static let never = IndexDisplayMode(display: .never)
    }
    let mode: IndexDisplayMode
    public init(indexDisplayMode: IndexDisplayMode = .automatic) { mode = indexDisplayMode }
    public var _kind: TabViewStyleKind { .page(mode.display) }
}

extension TabViewStyle where Self == PageTabViewStyle {
    public static var page: PageTabViewStyle { PageTabViewStyle() }
    public static func page(indexDisplayMode: PageTabViewStyle.IndexDisplayMode) -> PageTabViewStyle { PageTabViewStyle(indexDisplayMode: indexDisplayMode) }
}

public protocol IndexViewStyle { var _background: PageIndexViewStyle.BackgroundDisplayMode { get } }

public struct PageIndexViewStyle: IndexViewStyle {
    public enum BackgroundDisplayMode: Sendable { case automatic, interactive, always, never }
    let mode: BackgroundDisplayMode
    public init(backgroundDisplayMode: BackgroundDisplayMode = .automatic) { mode = backgroundDisplayMode }
    public var _background: BackgroundDisplayMode { mode }
}

extension IndexViewStyle where Self == PageIndexViewStyle {
    public static var page: PageIndexViewStyle { PageIndexViewStyle() }
    public static func page(backgroundDisplayMode: PageIndexViewStyle.BackgroundDisplayMode) -> PageIndexViewStyle { PageIndexViewStyle(backgroundDisplayMode: backgroundDisplayMode) }
}

private struct PageIndexBackgroundKey: EnvironmentKey { static let defaultValue = PageIndexViewStyle.BackgroundDisplayMode.automatic }
private struct IsOnScreenKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    var _pageIndexBackground: PageIndexViewStyle.BackgroundDisplayMode {
        get { self[PageIndexBackgroundKey.self] }
        set { self[PageIndexBackgroundKey.self] = newValue }
    }
    /// False in a tab or a screen of a stack that is kept while another one shows: `onDisappear` has run there and
    /// `onAppear` and `task` run again when it comes back.
    var _isOnScreen: Bool {
        get { self[IsOnScreenKey.self] }
        set { self[IsOnScreenKey.self] = newValue }
    }
}

extension View {
    public func indexViewStyle<S: IndexViewStyle>(_ style: S) -> some View { environment(\._pageIndexBackground, style._background) }
}

/// A screen of a stack is there while it is on top.
struct _ScreenPresenceScope: ViewModifier {
    let isTop: Bool
    func body(content: Content) -> some View { content.transformEnvironment(\._isOnScreen) { if !isTop { $0 = false } } }
}

/// Runs what comes and goes with a kept screen; returns whether it is there now.
@MainActor
final class ScreenPresence {
    private(set) var isPresent: Bool

    init(environment: Attribute<EnvironmentValues>, subgraph: Subgraph, host: ViewGraph, changed: @escaping @MainActor (Bool) -> Void) {
        isPresent = AnyAttribute.withoutDependencies { environment.value._isOnScreen }
        let observer = Attribute<Bool>(subgraph, isEqual: { $0 == $1 }) { environment.value._isOnScreen }
        observer.onChange = { [self] present in
            guard present != isPresent else { return }
            isPresent = present
            host.enqueueAfterUpdate { changed(present) }
        }
        observer.isEager = true
    }
}
#endif
