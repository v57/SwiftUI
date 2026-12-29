import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A modal or anchored presentation shown in the host's presentation layer (above the root view).
/// Presentations are rendered with SwiftUI views, so every backend gets them for free.
@MainActor
final class PresentationEntry {
    enum Kind: Equatable {
        case sheet
        case fullScreenCover
        case alert
        case confirmationDialog
        case popover
        case menu
        /// `_windowCover`: above every other presentation, whichever came first.
        case windowCover
    }

    let id: Int
    let kind: Kind
    /// Builds the presented content (with the presenter's environment).
    let make: @MainActor (_ViewInputs) -> _ViewOutputs
    let environment: Attribute<EnvironmentValues>
    /// Presenter frame in host coordinates (anchored presentations).
    let anchor: Attribute<CGRect>?
    /// For a presenter inside another presentation (a picker's menu in a sheet), its frame as of the last update:
    /// the presentation layer lays out both, so reading `anchor` while placing the menu would be a cycle. Nil until
    /// the first update has measured it.
    var deferredAnchor: Attribute<CGRect?>?
    let dismiss: @MainActor () -> Void
    #if os(iOS)
    /// The side of the anchor a popover is on
    var arrowEdge = Edge.top
    /// The bar item it points at, for the backend
    weak var anchorItem: AnyObject?
    #endif
    /// The content's `PresentationAppearance` (observed by the chrome): blocks or confirms
    /// interactive dismissal, sets background, corner radius and sizing.
    let appearanceBox = _PresentationAppearanceBox()
    var appearance: PresentationAppearance { appearanceBox.appearance }
    /// A sheet's toolbar items (`.toolbar` in its content): shown along the sheet's bottom edge, as on macOS,
    /// rather than in the window's toolbar.
    let toolbar: Attribute<[ToolbarEntry]>
    #if os(iOS)
    /// Its content's title, along its top
    let title: Attribute<Text?>
    #endif

    /// Escape key / click outside: honors `interactiveDismissDisabled` and
    /// `dismissalConfirmationDialog`.
    func interactiveDismiss() {
        if let confirm = appearance.dismissConfirmation { confirm(); return }
        if appearance.isInteractiveDismissDisabled { return }
        dismiss()
    }

    init(id: Int, kind: Kind, subgraph: Subgraph, environment: Attribute<EnvironmentValues>, anchor: Attribute<CGRect>?, dismiss: @escaping @MainActor () -> Void, make: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) {
        toolbar = Attribute(subgraph, value: [], isEqual: { $0 == $1 })
        #if os(iOS)
        title = Attribute(subgraph, value: nil, isEqual: { $0 == $1 })
        #endif
        self.id = id
        self.kind = kind
        self.environment = environment
        self.anchor = anchor
        self.dismiss = dismiss
        self.make = make
    }
}

@MainActor
final class PresentationRegistry {
    let entries: Attribute<[PresentationEntry]>
    /// One count for all: a bar item's presentations are another graph's.
    private static var nextID = 0

    init(subgraph: Subgraph) {
        entries = Attribute(subgraph, value: [], isEqual: { lhs, rhs in lhs.map(\.id) == rhs.map(\.id) })
    }

    func makeID() -> Int {
        Self.nextID += 1
        return Self.nextID
    }

    func present(_ entry: PresentationEntry) {
        guard !(entries.peekValue ?? []).contains(where: { $0.id == entry.id }) else { return }
        let shown = entries.peekValue ?? []
        // At once: what a cover hides must not show through while it comes in.
        if entry.kind == .windowCover { return entries.setValue(shown + [entry]) }
        withAnimation(.easeOut(duration: 0.18)) {
            entries.setValue(shown.filter { $0.kind != .windowCover } + [entry] + shown.filter { $0.kind == .windowCover })
        }
    }

    func remove(id: Int) {
        guard let entry = (entries.peekValue ?? []).first(where: { $0.id == id }) else { return }
        withAnimation(entry.kind == .windowCover ? nil : .easeIn(duration: 0.12)) {
            entries.setValue((entries.peekValue ?? []).filter { $0.id != id })
        }
    }

    var top: PresentationEntry? { entries.peekValue?.last }
    /// Whether a `_windowCover` hides the window's views and its other presentations.
    var isCovered: Bool { top?.kind == .windowCover }
}

