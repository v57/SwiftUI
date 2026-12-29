#if os(iOS)
import Foundation
import CoreGraphics

// iOS shows menus, context menus, alerts and confirmation dialogs with UIKit's own views. Their content is SwiftUI
// views, whose state, environment and conditions must work, so it is put up in the graph, invisible, while the menu or
// the dialog shows: there buttons, toggles, pickers, sections and fields don't draw themselves but say what they are, in
// a preference, and the backend makes UIKit's elements of it.

/// Something in a menu or a dialog.
@MainActor
public struct NativeMenuItem {
    public enum Kind {
        /// Words and pictures: a button's title, second line and icon, or a line of text in the menu.
        case words, picture
        case button, group, submenu, divider, field
    }
    public enum Role { case standard, destructive, cancel }

    public var kind: Kind
    public var title = ""
    public var subtitle: String?
    public var image: ResolvedImage?
    /// A toggle's or a picker choice's state; nil for a button.
    public var isOn: Bool?
    public var isMixed = false
    public var role = Role.standard
    public var isEnabled = true
    /// The button Return presses
    public var isDefault = false
    /// The menu stays open after it (`menuActionDismissBehavior(.disabled)`).
    public var staysOpen = false
    /// A `ControlGroup`: side by side
    public var isRow = false
    /// `pickerStyle(.palette)`
    public var isPalette = false
    public var children: [NativeMenuItem] = []
    public var field: ResolvedTextField?
    /// What a button does, and a field's typing.
    public var actions = RenderActions()

    init(_ kind: Kind) { self.kind = kind }

    /// All words in it, in order.
    public var words: [String] { kind == .words ? [title] : children.flatMap(\.words) }
}

public struct NativeMenuItemsKey: PreferenceKey {
    public static var defaultValue: [NativeMenuItem] { [] }
    public static func reduce(value: inout [NativeMenuItem], nextValue: () -> [NativeMenuItem]) { value += nextValue() }
}

private struct CollectsMenuKey: EnvironmentKey { static let defaultValue = false }
private struct MenuStaysOpenKey: EnvironmentKey { static let defaultValue = false }
private struct MenuOrderKey: EnvironmentKey { static let defaultValue = MenuOrder.automatic }
private struct NativeDialogsKey: EnvironmentKey { static var defaultValue: (any NativeDialogHost)? { nil } }

extension EnvironmentValues {
    /// The views say what they are for a menu or a dialog instead of drawing themselves.
    var _collectsMenu: Bool {
        get { self[CollectsMenuKey.self] }
        set { self[CollectsMenuKey.self] = newValue }
    }
    var _menuStaysOpen: Bool {
        get { self[MenuStaysOpenKey.self] }
        set { self[MenuStaysOpenKey.self] = newValue }
    }
    var _menuOrder: MenuOrder {
        get { self[MenuOrderKey.self] }
        set { self[MenuOrderKey.self] = newValue }
    }
    /// Shows alerts and confirmation dialogs; without one they are drawn like everything else.
    public var _nativeDialogs: (any NativeDialogHost)? {
        get { self[NativeDialogsKey.self] }
        set { self[NativeDialogsKey.self] = newValue }
    }
}

// MARK: - Saying what one is

extension _ViewInputs {
    var collectsMenu: Bool { requests(NativeMenuItemsKey.self) }

    /// The outputs of a view in a menu's content: no size, only `items`.
    func menuItems(_ items: @escaping @MainActor () -> [NativeMenuItem]) -> _ViewOutputs {
        let tracer = self.tracer, path = self.path
        var outputs = _ViewOutputs(layout: makeLayoutAttribute { FixedLayoutComputer(size: .zero, path: path, tracer: tracer) })
        let value = Attribute<[NativeMenuItem]>(subgraph)
        value.setRule { [unowned value] in observingChanges(invalidating: value) { items() } }
        outputs.preferences[NativeMenuItemsKey.self] = value
        return outputs
    }
}

/// A button, a toggle, a section… in a menu: `words` name it, `items` are in it.
struct _MenuItemSource<Words: View, Items: View>: View {
    let item: NativeMenuItem
    @ViewBuilder let words: Words
    @ViewBuilder let items: Items

