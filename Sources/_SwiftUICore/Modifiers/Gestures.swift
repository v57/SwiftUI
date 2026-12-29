import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Gestures are recognized in the core from raw pointer events delivered by the backend
// (`RenderActions.pointer`), so every platform behaves the same.

@MainActor
public class _GestureRecognizer {
    enum State { case possible, active, ended, failed }
    var state = State.possible
    /// Called when the gesture ends or fails (resets `@GestureState`).
    var resetHandlers: [@MainActor () -> Void] = []

    func handle(_ event: PointerEvent) {}

    /// How far the finger that is down has to go for a drag to follow it; nil where no drag would (or not yet: it
    /// comes after a hold).
    var dragDistance: CGFloat? { nil }

    /// Goes on from `previous`, the recognizer of the touch before: every touch gets a recognizer of its own (with
    /// the closures of the latest update), and a double tap takes two.
    func resume(from previous: _GestureRecognizer) {}

    func finish(_ final: State) {
        state = final
        for reset in resetHandlers { reset() }
    }
}

@MainActor
public class _TypedRecognizer<Value>: _GestureRecognizer {
    var changed: [@MainActor (Value) -> Void] = []
    var ended: [@MainActor (Value) -> Void] = []

    func emitChanged(_ value: Value) { for handler in changed { handler(value) } }
    func emitEnded(_ value: Value) {
        for handler in ended { handler(value) }
        finish(.ended)
    }
}

@MainActor @preconcurrency
public protocol Gesture<Value> {
    associatedtype Value
    associatedtype Body: Gesture = Never
    /// What a gesture of the app's own is made of; SwiftUI's have none.
    var body: Body { get }
    func _makeRecognizer() -> _TypedRecognizer<Value>
    /// Whether one tap does something: a screen reader offers to activate the view.
    var _takesTap: Bool { get }
    /// Whether it follows a moving finger.
    var _takesDrag: Bool { get }
    /// How far a finger that comes down now has to go to be followed; nil without a drag.
    var _dragDistance: CGFloat? { get }
}

extension Never: Gesture {
    public typealias Value = Never
    public func _makeRecognizer() -> _TypedRecognizer<Never> { fatalError("Never is no gesture") }
}

extension Gesture where Body == Never {
    public var body: Never { fatalError("\(Self.self) has no body") }
}

extension Gesture where Value == Body.Value {
    public func _makeRecognizer() -> _TypedRecognizer<Body.Value> { _installedBody._makeRecognizer() }
    public var _takesTap: Bool { _installedBody._takesTap }
    public var _takesDrag: Bool { _installedBody._takesDrag }
    public var _dragDistance: CGFloat? { _installedBody._dragDistance }

    /// The body with the gesture's own `@State` and `@GestureState` in place.
    private var _installedBody: Body {
        var gesture = self
        _GestureStates.current?.install(into: &gesture)
        return gesture.body
    }
}

/// The state gestures of an app's own keep, for one `.gesture(…)`: by their type and their order in it.
@MainActor
final class _GestureStates {
    static var current: _GestureStates?

    private let context: DynamicPropertyContext
    private var buffers: [String: DynamicPropertyBuffer] = [:]
    private var counts: [ObjectIdentifier: Int] = [:]

    init(inputs: _ViewInputs) {
        context = DynamicPropertyContext(host: inputs.host, subgraph: inputs.subgraph, environment: inputs.environment, path: inputs.path)
    }

    func install<G>(into gesture: inout G) {
        let type = ObjectIdentifier(G.self), index = counts[type, default: 0]
        counts[type] = index + 1
        let key = "\(type.hashValue).\(index)", buffer = buffers[key] ?? DynamicPropertyBuffer(for: G.self)
        buffers[key] = buffer
        buffer.install(into: &gesture, context: context)
    }

    func callAsFunction<R>(_ body: () -> R) -> R {
        counts = [:]
        let outer = Self.current
        Self.current = self
        defer { Self.current = outer }
        return body()
    }
}

extension Gesture {
    public var _takesTap: Bool { false }
    public var _takesDrag: Bool { false }
    public var _dragDistance: CGFloat? { nil }
}

/// Where the view a gesture is on lies: a recognizer keeps the one current as it is made.
@MainActor
enum _GestureSpace {
    typealias Origin = @MainActor (CoordinateSpace) -> CGPoint
    static var current: Origin?

    static func converter(to space: CoordinateSpace) -> (@MainActor (PointerEvent) -> PointerEvent)? {
        guard space != .local, let origin = current else { return nil }
        return { event in
            let origin = origin(space)
            var event = event
            event.location.x += origin.x
            event.location.y += origin.y
            return event
        }
    }
}

// MARK: - Primitive gestures

public struct TapGesture: Gesture {
    public typealias Value = Void
    public var count: Int
    public init(count: Int = 1) { self.count = count }