extension _ViewInputs {
    /// Registers a presentation driven by `isPresented` (evaluated in an eager observer).
    func makePresentation(
        kind: PresentationEntry.Kind,
        isPresented: @escaping @MainActor () -> Bool,
        setPresented: @escaping @MainActor (Bool) -> Void,
        onDismiss: @escaping @MainActor () -> Void = {},
        arrowEdge: Edge = .top,
        make: @escaping @MainActor (_ViewInputs) -> _ViewOutputs
    ) {
        let host = self.host
        let registry = host.presentations!
        let id = registry.makeID()
        let presenterEnvironment = environment
        let dismiss: @MainActor () -> Void = { setPresented(false) }
        let contentEnvironment = Attribute<EnvironmentValues>(subgraph) {
            var env = presenterEnvironment.value
            env.dismiss = DismissAction(action: dismiss)
            env.isPresented = true
            #if os(iOS)
            if let presenter = host.presenter {
                env._nativeDialogs = presenter.graph?.presentationHostDialogs
                presenter.restore(&env)
            }
            #endif
            if kind == .menu || kind == .alert || kind == .confirmationDialog {
                env.buttonDismissAction = dismiss
            }
            return env
        }
        // A view's geometry is its place in its scroll view's content, if it is in one.
        let geometry = self.geometry, spaces = coordinateSpaces
        #if os(iOS)
        let place = Attribute<CGPoint>(subgraph, value: .zero, isEqual: { $0 == $1 })
        #endif
        let frame = Attribute<CGRect>(subgraph, isEqual: { $0 == $1 }) {
            let offset = spaces?.globalOffset(inWindow: false) ?? .zero
            #if os(iOS)
            return geometry.value.frame.offsetBy(dx: offset.x + place.value.x, dy: offset.y + place.value.y)
            #else
            return geometry.value.frame.offsetBy(dx: offset.x, dy: offset.y)
            #endif
        }
        let entry = PresentationEntry(id: id, kind: kind, subgraph: subgraph, environment: contentEnvironment, anchor: frame, dismiss: dismiss, make: make)
        #if os(iOS)
        entry.arrowEdge = arrowEdge
        #endif
        if kind == .popover || kind == .menu, AnyAttribute.withoutDependencies({ presenterEnvironment.value.isPresented }) {
            let deferred = Attribute<CGRect?>(subgraph, value: nil, isEqual: { $0 == $1 })
            entry.deferredAnchor = deferred
            frame.order = depth
            frame.onChange = { value in host.enqueueAfterUpdate { deferred.setValue(value) } }
            frame.isEager = true
        }
        // Observed: `isPresented` often reads a binding into an `@Observable` model (`$model.isShown`), which changes
        // without the presenter's body running again.
        let observer = makeObservedAttribute(subgraph, of: Bool.self, isEqual: { $0 == $1 }) { isPresented() }
        observer.order = depth
        var wasPresented = false
        observer.onChange = { presented in
            host.enqueueAfterUpdate {
                #if os(iOS)
                if let presenter = host.presenter, let registry = presenter.graph?.presentations {
                    if presented {
                        place.setValue(presenter.place())
                        entry.anchorItem = presenter.item
                        registry.present(entry)
                    } else {
                        registry.remove(id: id)
                        if wasPresented { onDismiss() }
                    }
                    wasPresented = presented
                    return
                }
                #endif
                if presented {
                    registry.present(entry)
                } else {
                    registry.remove(id: id)
                    if wasPresented { onDismiss() }
                }
                wasPresented = presented
            }
        }
        observer.isEager = true
        subgraph.onDestroy { [weak host] in
            #if os(iOS)
            if let presenter = host?.presenter, let graph = presenter.graph { return graph.enqueueAfterUpdate { graph.presentations.remove(id: id) } }
            #endif
            host?.enqueueAfterUpdate { registry.remove(id: id) }
        }
    }
}

struct ButtonDismissKey: EnvironmentKey { static let defaultValue: (@MainActor () -> Void)? = nil }

extension EnvironmentValues {
    /// Inside menus, alerts and dialogs, buttons dismiss the presentation after their action.
    var buttonDismissAction: (@MainActor () -> Void)? {
        get { self[ButtonDismissKey.self] }
        set { self[ButtonDismissKey.self] = newValue }
    }
}

// MARK: - Presentation layer

/// Root of the presentation tree (one per host, above the root view).
struct _PresentationLayer: View {
    var body: Never { primitiveBody(Self.self) }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let registry = inputs.host.presentations!
        let parent = inputs.subgraph
        let attribute = Attribute<ViewList>(inputs.subgraph, isEqual: ViewList.isStructurallyEqual) {
            let entries = registry.entries.value
            return ViewList(nodes: entries.map { entry in
                .nested(.explicit(AnyHashable(entry.id)), ViewList(element: ViewListElement { placement in
                    var inputs = placement
                    #if os(iOS)
                    // What the presenter is in, the presentation isn't.
                    let environment = entry.environment
                    inputs.environment = Attribute<EnvironmentValues>(placement.subgraph) {
                        var values = environment.value
                        values.horizontalSizeClass = values._windowWidthClass
                        values._isUnderLargeTitle = false
                        values.isSidebarColumn = false
                        values._isContentColumn = false
                        values._isOnGround = true
                        return values
                    }
                    #else
                    inputs.environment = entry.environment
                    #endif
                    let chrome = Attribute<_PresentationChrome>(placement.subgraph) {
                        // Only anchored presentations read the presenter's frame (a presenter
                        // inside another presentation lives in this layer).
                        _PresentationChrome(
                            entry: entry,
                            anchor: entry.kind == .popover || entry.kind == .menu
                                ? entry.deferredAnchor.map { $0.value } ?? entry.anchor?.value : nil,
                            isCovered: registry.entries.value.last !== entry)
                    }
                    return _PresentationChrome._makeView(view: _GraphValue(chrome), inputs: inputs)
                }))
            })
        }
        _ = parent
        return inputs.makeLayoutContainer(layout: inputs.constant(_ZStackLayout(alignment: .topLeading)), list: ViewList(nodes: [.dynamic(nil, attribute)]))
    }
}

