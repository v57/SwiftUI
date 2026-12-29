import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// onAppear / onDisappear: fire after the update in which the view's identity was inserted /
/// removed (not on every update), like SwiftUI.
public struct _AppearanceActionModifier: ViewModifier {
    var appear: (@MainActor () -> Void)?
    var disappear: (@MainActor () -> Void)?
    public typealias Body = Never

    public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        let host = inputs.host
        let attribute = modifier.attribute
        #if os(iOS)
        // A tab or screen that is kept while another one shows comes and goes too.
        let presence = ScreenPresence(environment: inputs.environment, subgraph: inputs.subgraph, host: host) { [weak attribute] present in
            guard let value = attribute?.peekValue else { return }
            if present { value.appear?() } else { value.disappear?() }
        }
        let isPresent = { presence.isPresent }
        #else
        let isPresent = { true }
        #endif
        host.enqueueAfterUpdate { [weak attribute] in
            if isPresent() { attribute?.value.appear?() }
        }
        inputs.subgraph.onDestroy { [weak host] in
            guard isPresent(), let disappear = attribute.peekValue?.disappear else { return }
            host?.enqueueAfterUpdate { disappear() }
        }
        return body(inputs)
    }

    public static func _makeViewList(modifier: _GraphValue<Self>, inputs: _ViewListInputs, body: @escaping @MainActor (_ViewListInputs) -> _ViewListOutputs) -> _ViewListOutputs {
        let host = inputs.host
        let attribute = modifier.attribute
        return makeListPresence(modifier: modifier, inputs: inputs, list: body(inputs).list) { _ in
            host.enqueueAfterUpdate { [weak attribute] in attribute?.value.appear?() }
        } left: {
            attribute.peekValue?.disappear
        }
    }
}

/// Whether a group of views (`Group`, `ForEach`, an `if`) under a lifecycle modifier has any view on screen. Like
/// SwiftUI, `onAppear`, `onDisappear`, `task` and `onChange` belong to the group: they start with its first view and end
/// with its last, and a view replaced by another in the same update (an `if` that switches) is neither.
@MainActor
private final class ListPresence {
    var count = 0
    var subgraph: Subgraph?
}

extension ViewModifier where Body == Never {
    /// The list form of a lifecycle modifier. `entered` runs when the first element is made, with a subgraph that lives
    /// until the last one is gone; `left` is read as an element goes and what it returns runs if that was the last.
    fileprivate static func makeListPresence(
        modifier: _GraphValue<Self>, inputs: _ViewListInputs, list: ViewList,
        entered: @escaping @MainActor (Subgraph) -> Void,
        left: @escaping @MainActor () -> (@MainActor () -> Void)? = { nil }
    ) -> _ViewListOutputs {
        // One view that is always there: its own appearance is the group's.
        if list.staticSingleElement != nil {
            return _ViewListOutputs(list: applyToEach(of: list, modifier: modifier, inputs: inputs))
        }
        let presence = ListPresence()
        let parent = inputs.subgraph
        let mapped = list.mapElements(in: parent) { element in
            ViewListElement(traits: element.traits) { placement in
                let elementInputs = inputs.instantiate(placement)
                let host = elementInputs.host
                presence.count += 1
                if presence.subgraph == nil {
                    let subgraph = parent.makeChild()
                    presence.subgraph = subgraph
                    entered(subgraph)
                }
                elementInputs.subgraph.onDestroy { [weak host] in
                    presence.count -= 1
                    guard presence.count == 0 else { return }
                    let action = left()
                    let end: @MainActor () -> Void = {
                        guard presence.count == 0, let subgraph = presence.subgraph else { return }
                        presence.subgraph = nil
                        subgraph.destroy()
                        action?()
                    }
                    if let host { host.enqueueAfterUpdate(end) } else { end() }
                }
                return element.make(elementInputs)
            }
        }
        return _ViewListOutputs(list: mapped)
    }
}

/// onChange(of:): an eager attribute that compares the value after each update and runs the action
/// after the update completes.
public struct _ValueActionModifier<Value: Equatable>: ViewModifier {
    let value: Value
    let initial: Bool
    let action: @MainActor (Value, Value) -> Void
    public typealias Body = Never

