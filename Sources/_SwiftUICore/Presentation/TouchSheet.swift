#if os(iOS)
import Foundation
import CoreGraphics

// iOS sheets: in a compact width a card on the bottom edge that a finger drags between its detents and away, elsewhere a
// card in the middle. Its toolbar items and title sit along its top, as in a navigation bar.

struct _TouchSheet: View {
    let entry: PresentationEntry
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var chosen: PresentationDetent?
    @State private var drag: CGFloat = 0

    private var appearance: PresentationAppearance { entry.appearanceBox.appearance }
    private var isCompact: Bool { widthClass != .regular }

    var body: some View {
        let appearance = self.appearance
        GeometryReader { proxy in
            let room = CGSize(width: proxy.size.width, height: proxy.size.height)
            let bottom = proxy.safeAreaInsets.bottom
            ZStack(alignment: isCompact ? .bottom : .center) {
                if !appearance.isBackgroundInteractive {
                    Color.black.opacity(0.2).ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { entry.interactiveDismiss() }
                }
                if isCompact { bottomCard(room, bottom: bottom) } else { centerCard(room) }
            }
            .frame(width: room.width, height: room.height, alignment: isCompact ? .bottom : .center)
        }
    }

    private var ground: AnyShapeStyle { appearance.background ?? AnyShapeStyle(Color.sheetBackground) }

    // MARK: Compact

    private func height(_ detent: PresentationDetent, _ room: CGSize, bottom: CGFloat) -> CGFloat {
        let full = room.height - 10
        return switch detent.kind {
        case .large: full
        case .medium: min(full, (room.height + bottom) / 2 - bottom)
        case .height(let height): min(full, height)
        case .fraction(let fraction): min(full, (room.height + bottom) * fraction - bottom)
        }
    }

    private func bottomCard(_ room: CGSize, bottom: CGFloat) -> some View {
        let detents = appearance.detents.isEmpty ? [.large] : Array(appearance.detents)
        let heights = detents.map { ($0, height($0, room, bottom: bottom)) }.sorted { $0.1 < $1.1 }
        let current = appearance.selectedDetent?.wrappedValue ?? chosen
        let resting = heights.first { $0.0 == current } ?? heights[0]
        let tallest = heights[heights.count - 1].1
        let stretched = resting.1 - drag
        // Past the tallest detent it follows the finger only a little, below the lowest one it moves down whole.
        let height = stretched > tallest ? tallest + min(20, (stretched - tallest) / 8) : max(stretched, heights[0].1)
        let down = max(0, heights[0].1 - stretched)
        let shape = UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius)
        let showsGrabber = appearance.dragIndicator == .visible || appearance.dragIndicator == .automatic && detents.count > 1
        return VStack(spacing: 0) {
            _SheetTopBar(entry: entry, showsGrabber: showsGrabber)
            _PresentationContent(entry: entry).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: room.width, height: max(0, height))
        .clipShape(shape.outset(bottom: 200))
        .background { shape.fill(ground).ignoresSafeArea(edges: .bottom) }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { drag = $0.translation.height }
                .onEnded { value in
                    let end = resting.1 - value.predictedEndTranslation.height
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                        drag = 0
                        if end < heights[0].1 / 2 { return entry.interactiveDismiss() }
                        guard let nearest = heights.min(by: { abs($0.1 - end) < abs($1.1 - end) }) else { return }
                        chosen = nearest.0
                        appearance.selectedDetent?.wrappedValue = nearest.0
                    }
                })
        .offset(y: down)
        .transition(.move(edge: .bottom))
    }

    private var radius: CGFloat { appearance.cornerRadius ?? 34 }

    // MARK: Regular

    private func centerCard(_ room: CGSize) -> some View {
        let sizing = appearance.sizing
        let isPage = sizing == .page
        let limit = CGSize(width: min(room.width - 40, isPage ? 800 : sizing.idealSize?.width ?? 580), height: min(room.height - 40, isPage ? 960 : sizing.idealSize?.height ?? 680))
        let fits = sizing == .fitted
        return VStack(spacing: 0) {
            _SheetTopBar(entry: entry, showsGrabber: false)
            _PresentationContent(entry: entry).frame(maxWidth: fits ? nil : .infinity, maxHeight: fits ? nil : .infinity)
        }
        .frame(width: fits ? nil : limit.width, height: fits ? nil : limit.height)
        .background(RoundedRectangle(cornerRadius: radius).fill(ground))
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .contentShape(RoundedRectangle(cornerRadius: radius))
        .shadow(color: .black.opacity(0.2), radius: 30, y: 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// The top of a sheet or a cover: its title between its leading and trailing toolbar items.
struct _SheetTopBar: View {
    let entry: PresentationEntry
    let showsGrabber: Bool

    private static let leading: Set<ToolbarItemPlacement> = [.navigation, .cancellationAction, .topBarLeading]

    var body: some View {
        let items = entry.toolbar.value.filter { !$0.isSidebarItem && $0.search == nil }
        let search = entry.toolbar.value.first { $0.search != nil }
        let title = entry.title.value
        VStack(spacing: 0) {
            if showsGrabber {
                Capsule().fill(HierarchicalShapeStyle.tertiary).frame(width: 36, height: 5).padding(.top, 6)
            }
            if !items.isEmpty || title != nil {
                ZStack {
                    if let principal = items.first(where: { $0.placement == .principal }) {
                        item(principal)
                    } else if let title {
                        title.font(.headline).lineLimit(1).padding(.horizontal, 80)
                    }
                    HStack(spacing: 14) {
                        ForEach(items.filter { Self.leading.contains($0.placement) }, id: \.id) { item($0) }
                        Spacer(minLength: 0)
                        ForEach(items.filter { !Self.leading.contains($0.placement) && $0.placement != .principal }, id: \.id) { item($0) }
                    }
                }
                .padding(.horizontal, 20)
                .frame(minHeight: 44)
                .padding(.top, showsGrabber ? 4 : 10)
            }
            if let search { search.content.environment(\.self, search.environment).padding(.horizontal, 16).padding(.vertical, 6) }
        }
    }

    @ViewBuilder private func item(_ entry: ToolbarEntry) -> some View {
        if let button = entry.button {
            Button(action: button.action) {
                if let symbol = button.systemImage {
                    Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(minWidth: 32, minHeight: 44)
                } else {
                    Text(button.title ?? "").fontWeight(entry.placement == .confirmationAction ? .semibold : .regular)
                }
            }
            .buttonStyle(.borderless)
            .disabled(!button.isEnabled)
            .accessibilityLabel(button.title ?? button.help ?? "")
        } else {
            entry.content.environment(\.self, entry.environment)
        }
    }
}

extension UnevenRoundedRectangle {
    /// The shape going on past its bottom edge: what it clips may lie under the home indicator.
    fileprivate func outset(bottom: CGFloat) -> some Shape { _OutsetShape(shape: self, bottom: bottom) }
}

private struct _OutsetShape<S: Shape>: Shape {
    let shape: S
    let bottom: CGFloat
    func path(in rect: CGRect) -> Path { shape.path(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + bottom)) }
}
#endif