/// Content of an entry (calls the presenter's builder).
struct _PresentationContent: View {
    let entry: PresentationEntry
    var body: Never { primitiveBody(Self.self) }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let entry = AnyAttribute.withoutDependencies { view.attribute.value.entry }
        var contentInputs = inputs.requesting(PresentationAppearanceKey.self)
        let isSheet = entry.kind == .sheet || entry.kind == .fullScreenCover
        if isSheet { contentInputs = contentInputs.requesting(ToolbarItemsKey.self) }
        #if os(iOS)
        if isSheet { contentInputs = contentInputs.requesting(NavigationTitleKey.self) }
        if entry.kind == .sheet {
            let environment = inputs.environment
            contentInputs.navigationBarMargin = AnyAttribute.withoutDependencies { environment.value._windowWidthClass } == .regular ? 10 : 16
        }
        // Shown in a window part of its own
        if entry.kind == .popover { contentInputs.safeArea = nil }
        if entry.kind == .sheet, let safeArea = inputs.safeArea {
            // Only its bottom reaches the screen's edge.
            contentInputs.safeArea = Attribute<SafeArea>(inputs.subgraph, isEqual: { $0 == $1 }) {
                var area = safeArea.value
                area.insets.container = EdgeInsets(top: 0, leading: 0, bottom: area.insets.container.bottom, trailing: 0)
                return area
            }
        }
        #endif
        var outputs = entry.make(contentInputs)
        let host = inputs.host
        if let appearance = outputs.preferences.attribute(for: PresentationAppearanceKey.self, in: inputs.subgraph) {
            let observer = Attribute<PresentationAppearance>(inputs.subgraph, isEqual: { $0 == $1 }) { appearance.value }
            observer.onChange = { value in host.enqueueAfterUpdate { entry.appearanceBox.appearance = value } }
            observer.isEager = true
        }
        #if os(iOS)
        if isSheet {
            if let title = outputs.preferences.attribute(for: NavigationTitleKey.self, in: inputs.subgraph) {
                let observer = Attribute<Text?>(inputs.subgraph, isEqual: { $0 == $1 }) { title.value }
                observer.onChange = { value in host.enqueueAfterUpdate { entry.title.setValue(value) } }
                observer.isEager = true
            }
            if inputs.requests(NavigationTitleKey.self) {
                outputs.preferences[NavigationTitleKey.self] = Attribute(inputs.subgraph, value: nil, isEqual: { $0 == $1 })
            }
        }
        #endif
        if isSheet {
            // The sheet shows its own toolbar items (`_SheetActionBar`); the window's toolbar doesn't get them.
            if let items = outputs.preferences.attribute(for: ToolbarItemsKey.self, in: inputs.subgraph) {
                let observer = Attribute<[ToolbarEntry]>(inputs.subgraph, isEqual: { $0 == $1 }) { items.value }
                observer.onChange = { value in host.enqueueAfterUpdate { entry.toolbar.setValue(value) } }
                observer.isEager = true
            }
            if inputs.requests(ToolbarItemsKey.self) {
                outputs.preferences[ToolbarItemsKey.self] = Attribute(inputs.subgraph, value: [], isEqual: { $0 == $1 })
            }
        }
        return outputs
    }
}

extension _PresentationContent: _GraphComparable {
    nonisolated static func _isIdentical(_ lhs: _PresentationContent, _ rhs: _PresentationContent) -> Bool {
        _onMainActor { lhs.entry === rhs.entry }
    }
}

struct _PresentationChrome: View {
    let entry: PresentationEntry
    let anchor: CGRect?
    /// Under another presentation: a screen reader doesn't read it.
    var isCovered = false
    #if os(iOS)
    @Environment(\._nativeDialogs) private var dialogs
    #endif

    var body: some View {
        chrome.accessibilityHidden(isCovered).accessibilityAddTraits(.isModal)
    }

