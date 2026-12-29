import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// What a stack measured of its children, kept from one of its layout computers to the next (a
/// container makes a new computer whenever a child changes). An entry is valid while the child
/// has the same computer (computers never change their answers) and the cross-axis proposal is
/// the same: building one card in a 500-view stack measured all 500 again for every proposal.
public final class _StackLayoutCache {
    struct Entry {
        var computer: LayoutComputer?
        /// Main-axis length offered nothing and offered infinity.
        var min: CGFloat?
        var max: CGFloat?
        /// Size for an unspecified main-axis proposal.
        var ideal: CGSize?
        /// Size offered its own (fixed) length, for children whose minimum and maximum agree.
        var rigid: CGSize?
        var priority: Double?
        var isSpacer: Bool?
        var spacing: ViewSpacing?
        /// The cross-axis guide's value at a size.
        var alignment: (size: CGSize, value: CGFloat)?
    }

    var entries: [Entry] = []
    /// The cross-axis proposal the entries' sizes answer.
    var cross: CGFloat??
    var alignmentKey: AlignmentKey?

    init() {}

    /// Entries for `subviews`, dropping the ones whose child changed (or all, when the cross-axis
    /// proposal did).
    func prepare(_ subviews: LayoutSubviews, cross: CGFloat?) {
        if self.cross != .some(cross) {
            self.cross = .some(cross)
            for index in entries.indices {
                let computer = entries[index].computer
                let spacing = entries[index].spacing, priority = entries[index].priority, isSpacer = entries[index].isSpacer
                entries[index] = Entry(computer: computer, priority: priority, isSpacer: isSpacer, spacing: spacing)
            }
        }
        prepare(subviews)
    }

    /// Entries for `subviews`, for the current cross-axis proposal.
    func prepare(_ subviews: LayoutSubviews) {
        if entries.count != subviews.count {
            if entries.count > subviews.count { entries.removeLast(entries.count - subviews.count) }
            while entries.count < subviews.count { entries.append(Entry()) }
        }
        for index in 0..<subviews.count where entries[index].computer !== subviews[index].computer {
            entries[index] = Entry(computer: subviews[index].computer)
        }
    }
}