    public func _makeRecognizer() -> _TypedRecognizer<Void> { TapRecognizer(count: count) }
    public var _takesTap: Bool { count == 1 }

    final class TapRecognizer: _TapRecognizer<Void> {
        override func value(_ event: PointerEvent) {}
    }
}

/// Counts taps in one place; `value(_:)` makes the gesture's value from the last one.
@MainActor
class _TapRecognizer<Value>: _TypedRecognizer<Value> {
    let count: Int
    private var taps = 0
    private var start: PointerEvent?
    private var lastTapTime: Double = -1
    init(count: Int) { self.count = count }

    func value(_ event: PointerEvent) -> Value { fatalError("Overridden") }

    override func resume(from previous: _GestureRecognizer) {
        guard let previous = previous as? _TapRecognizer<Value>, previous.state == .possible else { return }
        taps = previous.taps
        lastTapTime = previous.lastTapTime
    }

    override func handle(_ event: PointerEvent) {
        switch event.phase {
        case .began:
            if event.timestamp - lastTapTime > 0.4 { taps = 0 }
            start = event
        case .moved:
            if event.pinch != nil { return finish(.failed) }
            if let start, distance(start.location, event.location) > 10 { finish(.failed) }
        case .ended:
            guard let start, distance(start.location, event.location) <= 10 else { return finish(.failed) }
            taps += 1
            lastTapTime = event.timestamp
            if taps >= count {
                taps = 0
                emitEnded(value(event))
            }
        case .cancelled:
            finish(.failed)
        }
    }
}

public struct SpatialTapGesture: Gesture {
    public struct Value: Equatable, Sendable { public var location: CGPoint }
    public var count: Int
    public var coordinateSpace: CoordinateSpace
    public init(count: Int = 1, coordinateSpace: CoordinateSpace = .local) {
        self.count = count
        self.coordinateSpace = coordinateSpace
    }

    public func _makeRecognizer() -> _TypedRecognizer<Value> {
        let recognizer = SpatialRecognizer(count: count)
        recognizer.convert = _GestureSpace.converter(to: coordinateSpace)
        return recognizer
    }
    public var _takesTap: Bool { count == 1 }

    final class SpatialRecognizer: _TapRecognizer<Value> {
        var convert: (@MainActor (PointerEvent) -> PointerEvent)?
        override func value(_ event: PointerEvent) -> Value { Value(location: (convert?(event) ?? event).location) }
    }
}

public struct LongPressGesture: Gesture {
    public typealias Value = Bool
    public var minimumDuration: Double
    public var maximumDistance: CGFloat

    public init(minimumDuration: Double = 0.5, maximumDistance: CGFloat = 10) {
        self.minimumDuration = minimumDuration
        self.maximumDistance = maximumDistance
    }

    public func _makeRecognizer() -> _TypedRecognizer<Bool> { LongPressRecognizer(duration: minimumDuration, maximumDistance: maximumDistance) }

    final class LongPressRecognizer: _TypedRecognizer<Bool> {
        let duration: Double
        let maximumDistance: CGFloat
        var start: PointerEvent?
        var generation = 0

        init(duration: Double, maximumDistance: CGFloat) {
            self.duration = duration
            self.maximumDistance = maximumDistance
        }

        override func handle(_ event: PointerEvent) {
            switch event.phase {
            case .began:
                start = event
                state = .active
                emitChanged(true)
                generation += 1
                let current = generation
                DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.generation == current, self.state == .active else { return }
                        self.emitEnded(true)
                    }
                }
            case .moved:
                if let start, distance(start.location, event.location) > maximumDistance {
                    generation += 1
                    finish(.failed)
                }
            case .ended:
                if let start, state == .active, event.timestamp - start.timestamp >= duration {
                    emitEnded(true)
                } else if state == .active {
                    generation += 1
                    finish(.failed)
                }
            case .cancelled:
                generation += 1
                finish(.failed)
            }
        }
    }
}

public struct DragGesture: Gesture {
    public struct Value: Equatable, Sendable {
        public var time: Date
        public var location: CGPoint
        public var startLocation: CGPoint
        public var velocity: CGSize
        public var translation: CGSize { CGSize(width: location.x - startLocation.x, height: location.y - startLocation.y) }
        public var predictedEndLocation: CGPoint {
            CGPoint(x: location.x + velocity.width * 0.25, y: location.y + velocity.height * 0.25)
        }
        public var predictedEndTranslation: CGSize {
            CGSize(width: predictedEndLocation.x - startLocation.x, height: predictedEndLocation.y - startLocation.y)
        }
    }

    public var minimumDistance: CGFloat
    public var coordinateSpace: CoordinateSpace

    public init(minimumDistance: CGFloat = 10, coordinateSpace: CoordinateSpace = .local) {
        self.minimumDistance = minimumDistance
        self.coordinateSpace = coordinateSpace
    }

