#if os(iOS)
import Foundation
import CoreGraphics

// A split view beside its columns, as on iPad. Measured from SwiftUI's on iPadOS 26.

private struct ContentColumnKey: EnvironmentKey { static let defaultValue = false }
private struct WindowWidthClassKey: EnvironmentKey { static let defaultValue: UserInterfaceSizeClass? = nil }

extension EnvironmentValues {
    /// The window's own width class: a column's or a sheet's is compact in a wide window too.
    public var _windowWidthClass: UserInterfaceSizeClass? {
        get { self[WindowWidthClassKey.self] }
        set { self[WindowWidthClassKey.self] = newValue }
    }
    /// Inside a split view's middle column: its list has rows on the column's ground, with room around their lines.
    var _isContentColumn: Bool {
        get { self[ContentColumnKey.self] }
        set { self[ContentColumnKey.self] = newValue }
    }
}

/// The glass a sidebar is of: the thinnest blur with a tint that gives the ground's color behind it Apple's.
struct _SidebarGlass: View {
    var body: some View {
        Color.dynamic(Color.rgb(0.8, 0.843, 0.878, 0.37), Color.rgb(0.05, 0.102, 0.137, 0.325))
            .background(.ultraThinMaterial)
            .ignoresSafeArea()
    }
}

struct _TouchSplitColumns<Sidebar: View, Content: View, Detail: View>: View {
    let sidebar: Sidebar
    let content: Content?
    let detail: Detail
    let visibility: Binding<NavigationSplitViewVisibility>
    @State private var sidebarWidth: CGFloat?
    @State private var contentWidth: CGFloat = 340
    /// A hidden column stays, with what it keeps (its scroll position, its state); it counts as gone once it has been
    /// on the screen.
    @State private var sidebarWasShown = false
    @State private var contentWasShown = false
    /// `toolbar(removing: .sidebarToggle)` in the sidebar holds for the columns' bars too.
    @State private var removesToggle = false
    @Environment(\.navigationSplitViewStyle) private var style

    /// What of the columns shows in a window: the detail alone until there is room for more.
    struct Shown: Equatable {
        var sidebar: Bool
        var content: Bool
        var overlays: Bool
        /// What the app's binding becomes.
        var visibility: NavigationSplitViewVisibility
    }

    static func shown(_ visibility: NavigationSplitViewVisibility, in size: CGSize, hasContent: Bool, sidebarWidth: CGFloat, contentWidth: CGFloat, isProminent: Bool = false) -> Shown {
        let isWide = size.width > size.height
        guard hasContent else {
            switch visibility.choice {
            case .automatic: return Shown(sidebar: isWide, content: false, overlays: false, visibility: isWide ? .all : .automatic)
            case .detailOnly: return Shown(sidebar: false, content: false, overlays: false, visibility: .detailOnly)
            case .all, .doubleColumn: return Shown(sidebar: true, content: false, overlays: isProminent, visibility: .all)
            }
        }
        switch visibility.choice {
        case .automatic: return Shown(sidebar: false, content: isWide, overlays: false, visibility: .automatic)
        case .detailOnly: return Shown(sidebar: false, content: false, overlays: false, visibility: .detailOnly)
        case .doubleColumn: return Shown(sidebar: false, content: true, overlays: false, visibility: .doubleColumn)
        case .all: return Shown(sidebar: true, content: true, overlays: isProminent || size.width - sidebarWidth - contentWidth < 480, visibility: .all)
        }
    }