/// Shared HStack/VStack algorithm (mirrors SwiftUI's): children are offered space in order of
/// descending layout priority and, within a priority, ascending flexibility.
///
/// Nonisolated, with loops rather than closures: a main-actor closure passed to the standard
/// library checks the executor on every call, and stacks call them per child and per probe.
nonisolated struct StackAlgorithm {
    let axis: Axis
    let spacing: CGFloat?
    /// Measurements kept between the stack's layout computers (nil: measure everything).
    var cache: _StackLayoutCache? = nil

    init(axis: Axis, spacing: CGFloat?, cache: _StackLayoutCache? = nil) {
        self.axis = axis
        self.spacing = spacing
        self.cache = cache
    }

    private func spacing(of subviews: LayoutSubviews, _ index: Int) -> ViewSpacing {
        guard let cache else { return subviews[index].spacing }
        if let value = cache.entries[index].spacing { return value }
        let value = subviews[index].spacing
        cache.entries[index].spacing = value
        return value
    }

    func spacings(_ subviews: LayoutSubviews) -> [CGFloat] {
        guard subviews.count > 1 else { return [] }
        cache?.prepare(subviews)
        var result: [CGFloat] = []
        result.reserveCapacity(subviews.count - 1)
        // Explicit spacing applies everywhere (SwiftUI doesn't collapse it around spacers).
        if let spacing {
            for _ in 0..<(subviews.count - 1) { result.append(spacing) }
            return result
        }
        var previous = spacing(of: subviews, 0)
        for index in 1..<subviews.count {
            let next = spacing(of: subviews, index)
            result.append(previous.distance(to: next, along: axis))
            previous = next
        }
        return result
    }

    func childSizes(_ proposal: ProposedViewSize, _ subviews: LayoutSubviews, spacings: [CGFloat]) -> [CGSize] {
        let cross = proposal[axis.other]
        let count = subviews.count
        cache?.prepare(subviews, cross: cross)
        var sizes = [CGSize](repeating: .zero, count: count)
        guard let main = proposal[axis], main.isFinite else {
            let childProposal = ProposedViewSize(main: proposal[axis], cross: cross, axis: axis)
            for index in 0..<count {
                if let cache, proposal[axis] == nil {
                    if let ideal = cache.entries[index].ideal {
                        sizes[index] = ideal
                    } else {
                        sizes[index] = subviews[index].sizeThatFits(childProposal)
                        cache.entries[index].ideal = sizes[index]
                    }
                } else {
                    sizes[index] = subviews[index].sizeThatFits(childProposal)
                }
            }
            return sizes
        }
        var spacingTotal: CGFloat = 0
        for value in spacings { spacingTotal += value }
        var remaining = max(0, main - spacingTotal)
        var mins = [CGFloat](repeating: 0, count: count)
        var maxs = [CGFloat](repeating: 0, count: count)
        var priorities = [Double](repeating: 0, count: count)
        var isSpacer = [Bool](repeating: false, count: count)
        let minProposal = ProposedViewSize(main: 0, cross: cross, axis: axis)
        let maxProposal = ProposedViewSize(main: .infinity, cross: cross, axis: axis)
        for index in 0..<count {
            if let value = cache?.entries[index].min {
                mins[index] = value
            } else {
                mins[index] = subviews[index].sizeThatFits(minProposal)[axis]
                cache?.entries[index].min = mins[index]
            }
        }
        for index in 0..<count {
            if let value = cache?.entries[index].max {
                maxs[index] = value
            } else {
                maxs[index] = subviews[index].sizeThatFits(maxProposal)[axis]
                cache?.entries[index].max = maxs[index]
            }
        }
        var uniform = true
        for index in 0..<count {
            if let cache, let priority = cache.entries[index].priority, let spacer = cache.entries[index].isSpacer {
                priorities[index] = priority
                isSpacer[index] = spacer
            } else {
                priorities[index] = subviews[index].priority
                isSpacer[index] = subviews[index].isSpacer
                cache?.entries[index].priority = priorities[index]
                cache?.entries[index].isSpacer = isSpacer[index]
            }
            if priorities[index] != priorities[0] { uniform = false }
        }
        let distinctPriorities = uniform ? (count > 0 ? [priorities[0]] : []) : Array(Set(priorities)).sorted(by: >)
        var views: [Int] = []
        views.reserveCapacity(count)
        // Spacers are offered space after every other view, whatever their priority (Apple's HStack: a
        // `.layoutPriority(-1)` text beside a `Spacer` keeps its full width, beside a flexible view it gets none), in
        // priority order among themselves; until then each keeps its minimum in reserve.
        var spacers: [Int] = []
        var spacerReserve: CGFloat = 0
        for index in 0..<count where isSpacer[index] {
            spacers.append(index)
            spacerReserve += mins[index]
        }
        for priority in distinctPriorities {
            var lowerMinimums: CGFloat = 0
            views.removeAll(keepingCapacity: true)
            for index in 0..<count where !isSpacer[index] {
                if priorities[index] < priority { lowerMinimums += mins[index] }
                if priorities[index] == priority { views.append(index) }
            }
            guard !views.isEmpty else { continue }
            var available = remaining - lowerMinimums
            var used: CGFloat = 0
            // Least flexible first: `Text` + `Spacer` gives the text everything but the spacer's minimum. Among equally
            // flexible ones (without bound, usually) the largest minimum first, so the others share what it leaves
            // (measured: a color beside a view at least 60 wide gets 40 of 100).
            views.sort { (maxs[$0] - mins[$0], -mins[$0], $0) < (maxs[$1] - mins[$1], -mins[$1], $1) }
            var left = views.count
            for index in views {
                let size: CGSize
                if mins[index] == maxs[index] {
                    // A child as long along the axis whatever it is offered (its minimum and
                    // maximum probes agree) is offered that length: the same size as its share,
                    // but a proposal that stays the same when space shifts elsewhere in the stack
                    // (one view growing in a long stack offered every view below a new share).
                    if let rigid = cache?.entries[index].rigid {
                        size = rigid
                    } else {
                        size = subviews[index].sizeThatFits(ProposedViewSize(main: mins[index], cross: cross, axis: axis))
                        cache?.entries[index].rigid = size
                    }
                } else {
                    let share = max(0, (available - spacerReserve) / CGFloat(left))
                    size = subviews[index].sizeThatFits(ProposedViewSize(main: share, cross: cross, axis: axis))
                }
                sizes[index] = size
                available -= size[axis]
                used += size[axis]
                left -= 1
            }
            remaining -= used
        }
        if !spacers.isEmpty {
            spacers.sort { (priorities[$0], -$0) > (priorities[$1], -$1) }
            var available = remaining
            var left = spacers.count
            for index in spacers {
                let share = max(0, available / CGFloat(left))
                let size = subviews[index].sizeThatFits(ProposedViewSize(main: share, cross: cross, axis: axis))
                sizes[index] = size
                available -= size[axis]
                left -= 1
            }
        }
        return sizes
    }

    /// The value of the cross-axis guide `key` for child `index` at `size`.
    private func alignment(_ key: AlignmentKey, _ subviews: LayoutSubviews, _ index: Int, size: CGSize) -> CGFloat {
        guard let cache else { return subviews[index].alignment(key, size: size) }
        if cache.alignmentKey != key {
            cache.alignmentKey = key
            for entry in cache.entries.indices { cache.entries[entry].alignment = nil }
        }
        if let memo = cache.entries[index].alignment, memo.size == size { return memo.value }
        let value = subviews[index].alignment(key, size: size)
        cache.entries[index].alignment = (size, value)
        return value
    }

    func sizeThatFits(_ proposal: ProposedViewSize, _ subviews: LayoutSubviews, crossGuide: AlignmentKey? = nil) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let spacings = spacings(subviews)
        let sizes = childSizes(proposal, subviews, spacings: spacings)
        var main: CGFloat = 0
        var cross: CGFloat = 0
        for size in sizes {
            main += size[axis]
            cross = max(cross, size[axis.other])
        }
        for value in spacings { main += value }
        if let crossGuide, subviews.count > 1 {
            // Children are aligned on the guide: the stack spans the union of their extents
            // (alignment guides can make it larger than any child).
            var above: CGFloat = 0
            var below: CGFloat = 0
            for index in 0..<subviews.count {
                let value = alignment(crossGuide, subviews, index, size: sizes[index])
                above = max(above, value)
                below = max(below, sizes[index][axis.other] - value)
            }
            cross = max(cross, above + below)
        }
        return CGSize(main: main, cross: cross, axis: axis)
    }

    func place(in bounds: CGRect, proposal original: ProposedViewSize, _ subviews: LayoutSubviews, crossGuide: AlignmentKey) {
        guard !subviews.isEmpty else { return }
        let spacings = spacings(subviews)
        // Re-run the allocation with the proposal the stack was sized for (not its bounds), so
        // placement agrees with sizeThatFits (SwiftUI does the same).
        var proposal = original
        if proposal[axis.other] == nil { proposal[axis.other] = bounds.size[axis.other] }
        let sizes = childSizes(proposal, subviews, spacings: spacings)
        var alignmentValues = [CGFloat](repeating: 0, count: subviews.count)
        var line: CGFloat = 0
        for index in 0..<subviews.count {
            let value = alignment(crossGuide, subviews, index, size: sizes[index])
            alignmentValues[index] = value
            line = index == 0 ? value : max(line, value)
        }
        var position = bounds.origin[axis]
        let crossOrigin = bounds.origin[axis.other]
        for index in 0..<subviews.count {
            let size = sizes[index]
            let point = axis == .horizontal
                ? CGPoint(x: position, y: crossOrigin + line - alignmentValues[index])
                : CGPoint(x: crossOrigin + line - alignmentValues[index], y: position)
            let childProposal = ProposedViewSize(main: size[axis], cross: proposal[axis.other], axis: axis)
            if let rigid = cache?.entries[index].rigid, rigid == size, cache?.entries[index].min == size[axis] {
                // Offered its own fixed length: the size it was measured at (no lookup).
                subviews[index].place(at: point, size: size, proposal: childProposal)
            } else {
                subviews[index].place(at: point, anchor: .topLeading, proposal: childProposal)
            }
            position += size[axis] + (index < spacings.count ? spacings[index] : 0)
        }
    }
}

