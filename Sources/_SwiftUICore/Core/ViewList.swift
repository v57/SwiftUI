import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Identity of an element inside a flattened view list: the path of tuple indices, `ForEach` ids
/// and conditional branches that lead to it. Mirrors SwiftUI's structural + explicit identity.
public struct ViewListID: Hashable, CustomStringConvertible {
    public enum Component: Hashable, CustomStringConvertible {
        case index(Int)
        case explicit(AnyHashable)
        case branch(Int)

        public var description: String {
            switch self {
            case .index(let i): return "[\(i)]"
            case .explicit(let id): return "#\(id)"
            case .branch(let b): return "?\(b)"
            }
        }
    }

    var components: [Component]

    init(_ components: [Component] = []) { self.components = components }

    func appending(_ component: Component) -> ViewListID { ViewListID(components + [component]) }

    public var description: String { components.map(\.description).joined() }
}

/// Factory for one unary view of a list. The closure receives placement (geometry, render parent,
/// subgraph) from the container and merges it with the list-level context it captured.
///
/// An element can be deferred: what makes it (a `ForEach` element's attributes) runs when something first asks for it. A
/// lazy container asks for the elements it shows, so a list costs an identity per element, not a graph for each.
public struct ViewListElement {
    private enum Storage {
        case made(ViewTraits, @MainActor (_ViewInputs) -> _ViewOutputs)
        case deferred(DeferredViewListElement)
    }
    private var storage: Storage

    init(traits: ViewTraits = ViewTraits(), make: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) {
        storage = .made(traits, make)
    }

    init(_ deferred: DeferredViewListElement) { storage = .deferred(deferred) }

    var deferred: DeferredViewListElement? {
        if case .deferred(let deferred) = storage { return deferred }
        return nil
    }

    private var made: (ViewTraits, @MainActor (_ViewInputs) -> _ViewOutputs) {
        switch storage {
        case .made(let traits, let make): return (traits, make)
        case .deferred(let deferred): return _onMainActor { deferred.element.made }
        }
    }

    @MainActor var make: @MainActor (_ViewInputs) -> _ViewOutputs {
        get {
            guard case .deferred(let deferred) = storage else { return made.1 }
            return { inputs in
                deferred.use(until: inputs.subgraph)
                return deferred.element.make(inputs)
            }
        }
        set { storage = .made(made.0, newValue) }
    }

    /// Per-element values set by trait modifiers in a list context (`.tag`, grid cell spans, ...).
    var traits: ViewTraits {
        get { made.0 }
        set { storage = .made(newValue, made.1) }
    }

    /// The element with `wrap` around it; a deferred one stays deferred.
    @MainActor
    func mapped(_ wrap: @escaping @MainActor (ViewListElement) -> ViewListElement) -> ViewListElement {
        guard let deferred else { return wrap(self) }
        // What wraps it may keep what it made: it can't be made again from the start.
        deferred.isKept = true
        return ViewListElement(WrappedViewListElement(deferred, wrap))
    }
}

/// An element of a list made when it is first asked for (see `ViewListElement`). A long list has one for every element, so
/// it is one small object: subclasses make the element.
@MainActor
class DeferredViewListElement {
    private var built: ViewListElement?
    /// Never let go once made.
    final var isKept = false
    private var uses: Int32 = 0

    final var isInUse: Bool { uses > 0 }

    func build() -> ViewListElement { fatalError("DeferredViewListElement is abstract") }

    /// The last view made from it is gone.
    func rest() {}

    final var element: ViewListElement {
        if let built { return built }
        // Whoever asks doesn't depend on what the element reads as it's made.
        let element = AnyAttribute.withoutDependencies { build() }
        built = element
        return element
    }

    fileprivate final func use(until subgraph: Subgraph) {
        uses += 1
        subgraph.onDestroy { [self] in
            uses -= 1
            if uses == 0 { rest() }
        }
    }

    /// Made anew when next asked for.
    final func letGo() { built = nil }
}

private final class WrappedViewListElement: DeferredViewListElement {
    private let base: DeferredViewListElement
    private let wrap: @MainActor (ViewListElement) -> ViewListElement