    var body: Never { primitiveBody(Self.self) }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let environment = inputs.environment
        let inner = inputs.requesting(NativeMenuItemsKey.self)
        let words = VStack<Words>._makeView(view: view.project(inputs) { source in VStack { source.words } }, inputs: inner).preferences.attribute(for: NativeMenuItemsKey.self, in: inputs.subgraph)
        let items = VStack<Items>._makeView(view: view.project(inputs) { source in VStack { source.items } }, inputs: inner).preferences.attribute(for: NativeMenuItemsKey.self, in: inputs.subgraph)
        return inputs.menuItems {
            var item = view.attribute.value.item
            let env = environment.value
            let named = words?.value ?? []
            let texts = named.flatMap(\.words)
            if item.title.isEmpty { item.title = texts.first ?? "" }
            if item.subtitle == nil, texts.count > 1 { item.subtitle = texts[1] }
            item.image = item.image ?? named.first { $0.kind == .picture }?.image
            item.isEnabled = env.isEnabled
            item.staysOpen = env._menuStaysOpen
            item.isDefault = env.keyboardShortcut == .defaultAction
            item.children = items?.value ?? []
            return [item]
        }
    }
}

extension _MenuItemSource where Items == EmptyView {
    /// Something that does something when chosen
    init(isOn: Bool? = nil, isMixed: Bool = false, role: ButtonRole? = nil, action: @escaping @MainActor () -> Void, @ViewBuilder words: () -> Words) {
        var item = NativeMenuItem(.button)
        item.isOn = isOn
        item.isMixed = isMixed
        item.role = role == .destructive ? .destructive : role == .cancel ? .cancel : .standard
        item.actions.primary = action
        self.init(item: item, words: words, items: { EmptyView() })
    }
}

extension _MenuItemSource {
    init(_ kind: NativeMenuItem.Kind, isRow: Bool = false, isPalette: Bool = false, @ViewBuilder words: () -> Words, @ViewBuilder items: () -> Items) {
        var item = NativeMenuItem(kind)
        item.isRow = isRow
        item.isPalette = isPalette
        self.init(item: item, words: words, items: items)
    }
}

/// A picker's choice in a menu
struct _MenuChoice: ViewModifier {
    let isSelected: Bool
    let select: @MainActor () -> Void
    func body(content: Content) -> some View { _MenuItemSource(isOn: isSelected, action: select) { content } }
}

/// A picker's choices, each with a check when it is the selection.
struct _MenuChoices<Choices: View>: View {
    let content: Choices
    let selection: SelectionContext

    var body: some View {
        let selection = self.selection
        _ListTransformView(content: content, transform: { list, inputs in
            list.wrapped(in: inputs.subgraph) { traits, subgraph in
                makeObservedAttribute(subgraph, of: _MenuChoice.self) {
                    let tag = traits.value(TagTraitKey.self)
                    return _MenuChoice(isSelected: selection.isSelected(tag), select: { selection.select(tag) })
                }
            }
        }, layout: AnyLayout(_VStackLayout(alignment: .leading, spacing: 0)))
    }
}

// MARK: - The menu

/// A view's menu, for the backend: `open` puts its content up and returns what is in it.
@MainActor
public final class NativeMenu {
    public internal(set) var items: [NativeMenuItem] = [] { didSet { onChange?() } }
    /// The content changed while it is open.
    public var onChange: (@MainActor () -> Void)?
    /// What a tap does where holding opens the menu.
    public internal(set) var primaryAction: (@MainActor () -> Void)?
    public internal(set) var keepsOrder = false
    /// A view to show above the menu in place of the one it is for
    public internal(set) var preview: (@MainActor () -> AnyView)?
    var setOpen: (@MainActor (Bool) -> Void)?

    public func open(update: () -> Void) -> [NativeMenuItem] {
        items = []
        setOpen?(true)
        update()
        return items
    }

    public func close() {
        onChange = nil
        setOpen?(false)
    }
}

struct _NativeMenuModifier<Items: View>: ViewModifier {
    var opensOnTap = false
    var primaryAction: (@MainActor () -> Void)?
    var preview: (@MainActor () -> AnyView)?
    let items: () -> Items
    @State private var isOpen = false
    @State private var menu = NativeMenu()
    @Environment(\._menuOrder) private var order
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        let menu = self.menu, isOpen = $isOpen
        menu.setOpen = { value in withTransaction(Transaction(animation: nil)) { isOpen.wrappedValue = value } }
        menu.primaryAction = primaryAction
        menu.preview = preview
        menu.keepsOrder = order == .fixed
        return content
            .modifier(_NativeMenuEffect(menu: menu, opensOnTap: opensOnTap, isEnabled: isEnabled))
            .background { if self.isOpen { _MenuCollector(menu: menu) { items() } } }
    }
}

struct _NativeMenuEffect: PlatformEffectModifier {
    static var hasActions: Bool { true }
    let menu: NativeMenu
    let opensOnTap: Bool, isEnabled: Bool
    static var pathComponent: String { "menu" }
    func effect(size: CGSize) -> DisplayEffect { .menu(opensOnTap: opensOnTap, isEnabled: isEnabled) }
    func actions(modifier: Attribute<Self>) -> RenderActions {
        var actions = RenderActions()
        actions.menu = { [weak modifier] in modifier.map { modifier in AnyAttribute.withoutDependencies { modifier.value.menu } } }
        return actions
    }
}