public struct _VStackLayout: Layout, Equatable {
    public var alignment: HorizontalAlignment
    public var spacing: CGFloat?

    public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil) {
        self.alignment = alignment
        self.spacing = spacing
    }

    public static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .vertical
        return properties
    }

    public typealias Cache = _StackLayoutCache
    public func makeCache(subviews: Subviews) -> _StackLayoutCache { _StackLayoutCache() }
    /// The cache checks its entries against the children itself.
    public func updateCache(_ cache: inout _StackLayoutCache, subviews: Subviews) {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout _StackLayoutCache) -> CGSize {
        StackAlgorithm(axis: .vertical, spacing: spacing, cache: cache).sizeThatFits(proposal, subviews, crossGuide: alignment.key)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout _StackLayoutCache) {
        StackAlgorithm(axis: .vertical, spacing: spacing, cache: cache).place(in: bounds, proposal: proposal, subviews, crossGuide: alignment.key)
    }

    public func spacing(subviews: Subviews, cache: inout _StackLayoutCache) -> ViewSpacing {
        stackSpacing(subviews, axis: .vertical, cache: cache)
    }

    public func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout _StackLayoutCache) -> CGFloat? {
        // The first (last) child's text baseline is the stack's first (last) baseline.
        guard guide == .firstTextBaseline || guide == .lastTextBaseline || guide == ._firstTextLineCenter else { return nil }
        let algorithm = StackAlgorithm(axis: .vertical, spacing: spacing, cache: cache)
        let spacings = algorithm.spacings(subviews)
        let sizes = algorithm.childSizes(ProposedViewSize(bounds.size), subviews, spacings: spacings)
        var offsets: [CGFloat] = []
        var y: CGFloat = 0
        for index in subviews.indices {
            offsets.append(y)
            y += sizes[index].height + (index < spacings.count ? spacings[index] : 0)
        }
        let order = guide != .lastTextBaseline ? Array(subviews.indices) : subviews.indices.reversed()
        for index in order {
            if let baseline = subviews[index].computer.dimensions(size: sizes[index])[explicit: guide] {
                return offsets[index] + baseline
            }
        }
        return nil
    }
}

