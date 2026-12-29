#if os(iOS)
import Foundation
import CoreGraphics

// iOS lists and forms: rows in rounded cards on a gray ground, or edge to edge (`.plain`, `.inset`, `.grouped`).
// Measured from SwiftUI's on iOS 26.

extension ResolvedListStyle {
    /// From the row's edge to its content.
    var touchSide: CGFloat { self == .cards ? 20 : 16 }
    var hasRowGround: Bool { self == .cards || self == .grouped }

    /// Above a section without a header, and above rows after a section.
    func gap(after previous: ListElementRole?, spacing: CGFloat?) -> CGFloat {
        switch self {
        case .plain: 0
        case .inset: previous == .footer ? 6 : 0
        default: previous == .footer ? 23.67 : spacing ?? 35
        }
    }
}

extension Color {
    /// Behind cards, and the cards: a step lighter in a sheet over the page.
    static let groupedBackground = dynamic(rgb(0.949, 0.949, 0.969), rgb(0, 0, 0))
    static let groupedCard = dynamic(rgb(1, 1, 1), rgb(0.11, 0.11, 0.118))
    static let raisedGroupedCard = dynamic(rgb(1, 1, 1), rgb(0.173, 0.173, 0.18))
    static let touchSeparator = dynamic(rgb(0, 0, 0, 0.09), rgb(0.329, 0.329, 0.345, 0.5))
    static let touchSelection = dynamic(rgb(0.898, 0.898, 0.918), rgb(0.227, 0.227, 0.235))
}

struct RaisedGroundKey: EnvironmentKey { static let defaultValue = false }
struct FillsRowKey: EnvironmentKey { static let defaultValue = false }

private struct IsUnderLargeTitleKey: EnvironmentKey { static let defaultValue = false }
private struct IsOnGlassKey: EnvironmentKey { static let defaultValue = false }
private struct ButtonIsGlassKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// In a sheet of glass: a list has no ground of its own.
    var _isOnGlass: Bool {
        get { self[IsOnGlassKey.self] }
        set { self[IsOnGlassKey.self] = newValue }
    }
    var _buttonIsGlass: Bool {
        get { self[ButtonIsGlassKey.self] }
        set { self[ButtonIsGlassKey.self] = newValue }
    }
    var _isUnderLargeTitle: Bool {
        get { self[IsUnderLargeTitleKey.self] }
        set { self[IsUnderLargeTitleKey.self] = newValue }
    }
    /// In a sheet, whose ground is a step lighter in the dark.
    var _isRaised: Bool {
        get { self[RaisedGroundKey.self] }
        set { self[RaisedGroundKey.self] = newValue }
    }

    /// The button takes the touches of its whole list row.
    var _fillsRow: Bool {
        get { self[FillsRowKey.self] }
        set { self[FillsRowKey.self] = newValue }
    }
}

/// The corners of a row's card that the row has.
public struct ListRowShape: Equatable, Sendable {
    public var radius: CGFloat
    public var top: Bool
    public var bottom: Bool
}

struct _ListRowEffect: PlatformEffectModifier, Equatable {
    static var hasActions: Bool { false }
    let shape: ListRowShape
    static var pathComponent: String { "listRow" }
    func effect(size: CGSize) -> DisplayEffect { .listRow(shape) }
}

/// A list row's own background: the card's color, unless the list or the row says otherwise.
struct _TouchRowGround: View {
    let isSelected: Bool
    let background: AnyView?
    let shape: ListRowShape
    let fills: Bool
    @Environment(\._isRaised) private var isRaised
    @Environment(\._isOnGlass) private var isOnGlass

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: self.shape.top ? self.shape.radius : 0, bottomLeadingRadius: self.shape.bottom ? self.shape.radius : 0,
            bottomTrailingRadius: self.shape.bottom ? self.shape.radius : 0, topTrailingRadius: self.shape.top ? self.shape.radius : 0)
        if isSelected {
            shape.fill(Color.touchSelection)
        } else if let background {
            if self.shape.top || self.shape.bottom { background.clipShape(shape) } else { background }
        } else if fills {
            shape.fill(isOnGlass ? AnyShapeStyle(HierarchicalShapeStyle.primary.opacity(0.066)) : AnyShapeStyle(isRaised ? Color.raisedGroupedCard : .groupedCard))
        }
    }
}