    public func _makeRecognizer() -> _TypedRecognizer<Value> {
        let recognizer = DragRecognizer(minimumDistance: minimumDistance)
        recognizer.convert = _GestureSpace.converter(to: coordinateSpace)
        return recognizer
    }
    public var _takesDrag: Bool { true }
    public var _dragDistance: CGFloat? { minimumDistance }

    final class DragRecognizer: _TypedRecognizer<Value> {
        let minimumDistance: CGFloat
        override var dragDistance: CGFloat? { state == .active ? 0 : state == .failed ? nil : minimumDistance }
        /// Into the gesture's coordinate space: a view that moves along with the drag measures it in one that stays.
        var convert: (@MainActor (PointerEvent) -> PointerEvent)?
        var start: PointerEvent?
        var last: PointerEvent?
        var velocity = CGSize.zero

        init(minimumDistance: CGFloat) { self.minimumDistance = minimumDistance }

        private func value(_ event: PointerEvent) -> Value {
            Value(time: Date(), location: event.location, startLocation: start?.location ?? event.location, velocity: velocity)
        }

        override func handle(_ event: PointerEvent) {
            let event = convert?(event) ?? event
            switch event.phase {
            case .began:
                start = event
                last = event
                velocity = .zero
                if minimumDistance <= 0 {
                    state = .active
                    emitChanged(value(event))
                }
            case .moved:
                guard let start else { return }
                if let last, event.timestamp > last.timestamp {
                    let dt = event.timestamp - last.timestamp
                    velocity = CGSize(width: (event.location.x - last.location.x) / dt, height: (event.location.y - last.location.y) / dt)
                }
                last = event
                if state != .active, distance(start.location, event.location) >= minimumDistance { state = .active }
                if state == .active { emitChanged(value(event)) }
            case .ended:
                if state == .active { emitEnded(value(event)) } else { finish(.failed) }
            case .cancelled:
                finish(.failed)
            }
        }
    }
}

/// Moves the window when dragged (a custom title bar's empty space). The backend runs the
/// platform's own window drag from the mouse-down, so the gesture itself reports nothing.
public struct WindowDragGesture: Gesture {
    public typealias Value = Void
    public init() {}

    public func _makeRecognizer() -> _TypedRecognizer<Void> { WindowDragRecognizer() }

    final class WindowDragRecognizer: _TypedRecognizer<Void> {
        override func handle(_ event: PointerEvent) {
            switch event.phase {
            case .began:
                state = .active
                AppRuntime.performWindowDrag?()
            case .moved: break
            case .ended: emitEnded(())
            case .cancelled: finish(.failed)
            }
        }
    }
}

/// Two fingers spreading or closing. Needs a touch screen whose backend reports `PointerEvent.pinch` (Android); with a
/// pointer it never fires.
public struct MagnifyGesture: Gesture {
    public var _takesDrag: Bool { true }
    public struct Value: Equatable, Sendable { public var magnification: CGFloat; public var startLocation: CGPoint }
    public var minimumScaleDelta: CGFloat
    public init(minimumScaleDelta: CGFloat = 0.01) { self.minimumScaleDelta = minimumScaleDelta }
    public func _makeRecognizer() -> _TypedRecognizer<Value> {
        let minimum = minimumScaleDelta
        return _PinchRecognizer(
            starts: { abs($0.magnification - 1) >= minimum },
            value: { Value(magnification: $0.magnification, startLocation: $0.startLocation) })
    }
}

/// Two fingers turning around each other; like `MagnifyGesture`, only from a touch screen.
public struct RotateGesture: Gesture {
    public var _takesDrag: Bool { true }
    public struct Value: Equatable, Sendable { public var rotation: Angle; public var startLocation: CGPoint }
    public var minimumAngleDelta: Angle
    public init(minimumAngleDelta: Angle = .degrees(1)) { self.minimumAngleDelta = minimumAngleDelta }
    public func _makeRecognizer() -> _TypedRecognizer<Value> {
        let minimum = abs(minimumAngleDelta.degrees)
        return _PinchRecognizer(
            starts: { abs($0.degrees) >= minimum },
            value: { Value(rotation: .degrees($0.degrees), startLocation: $0.startLocation) })
    }
}

/// Follows two fingers from their first real movement until one of them lifts.
@MainActor
final class _PinchRecognizer<Value>: _TypedRecognizer<Value> {
    let starts: (PointerEvent.Pinch) -> Bool
    let value: (PointerEvent.Pinch) -> Value
    private var last: PointerEvent.Pinch?

    init(starts: @escaping (PointerEvent.Pinch) -> Bool, value: @escaping (PointerEvent.Pinch) -> Value) {
        self.starts = starts
        self.value = value
    }