    init(_ base: DeferredViewListElement, _ wrap: @escaping @MainActor (ViewListElement) -> ViewListElement) {
        self.base = base
        self.wrap = wrap
    }

    override func build() -> ViewListElement { wrap(base.element) }
}

/// Type-keyed trait values (each an attribute so they can change without restructuring).
public struct ViewTraits {
    var values: [ObjectIdentifier: AnyAttribute] = [:]

    subscript<K: _ViewTraitKey>(key: K.Type) -> Attribute<K.Value>? {
        get { values[ObjectIdentifier(key)] as? Attribute<K.Value> }
        set { values[ObjectIdentifier(key)] = newValue }
    }

    /// Current value (reading registers a dependency).
    @MainActor
    func value<K: _ViewTraitKey>(_ key: K.Type) -> K.Value {
        self[key]?.value ?? K.defaultValue
    }
}

public protocol _ViewTraitKey {
    associatedtype Value
    static var defaultValue: Value { get }
}

/// A (possibly dynamic) list of views. Static parts are plain nodes; dynamic parts (ForEach, if,
/// id) are attributes producing nested lists, so a container re-diffs only when they change.
public struct ViewList {
    indirect enum Node {
        case element(ViewListElement)
        case nested(ViewListID.Component?, ViewList)
        case dynamic(ViewListID.Component?, Attribute<ViewList>)
    }

    var nodes: [Node]
    /// Identities of a filtered list (used for equality of derived lists).
    var debugIDs: [ViewListID] = []
    /// A keyed list (if/else, Optional, `.id`, AnyView): one dynamic node whose value changes
    /// exactly when its key does (its content is then built anew).
    var isKeyed = false

    init(nodes: [Node]) { self.nodes = nodes }
    init(element: ViewListElement) { self.nodes = [.element(element)] }

    /// The single element, if the list is static and contains exactly one view.
    var staticSingleElement: ViewListElement? {
        guard nodes.count == 1 else { return nil }
        switch nodes[0] {
        case .element(let element): return element
        case .nested(_, let list): return list.staticSingleElement
        case .dynamic: return nil
        }
    }

    var isStatic: Bool {
        nodes.allSatisfy {
            switch $0 {
            case .element: return true
            case .nested(_, let list): return list.isStatic
            case .dynamic: return false
            }
        }
    }

    /// Flattens the list, reading dynamic attributes (and thus depending on them).
    @MainActor
    func flatten(prefix: ViewListID = ViewListID(), into result: inout [(ViewListID, ViewListElement)]) {
        for (index, node) in nodes.enumerated() {
            switch node {
            case .element(let element):
                // Single-element lists keep the parent's identity; siblings are disambiguated by index.
                result.append((nodes.count == 1 ? prefix : prefix.appending(.index(index)), element))
            case .nested(let component, let list):
                list.flatten(prefix: component.map { prefix.appending($0) } ?? prefix, into: &result)
            case .dynamic(let component, let attribute):
                attribute.value.flatten(prefix: component.map { prefix.appending($0) } ?? prefix, into: &result)
            }
        }
    }

    /// Applies `wrap` to every element (used by modifiers in a list context). Dynamic sub-lists get
    /// a mapping attribute created once, here.
    @MainActor
    func mapElements(in subgraph: Subgraph, _ wrap: @escaping @MainActor (ViewListElement) -> ViewListElement) -> ViewList {
        var mapped = ViewList(nodes: nodes.map { node in
            switch node {
            case .element(let element):
                return .element(element.mapped(wrap))
            case .nested(let component, let list):
                return .nested(component, list.mapElements(in: subgraph, wrap))
            case .dynamic(let component, let attribute):
                let mapped = Attribute<ViewList>(subgraph, isEqual: ViewList.isStructurallyEqual) {
                    attribute.value.mapElements(in: subgraph, wrap)
                }
                return .dynamic(component, mapped)
            }
        })
        mapped.isKeyed = isKeyed
        return mapped
    }