/// The row and the line under it, which starts where the row's text does.
struct _TouchRowLayout: Layout {
    let leading: CGFloat
    let trailing: CGFloat
    let linesAbove: Bool
    let linesBelow: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let row = subviews.first else { return }
        row.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        guard subviews.count > 1 else { return }
        let dimensions = row.dimensions(in: ProposedViewSize(bounds.size))
        let start = dimensions[explicit: .listRowSeparatorLeading] ?? leading
        let end = dimensions[explicit: .listRowSeparatorTrailing] ?? bounds.width - trailing
        for (index, line) in subviews.dropFirst().enumerated() {
            let isTop = linesAbove && index == 0
            line.place(at: CGPoint(x: bounds.minX + start, y: isTop ? bounds.minY : bounds.maxY - 1), proposal: ProposedViewSize(width: max(0, end - start), height: 1))
        }
    }
}

extension _ListRowModifier {
    @ViewBuilder func touchBody(_ content: Content) -> some View {
        switch role {
        case .header: touchHeader(content)
        case .footer:
            if style == .plain {
                content
                    .padding(.horizontal, style.touchSide)
                    .padding(.vertical, 15)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            } else {
                content
                    .padding(.horizontal, style.touchSide)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .accessory:
            content.frame(maxWidth: .infinity).padding(.vertical, 8)
        case .sectionGap:
            Color.clear.frame(height: position.index == 0 ? 0 : style.gap(after: position.previous, spacing: sectionSpacing))
        case .sectionEnd:
            Color.clear.frame(height: 0)
        case .row: touchRow(content)
        }
    }

    private func touchHeader(_ content: Content) -> some View {
        let above: CGFloat = position.index == 0 ? (style.hasRowGround || isUnderLargeTitle ? 10 : 32) : style.hasRowGround ? (position.previous == .footer ? 16 : 27.33) : 32
        return HStack(spacing: 8) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
            if let sectionActions { sectionActions.buttonStyle(.borderless) }
        }
        .padding(.horizontal, style.touchSide)
        .padding(.top, above)
        .padding(.bottom, 10)
        .accessibilityAddTraits(.isHeader)
    }

