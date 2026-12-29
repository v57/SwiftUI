#if os(iOS)
import UIKit
import _SwiftUICore

// Menus, context menus, popovers, alerts and confirmation dialogs with UIKit's own views (core's `NativeMenu`,
// `NativeDialog`, `_PopoverEffect`).

// MARK: - Menu elements

extension UIMenu {
    /// The menu's items; the views around update after an action.
    static func make(_ items: [NativeMenuItem], keepsOrder: Bool, update: @escaping @MainActor () -> Void) -> UIMenu {
        let menu = UIMenu(children: elements(items, update: update))
        menu.preferredElementSize = .automatic
        return menu
    }

    static func elements(_ items: [NativeMenuItem], update: @escaping @MainActor () -> Void) -> [UIMenuElement] {
        // Dividers part the items into sections.
        let parts = items.split(omittingEmptySubsequences: true) { $0.kind == .divider }
        guard parts.count > 1 else { return (parts.first ?? []).flatMap { element($0, update: update) } }
        return parts.map { UIMenu(options: .displayInline, children: $0.flatMap { element($0, update: update) }) }
    }

    private static func element(_ item: NativeMenuItem, update: @escaping @MainActor () -> Void) -> [UIMenuElement] {
        let image = item.image.flatMap(menuImage)
        switch item.kind {
        case .divider, .picture, .field: return []
        case .words: return [UIAction(title: item.title, attributes: .disabled) { _ in }]
        case .button:
            var attributes: UIMenuElement.Attributes = []
            if item.role == .destructive { attributes.insert(.destructive) }
            if !item.isEnabled { attributes.insert(.disabled) }
            if item.staysOpen { attributes.insert(.keepsMenuPresented) }
            return [UIAction(title: item.title, subtitle: item.subtitle, image: image, attributes: attributes, state: item.isMixed ? .mixed : item.isOn == true ? .on : .off) { _ in
                item.actions.primary?()
                update()
            }]
        case .group:
            let children = elements(item.children, update: update)
            guard !children.isEmpty else { return [] }
            // A section with nothing but a picker shows the picker's own.
            if !item.isRow, !item.isPalette, children.count == 1, let inner = children[0] as? UIMenu, inner.options.contains(.displayInline), item.title.isEmpty { return children }
            let menu = UIMenu(title: item.title, image: image, options: item.isPalette ? [.displayInline, .displayAsPalette] : .displayInline, children: children)
            if item.isRow { menu.preferredElementSize = children.count > 3 ? .small : .medium }
            return [menu]
        case .submenu:
            let menu = UIMenu(title: item.title, image: image, children: elements(item.children, update: update))
            menu.subtitle = item.subtitle
            return [menu]
        }
    }

    private static func menuImage(_ image: ResolvedImage) -> UIImage? {
        if case .system(let name) = image.source { return UIImage(systemName: name) ?? UIKitImages.image(image) }
        return UIKitImages.image(image)
    }
}

enum UIKitWords {
    /// UIKit's own word, in the app's language
    static func system(_ word: String) -> String { Bundle(for: UIButton.self).localizedString(forKey: word, value: word, table: nil) }
}

// MARK: - A menu's button

/// A view with a menu that opens on a tap: `button` lies over it.
final class MenuNodeView: NodeView {
    private let content = UIView()
    private(set) var button: MenuButton?

    override var childContainer: UIView { content }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .effect(.menu(_, let isEnabled)) = content, let menu = node?.actions.menu?() else { return }
        if button?.model !== menu {
            button?.removeFromSuperview()
            let button = MenuButton(model: menu, source: self)
            addSubview(button)
            self.button = button
            layoutContents()
        }
        button?.isEnabled = isEnabled
        updateAccessibility()
    }

    override func layoutContents() {
        content.frame = bounds
        button?.frame = rowArea ?? bounds
    }

    private var rowArea: CGRect?

    /// The button over the whole row it is in: UIKit's controls take only touches inside them.
    func button(covering row: UIView) -> MenuButton? {
        rowArea = convert(row.bounds, from: row)
        button?.frame = rowArea ?? bounds
        return button
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard canTakeTouches, let button, button.isEnabled, bounds.contains(point) else { return nil }
        return button
    }

    /// Touches anywhere on its list row open it.
    var fillsRow: Bool { button?.isEnabled == true && canTakeTouches && (firstPressable as? ButtonNodeView)?.fillsRow == true }
}