    public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        observe(modifier.attribute, host: inputs.host, subgraph: inputs.subgraph, depth: inputs.depth)
        return body(inputs)
    }

    public static func _makeViewList(modifier: _GraphValue<Self>, inputs: _ViewListInputs, body: @escaping @MainActor (_ViewListInputs) -> _ViewListOutputs) -> _ViewListOutputs {
        let host = inputs.host, depth = inputs.depth
        return makeListPresence(modifier: modifier, inputs: inputs, list: body(inputs).list) { subgraph in
            observe(modifier.attribute, host: host, subgraph: subgraph, depth: depth)
        }
    }

    private static func observe(_ source: Attribute<Self>, host: ViewGraph, subgraph: Subgraph, depth: Int) {
        let previous = LastValue<Value>()
        let observer = Attribute<Value>(subgraph, isEqual: { $0 == $1 }) { source.value.value }
        observer.order = depth
        observer.onChange = { [weak source] newValue in
            defer { previous.value = newValue }
            guard let old = previous.value else {
                if let current = source?.peekValue, current.initial {
                    host.enqueueAfterUpdate { current.action(newValue, newValue) }
                }
                return
            }
            guard let action = source?.peekValue?.action else { return }
            host.enqueueAfterUpdate { action(old, newValue) }
        }
        observer.isEager = true
    }
}

/// `.task`: starts on appear, cancelled on disappear (or when `id` changes).
public struct _TaskModifier<ID: Equatable>: ViewModifier {
    let id: ID
    let priority: TaskPriority
    let action: @MainActor @Sendable () async -> Void
    public typealias Body = Never

    public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        run(modifier.attribute, host: inputs.host, subgraph: inputs.subgraph, depth: inputs.depth, environment: inputs.environment)
        return body(inputs)
    }

    public static func _makeViewList(modifier: _GraphValue<Self>, inputs: _ViewListInputs, body: @escaping @MainActor (_ViewListInputs) -> _ViewListOutputs) -> _ViewListOutputs {
        let host = inputs.host, depth = inputs.depth
        return makeListPresence(modifier: modifier, inputs: inputs, list: body(inputs).list) { subgraph in
            run(modifier.attribute, host: host, subgraph: subgraph, depth: depth, environment: inputs.environment)
        }
    }

    private static func run(_ source: Attribute<Self>, host: ViewGraph, subgraph: Subgraph, depth: Int, environment: Attribute<EnvironmentValues>) {
        let running = LastValue<Task<Void, Never>>()
        #if os(iOS)
        let presence = ScreenPresence(environment: environment, subgraph: subgraph, host: host) { [weak source] present in
            running.value?.cancel()
            guard present, let task = source?.peekValue else { return }
            running.value = Task(priority: task.priority) { @MainActor in await task.action() }
        }
        let isPresent = { presence.isPresent }
        #else
        let isPresent = { true }
        #endif
        let id = Attribute<ID>(subgraph, isEqual: { $0 == $1 }) { source.value.id }
        id.order = depth
        id.onChange = { [weak source] _ in
            host.enqueueAfterUpdate {
                running.value?.cancel()
                guard isPresent(), let task = source?.peekValue else { return }
                running.value = Task(priority: task.priority) { @MainActor in await task.action() }
            }
        }
        id.isEager = true
        subgraph.onDestroy { running.value?.cancel() }
    }
}

extension View {
    public func onAppear(perform action: (@MainActor () -> Void)? = nil) -> some View {
        modifier(_AppearanceActionModifier(appear: action, disappear: nil))
    }

    public func onDisappear(perform action: (@MainActor () -> Void)? = nil) -> some View {
        modifier(_AppearanceActionModifier(appear: nil, disappear: action))
    }

    public func onChange<V: Equatable>(of value: V, initial: Bool = false, _ action: @escaping @MainActor (_ oldValue: V, _ newValue: V) -> Void) -> some View {
        modifier(_ValueActionModifier(value: value, initial: initial, action: action))
    }

    public func onChange<V: Equatable>(of value: V, initial: Bool = false, _ action: @escaping @MainActor () -> Void) -> some View {
        modifier(_ValueActionModifier(value: value, initial: initial) { _, _ in action() })
    }

    /// `name` labels the task for debugging; `file`/`line` identify the call site.
    public func task(name: String? = nil, priority: TaskPriority = .userInitiated, file: String = #fileID, line: Int = #line, _ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        modifier(_TaskModifier(id: 0, priority: priority, action: action))
    }

    public func task<T: Equatable>(id value: T, name: String? = nil, priority: TaskPriority = .userInitiated, file: String = #fileID, line: Int = #line, _ action: @escaping @MainActor @Sendable () async -> Void) -> some View {
        modifier(_TaskModifier(id: value, priority: priority, action: action))
    }
}