extension _NativeMenuEffect: _GraphComparable {
    nonisolated static func _isIdentical(_ lhs: _NativeMenuEffect, _ rhs: _NativeMenuEffect) -> Bool {
        _onMainActor { lhs.menu === rhs.menu && lhs.opensOnTap == rhs.opensOnTap && lhs.isEnabled == rhs.isEnabled }
    }
}

/// Puts a menu's content up, invisible, and keeps what it says in `menu`.
struct _MenuCollector<Items: View>: View {
    let menu: NativeMenu
    @ViewBuilder let items: Items

    var body: some View {
        _MenuCollection(menu: menu, content: VStack { items }
            .environment(\._collectsMenu, true)
            .environment(\.labelStyleBox, nil))
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct _MenuCollection<Content: View>: View {
    let menu: NativeMenu
    let content: Content

    var body: Never { primitiveBody(Self.self) }

    static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        var outputs = Content._makeView(view: view.project(inputs) { $0.content }, inputs: inputs.requesting(NativeMenuItemsKey.self))
        let menu = AnyAttribute.withoutDependencies { view.attribute.value.menu }, host = inputs.host
        if let items = outputs.preferences.attribute(for: NativeMenuItemsKey.self, in: inputs.subgraph) {
            let observer = Attribute<[NativeMenuItem]>(inputs.subgraph) { items.value }
            observer.order = inputs.depth
            observer.onChange = { value in host.enqueueAfterUpdate { menu.items = value } }
            observer.isEager = true
            if inputs.collectsMenu { outputs.preferences[NativeMenuItemsKey.self] = Attribute(inputs.subgraph, value: []) }
        }
        return outputs
    }
}

// MARK: - Dialogs

/// An alert or a confirmation dialog, for the backend.
@MainActor
public final class NativeDialog {
    public let isConfirmation: Bool
    /// Where the view is that shows it, in the host.
    public let anchor: CGRect
    /// The bar item that shows it
    public internal(set) weak var item: AnyObject?
    /// The app takes it away.
    public let dismiss: @MainActor () -> Void
    public internal(set) var title: String?
    public internal(set) var message: String?
    /// Buttons and fields
    public internal(set) var actions: [NativeMenuItem] = []
    /// A way out the app didn't give
    public private(set) var needsCancel = false

    init(isConfirmation: Bool, anchor: CGRect, dismiss: @escaping @MainActor () -> Void) {
        self.isConfirmation = isConfirmation
        self.anchor = anchor
        self.dismiss = dismiss
    }

    func read(_ items: [NativeMenuItem]) {
        guard items.count == 3 else { return }
        func text(_ item: NativeMenuItem) -> String? {
            let words = item.children.flatMap(\.words).filter { !$0.isEmpty }
            return words.isEmpty ? nil : words.joined(separator: "\n")
        }
        title = text(items[0])
        message = text(items[1])
        func flat(_ items: [NativeMenuItem]) -> [NativeMenuItem] { items.flatMap { $0.kind == .group ? flat($0.children) : [$0] } }
        var hasCancel = false
        actions = flat(items[2].children).filter { item in
            guard item.kind == .button || item.kind == .field else { return false }
            guard item.role == .cancel else { return true }
            defer { hasCancel = true }
            return !hasCancel
        }
        needsCancel = !hasCancel && (isConfirmation || actions.contains { $0.role == .destructive })
    }
}

@MainActor
public protocol NativeDialogHost: AnyObject {
    /// Shows the dialog, or what changed in it.
    func show(_ dialog: NativeDialog)
    func hide(_ dialog: NativeDialog)
}

struct _NativeDialogPresenter: View {
    let entry: PresentationEntry
    let host: any NativeDialogHost
    @State private var shown: NativeDialog?
    @State private var menu = NativeMenu()

    var body: some View {
        let entry = self.entry, host = self.host, menu = self.menu
        _MenuCollector(menu: menu) { _PresentationContent(entry: entry) }
            .onAppear {
                let dialog = NativeDialog(isConfirmation: entry.kind == .confirmationDialog, anchor: AnyAttribute.withoutDependencies { entry.anchor?.value } ?? .zero, dismiss: entry.dismiss)
                dialog.item = entry.anchorItem
                shown = dialog
                @MainActor func show() {
                    guard menu.items.count == 3 else { return }
                    dialog.read(menu.items)
                    host.show(dialog)
                }
                menu.onChange = show
                show()
            }
            .onDisappear {
                menu.onChange = nil
                if let shown { host.hide(shown) }
            }
    }
}
#endif