public struct _HStackLayout: Layout, Equatable {
    public var alignment: VerticalAlignment
    public var spacing: CGFloat?

    public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil) {
        self.alignment = alignment
        self.spacing = spacing
    }

    public static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .horizontal
        return properties
    }

    public typealias Cache = _StackLayoutCache
    public func makeCache(subviews: Subviews) -> _StackLayoutCache { _StackLayoutCache() }
    /// The cache checks its entries against the children itself.
    public func updateCache(_ cache: inout _StackLayoutCache, subviews: Subviews) {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout _StackLayoutCache) -> CGSize {
        StackAlgorithm(axis: .horizontal, spacing: spacing, cache: cache).sizeThatFits(proposal, subviews, crossGuide: alignment.key)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout _StackLayoutCache) {
        StackAlgorithm(axis: .horizontal, spacing: spacing, cache: cache).place(in: bounds, proposal: proposal, subviews, crossGuide: alignment.key)
    }

    public func spacing(subviews: Subviews, cache: inout _StackLayoutCache) -> ViewSpacing {
        stackSpacing(subviews, axis: .horizontal, cache: cache)
    }

    public func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout _StackLayoutCache) -> CGFloat? {
        // Text baselines propagate out of an HStack (first child that has one).
        guard guide == .firstTextBaseline || guide == .lastTextBaseline || guide == ._firstTextLineCenter else { return nil }
        let algorithm = StackAlgorithm(axis: .horizontal, spacing: spacing, cache: cache)
        let sizes = algorithm.childSizes(ProposedViewSize(bounds.size), subviews, spacings: algorithm.spacings(subviews))
        let line = subviews.indices.map { subviews[$0].computer.dimensions(size: sizes[$0])[alignment] }.max() ?? 0
        for index in subviews.indices {
            let dimensions = subviews[index].computer.dimensions(size: sizes[index])
            if let baseline = dimensions[explicit: guide] {
                return line - dimensions[alignment] + baseline
            }
        }
        return nil
    }
}

