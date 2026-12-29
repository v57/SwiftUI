#if os(iOS)
import Foundation
import CoreGraphics

// iOS sheets: in a compact width a card on the bottom edge that a finger drags between its detents and away, elsewhere a
// card in the middle.

struct _TouchSheet: View {
    let entry: PresentationEntry
    @Environment(\._windowWidthClass) private var widthClass
    @Environment(\.colorScheme) private var scheme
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
                    Color.black.opacity(scheme == .dark ? 0.48 : 0.2).ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { entry.interactiveDismiss() }
                }
                if isCompact { bottomCard(room, bottom: bottom) } else { centerCard(room).offset(y: (bottom - proxy.safeAreaInsets.top) / 2) }
            }
            .frame(width: room.width, height: room.height, alignment: isCompact ? .bottom : .center)
        }
    }

    // MARK: Compact

    /// The heights are the content's: the card goes on under it to the screen's edge.
    private func height(_ detent: PresentationDetent, _ room: CGSize) -> CGFloat {
        switch detent.kind {
        case .large: room.height
        case .medium: room.height * 0.56
        case .height(let height): min(room.height, height)
        case .fraction(let fraction): min(room.height, room.height * fraction)
        }
    }

    private func bottomCard(_ room: CGSize, bottom: CGFloat) -> some View {
        let detents = appearance.detents.isEmpty ? [.large] : Array(appearance.detents)
        let heights = detents.map { ($0, height($0, room)) }.sorted { $0.1 < $1.1 }
        let current = appearance.selectedDetent?.wrappedValue ?? chosen
        let resting = heights.first { $0.0 == current } ?? heights[0]
        let tallest = heights[heights.count - 1].1
        let stretched = resting.1 - drag
        // Past the tallest detent it follows the finger only a little, below the lowest one it moves down whole.
        let height = stretched > tallest ? tallest + min(20, (stretched - tallest) / 8) : max(stretched, heights[0].1)
        let down = max(0, heights[0].1 - stretched)
        // Lower than the screen it floats: smaller, off the edges, of glass. On its way up it grows into the edges.
        let lower = heights.last { $0.1 < room.height }?.1
        let growth: CGFloat = lower.map { tallest < room.height ? 0 : max(0, min(1, (height - $0) / (room.height - $0))) } ?? 1
        let isShort = growth == 0 && height < 110
        let inset = isShort ? 28 : 8 * (1 - growth)
        let under = isShort ? 0 : bottom
        let scale = (room.width - 2 * inset) / max(1, room.width)
        let top = appearance.cornerRadius ?? (isShort ? 48 : 38) / scale
        let low = appearance.cornerRadius ?? (isShort ? 48 : bottom > 0 ? 54 : 38) / scale
        let shape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: growth < 1 ? low : 0, bottomTrailingRadius: growth < 1 ? low : 0, topTrailingRadius: top)
        let card = _OutsetShape(shape: shape, bottom: under)
        let showsGrabber = appearance.dragIndicator == .visible || appearance.dragIndicator == .automatic && detents.count > 1
        let isGlass = growth < 1 && appearance.background == nil
        // The scale also moves the card off the edge: an offset would take it out of the bottom safe area.
        let shift = isShort ? bottom - inset : -inset
        let anchor = scale < 1 ? height + under + shift / (1 - scale) : 0
        let whole = height + under + (growth < 1 ? 0 : 60)
        func end(_ translation: CGFloat) {
            let end = resting.1 - translation
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                drag = 0
                if end < heights[0].1 / 2 { return entry.interactiveDismiss() }
                guard let nearest = heights.min(by: { abs($0.1 - end) < abs($1.1 - end) }) else { return }
                chosen = nearest.0
                appearance.selectedDetent?.wrappedValue = nearest.0
            }
        }
        return ZStack(alignment: .top) {
            Group {
                if isGlass { shape.fill(_GlassStyle(glass: .regular)) }
                if !isGlass || growth > 0 { shape.fill(appearance.background ?? AnyShapeStyle(Color.sheetBackground)).opacity(isGlass ? growth : 1) }
            }
            .frame(width: room.width, height: max(0, whole))
            _PresentationContent(entry: entry)
            .environment(\._isRaised, true)
            .environment(\._isOnGlass, isGlass)
            .frame(width: room.width, height: max(0, height))
            .clipShape(card)
            .overlay(alignment: .top) {
                if showsGrabber {
                    Capsule().fill(HierarchicalShapeStyle.tertiary).frame(width: 60, height: 4.5).padding(.top, 5.5).allowsHitTesting(false)
                }
            }
            }
            .frame(width: room.width, height: max(0, height), alignment: .top)
            .contentShape(card)
            .gesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .global)
                    .onChanged { drag = $0.translation.height }
                    .onEnded { end($0.predictedEndTranslation.height) })
            .modifier(_SheetDragModifier { event in
                // The content scrolls once the card is at its tallest, at once where the app wants that.
                let highest = appearance.contentInteraction == .scrolls ? 0 : resting.1 - tallest
                switch event {
                case .moved(let distance):
                    drag = max(highest, distance)
                    return .init(distance: drag)
                case let .ended(distance, velocity):
                    end(max(highest, distance) + velocity * 0.15)
                    return .init(distance: 0)
                }
            })
            .scaleEffect(scale, anchor: UnitPoint(x: 0.5, y: anchor / max(1, height)))
            .offset(y: down)
            .transition(.move(edge: .bottom))
    }

    // MARK: Regular

    private var ground: AnyShapeStyle { appearance.background ?? AnyShapeStyle(Color.sheetBackground) }
    private var radius: CGFloat { appearance.cornerRadius ?? 34 }

    private func centerCard(_ room: CGSize) -> some View {
        let sizing = appearance.sizing
        let isPage = sizing == .page
        let limit = CGSize(width: min(room.width - 40, isPage ? 800 : sizing.idealSize?.width ?? 580), height: min(room.height - 40, isPage ? 960 : sizing.idealSize?.height ?? 660))
        let fits = sizing == .fitted
        return _PresentationContent(entry: entry).environment(\._isRaised, true).environment(\.horizontalSizeClass, isPage ? .regular : .compact).frame(maxWidth: fits ? nil : .infinity, maxHeight: fits ? nil : .infinity)
        .frame(width: fits ? nil : limit.width, height: fits ? nil : limit.height)
        .background(RoundedRectangle(cornerRadius: radius).fill(ground))
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .contentShape(RoundedRectangle(cornerRadius: radius))
        .shadow(color: .black.opacity(0.2), radius: 30, y: 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// How a scroll in a sheet moves the sheet: down positive, since its start.
public enum SheetDrag: Sendable {
    public struct Answer: Sendable {
        /// How far the sheet went
        public var distance: CGFloat
    }
    case moved(CGFloat), ended(CGFloat, velocity: CGFloat)
}

struct _SheetDragModifier: PlatformEffectModifier {
    static var hasActions: Bool { true }
    static var pathComponent: String { "sheetDrag" }
    let action: @MainActor (SheetDrag) -> SheetDrag.Answer
    func effect(size: CGSize) -> DisplayEffect { .group }
    func actions(modifier: Attribute<Self>) -> RenderActions {
        var actions = RenderActions()
        actions.sheetDrag = { [weak modifier] event in
            guard let modifier else { return .init(distance: 0) }
            return AnyAttribute.withoutDependencies { modifier.value.action }(event)
        }
        return actions
    }
}

/// The shape going on past its bottom edge: what it clips may lie under the home indicator.
private struct _OutsetShape<S: Shape>: Shape {
    let shape: S
    let bottom: CGFloat
    func path(in rect: CGRect) -> Path { shape.path(in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + bottom)) }
}
#endif