    @ViewBuilder private var chrome: some View {
        let entry = self.entry
        let appearance = entry.appearanceBox.appearance
        let radius = appearance.cornerRadius ?? 10
        switch entry.kind {
        #if os(iOS)
        case .sheet: _TouchSheet(entry: entry)
        case .fullScreenCover:
            _PresentationContent(entry: entry).frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\._isOnGround, appearance.background != nil)
            .background { Rectangle().fill(appearance.background ?? AnyShapeStyle(BackgroundStyle())).ignoresSafeArea() }
            .transition(.move(edge: .bottom))
        #else
        case .sheet:
            let actions = entry.toolbar.value.filter { !$0.isSidebarItem && $0.search == nil && $0.placement != .principal }
            ZStack {
                Color.black.opacity(0.25)
                VStack(spacing: 0) {
                    _PresentationContent(entry: entry)
                    if !actions.isEmpty { _SheetActionBar(items: actions) }
                }
                    .frame(minWidth: appearance.sizing.minimumSize.width, idealWidth: appearance.sizing.idealSize?.width,
                           minHeight: appearance.sizing.minimumSize.height, idealHeight: appearance.sizing.idealSize?.height)
                    .background(RoundedRectangle(cornerRadius: radius).fill(appearance.background ?? AnyShapeStyle(Color.dialogBackground)))
                    .clipShape(RoundedRectangle(cornerRadius: radius))
                    .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
                    .padding(40)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        case .fullScreenCover:
            let actions = entry.toolbar.value.filter { !$0.isSidebarItem && $0.search == nil && $0.placement != .principal }
            VStack(spacing: 0) {
                _PresentationContent(entry: entry).frame(maxWidth: .infinity, maxHeight: .infinity)
                if !actions.isEmpty { _SheetActionBar(items: actions) }
            }
            .background(Rectangle().fill(appearance.background ?? AnyShapeStyle(BackgroundStyle())))
            .transition(.move(edge: .bottom))
        #endif
        case .windowCover:
            _PresentationContent(entry: entry)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .transition(.identity)
        #if os(iOS)
        case .alert where dialogs != nil, .confirmationDialog where dialogs != nil:
            if let dialogs { _NativeDialogPresenter(entry: entry, host: dialogs) }
        case .popover: _TouchPopover(entry: entry, anchor: anchor)
        #endif
        case .alert, .confirmationDialog:
            ZStack {
                Color.black.opacity(0.2).ignoresSafeArea()
                _PresentationContent(entry: entry)
                    .padding(20)
                    .frame(width: 280)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.dialogBackground))
                    .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        case .popover, .menu:
            // A deferred anchor not measured yet: shown once it is (the next update), not at the corner.
            let measuring = anchor == nil && entry.deferredAnchor != nil
            // Content with a background of its own (`presentationBackground(.clear)`) draws the whole card.
            let isCard = appearance.background == nil
            _AnchoredLayout(anchor: anchor ?? .zero, gap: entry.kind == .menu ? 2 : 8) {
                Color.clear.contentShape(Rectangle()).onTapGesture { entry.interactiveDismiss() }.ignoresSafeArea()
                _PresentationContent(entry: entry)
                    .padding(!isCard ? 0 : entry.kind == .menu ? 4 : 12)
                    .background(RoundedRectangle(cornerRadius: 8).fill(appearance.background ?? AnyShapeStyle(Color.dialogBackground)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isCard ? Color.separator : .clear))
                    .shadow(color: .black.opacity(isCard ? 0.25 : 0), radius: 10, y: 4)
                    .opacity(measuring ? 0 : 1)
            }
        }
    }
}

/// A sheet's toolbar items along its bottom edge, as macOS shows them: other items leading, then destructive,
/// cancellation and confirmation actions trailing.
struct _SheetActionBar: View {
    let items: [ToolbarEntry]

    private static let trailing: [ToolbarItemPlacement] = [.destructiveAction, .cancellationAction, .confirmationAction]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(items.filter { !Self.trailing.contains($0.placement) }, id: \.id) { item($0) }
            Spacer(minLength: 0)
            ForEach(Self.trailing, id: \.self) { placement in
                ForEach(items.filter { $0.placement == placement }, id: \.id) { item($0) }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func item(_ entry: ToolbarEntry) -> some View {
        entry.content.environment(\.self, entry.environment)
    }
}

extension _PresentationChrome: _GraphComparable {
    nonisolated static func _isIdentical(_ lhs: _PresentationChrome, _ rhs: _PresentationChrome) -> Bool {
        _onMainActor { lhs.entry === rhs.entry && lhs.anchor == rhs.anchor && lhs.isCovered == rhs.isCovered }
    }
}

/// Fills the layer with the first subview (backdrop) and places the second below (or above) the
/// anchor rectangle, clamped to the layer bounds.
struct _AnchoredLayout: Layout, Equatable {
    let anchor: CGRect
    let gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 400, height: 400))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        guard subviews.count == 2 else { return }
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        var size = subviews[1].sizeThatFits(ProposedViewSize(width: min(bounds.width - 16, 420), height: nil))
        // Taller than the window: it gets the window's height, to scroll in.
        if size.height > bounds.height - 16 {
            size = subviews[1].sizeThatFits(ProposedViewSize(width: min(bounds.width - 16, 420), height: bounds.height - 16))
        }
        var x = anchor.midX - size.width / 2
        if size.width < anchor.width + 40 { x = anchor.minX }
        x = min(max(bounds.minX + 8, x), bounds.maxX - size.width - 8)
        var y = anchor.maxY + gap
        if y + size.height > bounds.maxY - 8, anchor.minY - gap - size.height > bounds.minY { y = anchor.minY - gap - size.height }
        y = max(bounds.minY + 8, min(y, bounds.maxY - size.height - 8))
        subviews[1].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
    }
}