    override func handle(_ event: PointerEvent) {
        switch event.phase {
        case .began: break
        case .moved:
            if let pinch = event.pinch {
                if state != .active {
                    guard starts(pinch) else { return }
                    state = .active
                }
                last = pinch
                emitChanged(value(pinch))
            } else if state == .active, let last {
                emitEnded(value(last))
            }
        case .ended:
            if state == .active, let last { emitEnded(value(last)) } else { finish(.failed) }
        case .cancelled: finish(.failed)
        }
    }
}

@MainActor
private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
    ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
}

@MainActor
private func shorter(_ a: CGFloat?, _ b: CGFloat?) -> CGFloat? {
    guard let a, let b else { return a ?? b }
    return min(a, b)
}

// MARK: - Combinators

public struct _ChangedGesture<Base: Gesture>: Gesture {
    public var _takesTap: Bool { base._takesTap }
    public var _takesDrag: Bool { base._takesDrag }
    public var _dragDistance: CGFloat? { base._dragDistance }
    let base: Base
    let action: @MainActor (Base.Value) -> Void
    public func _makeRecognizer() -> _TypedRecognizer<Base.Value> {
        let recognizer = base._makeRecognizer()
        recognizer.changed.append(action)
        return recognizer
    }
}

public struct _EndedGesture<Base: Gesture>: Gesture {
    public var _takesTap: Bool { base._takesTap }
    public var _takesDrag: Bool { base._takesDrag }
    public var _dragDistance: CGFloat? { base._dragDistance }
    let base: Base
    let action: @MainActor (Base.Value) -> Void
    public func _makeRecognizer() -> _TypedRecognizer<Base.Value> {
        let recognizer = base._makeRecognizer()
        recognizer.ended.append(action)
        return recognizer
    }
}

public struct _MapGesture<Base: Gesture, Value>: Gesture {
    public var _takesTap: Bool { base._takesTap }
    public var _takesDrag: Bool { base._takesDrag }
    public var _dragDistance: CGFloat? { base._dragDistance }
    let base: Base
    let transform: @MainActor (Base.Value) -> Value
    public func _makeRecognizer() -> _TypedRecognizer<Value> {
        let inner = base._makeRecognizer()
        let outer = _ForwardingRecognizer<Value>(inner: inner)
        inner.changed.append { [unowned outer] in outer.emitChanged(transform($0)) }
        inner.ended.append { [unowned outer] in outer.emitEnded(transform($0)) }
        return outer
    }
}

/// Delivers events to `inner` and mirrors its state.
@MainActor
final class _ForwardingRecognizer<Value>: _TypedRecognizer<Value> {
    let inner: _GestureRecognizer
    init(inner: _GestureRecognizer) { self.inner = inner }
    override var dragDistance: CGFloat? { inner.dragDistance }
    override func handle(_ event: PointerEvent) {
        inner.handle(event)
        if inner.state == .failed, state != .failed { finish(.failed) }
    }
    override func resume(from previous: _GestureRecognizer) {
        if let previous = previous as? _ForwardingRecognizer<Value> { inner.resume(from: previous.inner) }
    }
}

public struct _UpdatingGesture<Base: Gesture, State>: Gesture {
    public var _takesTap: Bool { base._takesTap }
    public var _takesDrag: Bool { base._takesDrag }
    public var _dragDistance: CGFloat? { base._dragDistance }
    let base: Base
    let state: GestureState<State>
    let body: @MainActor (Base.Value, inout State, inout Transaction) -> Void

    public func _makeRecognizer() -> _TypedRecognizer<Base.Value> {
        let recognizer = base._makeRecognizer()
        let gestureState = state
        let update = body
        recognizer.changed.append { value in
            var current = gestureState.wrappedValue
            var transaction = Transaction()
            update(value, &current, &transaction)
            withTransaction(transaction) { gestureState.set(current) }
        }
        recognizer.resetHandlers.append { gestureState.reset() }
        return recognizer
    }
}

public struct SimultaneousGesture<First: Gesture, Second: Gesture>: Gesture {
    public struct Value { public var first: First.Value?; public var second: Second.Value? }
    let first: First
    let second: Second
    public var _takesTap: Bool { first._takesTap || second._takesTap }
    public var _takesDrag: Bool { first._takesDrag || second._takesDrag }
    public var _dragDistance: CGFloat? { shorter(first._dragDistance, second._dragDistance) }

    public func _makeRecognizer() -> _TypedRecognizer<Value> {
        let a = first._makeRecognizer()
        let b = second._makeRecognizer()
        let combined = _MultiRecognizer<Value>(children: [a, b])
        a.changed.append { [unowned combined] in combined.emitChanged(Value(first: $0, second: nil)) }
        b.changed.append { [unowned combined] in combined.emitChanged(Value(first: nil, second: $0)) }
        a.ended.append { [unowned combined] in combined.report(Value(first: $0, second: nil)) }
        b.ended.append { [unowned combined] in combined.report(Value(first: nil, second: $0)) }
        return combined
    }
}

