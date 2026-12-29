#if os(iOS)
import UIKit
import _SwiftUICore

/// A bar's item whose view lives in a graph of its own: UIKit's button or menu when the view is only that (the view
/// itself is hidden then, but its sheets, tasks and state live), else the view.
@MainActor
final class HostedBarItem {
    let view: GraphHostingView
    private(set) var item = UIBarButtonItem()
    private weak var host: GraphHostingView?
    /// Where the hidden view is kept in the window
    private weak var store: UIView?
    private var content: BarContent?
    private var isWord: Bool { content?.title != nil }
    /// The item became another kind: the bar has to take the new one.
    var kindChanged: (() -> Void)?
    /// Words beside other items share their capsule only as a view.
    var prefersView = false { didSet { if prefersView != oldValue, isWord { refresh() } } }

    init(_ entry: ToolbarEntry, host: GraphHostingView?, store: UIView) {
        self.host = host
        self.store = store
        let content = Self.root(entry)
        view = GraphHostingView { ViewGraph(rootView: content, backend: $0) }
        view.tracksSafeArea = false
        view.sizesToContent = true
        setPresenter(entry)
        view.graph.update()
        view.graph.onUpdate = { [weak self] in self?.refresh() }
        refresh(isFirst: true)
    }

    private static func root(_ entry: ToolbarEntry) -> AnyView {
        var environment = entry.environment
        environment._applyBarStyle()
        return AnyView(entry.content.environment(\.self, environment))
    }

    private func setPresenter(_ entry: ToolbarEntry) {
        guard let graph = host?.graph else { return }
        let presenter = GraphPresenter(graph: graph, environment: entry.environment) { [weak self] in
            guard let self, let root = self.host?.backend.rootView, self.view.window != nil else { return .zero }
            return self.view.convert(.zero, to: root)
        }
        view.graph.presenter = presenter
    }

    func update(_ entry: ToolbarEntry) {
        setPresenter(entry)
        view.graph.presenter?.item = content == nil ? nil : item
        view.graph.setRootView(Self.root(entry))
        view.invalidateIntrinsicContentSize()
    }

    private func refresh(isFirst: Bool = false) {
        var new = view.graph.barContent
        if prefersView, new?.title != nil, new?.button?.style != .borderedProminent { new = nil }
        if let new, let content, new.looksLike(content) { return }
        guard isFirst || (new == nil) != (content == nil) else {
            content = new
            if let new { apply(new) }
            return
        }
        content = new
        if let new {
            item = UIBarButtonItem()
            view.isHidden = true
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            view.accessibilityElementsHidden = true
            view.removeFromSuperview()
            store?.addSubview(view)
            view.frame = CGRect(origin: .zero, size: view.graph.sizeThatFits(.unspecified))
            apply(new)
        } else {
            view.removeFromSuperview()
            view.isHidden = false
            view.isUserInteractionEnabled = true
            view.accessibilityElementsHidden = false
            item = UIBarButtonItem(customView: view)
        }
        view.graph.presenter?.item = new == nil ? nil : item
        if !isFirst { DispatchQueue.main.async { [weak self] in self?.kindChanged?() } }
    }

    private func apply(_ content: BarContent) {
        item.title = content.image == nil ? content.title : nil
        item.image = content.image.flatMap { image in
            if case .system(let name) = image.source { UIImage(systemName: name) ?? UIKitImages.image(image) } else { UIKitImages.image(image) }
        }
        item.isEnabled = content.isEnabled
        item.accessibilityLabel = content.label ?? content.title
        let label = view.traitCollection.userInterfaceStyle == .dark ? UIColor.white : UIColor.black
        func own(_ color: Color.Resolved?) -> UIColor? {
            guard let color else { return nil }
            let made = UIColor(color)
            var (a, b): ((CGFloat, CGFloat, CGFloat, CGFloat), (CGFloat, CGFloat, CGFloat, CGFloat)) = ((0, 0, 0, 0), (0, 0, 0, 0))
            made.getRed(&a.0, green: &a.1, blue: &a.2, alpha: &a.3)
            label.getRed(&b.0, green: &b.1, blue: &b.2, alpha: &b.3)
            return abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2) < 0.02 ? nil : made
        }
        let isOn = content.button?.isOn == true, isFilled = content.button?.style == .borderedProminent || isOn
        if #available(iOS 26.0, *) { item.style = isFilled && !isOn ? .prominent : .plain }
        item.isSelected = isOn
        item.tintColor = isFilled ? own(content.button?.tint) : content.isEnabled ? own(content.color) ?? own(content.button?.tint) : nil
        guard let menuNode = content.menuNode, let model = menuNode.actions.menu?() else {
            item.menu = nil
            item.primaryAction = UIAction(title: item.title ?? "", image: item.image) { [weak self] _ in self?.press() }
            return
        }
        item.primaryAction = model.primaryAction == nil ? nil : UIAction(title: item.title ?? "", image: item.image) { [weak self] _ in
            model.primaryAction?()
            self?.updated()
        }
        item.preferredMenuElementOrder = model.keepsOrder ? .fixed : .automatic
        item.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self else { return completion([]) }
            // UIKit doesn't say when a bar's menu closes: its content goes when it opens again.
            model.close()
            self.view.graph.update()
            let items = model.open { self.view.graph.update() }
            completion(UIMenu.elements(items) { [weak self] in
                self?.updated()
                DispatchQueue.main.async {
                    model.close()
                    self?.view.graph.update()
                }
            })
        }])
    }

    private func press() {
        content?.buttonNode?.actions.primary?()
        updated()
    }

    private func updated() {
        view.graph.update()
        host?.graph.update()
    }
}
#endif