// MARK: - Presentation modifiers

public struct _SheetModifier<SheetContent: View>: ViewModifier {
    let isPresented: Binding<Bool>
    let onDismiss: (() -> Void)?
    let content: () -> SheetContent
    let kind: PresentationEntry.Kind
    var arrowEdge = Edge.top
    public typealias Body = Never

    public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        let outputs = body(inputs)
        let source = modifier.attribute
        let (kind, arrowEdge) = AnyAttribute.withoutDependencies { (source.value.kind, source.value.arrowEdge) }
        inputs.makePresentation(
            kind: kind,
            isPresented: { source.value.isPresented.wrappedValue },
            setPresented: { value in AnyAttribute.withoutDependencies { source.value.isPresented.wrappedValue = value } },
            onDismiss: { AnyAttribute.withoutDependencies { source.peekValue?.onDismiss?() } },
            arrowEdge: arrowEdge
        ) { inputs in
            let content = Attribute<SheetContent>(inputs.subgraph)
            content.setRule { [unowned content] in
                let builder = source.value.content
                return observingChanges(invalidating: content) { builder() }
            }
            return SheetContent._makeView(view: _GraphValue(content), inputs: inputs)
        }
        return outputs
    }
}

extension View {
    public func sheet<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) -> some View {
        modifier(_SheetModifier(isPresented: isPresented, onDismiss: onDismiss, content: content, kind: .sheet))
    }

    public func sheet<Item: Identifiable, Content: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        let presented = Binding<Bool>(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
        return modifier(_SheetModifier(isPresented: presented, onDismiss: onDismiss, content: {
            Group { if let value = item.wrappedValue { content(value) } }
        }, kind: .sheet))
    }

    /// Covers all of the window, its toolbar (Android's app bar) too.
    public func fullScreenCover<Content: View>(isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) -> some View {
        modifier(_SheetModifier(isPresented: isPresented, onDismiss: onDismiss, content: content, kind: .fullScreenCover))
            .toolbar(isPresented.wrappedValue ? .hidden : .automatic, for: .automatic)
    }

    public func fullScreenCover<Item: Identifiable, Content: View>(item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        let presented = Binding<Bool>(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
        return fullScreenCover(isPresented: presented, onDismiss: onDismiss) {
            Group { if let value = item.wrappedValue { content(value) } }
        }
    }

    /// Not in Apple's SwiftUI, whose apps put a window of their own above the scene's for this: covers the window and
    /// everything it presents (sheets, menus, alerts, those that come later too), at once, while `isPresented`. What is
    /// under it gets no touches, keys or shortcuts, and screen readers don't read it. For an app's lock screen.
    public func _windowCover<Content: View>(isPresented: Bool, @ViewBuilder content: @escaping () -> Content) -> some View {
        accessibilityHidden(isPresented)
            .modifier(_SheetModifier(isPresented: .constant(isPresented), onDismiss: nil, content: content, kind: .windowCover))
            .toolbar(isPresented ? .hidden : .automatic, for: .automatic)
    }

    public func popover<Content: View>(isPresented: Binding<Bool>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds), arrowEdge: Edge = .top, @ViewBuilder content: @escaping () -> Content) -> some View {
        modifier(_SheetModifier(isPresented: isPresented, onDismiss: nil, content: content, kind: .popover, arrowEdge: arrowEdge))
    }

    public func popover<Item: Identifiable, Content: View>(item: Binding<Item?>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds), arrowEdge: Edge = .top, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        let presented = Binding<Bool>(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
        return modifier(_SheetModifier(isPresented: presented, onDismiss: nil, content: {
            Group { if let value = item.wrappedValue { content(value) } }
        }, kind: .popover, arrowEdge: arrowEdge))
    }

    public func alert<A: View>(_ title: Text, isPresented: Binding<Bool>, @ViewBuilder actions: @escaping () -> A) -> some View {
        modifier(_SheetModifier(isPresented: isPresented, onDismiss: nil, content: {
            _DialogContent(title: title, message: nil, actions: AnyView(actions()), vertical: false)
        }, kind: .alert))
    }

    public func alert<A: View, M: View>(_ title: Text, isPresented: Binding<Bool>, @ViewBuilder actions: @escaping () -> A, @ViewBuilder message: @escaping () -> M) -> some View {
        modifier(_SheetModifier(isPresented: isPresented, onDismiss: nil, content: {
            _DialogContent(title: title, message: AnyView(message()), actions: AnyView(actions()), vertical: false)
        }, kind: .alert))
    }

    @_disfavoredOverload public func alert<S: StringProtocol, A: View>(_ title: S, isPresented: Binding<Bool>, @ViewBuilder actions: @escaping () -> A) -> some View {
        alert(Text(title), isPresented: isPresented, actions: actions)
    }

    @_disfavoredOverload public func alert<S: StringProtocol, A: View, M: View>(_ title: S, isPresented: Binding<Bool>, @ViewBuilder actions: @escaping () -> A, @ViewBuilder message: @escaping () -> M) -> some View {
        alert(Text(title), isPresented: isPresented, actions: actions, message: message)
    }

    #if os(iOS)
    public func presentationDetents(_ detents: Set<PresentationDetent>) -> some View { _presentationAppearance { $0.detents = detents } }
    public func presentationDetents(_ detents: Set<PresentationDetent>, selection: Binding<PresentationDetent>) -> some View {
        _presentationAppearance {
            $0.detents = detents
            $0.selectedDetent = selection
        }
    }
    public func presentationDragIndicator(_ visibility: Visibility) -> some View { _presentationAppearance { $0.dragIndicator = visibility } }
    #else
    public func presentationDetents(_ detents: Set<PresentationDetent>) -> some View { self }
    public func presentationDetents(_ detents: Set<PresentationDetent>, selection: Binding<PresentationDetent>) -> some View { self }
    public func presentationDragIndicator(_ visibility: Visibility) -> some View { self }
    #endif
}

