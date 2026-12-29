import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Safe areas. A host whose window runs under bars (iOS) lays the root out inside them and tells the graph how far the
// window goes on past each edge (`ViewGraph.setSafeArea`). Views stay inside unless they ignore the safe area: then the
// edges that lie on the safe area's move out to the window's. Hosts that report nothing (`RenderBackend.tracksSafeArea`)
// cost nothing: no view gets an attribute for it.

/// What covers a window's edges: the system's bars and the app's own native ones, and the on-screen keyboard.
public struct SafeAreaInsets: Hashable, Sendable {
    public var container = EdgeInsets()
    /// The keyboard's height above the window's bottom edge (0: none)
    public var keyboard: CGFloat = 0

    public init(container: EdgeInsets = EdgeInsets(), keyboard: CGFloat = 0) {
        self.container = container
        self.keyboard = keyboard
    }

    /// The insets the root is laid out in.
    public var all: EdgeInsets {
        var insets = container
        insets.bottom = max(insets.bottom, keyboard)
        return insets
    }

    /// How far a view that ignores `regions` goes out on each edge.
    func ignored(_ regions: SafeAreaRegions, edges: Edge.Set) -> EdgeInsets {
        var insets = regions.contains(.container) ? container : EdgeInsets()
        if keyboard > container.bottom {
            // The keyboard lies over the bottom bar's edge: only a view that ignores it goes there.
            insets.bottom = !regions.contains(.keyboard) ? 0 : regions.contains(.container) ? keyboard : keyboard - container.bottom
        }
        return EdgeInsets(
            top: edges.contains(.top) ? insets.top : 0, leading: edges.contains(.leading) ? insets.leading : 0,
            bottom: edges.contains(.bottom) ? insets.bottom : 0, trailing: edges.contains(.trailing) ? insets.trailing : 0)
    }

    /// What is left for the views inside one that went out by `insets`.
    func subtracting(_ insets: EdgeInsets) -> SafeAreaInsets {
        var rest = self
        rest.container.top -= insets.top
        rest.container.leading -= insets.leading
        rest.container.trailing -= insets.trailing
        rest.container.bottom = max(0, container.bottom - insets.bottom)
        rest.keyboard = max(0, keyboard - insets.bottom)
        return rest
    }
}

/// The safe area as a view sees it, in its geometry's space.
struct SafeArea: Equatable {
    /// The area the insets lie around
    var rect: CGRect
    var insets: SafeAreaInsets

    private static let tolerance: CGFloat = 0.5

    /// `insets` on the edges of `frame` that lie on the safe area's (or past them).
    func touching(_ frame: CGRect, _ insets: EdgeInsets) -> EdgeInsets {
        EdgeInsets(
            top: frame.minY <= rect.minY + Self.tolerance ? max(0, insets.top - (rect.minY - frame.minY)) : 0,
            leading: frame.minX <= rect.minX + Self.tolerance ? max(0, insets.leading - (rect.minX - frame.minX)) : 0,
            bottom: frame.maxY >= rect.maxY - Self.tolerance ? max(0, insets.bottom - (frame.maxY - rect.maxY)) : 0,
            trailing: frame.maxX >= rect.maxX - Self.tolerance ? max(0, insets.trailing - (frame.maxX - rect.maxX)) : 0)
    }
}

public struct _IgnoresSafeAreaModifier: ViewModifier, Equatable {
    let regions: SafeAreaRegions
    let edges: Edge.Set
    public typealias Body = Never

    public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        guard let safeArea = inputs.safeArea else { return body(inputs) }
        let geometry = inputs.geometry
        let extent = Attribute<EdgeInsets>(inputs.subgraph, isEqual: { $0 == $1 }) {
            let value = modifier.attribute.value, area = safeArea.value
            return area.touching(geometry.value.frame, area.insets.ignored(value.regions, edges: value.edges))
        }
        let inner = Attribute<SafeArea>(inputs.subgraph, isEqual: { $0 == $1 }) {
            let area = safeArea.value, out = extent.value
            return SafeArea(rect: area.rect.outset(by: out), insets: area.insets.subtracting(out))
        }
        let childGeometry = inputs.makeChildGeometry()
        var childInputs = inputs.child(geometry: childGeometry)
        childInputs.safeArea = inner
        let outputs = body(childInputs)
        let layout = outputs.layout
        childGeometry.setRule {
            let placed = geometry.value, out = extent.value
            if out == EdgeInsets() { return placed }
            // The view is asked again with the larger space, and centred in it, as in a window without bars.
            let area = placed.frame.outset(by: out)
            var proposal = placed.proposal
            proposal.width = proposal.width.map { $0 + out.horizontal }
            proposal.height = proposal.height.map { $0 + out.vertical }
            let size = layout.value.sizeThatFits(proposal)
            return ViewGeometry(
                origin: CGPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2), size: size, proposal: proposal)
        }
        return outputs
    }
}

