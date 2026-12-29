#if os(iOS)
import Foundation
import CoreGraphics

/// A popover: UIKit's, pointing at the view it is on; in a narrow window a sheet, unless the content wants it to stay one
/// (`presentationCompactAdaptation(.popover)`).
struct _TouchPopover: View {
    let entry: PresentationEntry
    let anchor: CGRect?
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.self) private var environment

    var body: some View {
        let appearance = entry.appearanceBox.appearance
        if widthClass != .regular, ![.popover, .none].contains(appearance.compactAdaptation) {
            _TouchSheet(entry: entry)
        } else if let anchor {
            _PopoverLayout {
                _PresentationContent(entry: entry)
                    .modifier(_PopoverEffect(
                        popover: ResolvedPopover(
                            anchor: anchor, edge: entry.arrowEdge, background: appearance.background.flatMap(color),
                            item: PopoverItem(entry.anchorItem), isDismissDisabled: appearance.isInteractiveDismissDisabled || appearance.dismissConfirmation != nil),
                        dismiss: { entry.interactiveDismiss() }))
            }
            .transition(.identity)
        }
    }

    private func color(_ style: AnyShapeStyle) -> Color.Resolved? {
        if case .color(let color) = style._resolvePaint(in: environment) { color } else { nil }
    }
}

/// The content's own size, as far as there is room.
private struct _PopoverLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        for view in subviews {
            let ideal = view.sizeThatFits(.unspecified)
            var size = CGSize(width: min(ideal.width, bounds.width - 20), height: min(ideal.height, bounds.height - 20))
            // Narrower than it wants to be, it may be higher.
            if size.width < ideal.width { size.height = min(view.sizeThatFits(ProposedViewSize(width: size.width, height: nil)).height, bounds.height - 20) }
            view.place(at: bounds.origin, proposal: ProposedViewSize(size))
        }
    }
}

private struct _PopoverEffect: PlatformEffectModifier {
    static var hasActions: Bool { true }
    let popover: ResolvedPopover
    let dismiss: @MainActor () -> Void
    static var pathComponent: String { "popover" }
    func effect(size: CGSize) -> DisplayEffect { .popover(popover) }
    func actions(modifier: Attribute<Self>) -> RenderActions {
        var actions = RenderActions()
        actions.primary = { [weak modifier] in
            guard let modifier else { return }
            AnyAttribute.withoutDependencies { modifier.value.dismiss() }
        }
        return actions
    }
}
#endif