    private func touchRow(_ content: Content) -> some View {
        let side = style.touchSide
        var insets = partialInsets.applied(to: rowInsets ?? EdgeInsets(top: 15, leading: side, bottom: 15, trailing: side))
        insets.leading += CGFloat(outlineLevel) * 20
        let isFirst = position.previous != .row, isLast = position.next != .row
        let isCard = style == .cards
        let shape = ListRowShape(radius: isCard ? 26 : 0, top: isCard && isFirst, bottom: isCard && isLast)
        let isSelected = self.isSelected && !(isEditing && canCheck)
        let below = separator.bottomVisibility == .visible || separator.bottomVisibility == .automatic && !isSelected && (!isLast || !style.hasRowGround)
        let above = separator.topVisibility == .visible || separator.topVisibility == .automatic && !isSelected && isFirst && !style.hasRowGround
        let afterSection = isFirst && position.index > 0 && (position.previous == .sectionEnd || position.previous == .footer)
        return _TouchRowLayout(leading: insets.leading + (isEditing && (canCheck || delete != nil) ? 38 : 0), trailing: isCard ? 20 : 16, linesAbove: above, linesBelow: below) {
            HStack(spacing: 0) {
                if isEditing { _TouchRowEditControl(isChecked: canCheck ? self.isSelected : nil, delete: delete != nil).padding(.leading, side).frame(width: 38 + side - insets.leading, alignment: .leading) }
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let badge { _ListRowBadge(badge: badge, isSidebar: false).padding(.leading, 8) }
                if let disclosure { _TouchDisclosureButton(isExpanded: disclosure).padding(.leading, 8) }
                if isEditing, reorder != nil {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).padding(.leading, 12).accessibilityLabel("Reorder")
                }
            }
            .padding(insets)
            .frame(maxWidth: .infinity, minHeight: minRowHeight ?? 52, alignment: .leading)
            if above { Rectangle().fill(separator.topTint ?? Color.touchSeparator) }
            if below { Rectangle().fill(separator.bottomTint ?? Color.touchSeparator) }
        }
        .background { _TouchRowGround(isSelected: isSelected, background: background, shape: shape, fills: style.hasRowGround) }
        .modifier(_ListRowEffect(shape: shape))
        .environment(\._listLabelTint, itemTint)
        .modifier(_OptionalTap(action: isEditing ? check : canCheck ? nil : select))
        .modifier(_SwipeRow(groups: swipeActions, delete: delete, isEditing: isEditing))
        .modifier(_OptionalReorder(reorder: reorder))
        .modifier(_TypeSelectRow(text: typeSelect, tag: tag))
        .padding(.top, afterSection ? style.gap(after: position.previous, spacing: sectionSpacing) : position.index == 0 && style.hasRowGround && !isUnderLargeTitle ? 35 : 0)
        .padding(.bottom, position.next == .row ? rowSpacing ?? 0 : 0)
    }
}

/// The words of a section's header or footer.
struct _TouchSectionText<Content: View>: View {
    let content: Content
    let role: ListElementRole
    @Environment(\.listContext) private var context
    @Environment(\.headerProminence) private var prominence