extension _ViewInputs {
    /// Moves the view's edges along `axes` that lie on the safe area's out to the window's; returns how far.
    mutating func extendingUnderSafeArea(_ axes: @escaping @MainActor () -> Axis.Set) -> Attribute<EdgeInsets>? {
        guard let safeArea else { return nil }
        let placed = geometry
        let extent = Attribute<EdgeInsets>(subgraph, isEqual: { $0 == $1 }) {
            let area = safeArea.value, axes = axes()
            var insets = area.touching(placed.value.frame, area.insets.all)
            if !axes.contains(.vertical) { (insets.top, insets.bottom) = (0, 0) }
            if !axes.contains(.horizontal) { (insets.leading, insets.trailing) = (0, 0) }
            return insets
        }
        let extended = makeChildGeometry()
        self = child(geometry: extended)
        extended.setRule {
            let geometry = placed.value, frame = geometry.frame.outset(by: extent.value)
            return ViewGeometry(origin: frame.origin, size: frame.size, proposal: geometry.proposal)
        }
        return extent
    }
}

extension EdgeInsets {
    func adding(_ other: EdgeInsets?) -> EdgeInsets {
        guard let other else { return self }
        return EdgeInsets(top: top + other.top, leading: leading + other.leading, bottom: bottom + other.bottom, trailing: trailing + other.trailing)
    }
}

extension ScrollGeometry {
    /// As apps see it: at rest the content's offset is minus the bars' insets.
    func inside(_ bars: EdgeInsets?) -> ScrollGeometry {
        guard let bars, bars != EdgeInsets() else { return self }
        return ScrollGeometry(
            contentOffset: CGPoint(x: contentOffset.x - bars.leading, y: contentOffset.y - bars.top), contentSize: contentSize,
            contentInsets: contentInsets.adding(bars), containerSize: containerSize)
    }
}

// MARK: - Insets of the app's own

/// The view that bars or padding take room from (`safeAreaInset`, `safeAreaPadding`).
struct _SafeAreaContainer: ViewModifier {
    typealias Body = Never
    static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        var inputs = inputs
        if inputs.safeArea != nil { inputs.safeAreaContainer = inputs.geometry }
        return body(inputs)
    }
}

/// The rest of that view: what the bars took counts as its safe area's insets.
struct _SafeAreaContent: ViewModifier {
    typealias Body = Never
    static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        guard let safeArea = inputs.safeArea, let container = inputs.safeAreaContainer else { return body(inputs) }
        var inputs = inputs
        let geometry = inputs.geometry
        inputs.safeAreaContainer = nil
        inputs.safeArea = Attribute<SafeArea>(inputs.subgraph, isEqual: { $0 == $1 }) {
            let area = safeArea.value, whole = container.value.frame, frame = geometry.value.frame
            return area.inside(whole, content: frame)
        }
        return body(inputs)
    }
}

extension SafeArea {
    /// The area of what is left at `frame` of a view at `whole`.
    func inside(_ whole: CGRect, content frame: CGRect) -> SafeArea {
        let taken = EdgeInsets(
            top: max(0, frame.minY - whole.minY), leading: max(0, frame.minX - whole.minX),
            bottom: max(0, whole.maxY - frame.maxY), trailing: max(0, whole.maxX - frame.maxX))
        // The keyboard stays the keyboard's, for the views that ignore it.
        let keyboard = touching(whole, EdgeInsets(top: 0, leading: 0, bottom: insets.keyboard, trailing: 0)).bottom
        return SafeArea(rect: frame, insets: SafeAreaInsets(
            container: touching(whole, insets.container).adding(taken), keyboard: keyboard > 0 ? keyboard + taken.bottom : 0))
    }
}

/// The navigation bar at the top of a navigation container (the outermost one), over its content, which has the room below.
struct _NavigationBarSpace: ViewModifier {
    typealias Body = Never
    static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        guard let bar = inputs.navigationBar, let safeArea = inputs.safeArea else { return body(inputs) }
        let whole = inputs.geometry, tracer = inputs.tracer
        let outputs = inputs.makeUnaryLayout(component: "navigationBar", separatePlacement: false, body: { inner in
            var inner = inner
            let geometry = inner.geometry
            inner.navigationBar = nil
            inner.safeArea = Attribute<SafeArea>(inner.subgraph, isEqual: { $0 == $1 }) {
                safeArea.value.inside(whole.value.frame, content: geometry.value.frame)
            }
            return body(inner)
        }) { child, path in
            PaddingComputer(insets: EdgeInsets(top: bar.value, leading: 0, bottom: 0, trailing: 0), child: child, path: path, tracer: tracer)
        }
        if let view = inputs.host.renderer.backend.navigationBar {
            var inputs = inputs
            inputs.accessibility = nil
            inputs.geometry = Attribute<ViewGeometry>(inputs.subgraph, isEqual: { $0 == $1 }) {
                let frame = whole.value.frame, size = CGSize(width: frame.width, height: bar.value)
                return ViewGeometry(origin: frame.origin, size: size, proposal: ProposedViewSize(size))
            }
            inputs.makePlatformNode(content: inputs.constant(.platformView(PlatformViewToken(object: view, version: 0))))
        }
        return outputs
    }
}

extension CGRect {
    func outset(by insets: EdgeInsets) -> CGRect {
        CGRect(x: minX - insets.leading, y: minY - insets.top, width: width + insets.horizontal, height: height + insets.vertical)
    }
}

extension View {
    public func ignoresSafeArea(_ regions: SafeAreaRegions = .all, edges: Edge.Set = .all) -> some View {
        modifier(_IgnoresSafeAreaModifier(regions: regions, edges: edges))
    }

    public func edgesIgnoringSafeArea(_ edges: Edge.Set) -> some View { ignoresSafeArea(edges: edges) }
}