public struct SequenceGesture<First: Gesture, Second: Gesture>: Gesture {
    public enum Value { case first(First.Value), second(First.Value, Second.Value?) }
    let first: First
    let second: Second
    public var _dragDistance: CGFloat? { first._dragDistance }

    public func _makeRecognizer() -> _TypedRecognizer<Value> {
        let a = first._makeRecognizer()
        let b = second._makeRecognizer()
        let combined = _SequenceRecognizer<Value>(first: a, second: b)
        var firstValue: First.Value?
        a.changed.append { [unowned combined] in combined.emitChanged(.first($0)) }
        a.ended.append { value in firstValue = value }
        b.changed.append { [unowned combined] value in if let firstValue { combined.emitChanged(.second(firstValue, value)) } }
        b.ended.append { [unowned combined] value in if let firstValue { combined.emitEnded(.second(firstValue, value)) } }
        return combined
    }
}

public struct ExclusiveGesture<First: Gesture, Second: Gesture>: Gesture {
    public enum Value { case first(First.Value), second(Second.Value) }
    let first: First
    let second: Second
    public var _takesTap: Bool { first._takesTap || second._takesTap }
    public var _takesDrag: Bool { first._takesDrag || second._takesDrag }
    public var _dragDistance: CGFloat? { shorter(first._dragDistance, second._dragDistance) }

    public func _makeRecognizer() -> _TypedRecognizer<Value> {
        let a = first._makeRecognizer()
        let b = second._makeRecognizer()
        let combined = _MultiRecognizer<Value>(children: [a, b], exclusive: true)
        a.changed.append { [unowned combined] in combined.emitChanged(.first($0)) }
        a.ended.append { [unowned combined] in combined.emitEnded(.first($0)) }
        b.changed.append { [unowned combined] in if a.state != .active { combined.emitChanged(.second($0)) } }
        b.ended.append { [unowned combined] in if a.state != .ended { combined.emitEnded(.second($0)) } }
        return combined
    }
}

@MainActor
final class _MultiRecognizer<Value>: _TypedRecognizer<Value> {
    let children: [_GestureRecognizer]
    let exclusive: Bool
    init(children: [_GestureRecognizer], exclusive: Bool = false) {
        self.children = children
        self.exclusive = exclusive
    }
    override var dragDistance: CGFloat? { children.reduce(nil) { shorter($0, $1.dragDistance) } }
    override func handle(_ event: PointerEvent) {
        for child in children where child.state != .failed && child.state != .ended {
            child.handle(event)
            if exclusive, child.state == .ended { break }
        }
        if children.allSatisfy({ $0.state == .failed }) { return finish(.failed) }
        // One of two gestures ending leaves the other going (a pinch ends when a finger lifts, a drag goes on).
        guard !exclusive, state != .ended, children.contains(where: { $0.state == .ended }) else { return }
        if event.phase == .ended || event.phase == .cancelled || children.allSatisfy({ $0.state == .ended || $0.state == .failed }) {
            finish(.ended)
        }
    }
    /// A child ended: tells the handlers, and leaves ending the whole to `handle`.
    func report(_ value: Value) { for handler in ended { handler(value) } }
    override func resume(from previous: _GestureRecognizer) {
        guard let previous = previous as? _MultiRecognizer<Value> else { return }
        for (child, old) in zip(children, previous.children) { child.resume(from: old) }
    }
}

@MainActor
final class _SequenceRecognizer<Value>: _TypedRecognizer<Value> {
    let first: _GestureRecognizer
    let second: _GestureRecognizer
    init(first: _GestureRecognizer, second: _GestureRecognizer) {
        self.first = first
        self.second = second
    }
    override var dragDistance: CGFloat? { first.state == .ended ? second.dragDistance : first.dragDistance }
    private var hasBegunSecond = false

    override func handle(_ event: PointerEvent) {
        if first.state != .ended {
            first.handle(event)
            if first.state == .failed { finish(.failed) }
            if first.state == .ended, event.phase != .ended { beginSecond(event) }
        } else {
            // A hold ends by itself, between two events.
            if !hasBegunSecond, event.phase != .began { beginSecond(event) }
            hasBegunSecond = true
            second.handle(event)
            if second.state == .failed { finish(.failed) }
        }
    }

    private func beginSecond(_ event: PointerEvent) {
        hasBegunSecond = true
        second.handle(PointerEvent(phase: .began, location: event.location, timestamp: event.timestamp))
    }
    override func resume(from previous: _GestureRecognizer) {
        guard let previous = previous as? _SequenceRecognizer<Value>, previous.first.state != .ended else { return }
        first.resume(from: previous.first)
    }
}