    var body: some View {
        if context?.style.isSidebar == true {
            _ListSectionHeader(content: content)
        } else if role == .header {
            content
                .font(prominence == .increased ? .title3.weight(.bold) : .headline)
                .foregroundStyle(prominence == .increased ? HierarchicalShapeStyle.primary : .secondary)
        } else {
            content
                .font(context?.style == .plain ? .body : .footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// Before a row's content while the list is edited: a check for a list of several selected rows, a minus to delete.
struct _TouchRowEditControl: View {
    let isChecked: Bool?
    let delete: Bool

    var body: some View {
        if let isChecked {
            Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 22))
                .foregroundStyle(isChecked ? AnyShapeStyle(.tint) : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
        } else if delete {
            Image(systemName: "minus.circle.fill")
                .font(.system(size: 22))
                .foregroundStyle(.white, .red)
                .accessibilityLabel("Delete")
        }
    }
}

struct _TouchDisclosureButton: View {
    let isExpanded: Binding<Bool>
    var body: some View {
        let isExpanded = self.isExpanded
        Button {
            withAnimation(.easeInOut(duration: 0.25)) { isExpanded.wrappedValue.toggle() }
        } label: {
            Image(systemName: "chevron.right")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.tint)
                .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .environment(\._fillsRow, true)
        .accessibilityLabel(isExpanded.wrappedValue ? "Collapse" : "Expand")
    }
}

/// The arrow of a navigation link in a list.
struct _RowChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

struct ListLabelTintKey: EnvironmentKey { static let defaultValue: Color? = nil }
extension EnvironmentValues {
    /// `listItemTint`: the color of the row's label icons.
    var _listLabelTint: Color? {
        get { self[ListLabelTintKey.self] }
        set { self[ListLabelTintKey.self] = newValue }
    }
}

// MARK: - Swipe actions

/// A row whose actions come out from under it as it's swiped aside.
struct _SwipeRow: ViewModifier {
    let groups: [SwipeActionGroup]
    let delete: (@MainActor () -> Void)?
    let isEditing: Bool
    @State private var offset: CGFloat = 0
    @State private var start: CGFloat = 0
    @State private var widths: [HorizontalEdge: CGFloat] = [:]
    @Environment(\._openSwipeRow) private var openRow
    @State private var id = SwipeRowID()

    func body(content: Content) -> some View {
        if groups.isEmpty && delete == nil {
            content
        } else {
            content
                .offset(x: offset)
                .background(alignment: .trailing) { actions(.trailing) }
                .background(alignment: .leading) { actions(.leading) }
                .modifier(_HorizontalPan(action: pan))
                .modifier(_EditDeleteTap(isOn: isEditing && delete != nil) { settle(at: -(widths[.trailing] ?? 90)) })
                .onChange(of: openRow?.id) { if openRow?.id != id, offset != 0 { settle(at: 0) } }
        }
    }

    private func has(_ edge: HorizontalEdge) -> Bool { groups.contains { $0.edge == edge } || edge == .trailing && showsDelete }

    /// The app's own trailing actions take the place of the list's Delete.
    private var showsDelete: Bool { delete != nil && !groups.contains { $0.edge == .trailing } }

    @ViewBuilder private func actions(_ edge: HorizontalEdge) -> some View {
        let shown = edge == .leading ? max(0, offset) : max(0, -offset)
        if shown > 0 {
            let width = widths[edge] ?? 0
            _SwipeActionsLayout(isReversed: edge == .trailing) {
                let own = groups.filter { $0.edge == edge }
                ForEach(Array(own.enumerated()), id: \.offset) { $0.element.view }
                if edge == .trailing, showsDelete, let delete { Button("Delete", role: .destructive, action: delete) }
            }
            .modifier(_SwipeButtons { settle(at: 0) })
            .fixedSize()
            .padding(edge == .leading ? .trailing : .leading, 8)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { widths[edge] = $0 }
            .scaleEffect(width > 0 ? min(1, max(0.3, shown / width)) : 1, anchor: edge == .leading ? .leading : .trailing)
            .opacity(width > 0 ? min(1, shown / width) : 0)
        }
    }

    private func settle(at target: CGFloat) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { offset = target }
        if target != 0 { openRow?.open(id) } else if openRow?.id == id { openRow?.open(nil) }
    }

    private func pan(_ pan: HorizontalPan) {
        switch pan.phase {
        case .began: start = offset
        case .changed:
            var next = start + pan.translation
            if next > 0, !has(.leading) { next = start > 0 ? next : next / 6 }
            if next < 0, !has(.trailing) { next /= 6 }
            offset = next
        case .ended:
            let edge: HorizontalEdge = offset > 0 ? .leading : .trailing
            let width = widths[edge] ?? 80
            let end = offset + pan.velocity * 0.15
            guard has(edge), abs(offset) > 10, abs(end) > width / 2, (end > 0) == (offset > 0) else { return settle(at: 0) }
            // Swiped most of the way across: the first action is done at once.
            if abs(offset) > pan.width * 0.6, edge == .trailing, showsDelete, let delete { settle(at: 0); return delete() }
            settle(at: edge == .leading ? width : -width)
        }
    }
}

final class SwipeRowID: Equatable { static func == (a: SwipeRowID, b: SwipeRowID) -> Bool { a === b } }

/// The one row of a list whose actions are out.
@Observable @MainActor
final class OpenSwipeRow {
    private(set) var id: SwipeRowID?
    func open(_ id: SwipeRowID?) { if self.id != id { self.id = id } }
}

struct OpenSwipeRowKey: EnvironmentKey { static let defaultValue: OpenSwipeRow? = nil }
extension EnvironmentValues {
    var _openSwipeRow: OpenSwipeRow? {
        get { self[OpenSwipeRowKey.self] }
        set { self[OpenSwipeRowKey.self] = newValue }
    }
}

struct _EditDeleteTap: ViewModifier {
    let isOn: Bool
    let action: @MainActor () -> Void
    func body(content: Content) -> some View {
        if isOn { content.overlay(alignment: .leading) { Color.clear.frame(width: 50).contentShape(Rectangle()).onTapGesture(perform: action) } } else { content }
    }
}

/// Swipe actions: white on a capsule of the button's tint, red to delete.
struct _SwipeButtons: ViewModifier {
    let close: @MainActor () -> Void
    func body(content: Content) -> some View {
        content
            .buttonStyle(_SwipeButtonStyle(close: close))
            .tint(Color.gray)
    }
}

/// Swipe actions side by side, the first one at the row's edge.
struct _SwipeActionsLayout: Layout {
    let isReversed: Bool
    static let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: sizes.reduce(0) { $0 + $1.width } + Self.spacing * CGFloat(max(0, sizes.count - 1)), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = isReversed ? bounds.maxX : bounds.minX
        for subview in subviews {
            let width = subview.sizeThatFits(.unspecified).width
            subview.place(at: CGPoint(x: isReversed ? x - width : x, y: bounds.midY), anchor: .leading, proposal: .unspecified)
            x += (width + Self.spacing) * (isReversed ? -1 : 1)
        }
    }
}

struct _SwipeButtonStyle: PrimitiveButtonStyle {
    let close: @MainActor () -> Void
    func makeBody(configuration: Configuration) -> some View {
        let close = self.close
        Button { configuration.trigger(); close() } label: {
            configuration.label
                .labelStyle(_SwipeLabelStyle())
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minWidth: 52, minHeight: 44)
                .background { Capsule().fill(configuration.role == .destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tint)) }
        }
        .buttonStyle(.plain)
    }
}

