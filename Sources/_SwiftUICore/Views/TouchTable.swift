#if os(iOS)
import Foundation
import CoreGraphics

// A table as on iPad: rows of a finger's height on the page's ground, the names of the columns over them. In a compact
// width it is a list of its first column. Measured from SwiftUI's on iPadOS 26.

extension Table {
    var touchBody: some View {
        _TouchTable(rows: rows, columns: columns, selection: selection, sort: sort)
    }
}

struct _TouchTable<Value: Identifiable>: View {
    let rows: [TableRowEntry<Value>]
    let columns: [TableColumn<Value>]
    let selection: SelectionContext?
    let sort: TableSortState?
    @Environment(\.tableHeaders) private var headers
    @Environment(\.selectionMenu) private var selectionMenu
    @Environment(\.horizontalSizeClass) private var widthClass

    private static var inset: CGFloat { 28 }
    private static var gap: CGFloat { 8 }

    var body: some View {
        let isWide = widthClass == .regular
        let shown = isWide ? columns : Array(columns.prefix(1))
        ScrollView {
            LazyVStack(spacing: 0) {
                if isWide, headers != .hidden { header(shown) }
                ForEach(rows, id: \.value.id) { entry in row(entry, shown, inset: isWide ? Self.inset : 16) }
            }
        }
        .background(.background)
    }

    private func layout(_ columns: [TableColumn<Value>]) -> _TouchTableLayout { _TouchTableLayout(columns: columns.map { _TableColumnSpec(width: $0.width) }, gap: Self.gap) }

    private func header(_ columns: [TableColumn<Value>]) -> some View {
        let layout = layout(columns)
        return layout {
            ForEach(columns.indices, id: \.self) { index in
                let column = columns[index]
                let direction = sort?.direction(column.comparator)
                Button {
                    if let comparator = column.comparator, let sort { sort.sort(comparator) }
                } label: {
                    HStack(spacing: 4) {
                        column.title.lineLimit(1)
                        if let direction { Image(systemName: direction == .forward ? "chevron.up" : "chevron.down").imageScale(.small) }
                        Spacer(minLength: 0)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(column.comparator != nil && sort != nil)
                .offset(x: index == 0 ? -4 : 0)
            }
        }
        .padding(.horizontal, Self.inset)
        .frame(height: 40)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ entry: TableRowEntry<Value>, _ columns: [TableColumn<Value>], inset: CGFloat) -> some View {
        let id = AnyHashable(entry.value.id), isSelected = selection?.isSelected(id) ?? false
        var tap: (@MainActor () -> Void)?
        if selection != nil || selectionMenu?.primaryAction != nil { tap = { choose(id) } }
        let menu: AnyView? = entry.contextMenu ?? selectionMenu.map { $0.menu(chosen(with: id)) }
        return cells(entry.value, columns)
            .padding(.vertical, 8)
            .padding(.horizontal, inset)
            .frame(minHeight: 52)
            .overlay(alignment: .bottom) {
                if !isSelected { Rectangle().fill(Color.touchSeparator).frame(height: 1).padding(.horizontal, inset) }
            }
            .background { if isSelected { RoundedRectangle(cornerRadius: 26).fill(Color.columnSelection).padding(.horizontal, inset - 12) } }
            .contentShape(Rectangle())
            .modifier(_OptionalTap(action: tap))
            .modifier(_TableRowMenu(menu: menu))
            .modifier(_TableRowDrag(makeItem: entry.dragItem))
            .modifier(_TableRowDrop(drop: entry.drop))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func cells(_ value: Value, _ columns: [TableColumn<Value>]) -> some View {
        let layout = layout(columns)
        return layout {
            ForEach(columns.indices, id: \.self) { index in
                columns[index].content(value)
                    .foregroundStyle(index == 0 ? HierarchicalShapeStyle.primary : .secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func choose(_ id: AnyHashable) {
        if let toggle = selection?.toggle { toggle(id) } else { selection?.select(id) }
        selectionMenu?.primaryAction?([id])
    }

    /// What a row's menu is about: the selection it is part of, else the row.
    private func chosen(with id: AnyHashable) -> [AnyHashable] {
        let current = selection?.current() ?? []
        return current.contains(id) ? current : [id]
    }
}

/// Columns with room between them: fixed widths first, the rest shared evenly within their limits.
struct _TouchTableLayout: Layout, Equatable {
    let columns: [_TableColumnSpec]
    let gap: CGFloat

    private func widths(for width: CGFloat?) -> [CGFloat] {
        var widths = columns.map { $0.fixed ?? $0.ideal ?? 100 }
        guard let width else { return widths }
        var open = columns.indices.filter { columns[$0].fixed == nil }
        var remaining = max(0, width - gap * CGFloat(max(0, columns.count - 1)) - columns.indices.filter { columns[$0].fixed != nil }.reduce(0) { $0 + widths[$1] })
        while !open.isEmpty {
            let share = remaining / CGFloat(open.count)
            // Those at a limit first: what they leave is shared again.
            let limited = open.filter { max(columns[$0].min ?? 0, min(columns[$0].max ?? .infinity, share)) != share }
            for index in limited.isEmpty ? open : limited {
                widths[index] = max(columns[index].min ?? 0, min(columns[index].max ?? .infinity, share))
                remaining = max(0, remaining - widths[index])
            }
            if limited.isEmpty { break }
            open.removeAll { limited.contains($0) }
        }
        return widths
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let widths = widths(for: proposal.width)
        let height = zip(subviews, widths).reduce(CGFloat(0)) { max($0, $1.0.sizeThatFits(ProposedViewSize(width: $1.1, height: proposal.height)).height) }
        return CGSize(width: proposal.width ?? widths.reduce(0, +) + gap * CGFloat(max(0, columns.count - 1)), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(for: bounds.width)) {
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + gap
        }
    }
}
#endif