extension Gesture {
    public func onChanged(_ action: @escaping @MainActor (Value) -> Void) -> _ChangedGesture<Self> { _ChangedGesture(base: self, action: action) }
    public func onEnded(_ action: @escaping @MainActor (Value) -> Void) -> _EndedGesture<Self> { _EndedGesture(base: self, action: action) }
    public func map<T>(_ body: @escaping @MainActor (Value) -> T) -> _MapGesture<Self, T> { _MapGesture(base: self, transform: body) }
    public func updating<State>(_ state: GestureState<State>, body: @escaping @MainActor (Value, inout State, inout Transaction) -> Void) -> _UpdatingGesture<Self, State> {
        _UpdatingGesture(base: self, state: state, body: body)
    }
    public func simultaneously<Other: Gesture>(with other: Other) -> SimultaneousGesture<Self, Other> { SimultaneousGesture(first: self, second: other) }
    public func sequenced<Other: Gesture>(before other: Other) -> SequenceGesture<Self, Other> { SequenceGesture(first: self, second: other) }
    public func exclusively<Other: Gesture>(before other: Other) -> ExclusiveGesture<Self, Other> { ExclusiveGesture(first: self, second: other) }
}

/// A gesture whose type isn't told.
public struct AnyGesture<Value>: Gesture {
    private let make: @MainActor () -> _TypedRecognizer<Value>
    public let _takesTap: Bool
    public let _takesDrag: Bool
    private let distance: @MainActor () -> CGFloat?

    public init<G: Gesture>(_ gesture: G) where G.Value == Value {
        make = { gesture._makeRecognizer() }
        _takesTap = gesture._takesTap
        _takesDrag = gesture._takesDrag
        distance = { gesture._dragDistance }
    }

    public func _makeRecognizer() -> _TypedRecognizer<Value> { make() }
    public var _dragDistance: CGFloat? { distance() }
}

/// `MagnifyGesture`'s forerunner: the scale alone.
public struct MagnificationGesture: Gesture {
    public var minimumScaleDelta: CGFloat
    public init(minimumScaleDelta: CGFloat = 0.01) { self.minimumScaleDelta = minimumScaleDelta }
    public var body: some Gesture<CGFloat> { MagnifyGesture(minimumScaleDelta: minimumScaleDelta).map(\.magnification) }
}

/// `RotateGesture`'s forerunner: the angle alone.
public struct RotationGesture: Gesture {
    public var minimumAngleDelta: Angle
    public init(minimumAngleDelta: Angle = .degrees(1)) { self.minimumAngleDelta = minimumAngleDelta }
    public var body: some Gesture<Angle> { RotateGesture(minimumAngleDelta: minimumAngleDelta).map(\.rotation) }
}

// MARK: - @GestureState

@propertyWrapper
public struct GestureState<Value>: DynamicProperty {
    let initial: Value
    var location: StoredLocation<Value>?

    public init(wrappedValue: Value) { initial = wrappedValue }
    public init(initialValue: Value) { initial = initialValue }
    public init(wrappedValue: Value, resetTransaction: Transaction) { initial = wrappedValue }

    public var wrappedValue: Value { location?.get() ?? initial }
    public var projectedValue: GestureState<Value> { self }

    func set(_ value: Value) { location?.set(value, transaction: Transaction.current) }
    func reset() { location?.set(initial, transaction: Transaction.current) }
}

extension GestureState: _DynamicPropertyInstallable {
    mutating func _install(slot: inout AnyObject?, context: DynamicPropertyContext) {
        if let existing = slot as? StoredLocation<Value> {
            location = existing
            return
        }
        let created = StoredLocation(attribute: Attribute(context.subgraph, value: initial))
        slot = created
        location = created
    }
}

extension GestureState: _GraphComparable {
    public nonisolated static func _isIdentical(_ lhs: GestureState, _ rhs: GestureState) -> Bool { true }
}

// MARK: - Attaching gestures

public enum GesturePriority { case normal, simultaneous, high }

public struct GestureMask: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let none = GestureMask([])
    public static let gesture = GestureMask(rawValue: 1)
    public static let subviews = GestureMask(rawValue: 2)
    public static let all: GestureMask = [.gesture, .subviews]
}

@MainActor
final class GestureSession {
    var recognizer: _GestureRecognizer?
    var isDown = false
}

public struct _GestureModifier<G: Gesture>: PlatformEffectModifier {
    static var hasActions: Bool { true }
    let gesture: G
    var isEnabled = true
    var isSimultaneousGesture = false
    static var pathComponent: String { "gesture" }
    func effect(size: CGSize) -> DisplayEffect { isEnabled ? .tapTarget : .group }