public struct _ZStackLayout: Layout, Equatable {
    public var alignment: Alignment
    public init(alignment: Alignment = .center) { self.alignment = alignment }

    /// Children's frames with their alignment guides at the origin (SwiftUI sizes a ZStack to
    /// the union of these, so alignment guides can make it larger than any child).
    private func alignedFrames(_ subviews: Subviews, proposal: ProposedViewSize) -> [CGRect] {
        var frames: [CGRect] = []
        frames.reserveCapacity(subviews.count)
        let horizontal = alignment.horizontal.key, vertical = alignment.vertical.key
        for subview in subviews {
            let size = subview.sizeThatFits(proposal)
            frames.append(CGRect(x: -subview.alignment(horizontal, size: size), y: -subview.alignment(vertical, size: size), width: size.width, height: size.height))
        }
        return frames
    }

    private static func union(_ frames: [CGRect]) -> CGRect? {
        guard var result = frames.first else { return nil }
        for frame in frames.dropFirst() { result = result.union(frame) }
        return result
    }

    public func spacing(subviews: Subviews, cache: inout Void) -> ViewSpacing {
        subviews.reduce(into: ViewSpacing.empty) { $0.formUnion($1.spacing) }
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        Self.union(alignedFrames(subviews, proposal: proposal))?.size ?? .zero
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        // Children are proposed the stack's size (a flexible child fills it).
        let placement = ProposedViewSize(bounds.size)
        let frames = alignedFrames(subviews, proposal: placement)
        guard let union = Self.union(frames) else { return }
        let fx = _LazyGridLayout.fraction(alignment.horizontal), fy = _LazyGridLayout.fraction(alignment.vertical)
        let origin = CGPoint(x: bounds.minX + (bounds.width - union.width) * fx - union.minX, y: bounds.minY + (bounds.height - union.height) * fy - union.minY)
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: origin.x + frame.minX, y: origin.y + frame.minY), proposal: placement)
        }
    }
}

@MainActor
private func stackSpacing(_ subviews: LayoutSubviews, axis: Axis, cache: _StackLayoutCache? = nil) -> ViewSpacing {
    // An empty stack asks for no distance (measured).
    guard !subviews.isEmpty else { return .empty }
    // Children's spacings come from the cache when it has them (a new computer for one changed
    // child asked all of them again).
    cache?.prepare(subviews)
    func spacing(_ index: Int) -> ViewSpacing {
        guard let cache else { return subviews[index].spacing }
        if let value = cache.entries[index].spacing { return value }
        let value = subviews[index].spacing
        cache.entries[index].spacing = value
        return value
    }
    var result = ViewSpacing.empty
    for index in 0..<subviews.count { result.formUnion(spacing(index), edges: axis == .vertical ? .horizontal : .vertical) }
    result.formUnion(spacing(0), edges: axis == .vertical ? .top : .leading)
    result.formUnion(spacing(subviews.count - 1), edges: axis == .vertical ? .bottom : .trailing)
    result.isSpacer = false
    return result
}

public typealias VStackLayout = _VStackLayout
public typealias HStackLayout = _HStackLayout
public typealias ZStackLayout = _ZStackLayout

// MARK: - Stack views

public struct VStack<Content: View>: View {
    let alignment: HorizontalAlignment
    let spacing: CGFloat?
    let content: Content

    public init(alignment: HorizontalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
    }

    public var body: Never { primitiveBody(Self.self) }

    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "VStack")
        let list = Content._makeViewList(view: view.project(inputs) { $0.content }, inputs: inputs.listInputs)
        let layout = view.project(inputs) { _VStackLayout(alignment: $0.alignment, spacing: $0.spacing) }
        return inputs.makeLayoutContainer(layout: layout.attribute, list: list.list)
    }
}

public struct HStack<Content: View>: View {
    let alignment: VerticalAlignment
    let spacing: CGFloat?
    let content: Content

    public init(alignment: VerticalAlignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
    }

    public var body: Never { primitiveBody(Self.self) }

    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "HStack")
        let list = Content._makeViewList(view: view.project(inputs) { $0.content }, inputs: inputs.listInputs)
        let layout = view.project(inputs) { _HStackLayout(alignment: $0.alignment, spacing: $0.spacing) }
        return inputs.makeLayoutContainer(layout: layout.attribute, list: list.list)
    }
}