    /// The keyed list's attribute, when this is a keyed list.
    var keyedAttribute: Attribute<ViewList>? {
        guard isKeyed, nodes.count == 1, case .dynamic(_, let attribute) = nodes[0] else { return nil }
        return attribute
    }

    /// Whether the list is static and has no element.
    var isStaticallyEmpty: Bool {
        nodes.allSatisfy {
            switch $0 {
            case .element: return false
            case .nested(_, let list): return list.isStaticallyEmpty
            case .dynamic: return false
            }
        }
    }

    /// Cheap structural equality: same shape, same identities, same dynamic attributes.
    /// Element closures are not compared — an element at the same identity is the same view.
    static func isStructurallyEqual(_ lhs: ViewList, _ rhs: ViewList) -> Bool {
        guard lhs.nodes.count == rhs.nodes.count else { return false }
        for (l, r) in zip(lhs.nodes, rhs.nodes) {
            switch (l, r) {
            case (.element, .element):
                continue
            case let (.nested(lc, ll), .nested(rc, rl)):
                if lc != rc || !isStructurallyEqual(ll, rl) { return false }
            case let (.dynamic(lc, la), .dynamic(rc, ra)):
                if lc != rc || la !== ra { return false }
            default:
                return false
            }
        }
        return true
    }
}

/// A flattened view list: identities and element factories in order (lazy containers keep it
/// while only the visible part changes).
@MainActor
final class FlatViewList {
    let ids: [ViewListID]
    let elements: [ViewListElement]

    init(_ flat: [(ViewListID, ViewListElement)]) {
        ids = flat.map(\.0)
        elements = flat.map(\.1)
    }

    var count: Int { ids.count }
    subscript(index: Int) -> (ViewListID, ViewListElement) { (ids[index], elements[index]) }
    /// Where each element is (made when a row first asks)
    private(set) lazy var index = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
}

/// Instantiates the elements of a `ViewList` as unary child views, keyed by identity.
/// Children appear/disappear (with their own subgraph, state and render nodes) only when their
/// identity enters or leaves the list.
@MainActor
final class ViewListContainer {
    struct Item {
        let id: ViewListID
        let subgraph: Subgraph
        let outputs: _ViewOutputs
        /// The item's placement (nil for an item with its own space: `space` holds it).
        let geometry: Attribute<ViewGeometry>?
        let group: RenderNode
        let traits: ViewTraits
        let space: ItemSpace?
    }

    /// An item that starts its own geometry space (see `isolate`). Its size and origin are sources
    /// the container's placer sets, and the placer moves its container view: when a view above
    /// grows or is built, moving the items below costs no attribute evaluations (a build in a
    /// 500-item page evaluated two attributes for every item below it).
    @MainActor final class ItemSpace {
        let node: RenderNode
        /// Placement inside the space: origin zero, the item's size and proposal.
        let size: Attribute<ViewGeometry>
        /// The item's origin in its parent's space.
        let origin: Attribute<CGPoint>
        private let parentPath: ViewPath
        private let id: ViewListID

        init(node: RenderNode, size: Attribute<ViewGeometry>, origin: Attribute<CGPoint>, parentPath: ViewPath, id: ViewListID) {
            self.node = node
            self.size = size
            self.origin = origin
            self.parentPath = parentPath
            self.id = id
        }

        /// The item's path, for the tracer (made only while it records).
        var path: ViewPath { parentPath.appending(id.description) }

        var frame: CGRect { CGRect(origin: origin.peekValue ?? .zero, size: size.peekValue?.size ?? .zero) }
    }

    let inputs: _ViewInputs
    let group: RenderNode
    private(set) var items: Attribute<[Item]>!
    private var live: [ViewListID: Item] = [:]
    private var indexByID: [ViewListID: Int] = [:]
    /// A lazy container's whole list: its items are only the ones near the viewport.
    private var flatList: Attribute<FlatViewList>?
    /// Produces the geometry of the child at an index; installed by the owning layout.
    var placement: ((Int) -> ViewGeometry)?
    /// Set when the owning layout decides which children are rendered (hidden subviews).
    var ownsRenderMembership = false
    /// Lazy containers isolate every item; eager ones once they have this many children.
    let isolationThreshold: Int
    /// Places the items with their own space (created with the first one).
    private var placer: Attribute<Int>?
    static let eagerIsolationThreshold = 16