public enum Visibility: Hashable, Sendable { case automatic, visible, hidden }
public struct PresentationDetent: Hashable, Sendable {
    enum Kind: Hashable, Sendable { case medium, large, height(CGFloat), fraction(CGFloat) }
    let kind: Kind
    public static let medium = PresentationDetent(kind: .medium)
    public static let large = PresentationDetent(kind: .large)
    public static func height(_ height: CGFloat) -> PresentationDetent { PresentationDetent(kind: .height(height)) }
    public static func fraction(_ fraction: CGFloat) -> PresentationDetent { PresentationDetent(kind: .fraction(fraction)) }
}

public enum PopoverAttachmentAnchor: Sendable {
    case rect(Anchor<CGRect>.Source)
    case point(UnitPoint)
}

extension Anchor.Source: @unchecked Sendable {}

struct _DialogContent: View {
    let title: Text
    let message: AnyView?
    let actions: AnyView
    let vertical: Bool
    var titleVisibility = Visibility.automatic
    #if os(iOS)
    @Environment(\._collectsMenu) private var isCollected
    #endif
    @Environment(\.dialogIcon) private var icon
    @Environment(\.dialogSeverity) private var severity
    @Environment(\.dialogSuppression) private var suppression

    var body: some View {
        #if os(iOS)
        if isCollected {
            VStack {
                _MenuItemSource(.group) { EmptyView() } items: { if !vertical || titleVisibility == .visible { title } }
                _MenuItemSource(.group) { EmptyView() } items: { message }
                _MenuItemSource(.group) { EmptyView() } items: { actions }
            }
        } else { card }
        #else
        card
        #endif
    }

    private var card: some View {
        VStack(spacing: 12) {
            if icon != nil || severity == .critical {
                ZStack(alignment: .bottomTrailing) {
                    (icon ?? Image(systemName: "app.dashed")).resizable().scaledToFit().frame(width: 56, height: 56)
                    if severity == .critical {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 22)).foregroundStyle(Color.yellow)
                    }
                }
            }
            title.font(.headline).multilineTextAlignment(.center)
            if let message {
                message.font(.callout).multilineTextAlignment(.center)
            }
            if let suppression {
                Toggle(isOn: suppression.binding) { suppression.label.font(.callout) }
                    .toggleStyle(.checkbox)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if vertical {
                VStack(spacing: 6) { actions }.buttonStyle(.bordered).frame(maxWidth: .infinity)
            } else {
                #if os(iOS)
                HStack(spacing: 8) { actions }.buttonStyle(.bordered).controlSize(.large).buttonSizing(.flexible)
                #else
                HStack(spacing: 8) { actions }
                #endif
            }
        }
    }
}

// MARK: - Menu