public struct ZStack<Content: View>: View {
    let alignment: Alignment
    let content: Content

    public init(alignment: Alignment = .center, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.content = content()
    }

    public var body: Never { primitiveBody(Self.self) }

    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "ZStack")
        let list = Content._makeViewList(view: view.project(inputs) { $0.content }, inputs: inputs.listInputs)
        let layout = view.project(inputs) { _ZStackLayout(alignment: $0.alignment) }
        return inputs.makeLayoutContainer(layout: layout.attribute, list: list.list)
    }
}


// MARK: - Spacer / Divider

public struct Spacer: View, Equatable {
    public var minLength: CGFloat?
    public init(minLength: CGFloat? = nil) { self.minLength = minLength }
    public var body: Never { primitiveBody(Self.self) }

    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let axis = inputs.stackAxis
        let tracer = inputs.tracer
        let path = inputs.path.appending("Spacer")
        let layout = inputs.makeLayoutAttribute {
            SpacerComputer(minLength: view.attribute.value.minLength ?? 8, axis: axis, path: path, tracer: tracer)
        }
        return _ViewOutputs(layout: layout)
    }
}

final class SpacerComputer: LayoutComputer {
    let minLength: CGFloat
    let axis: Axis?

    init(minLength: CGFloat, axis: Axis?, path: ViewPath, tracer: UpdateTracer) {
        self.minLength = minLength
        self.axis = axis
        super.init(path: path, tracer: tracer)
    }

    override func computeSize(_ proposal: ProposedViewSize) -> CGSize {
        func expand(_ value: CGFloat?) -> CGFloat { max(minLength, value ?? minLength) }
        switch axis {
        case .horizontal?: return CGSize(width: expand(proposal.width), height: 0)
        case .vertical?: return CGSize(width: 0, height: expand(proposal.height))
        case nil: return CGSize(width: expand(proposal.width), height: expand(proposal.height))
        }
    }

    override var computedSpacing: ViewSpacing { .spacer }

    override func isEquivalent(to other: LayoutComputer) -> Bool {
        guard let other = other as? SpacerComputer else { return false }
        return other.minLength == minLength && other.axis == axis
    }
}

public struct Divider: View, Equatable {
    public init() {}
    public var body: Never { primitiveBody(Self.self) }

    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "Divider")
        #if os(iOS)
        if inputs.collectsMenu { return inputs.menuItems { [NativeMenuItem(.divider)] } }
        #endif
        let axis = inputs.stackAxis ?? .vertical
        let tracer = inputs.tracer
        let path = inputs.path
        let environment = inputs.environment
        // One pixel on iOS, a point elsewhere.
        #if os(iOS)
        let scale = Attribute<CGFloat>(inputs.subgraph, isEqual: { $0 == $1 }) { environment.value.displayScale }
        let thickness = { 1 / max(1, scale.value) }
        #else
        let thickness = { CGFloat(1) }
        #endif
        let layout = inputs.makeLayoutAttribute { DividerComputer(stackAxis: axis, thickness: thickness(), path: path, tracer: tracer) }
        let content = Attribute<RenderContent>(inputs.subgraph) {
            .color(Color.separator.resolve(in: environment.value))
        }
        inputs.makePlatformNode(content: content)
        return _ViewOutputs(layout: layout)
    }
}

final class DividerComputer: LayoutComputer {
    let stackAxis: Axis
    let thickness: CGFloat
    init(stackAxis: Axis, thickness: CGFloat, path: ViewPath, tracer: UpdateTracer) {
        self.stackAxis = stackAxis
        self.thickness = thickness
        super.init(path: path, tracer: tracer)
    }

    override func computeSize(_ proposal: ProposedViewSize) -> CGSize {
        stackAxis == .vertical
            ? CGSize(width: proposal.width ?? 0, height: thickness)
            : CGSize(width: thickness, height: proposal.height ?? 0)
    }

    override func isEquivalent(to other: LayoutComputer) -> Bool {
        guard let other = other as? DividerComputer else { return false }
        return other.stackAxis == stackAxis && other.thickness == thickness
    }
}