    func actions(modifier: Attribute<Self>, inputs: _ViewInputs) -> RenderActions {
        let session = GestureSession()
        var actions = RenderActions()
        let geometry = inputs.geometry, spaces = inputs.coordinateSpaces
        let origin: _GestureSpace.Origin = { GeometryProxy(geometry: geometry.value, spaces: spaces).frame(in: $0).origin }
        let states = _GestureStates(inputs: inputs)
        actions.pointerTakesDrag = AnyAttribute.withoutDependencies { states { modifier.value.gesture._takesDrag } }
        actions.dragDistance = { [weak modifier] in
            guard let modifier else { return nil }
            return AnyAttribute.withoutDependencies {
                guard modifier.value.isEnabled else { return nil }
                if let recognizer = session.recognizer, recognizer.state != .ended, recognizer.state != .failed { return recognizer.dragDistance }
                return session.isDown ? nil : states { modifier.value.gesture._dragDistance }
            }
        }
        // One beside the view's own (a tooltip that hides, a list that takes the focus) isn't what the view is for.
        actions.pointerTakesTap = AnyAttribute.withoutDependencies {
            !modifier.value.isSimultaneousGesture && states { modifier.value.gesture._takesTap }
        }
        actions.pointer = { [weak modifier] event in
            guard let modifier else { return }
            session.isDown = event.phase == .began || event.phase == .moved
            AnyAttribute.withoutDependencies {
                guard modifier.value.isEnabled else { session.recognizer = nil; return }
                if event.phase == .began || session.recognizer == nil || session.recognizer?.state == .ended || session.recognizer?.state == .failed {
                    if event.phase != .began { return }
                    _GestureSpace.current = origin
                    defer { _GestureSpace.current = nil }
                    let recognizer = states { modifier.value.gesture._makeRecognizer() }
                    if let previous = session.recognizer { recognizer.resume(from: previous) }
                    session.recognizer = recognizer
                }
                session.recognizer?.handle(event)
            }
        }
        return actions
    }
}

extension View {
    public func gesture<G: Gesture>(_ gesture: G, including mask: GestureMask = .all) -> some View {
        modifier(_GestureModifier(gesture: gesture, isEnabled: mask.contains(.gesture)))
    }

    public func gesture<G: Gesture>(_ gesture: G, isEnabled: Bool) -> some View {
        modifier(_GestureModifier(gesture: gesture, isEnabled: isEnabled))
    }

    public func gesture<G: Gesture>(_ gesture: G, name: String, isEnabled: Bool = true) -> some View {
        modifier(_GestureModifier(gesture: gesture, isEnabled: isEnabled))
    }

    public func simultaneousGesture<G: Gesture>(_ gesture: G, including mask: GestureMask = .all) -> some View {
        modifier(_GestureModifier(gesture: gesture, isEnabled: mask.contains(.gesture), isSimultaneousGesture: true))
    }

    public func simultaneousGesture<G: Gesture>(_ gesture: G, isEnabled: Bool) -> some View {
        modifier(_GestureModifier(gesture: gesture, isEnabled: isEnabled, isSimultaneousGesture: true))
    }

    public func simultaneousGesture<G: Gesture>(_ gesture: G, name: String, isEnabled: Bool = true) -> some View {
        modifier(_GestureModifier(gesture: gesture, isEnabled: isEnabled, isSimultaneousGesture: true))
    }

    public func highPriorityGesture<G: Gesture>(_ gesture: G, isEnabled: Bool) -> some View {
        modifier(_GestureModifier(gesture: gesture, isEnabled: isEnabled))
    }

    public func highPriorityGesture<G: Gesture>(_ gesture: G, name: String, isEnabled: Bool = true) -> some View {
        modifier(_GestureModifier(gesture: gesture, isEnabled: isEnabled))
    }

    public func highPriorityGesture<G: Gesture>(_ gesture: G, including mask: GestureMask = .all) -> some View {
        modifier(_GestureModifier(gesture: gesture, isEnabled: mask.contains(.gesture)))
    }

    public func onLongPressGesture(minimumDuration: Double = 0.5, maximumDistance: CGFloat = 10, perform action: @escaping @MainActor () -> Void, onPressingChanged: (@MainActor (Bool) -> Void)? = nil) -> some View {
        gesture(LongPressGesture(minimumDuration: minimumDuration, maximumDistance: maximumDistance)
            .onChanged { pressing in onPressingChanged?(pressing) }
            .onEnded { _ in
                onPressingChanged?(false)
                action()
            })
    }

    public func onTapGesture(count: Int = 1, coordinateSpace: CoordinateSpace = .local, perform action: @escaping @MainActor (CGPoint) -> Void) -> some View {
        gesture(SpatialTapGesture(count: count, coordinateSpace: coordinateSpace).onEnded { action($0.location) })
    }

    public func onHover(perform action: @escaping @MainActor (Bool) -> Void) -> some View {
        modifier(_HoverModifier(action: action))
    }