public struct Menu<Label: View, Content: View>: View {
    let label: Label
    let content: Content
    let primaryAction: (@MainActor () -> Void)?
    @State private var isPresented = false
    @Environment(\.menuIsBorderless) private var isBorderless
    @Environment(\.menuIndicatorVisibility) private var indicator
    @Environment(\.buttonStyle) private var buttonStyle
    @Environment(\.customButtonStyle) private var customStyle
    @Environment(\.customMenuStyle) private var customMenuStyle
    #if os(iOS)
    @Environment(\._collectsMenu) private var collectsMenu
    #endif
    /// Menus created from a style configuration render natively (not through the style again).
    var fromConfiguration = false

    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.content = content()
        self.label = label()
        self.primaryAction = nil
    }

    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label, primaryAction: @escaping @MainActor () -> Void) {
        self.content = content()
        self.label = label()
        self.primaryAction = primaryAction
    }

    public var body: some View {
        #if os(iOS)
        if collectsMenu {
            _MenuItemSource(.submenu) { label } items: { content }
        } else { shown }
        #else
        shown
        #endif
    }

    @ViewBuilder private var shown: some View {
        if !fromConfiguration, let customMenuStyle {
            customMenuStyle.make(MenuStyleConfiguration(label: _StyleContent(label), content: _StyleContent(content)))
        } else {
            nativeMenu
        }
    }

    #if os(iOS)
    private var nativeMenu: some View {
        Button { primaryAction?() } label: { menuLabel }
            .modifier(_OptionalBorderless(isBorderless: isBorderless && customStyle == nil && buttonStyle != .plain))
            .modifier(_NativeMenuModifier(opensOnTap: true, primaryAction: primaryAction, items: { content }))
    }
    #else
    private var nativeMenu: some View {
        Button {
            if let primaryAction { primaryAction() } else { isPresented = true }
        } label: {
            menuLabel
        }
        .modifier(_OptionalBorderless(isBorderless: isBorderless && customStyle == nil && buttonStyle != .plain))
        .modifier(_SheetModifier(isPresented: $isPresented, onDismiss: nil, content: {
            _MenuItems(content: content)
        }, kind: .menu))
    }
    #endif

    /// macOS SwiftUI: with a plain or custom button style the menu is just its label, drawn by that
    /// style; borderless buttons add the indicator; otherwise it is a pull-down button showing the
    /// label's title and symbol, filling the proposed width (its label's own layout is ignored).
    @ViewBuilder private var menuLabel: some View {
        if customStyle != nil || buttonStyle == .plain {
            label
        } else if buttonStyle == .borderless && !isBorderless {
            // Unlike borderless buttons, the menu's label keeps the primary color.
            HStack(spacing: 9) {
                label
                if indicator != .hidden { _MenuIndicator() }
            }
            .foregroundStyle(.primary)
        } else {
            #if os(iOS)
            label
            #else
            let (title, symbol) = MenuItems.title(of: label)
            HStack(spacing: 0) {
                if let symbol {
                    _SwiftUICore.Label(title, systemImage: symbol)
                } else {
                    Text(title)
                }
                Spacer(minLength: 6.5)
                if indicator != .hidden { _MenuIndicator() }
            }
            .lineLimit(1)
            #endif
        }
    }
}

struct _MenuIndicator: View {
    var body: some View {
        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
    }
}

extension Menu where Label == MenuStyleConfiguration.Label, Content == MenuStyleConfiguration.Content {
    /// A native menu from a style configuration (inside custom menu styles).
    public init(_ configuration: MenuStyleConfiguration) {
        self.init(content: { configuration.content }, label: { configuration.label })
        self.fromConfiguration = true
    }
}

extension EnvironmentValues {
    var customMenuStyle: _AnyStyle<MenuStyleConfiguration>? { self[style: MenuStyleConfiguration.self] }
}

extension Menu where Label == Text {
    public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(titleKey) }
    }

    public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content, primaryAction: @escaping @MainActor () -> Void) {
        self.init(content: content, label: { Text(titleKey) }, primaryAction: primaryAction)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content, primaryAction: @escaping @MainActor () -> Void) {
        self.init(content: content, label: { Text(title) }, primaryAction: primaryAction)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(title) }
    }
}

extension Menu where Label == _SwiftUICore.Label<Text, Image> {
    public init(_ titleKey: LocalizedStringKey, systemImage: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { _SwiftUICore.Label(titleKey, systemImage: systemImage) }
    }

    public init(_ titleKey: LocalizedStringKey, systemImage: String, @ViewBuilder content: () -> Content, primaryAction: @escaping @MainActor () -> Void) {
        self.init(content: content, label: { _SwiftUICore.Label(titleKey, systemImage: systemImage) }, primaryAction: primaryAction)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, systemImage: String, @ViewBuilder content: () -> Content, primaryAction: @escaping @MainActor () -> Void) {
        self.init(content: content, label: { _SwiftUICore.Label(title, systemImage: systemImage) }, primaryAction: primaryAction)
    }

    @_disfavoredOverload public init<S: StringProtocol>(_ title: S, systemImage: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { _SwiftUICore.Label(title, systemImage: systemImage) }
    }
}

struct _MenuItems<Content: View>: View {
    let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .buttonStyle(_MenuItemButtonStyle())
            .frame(minWidth: 140, alignment: .leading)
    }
}

struct _MenuItemButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(configuration.isPressed ? Color.accentColor : Color.clear))
            .foregroundStyle(configuration.isPressed ? Color.white : Color.primary)
    }
}

public struct _ContextMenuModifier<MenuContent: View>: ViewModifier {
    let menu: () -> MenuContent
    #if os(iOS)
    var preview: (@MainActor () -> AnyView)?

    public func body(content: Content) -> some View {
        content.modifier(_NativeMenuModifier(preview: preview, items: menu))
    }
    #else
    @State private var isPresented = false

    public func body(content: Content) -> some View {
        content
            .modifier(_SecondaryClickModifier { _ in isPresented = true })
            .modifier(_SheetModifier(isPresented: $isPresented, onDismiss: nil, content: { _MenuItems(content: menu()) }, kind: .menu))
    }
    #endif
}