    var body: some View {
        let hasContent = content != nil
        let sidebarWidth = self.sidebarWidth ?? (hasContent ? 280 : 320)
        GeometryReader { geometry in
            let size = CGSize(width: geometry.size.width, height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom)
            let shown = Self.shown(visibility.wrappedValue, in: size, hasContent: hasContent, sidebarWidth: sidebarWidth, contentWidth: contentWidth, isProminent: style == .prominentDetail)
            ZStack(alignment: .leading) {
                columns(shown, sidebarWidth: sidebarWidth)
                if shown.sidebar, shown.overlays {
                    Color.black.opacity(0.2)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { toggle(shown, hasContent: hasContent) }
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
                Group {
                    sidebar
                        .environment(\.isSidebarColumn, true)
                        .frame(width: sidebarWidth)
                        .frame(maxHeight: .infinity)
                        .onPreferenceChange(ColumnWidthKey.self) { if let width = $0 { self.sidebarWidth = width } }
                        .onPreferenceChange(NavigationChromeKey.self) { removesToggle = $0.removesSidebarToggle }
                        .modifier(_ColumnBar(toggleSidebar: { toggle(shown, hasContent: hasContent) }, isSidebar: true))
                        .environment(\.horizontalSizeClass, .compact)
                        .background { _SidebarGlass() }
                        .modifier(_ColumnPresence(isShown: shown.sidebar, wasShown: $sidebarWasShown))
                        .offset(x: shown.sidebar ? 0 : -sidebarWidth - geometry.safeAreaInsets.leading - 20)
                }
            }
            // The app reads which columns there are; three don't fit beside each other in a narrow window at once.
            .onChange(of: !shown.overlays || isShowing ? shown.visibility : hasContent && style != .prominentDetail ? .doubleColumn : .detailOnly, initial: true) { _, now in
                if size.width > 0, now != visibility.wrappedValue { visibility.wrappedValue = now }
            }
        }
    }

    /// The sidebar's button was used: what it shows may lie over the columns.
    @State private var isShowing = false

    /// Between the detail alone and the columns, or the sidebar over them.
    private func toggle(_ shown: Shown, hasContent: Bool) {
        isShowing = !shown.sidebar
        withAnimation(.default) {
            visibility.wrappedValue = shown.sidebar ? (hasContent && shown.content ? .doubleColumn : .detailOnly) : hasContent && !shown.content ? .doubleColumn : .all
        }
    }

    private func columns(_ shown: Shown, sidebarWidth: CGFloat) -> some View {
        let hasContent = content != nil
        let beside = shown.sidebar && !shown.overlays ? sidebarWidth : 0
        let show: @MainActor () -> Void = { toggle(shown, hasContent: hasContent) }
        return HStack(spacing: 0) {
            if let content {
                content
                    .environment(\._isContentColumn, true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onPreferenceChange(ColumnWidthKey.self) { if let width = $0 { contentWidth = width } }
                    .modifier(_ColumnBar(toggleSidebar: shown.sidebar ? nil : show, removesToggle: removesToggle))
                    .environment(\.horizontalSizeClass, .compact)
                    // What it is over runs on under the sidebar.
                    .safeAreaPadding(.leading, beside)
                    .frame(width: contentWidth + beside)
                    .overlay(alignment: .trailing) { _SplitDivider().ignoresSafeArea().offset(x: 1) }
                    .modifier(_ColumnPresence(isShown: shown.content, wasShown: $contentWasShown))
                    .frame(width: shown.content ? contentWidth + beside + 1 : 0, alignment: shown.content ? .leading : .trailing)
            }
            // The column stays when its content is empty.
            ZStack { detail }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(_ColumnBar(toggleSidebar: shown.sidebar || shown.content ? nil : show, removesToggle: removesToggle, keepsRoom: shown.sidebar ? !removesToggle : true))
                .safeAreaPadding(.leading, shown.content ? 0 : beside)
        }
    }
}

/// A column out of sight takes no touches and says nothing.
private struct _ColumnPresence: ViewModifier {
    let isShown: Bool
    @Binding var wasShown: Bool

    func body(content: Content) -> some View {
        content
            .modifier(_ScreenPresenceScope(isTop: isShown || !wasShown))
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
            .onChange(of: isShown, initial: true) { _, now in if now { wasShown = true } }
    }
}

/// A column of a split view has a bar of its own; the first one on the screen has the sidebar's button.
struct _ColumnBar: ViewModifier {
    let toggleSidebar: (@MainActor () -> Void)?
    var isSidebar = false
    var removesToggle = false
    /// Its bar is there with nothing in it.
    var keepsRoom = false

    func body(content: Content) -> some View {
        content
            .transformPreference(NavigationChromeKey.self) { chrome in
                chrome.hasNavigation = true
                chrome.hasSidebar = toggleSidebar != nil
                chrome.isSidebarVisible = isSidebar
                chrome.toggleSidebar = toggleSidebar
                if removesToggle { chrome.removesSidebarToggle = true }
                if keepsRoom { chrome.wantsToolbar = true }
                if isSidebar, chrome.titleDisplayMode != .large { chrome.titleDisplayMode = .inline }
            }
            .modifier(_NavigationBar())
            .environment(\._isOnGround, true)
    }
}
#endif