    @_disfavoredOverload public func onContinuousHover(coordinateSpace: CoordinateSpace = .local, perform action: @escaping @MainActor (HoverPhase) -> Void) -> some View {
        modifier(_ContinuousHoverModifier(coordinateSpace: coordinateSpace, action: action))
    }

    public func onContinuousHover(coordinateSpace: some CoordinateSpaceProtocol = .local, perform action: @escaping @MainActor (HoverPhase) -> Void) -> some View {
        modifier(_ContinuousHoverModifier(coordinateSpace: coordinateSpace.coordinateSpace, action: action))
    }
}

public enum HoverPhase: Equatable, Sendable {
    case active(CGPoint)
    case ended
}

struct _HoverModifier: PlatformEffectModifier {
    static var hasActions: Bool { true }
    let action: @MainActor (Bool) -> Void
    static var pathComponent: String { "onHover" }
    func effect(size: CGSize) -> DisplayEffect { .opacity(1) }
    func actions(modifier: Attribute<Self>) -> RenderActions {
        var actions = RenderActions()
        actions.hover = { [weak modifier] hovering in
            guard let modifier else { return }
            AnyAttribute.withoutDependencies { modifier.value.action(hovering) }
        }
        return actions
    }
}

/// Reports the pointer location in the requested coordinate space while it hovers the view.
struct _ContinuousHoverModifier: ViewModifier {
    let coordinateSpace: CoordinateSpace
    let action: @MainActor (HoverPhase) -> Void
    typealias Body = Never

    static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        let inputs = inputs.with(path: "onContinuousHover")
        let geometry = inputs.geometry
        let spaces = inputs.coordinateSpaces
        let source = modifier.attribute
        let content = Attribute<RenderContent>(inputs.subgraph) { .effect(.opacity(1)) }
        var actions = RenderActions()
        actions.hover = { _ in }
        actions.hoverLocation = { [weak source] point in
            guard let source else { return }
            AnyAttribute.withoutDependencies {
                let current = source.value
                guard let point else { return current.action(.ended) }
                let origin = GeometryProxy(geometry: geometry.value, spaces: spaces).frame(in: current.coordinateSpace).origin
                current.action(.active(CGPoint(x: point.x + origin.x, y: point.y + origin.y)))
            }
        }
        let render = inputs.makePlatformNode(content: content, actions: actions)
        var childInputs = inputs
        childInputs.render = render
        return body(childInputs)
    }
}

// MARK: - matchedGeometryEffect

@propertyWrapper
public struct Namespace: DynamicProperty {
    public struct ID: Hashable, Sendable { let value: Int }
    var id: ID?

    public init() {}

    public var wrappedValue: ID { id ?? ID(value: MainActor.assumeIsolated { NamespaceCounter.next() }) }
}

@MainActor
enum NamespaceCounter {
    static var value = 0
    static func next() -> Int {
        value += 1
        return value
    }
}

@MainActor
final class NamespaceBox {
    let id = Namespace.ID(value: NamespaceCounter.next())
}

extension Namespace: _DynamicPropertyInstallable {
    mutating func _install(slot: inout AnyObject?, context: DynamicPropertyContext) {
        let box = (slot as? NamespaceBox) ?? NamespaceBox()
        slot = box
        id = box.id
    }
}

extension Namespace: _GraphComparable {
    public nonisolated static func _isIdentical(_ lhs: Namespace, _ rhs: Namespace) -> Bool { true }
}

public struct MatchedGeometryProperties: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let position = MatchedGeometryProperties(rawValue: 1)
    public static let size = MatchedGeometryProperties(rawValue: 2)
    public static let frame: MatchedGeometryProperties = [.position, .size]
}

public struct _MatchedGeometryModifier: ViewModifier {
    let key: AnyHashable
    public typealias Body = Never

    public static func _makeView(modifier: _GraphValue<Self>, inputs: _ViewInputs, body: @escaping @MainActor (_ViewInputs) -> _ViewOutputs) -> _ViewOutputs {
        let renderer = inputs.host.renderer
        let group = renderer.makeGroup(path: inputs.path)
        group.matchKey = AnyAttribute.withoutDependencies { modifier.attribute.value.key }
        renderer.append(group, to: inputs.render.parent)
        inputs.subgraph.onDestroy { renderer.remove(group) }
        var childInputs = inputs
        childInputs.render = _RenderInputs(parent: group, origin: inputs.render.origin)
        return body(childInputs)
    }
}

struct MatchKey: Hashable {
    let namespace: Namespace.ID
    let id: AnyHashable
}

extension View {
    public func matchedGeometryEffect<ID: Hashable>(id: ID, in namespace: Namespace.ID, properties: MatchedGeometryProperties = .frame, anchor: UnitPoint = .center, isSource: Bool = true) -> some View {
        modifier(_MatchedGeometryModifier(key: AnyHashable(MatchKey(namespace: namespace, id: AnyHashable(id)))))
    }
}