struct _SecondaryClickModifier: PlatformEffectModifier {
    static var hasActions: Bool { true }
    let action: @MainActor (CGPoint?) -> Void
    static var pathComponent: String { "contextMenu" }
    func effect(size: CGSize) -> DisplayEffect { .opacity(1) }
    func actions(modifier: Attribute<Self>) -> RenderActions {
        var actions = RenderActions()
        actions.secondaryClick = { [weak modifier] point in
            guard let modifier else { return }
            AnyAttribute.withoutDependencies { modifier.value.action(point) }
        }
        return actions
    }
}

extension View {
    public func contextMenu<M: View>(@ViewBuilder menuItems: @escaping () -> M) -> some View {
        modifier(_ContextMenuModifier(menu: menuItems))
    }

    /// `preview` shows above the menu in place of the view (iOS; elsewhere menus have no preview).
    public func contextMenu<M: View, P: View>(@ViewBuilder menuItems: @escaping () -> M, @ViewBuilder preview: @escaping () -> P) -> some View {
        #if os(iOS)
        modifier(_ContextMenuModifier(menu: menuItems, preview: { AnyView(preview()) }))
        #else
        modifier(_ContextMenuModifier(menu: menuItems))
        #endif
    }

    /// What opens a context menu (a secondary click, a long press where there is only touch), for a menu the app draws
    /// itself. The point is in the view's coordinates; nil when the backend doesn't know it.
    public func _onSecondaryClick(perform action: @escaping @MainActor (CGPoint?) -> Void) -> some View {
        modifier(_SecondaryClickModifier(action: action))
    }
}

/// `.menuStyle(.borderlessButton)`: the menu's button has no bezel.
struct _OptionalBorderless: ViewModifier {
    let isBorderless: Bool
    func body(content: Content) -> some View {
        if isBorderless { content.buttonStyle(.borderless) } else { content }
    }
}

// MARK: - Legacy Alert / ActionSheet values

/// Mirrors the pre-iOS 15 `Alert` value (shown with the modern alert presentation).
public struct Alert {
    public struct Button {
        enum Role { case `default`, cancel, destructive }
        let label: Text
        let role: Role
        let action: (@MainActor () -> Void)?

        public static func `default`(_ label: Text, action: (@MainActor () -> Void)? = {}) -> Button { Button(label: label, role: .default, action: action) }
        public static func cancel(_ label: Text, action: (@MainActor () -> Void)? = {}) -> Button { Button(label: label, role: .cancel, action: action) }
        public static func cancel(_ action: (@MainActor () -> Void)? = {}) -> Button { Button(label: Text("Cancel"), role: .cancel, action: action) }
        public static func destructive(_ label: Text, action: (@MainActor () -> Void)? = {}) -> Button { Button(label: label, role: .destructive, action: action) }
    }

    let title: Text
    let message: Text?
    let buttons: [Button]

    public init(title: Text, message: Text? = nil, dismissButton: Button? = nil) {
        self.title = title
        self.message = message
        self.buttons = [dismissButton ?? .default(Text("OK"))]
    }

    public init(title: Text, message: Text? = nil, primaryButton: Button, secondaryButton: Button) {
        self.title = title
        self.message = message
        self.buttons = [primaryButton, secondaryButton]
    }

    @MainActor @ViewBuilder var actions: some View {
        ForEach(buttons.indices, id: \.self) { index in
            let button = buttons[index]
            _SwiftUICore.Button(role: button.role == .cancel ? .cancel : button.role == .destructive ? .destructive : nil) {
                button.action?()
            } label: {
                button.label
            }
        }
    }
}

public struct ActionSheet {
    let alert: Alert
    public init(title: Text, message: Text? = nil, buttons: [Alert.Button] = [.cancel()]) {
        var alert = Alert(title: title, message: message)
        alert = Alert(title: title, message: message, buttons: buttons)
        self.alert = alert
    }
}

extension Alert {
    init(title: Text, message: Text?, buttons: [Button]) {
        self.title = title
        self.message = message
        self.buttons = buttons
    }
}

extension View {
    public func alert(isPresented: Binding<Bool>, content: () -> Alert) -> some View {
        let alert = content()
        return self.alert(alert.title, isPresented: isPresented) {
            alert.actions
        } message: {
            if let message = alert.message { message }
        }
    }

    public func alert<Item: Identifiable>(item: Binding<Item?>, content: @escaping (Item) -> Alert) -> some View {
        let isPresented = Binding<Bool>(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
        let alert = item.wrappedValue.map(content)
        return self.alert(alert?.title ?? Text(""), isPresented: isPresented) {
            if let alert { alert.actions }
        } message: {
            if let message = alert?.message { message }
        }
    }

    public func actionSheet(isPresented: Binding<Bool>, content: () -> ActionSheet) -> some View {
        alert(isPresented: isPresented) { content().alert }
    }
}