    init(list: ViewList, inputs: _ViewInputs, childAxis: Axis?, filter: (@MainActor (FlatViewList) -> [(ViewListID, ViewListElement)])? = nil) {
        self.inputs = inputs
        self.isolationThreshold = filter == nil ? Self.eagerIsolationThreshold : 0
        self.group = inputs.host.renderer.makeGroup(path: inputs.path)
        inputs.host.renderer.append(group, to: inputs.render.parent)
        let renderer = inputs.host.renderer
        let ownGroup = group
        // The subgraph owns the container (its attributes' rules reference it unowned).
        inputs.subgraph.onDestroy { [self] in
            renderer.remove(ownGroup)
            self.live.removeAll()
        }

        let items = Attribute<[Item]>(inputs.subgraph, isEqual: { lhs, rhs in
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.id == $1.id }
        })
        items.setLabel("items \(inputs.path)")
        items.order = inputs.depth
        self.items = items
        let isStatic = list.isStatic
        if let filter {
            // A filtered (lazy) container keeps the flattened list in its own attribute: it changes
            // with the list only, while the filter (the viewport) changes on every scroll step.
            let flatList = Attribute<FlatViewList>(inputs.subgraph, isEqual: { $0.ids == $1.ids }) {
                var flat: [(ViewListID, ViewListElement)] = []
                list.flatten(into: &flat)
                inputs.tracer.counters.listElementVisits += flat.count
                return FlatViewList(flat)
            }
            flatList.setLabel("flat list \(inputs.path)")
            self.flatList = flatList
            items.setRule { [unowned self] in
                let flat = flatList.value
                if !isStatic { self.inputs.tracer.record(.listUpdate, self.inputs.path) }
                return self.reconcile(filter(flat), childAxis: childAxis)
            }
        } else {
            items.setRule { [unowned self] in
                var flat: [(ViewListID, ViewListElement)] = []
                list.flatten(into: &flat)
                self.inputs.tracer.counters.listElementVisits += flat.count
                if !isStatic { self.inputs.tracer.record(.listUpdate, self.inputs.path) }
                return self.reconcile(flat, childAxis: childAxis)
            }
        }
        items.isEager = true
    }

    private func reconcile(_ flat: [(ViewListID, ViewListElement)], childAxis: Axis?) -> [Item] {
        var result: [Item] = []
        result.reserveCapacity(flat.count)
        var seen = Set<ViewListID>()
        var newIndex: [ViewListID: Int] = [:]
        for (id, element) in flat {
            guard seen.insert(id).inserted else {
                // One identity twice in a list (`ForEach` tells its own repeats apart): the first is kept.
                continue
            }
            newIndex[id] = result.count
            if let existing = live[id] {
                result.append(existing)
            } else {
                let isolated = flat.count >= isolationThreshold && !ownsRenderMembership
                result.append(makeItem(id: id, element: element, childAxis: childAxis, isolated: isolated))
            }
        }
        for (id, item) in live where !seen.contains(id) {
            item.subgraph.destroy()
        }
        var newLive: [ViewListID: Item] = [:]
        newLive.reserveCapacity(result.count)
        var zIndices: [Double] = []
        zIndices.reserveCapacity(result.count)
        var hasZIndex = false
        var groups: [RenderNode] = []
        groups.reserveCapacity(result.count)
        for item in result {
            newLive[item.id] = item
            let zIndex = item.traits.value(ZIndexTraitKey.self)
            zIndices.append(zIndex)
            if zIndex != 0 { hasZIndex = true }
            groups.append(item.group)
        }
        live = newLive
        indexByID = newIndex
        if ownsRenderMembership {
            // membership attribute updates the render group
        } else if hasZIndex {
            let ordered = sortedByZIndex(groups, zIndices)
            inputs.host.renderer.setChildren(of: group, ordered)
        } else {
            inputs.host.renderer.setChildren(of: group, groups)
        }
        return result
    }

    private nonisolated func sortedByZIndex(_ groups: [RenderNode], _ zIndices: [Double]) -> [RenderNode] {
        groups.indices.sorted { (zIndices[$0], $0) < (zIndices[$1], $1) }.map { groups[$0] }
    }

    private func makeItem(id: ViewListID, element: ViewListElement, childAxis: Axis?, isolated: Bool) -> Item {
        let subgraph = inputs.subgraph.makeChild()
        let renderer = inputs.host.renderer
        let itemGroup = renderer.makeGroup(path: inputs.path)
        var childInputs = inputs
        childInputs.subgraph = subgraph
        childInputs.depth += 1
        childInputs.stackAxis = childAxis
        childInputs.isScrollTargetLayout = false
        childInputs.render = _RenderInputs(parent: itemGroup, origin: inputs.render.origin)
        var geometry: Attribute<ViewGeometry>?
        var space: ItemSpace?
        if isolated {
            space = isolate(&childInputs, id: id)
        } else {
            let placed = Attribute<ViewGeometry>(subgraph, isEqual: { $0 == $1 })
            placed.setLabel("geometry \(id)")
            childInputs.geometry = placed
            geometry = placed
        }
        childInputs.listItem = ListItemReference(container: self, id: id)
        let outputs = element.make(childInputs)
        if let geometry {
            let tracer = inputs.tracer
            geometry.setRule { [unowned self] in
                guard let index = self.index(of: id), let placement = self.placement else { return geometry.peekValue ?? .zero }
                return placement(index)
            }
            let parentPath = inputs.path
            geometry.onChange = { _ in tracer.record(.geometry) { parentPath.appending(id.description) } }
        }
        if let targets = inputs.scrollTargets, let key = id.lastExplicit {
            let spaceOrigin = inputs.spaceOrigin
            targets.register(key, inTargetLayout: inputs.isScrollTargetLayout) { [weak geometry, weak space] in
                guard let frame = space?.frame ?? geometry?.peekValue?.frame else { return nil }
                let origin = spaceOrigin?.peekValue ?? .zero
                return frame.offsetBy(dx: origin.x, dy: origin.y)
            }
            subgraph.onDestroy { [weak targets] in targets?.unregister(key) }
        }
        return Item(id: id, subgraph: subgraph, outputs: outputs, geometry: geometry, group: itemGroup, traits: element.traits, space: space)
    }

    /// Makes an item start its own geometry space: a platform container node at the item's
    /// placement, and the item's views laid out from origin zero inside it. When the item moves (a
    /// view above it was built or grew), its container moves and nothing inside it is placed,
    /// framed or rendered again; without this a build in a long page shifted every built view
    /// below it, one by one.
    private func isolate(_ childInputs: inout _ViewInputs, id: ViewListID) -> ItemSpace {
        let subgraph = childInputs.subgraph
        var nodeInputs = childInputs
        nodeInputs.accessibility = nil
        let node = nodeInputs.makePlatformNodeWithoutSink()
        node.forwardsTransitions = true
        childInputs.render = _RenderInputs(parent: node, origin: nodeInputs.constant(CGPoint.zero))
        let size = Attribute<ViewGeometry>(subgraph, value: .zero, isEqual: { $0 == $1 })
        let origin = Attribute<CGPoint>(subgraph, value: .zero, isEqual: { $0 == $1 })
        childInputs.geometry = size
        // Global and named coordinate spaces see the item's origin as a translation.
        childInputs.coordinateSpaces = CoordinateSpaces(scrollTransform: origin, parent: childInputs.coordinateSpaces)
        let outer = childInputs.spaceOrigin
        childInputs.safeArea = nil
        childInputs.spaceOrigin = Attribute<CGPoint>(subgraph, isEqual: { $0 == $1 }) {
            let base = outer?.value ?? .zero
            let point = origin.value
            return CGPoint(x: base.x + point.x, y: base.y + point.y)
        }
        if let viewport = childInputs.scrollViewport {
            childInputs.scrollViewport = Attribute<CGRect>(subgraph, isEqual: { $0 == $1 }) {
                let point = origin.value
                return viewport.value.offsetBy(dx: -point.x, dy: -point.y)
            }
        }
        if placer == nil { makePlacer() }
        return ItemSpace(node: node, size: size, origin: origin, parentPath: inputs.path, id: id)
    }

    /// The attribute that places items with their own space: it reads the container's placements
    /// once and sets each item's size and origin (sources: only items whose own placement changed
    /// are invalidated) and the frame of its container view.
    private func makePlacer() {
        let renderer = inputs.host.renderer
        let tracer = inputs.tracer
        let parentOrigin = inputs.render.origin
        let placer = Attribute<Int>(inputs.subgraph, isEqual: { _, _ in false })
        placer.setLabel("placer \(inputs.path)")
        placer.order = inputs.depth
        placer.setRule { [unowned self] in
            let current = self.items.value
            guard let placement = self.placement else { return 0 }
            let base = parentOrigin?.value ?? .zero
            for index in current.indices {
                guard let space = current[index].space else { continue }
                let placed = placement(index)
                let size = ViewGeometry(origin: .zero, size: placed.size, proposal: placed.proposal)
                let moved = space.origin.peekValue != placed.origin
                if moved || space.size.peekValue != size {
                    tracer.record(.geometry) { space.path }
                    space.size.setSourceValueDuringUpdate(size)
                    space.origin.setSourceValueDuringUpdate(placed.origin)
                }
                renderer.update(space.node, frame: CGRect(origin: placed.origin - base, size: placed.size), content: .effect(.group))
            }
            return 0
        }
        placer.isEager = true
        self.placer = placer
    }

    /// Where the child `id` sits among its siblings (reads the item list).
    func position(of id: ViewListID) -> ListItemPosition {
        if let flat = flatList?.value {
            guard let index = flat.index[id] else { return ListItemPosition() }
            @MainActor func role(_ i: Int) -> ListElementRole? {
                flat.elements.indices.contains(i) ? flat.elements[i].traits.value(ListElementRoleKey.self) : nil
            }
            return ListItemPosition(index: index, count: flat.count, previous: role(index - 1), next: role(index + 1), first: role(0))
        }
        let items = self.items.value
        guard let index = indexByID[id] else { return ListItemPosition() }
        @MainActor func role(_ i: Int) -> ListElementRole? {
            items.indices.contains(i) ? items[i].traits.value(ListElementRoleKey.self) : nil
        }
        return ListItemPosition(index: index, count: items.count, previous: role(index - 1), next: role(index + 1), first: role(0))
    }

    /// Current index of a child (reads the item list, so geometry follows structural changes).
    func index(of id: ViewListID) -> Int? {
        _ = items.value
        return indexByID[id]
    }
}