struct _SwipeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.icon.font(.system(size: 20)).accessibilityLabel(configuration.title.name ?? "")
    }
}

/// A finger that moves sideways over the view.
public struct HorizontalPan: Sendable {
    public enum Phase: Sendable { case began, changed, ended }
    public var phase: Phase
    public var translation: CGFloat
    public var velocity: CGFloat
    /// The view's own width.
    public var width: CGFloat
    public init(phase: Phase, translation: CGFloat, velocity: CGFloat, width: CGFloat) {
        self.phase = phase
        self.translation = translation
        self.velocity = velocity
        self.width = width
    }
}

struct _HorizontalPan: PlatformEffectModifier {
    static var hasActions: Bool { true }
    let action: @MainActor (HorizontalPan) -> Void
    static var pathComponent: String { "swipe" }
    func effect(size: CGSize) -> DisplayEffect { .group }
    func actions(modifier: Attribute<Self>) -> RenderActions {
        var actions = RenderActions()
        actions.horizontalPan = { [weak modifier] pan in
            guard let modifier else { return }
            AnyAttribute.withoutDependencies { modifier.value.action }(pan)
        }
        return actions
    }
}

// MARK: - Edit mode

/// Whether the content of a list can be edited: `EditButton` turns it on and off.
public enum EditMode: Sendable, Hashable {
    case inactive, transient, active
    public var isEditing: Bool { self != .inactive }
}

struct EditModeKey: EnvironmentKey { static let defaultValue: Binding<EditMode>? = nil }

extension EnvironmentValues {
    public var editMode: Binding<EditMode>? {
        get { self[EditModeKey.self] }
        set { self[EditModeKey.self] = newValue }
    }
}

/// Each screen's edit mode, unless the app keeps its own.
struct _EditModeScope: ViewModifier {
    @State private var mode = EditMode.inactive
    func body(content: Content) -> some View { content.environment(\.editMode, $mode) }
}

/// Edits the list on its screen: Edit, then Done.
public struct EditButton: View {
    @Environment(\.editMode) private var editMode
    public init() {}
    public var body: some View {
        let isEditing = editMode?.wrappedValue.isEditing == true
        Button(isEditing ? "Done" : "Edit") {
            withAnimation(.easeInOut(duration: 0.3)) { editMode?.wrappedValue = isEditing ? .inactive : .active }
        }
    }
}
#endif