/// Takes the touches of a view with a menu that opens on a tap: UIKit's own opening, sliding to an item and closing.
final class MenuButton: UIButton {
    let model: NativeMenu
    private weak var source: NodeView?

    init(model: NativeMenu, source: NodeView) {
        self.model = model
        self.source = source
        super.init(frame: .zero)
        isAccessibilityElement = false
        menu = UIMenu()
        showsMenuAsPrimaryAction = model.primaryAction == nil
        addAction(UIAction { [weak self] _ in self?.model.primaryAction?() }, for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool { didSet { source?.firstPressable?.showPressed(isHighlighted) } }

    /// Over a whole row, the menu still grows out of the label.
    override func menuAttachmentPoint(for configuration: UIContextMenuConfiguration) -> CGPoint {
        guard let source, source.bounds.size != bounds.size else { return super.menuAttachmentPoint(for: configuration) }
        let whole = frame
        frame = source.bounds
        let point = convert(super.menuAttachmentPoint(for: configuration), to: source)
        frame = whole
        return convert(point, from: source)
    }

    private var host: GraphHostingView? { source?.backend?.host }

    private func makeMenu(_ items: [NativeMenuItem]) -> UIMenu {
        UIMenu.make(items, keepsOrder: model.keepsOrder) { [weak host] in host?.graph.update() }
    }

    func open() { if #available(iOS 17.4, *) { performPrimaryAction() } }

    /// The label under the button is what the menu grows out of.
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        let host = self.host
        let items = model.open { host?.graph.update() }
        guard !items.isEmpty else {
            model.close()
            return nil
        }
        preferredMenuElementOrder = model.keepsOrder ? .fixed : .automatic
        menu = makeMenu(items)
        model.onChange = { [weak self, weak interaction] in
            guard let self else { return }
            let menu = self.makeMenu(self.model.items)
            self.menu = menu
            interaction?.updateVisibleMenu { _ in menu }
        }
        let configuration = super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
        if source?.bounds.size != bounds.size { DispatchQueue.main.async { [weak self] in self?.source?.firstPressable?.showPressed(false) } }
        return configuration
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        let model = self.model, host = self.host
        // The chosen item's action comes after this.
        func close() {
            DispatchQueue.main.async {
                model.close()
                host?.graph.update()
            }
        }
        if let animator { animator.addCompletion(close) } else { close() }
    }
}

extension NodeView {
    /// The view in here that shows a press.
    var firstPressable: NodeView? {
        func find(_ view: UIView) -> NodeView? {
            for child in view.subviews {
                if let child = child as? NodeView, child.showsPress { return child }
                if let found = find(child) { return found }
            }
            return nil
        }
        return find(self)
    }
}

// MARK: - Context menus

/// Opens a view's menu when it is held (or clicked with the second button), the view lifted above the rest.
final class ContextMenu: NSObject, UIContextMenuInteractionDelegate {
    private weak var view: EffectNodeView?
    private(set) var interaction: UIContextMenuInteraction!

    init(view: EffectNodeView) {
        self.view = view
        super.init()
        interaction = UIContextMenuInteraction(delegate: self)
        view.addInteraction(interaction)
    }

    private var model: NativeMenu? { view?.node?.actions.menu?() }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let model, let host = view?.backend?.host else { return nil }
        let items = model.open { host.graph.update() }
        guard !items.isEmpty else {
            model.close()
            return nil
        }
        func menu(_ items: [NativeMenuItem]) -> UIMenu { UIMenu.make(items, keepsOrder: model.keepsOrder) { [weak host] in host?.graph.update() } }
        model.onChange = { [weak interaction] in interaction?.updateVisibleMenu { _ in menu(model.items) } }
        let configuration = UIContextMenuConfiguration(identifier: nil, previewProvider: model.preview.map { preview in
            {
                let controller = UIHostingController(rootView: preview())
                controller.preferredContentSize = controller.sizeThatFits(in: UIView.layoutFittingExpandedSize)
                return controller
            }
        }) { _ in menu(items) }
        configuration.preferredMenuElementOrder = model.keepsOrder ? .fixed : .automatic
        return configuration
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? { preview }
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? { preview }

    private var preview: UITargetedPreview? {
        guard let view, view.window != nil else { return nil }
        let lifted: UIView = view.listRow ?? view
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        if let path = view.listRow?.rowPath ?? view.previewPath { parameters.visiblePath = UIBezierPath(cgPath: path) }
        return UITargetedPreview(view: lifted, parameters: parameters)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        guard let model else { return }
        let host = view?.backend?.host
        func close() {
            DispatchQueue.main.async {
                model.close()
                host?.graph.update()
            }
        }
        if let animator { animator.addCompletion(close) } else { close() }
    }
}

// MARK: - Dialogs

final class DialogPresenter: NativeDialogHost {
    private weak var host: GraphHostingView?
    private var shown: [ObjectIdentifier: DialogController] = [:]

    init(host: GraphHostingView) { self.host = host }

    func show(_ dialog: NativeDialog) {
        if let controller = shown[ObjectIdentifier(dialog)] { return controller.refresh() }
        guard let host else { return }
        // UIKit keeps an action sheet's cancel button out of a popover by itself.
        let controller = DialogController(title: dialog.title, message: dialog.message, preferredStyle: dialog.isConfirmation ? .actionSheet : .alert)
        controller.build(dialog, host: host) { [weak self] in self?.shown[ObjectIdentifier(dialog)] = nil }
        if dialog.isConfirmation, let popover = controller.popoverPresentationController {
            if let item = dialog.item as? UIBarButtonItem {
                popover.sourceItem = item
            } else {
                popover.sourceView = host.backend.rootView
                popover.sourceRect = dialog.anchor
                // On a whole page there is no room beside it.
                popover.canOverlapSourceViewRect = true
            }
        }
        shown[ObjectIdentifier(dialog)] = controller
        host.present(controller) { [weak self] in self?.shown[ObjectIdentifier(dialog)] === controller }
    }

    func hide(_ dialog: NativeDialog) {
        guard let controller = shown.removeValue(forKey: ObjectIdentifier(dialog)) else { return }
        controller.end()
        if controller.presentingViewController != nil, !controller.isBeingDismissed { controller.dismiss(animated: true) }
    }
}

final class DialogController: UIAlertController {
    private var dialog: NativeDialog?
    private weak var host: GraphHostingView?
    private var ended: (() -> Void)?
    private var made: [UIAlertAction] = []
    private var inputs: [UITextField] = []

    func build(_ dialog: NativeDialog, host: GraphHostingView, ended: @escaping () -> Void) {
        self.dialog = dialog
        self.host = host
        self.ended = ended
        // UIKit wants a button.
        if !dialog.actions.contains(where: { $0.kind == .button }), !dialog.isConfirmation { addButton(nil, title: UIKitWords.system("OK")) }
        for item in dialog.actions {
            if item.kind == .button { addButton(item, title: item.title) } else if item.kind == .field, !dialog.isConfirmation {
                addTextField { [weak self] field in
                    guard let self else { return }
                    self.inputs.append(field)
                    field.addTarget(self, action: #selector(self.edited), for: .editingChanged)
                    if let model = item.field { TextFieldNodeView.configure(field, model) }
                }
            }
        }
        if dialog.needsCancel { addAction(UIAlertAction(title: UIKitWords.system("Cancel"), style: .cancel) { [weak self] _ in self?.choose(-1) }) }
        refresh()
    }

    private func addButton(_ item: NativeMenuItem?, title: String) {
        let index = made.count
        let action = UIAlertAction(title: title, style: item?.role == .destructive ? .destructive : item?.role == .cancel ? .cancel : .default) { [weak self] _ in self?.choose(index) }
        made.append(action)
        addAction(action)
        if item?.isDefault == true { preferredAction = action }
    }

    private var buttons: [NativeMenuItem] { dialog?.actions.filter { $0.kind == .button } ?? [] }
    private var fields: [NativeMenuItem] { dialog?.actions.filter { $0.kind == .field } ?? [] }

    func refresh() {
        guard let dialog else { return }
        if title != dialog.title { title = dialog.title }
        if message != dialog.message { message = dialog.message }
        for (action, item) in zip(made, buttons) where action.isEnabled != item.isEnabled { action.isEnabled = item.isEnabled }
        for (field, item) in zip(inputs, fields) where field.markedTextRange == nil {
            if let text = item.field?.text, field.text != text { field.text = text }
        }
    }

    @objc private func edited(_ field: UITextField) {
        guard let index = inputs.firstIndex(of: field), fields.indices.contains(index) else { return }
        fields[index].actions.setText?(field.text ?? "")
        host?.graph.update()
    }

    private func choose(_ index: Int) {
        guard let dialog else { return }
        let item = buttons.indices.contains(index) ? buttons[index] : nil
        end()
        dialog.dismiss()
        item?.actions.primary?()
        host?.graph.update()
    }

    func end() {
        dialog = nil
        ended?()
        ended = nil
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Closed by a tap beside it: UIKit has called the cancel button's action, if there is one.
        DispatchQueue.main.async { [weak self] in
            guard let self, let dialog = self.dialog, self.presentingViewController == nil else { return }
            self.end()
            dialog.dismiss()
            self.host?.graph.update()
        }
    }
}

extension GraphHostingView {
    /// Presents over what is in front, once nothing is on its way out, while `isWanted`.
    func present(_ controller: UIViewController, tries: Int = 60, while isWanted: @escaping () -> Bool) {
        guard tries > 0, isWanted() else { return }
        var top = window?.rootViewController ?? firstViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        if let top, top.viewIfLoaded?.window != nil, top.presentedViewController == nil, !top.isBeingPresented {
            return top.present(controller, animated: UIView.areAnimationsEnabled)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.present(controller, tries: tries - 1, while: isWanted) }
    }
}

// MARK: - Popovers

/// A popover's content: laid out here, shown in UIKit's popover.
final class PopoverNodeView: NodeView, UIPopoverPresentationControllerDelegate {
    private let content = UIView()
    private var controller: UIViewController?
    private var popover: ResolvedPopover?

    override var childContainer: UIView { content }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .effect(.popover(let popover)) = content else { return }
        self.popover = popover
        if let presented = controller?.popoverPresentationController, presented.sourceRect != popover.anchor { presented.sourceRect = popover.anchor }
        controller?.popoverPresentationController?.backgroundColor = popover.background.map { UIColor($0) }
    }

    override func layoutContents() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        content.frame = CGRect(origin: .zero, size: bounds.size)
        if let controller {
            if controller.preferredContentSize != bounds.size { controller.preferredContentSize = bounds.size }
        } else { open() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { close() } else { layoutContents() }
    }

    private func open() {
        guard window != nil, let host = backend?.host, let popover else { return }
        let controller = UIViewController()
        controller.view.addSubview(content)
        controller.modalPresentationStyle = .popover
        controller.preferredContentSize = bounds.size
        if let presentation = controller.popoverPresentationController {
            presentation.delegate = self
            if let item = popover.item.object as? UIBarButtonItem {
                presentation.sourceItem = item
            } else {
                presentation.sourceView = host.backend.rootView
                presentation.sourceRect = popover.anchor
                presentation.permittedArrowDirections = directions(popover, in: host)
            }
            presentation.backgroundColor = popover.background.map { UIColor($0) }
        }
        self.controller = controller
        host.present(controller) { [weak self] in self?.controller === controller && self?.window != nil }
    }

    /// The edge the app asked for, where there is room for the popover; else any.
    private func directions(_ popover: ResolvedPopover, in host: GraphHostingView) -> UIPopoverArrowDirection {
        let room = host.backend.rootView.bounds, size = CGSize(width: bounds.width + 20, height: bounds.height + 20)
        return switch popover.edge {
        case .top where popover.anchor.minY - room.minY >= size.height: .down
        case .bottom where room.maxY - popover.anchor.maxY >= size.height: .up
        case .leading where popover.anchor.minX - room.minX >= size.width: .right
        case .trailing where room.maxX - popover.anchor.maxX >= size.width: .left
        default: .any
        }
    }

    private func close() {
        guard let controller else { return }
        self.controller = nil
        if controller.presentingViewController != nil, !controller.isBeingDismissed { controller.dismiss(animated: true) }
    }

    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

    func presentationControllerShouldDismiss(_ presentation: UIPresentationController) -> Bool {
        // The app may refuse or ask first.
        guard self.popover?.isDismissDisabled == true else { return true }
        node?.actions.primary?()
        return false
    }

    func presentationControllerDidDismiss(_ presentation: UIPresentationController) {
        controller = nil
        node?.actions.primary?()
        backend?.host?.graph.update()
    }
}
#endif