/// A list element's kind (sections flatten into header / rows / footer).
public enum ListElementRole: Hashable, Sendable {
    case row, header, footer, sectionGap
    /// A list-provided leading row (a sidebar list's search field).
    case accessory
    /// After a section's last row, where the section has no footer (iOS: rows that follow are a card of their own).
    case sectionEnd
}

public enum ListElementRoleKey: _ViewTraitKey {
    public static var defaultValue: ListElementRole { .row }
}

/// Where a child sits in its container (list chrome such as separators depends on neighbours).
struct ListItemPosition: Equatable {
    var index = 0
    var count = 0
    var previous: ListElementRole?
    var next: ListElementRole?
    /// The container's first element (list stripes count from a leading header).
    var first: ListElementRole?
}

/// A container child, for views that depend on where it sits (list rows, split panes): they make
/// the attribute; every item of every container used to.
@MainActor
final class ListItemReference {
    unowned let container: ViewListContainer
    let id: ViewListID

    init(container: ViewListContainer, id: ViewListID) {
        self.container = container
        self.id = id
    }

    func position(in subgraph: Subgraph) -> Attribute<ListItemPosition> {
        let container = self.container
        let id = self.id
        return Attribute<ListItemPosition>(subgraph, isEqual: { $0 == $1 }) { container.position(of: id) }
    }
}

