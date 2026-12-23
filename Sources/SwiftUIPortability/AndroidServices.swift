// Android's system services, which are Java: the host (dev.v57.swiftui.SystemServices) calls them for the kits.
#if os(Android)
import Foundation

/// Calls to Android's system services through the host activity's process, from any thread: a name ("notifications.post"),
/// text and bytes, answered the same way. What comes later (a permission, a camera's frames) reaches a listener, whose
/// number the call passes along.
public enum AndroidServices {
    public struct Message: Sendable {
        public var fields: [String]
        /// Valid as long as the message is kept.
        public var bytes: Data?

        public init(fields: [String] = [], bytes: Data? = nil) {
            self.fields = fields
            self.bytes = bytes
        }

        /// The field at `index`; "" for one that isn't there.
        public subscript(index: Int) -> String { fields.indices.contains(index) ? fields[index] : "" }
    }

    /// nil when the service has no answer: it failed, or there is no host.
    @discardableResult
    public static func call(_ name: String, _ fields: [String] = [], bytes: Data? = nil) -> Message? {
        guard let symbol = dlsym(nil, "v57_android_call") else { return nil }
        typealias Call = @convention(c) (
            UnsafePointer<CChar>, UnsafePointer<UnsafePointer<CChar>?>, Int32, UnsafeRawPointer?, Int64, Receiver, UnsafeMutableRawPointer?
        ) -> Int32
        let call = unsafeBitCast(symbol, to: Call.self)
        var answer = Message()
        let texts = fields.map { strdup($0) }
        defer { for text in texts { free(text) } }
        let arguments = texts.map { UnsafePointer<CChar>($0) } + [nil]
        let answered = withUnsafeMutablePointer(to: &answer) { answer in
            func send(_ bytes: UnsafeRawBufferPointer?) -> Int32 {
                call(name, arguments, Int32(fields.count), bytes?.baseAddress, Int64(bytes?.count ?? 0), { context, _, fields, count, bytes, length in
                    context!.assumingMemoryBound(to: Message.self).pointee = AndroidServices.message(fields, count, bytes, length)
                }, answer)
            }
            return bytes.map { $0.withUnsafeBytes { send($0) } } ?? send(nil)
        }
        return answered != 0 ? answer : nil
    }

    /// Calls `name` with a listener's number before `fields`, and waits for its one event.
    public static func request(_ name: String, _ fields: [String] = [], bytes: Data? = nil) async -> Message? {
        await withCheckedContinuation { continuation in
            let answer = Once(continuation)
            let listener = listen { answer.resume($0) }
            answer.whenDone { stopListening(listener) }
            if call(name, [String(listener)] + fields, bytes: bytes) == nil { answer.resume(nil) }
        }
    }

    /// A listener for a service's events, on whatever thread they come from. Returns the number to pass to the service.
    public static func listen(_ handler: @escaping @Sendable (Message) -> Void) -> Int32 {
        listeners.withLock { listeners in
            if listeners.last == 0 { receive() }
            listeners.last += 1
            listeners.handlers[listeners.last] = handler
            return listeners.last
        }
    }

    public static func stopListening(_ listener: Int32) {
        listeners.withLock { _ = $0.handlers.removeValue(forKey: listener) }
    }

    typealias Receiver = @convention(c) (
        UnsafeMutableRawPointer?, Int32, UnsafePointer<UnsafePointer<CChar>?>?, Int32, UnsafeRawPointer?, Int64
    ) -> Void

    private struct Listeners {
        var last: Int32 = 0
        var handlers: [Int32: @Sendable (Message) -> Void] = [:]
    }

    private static let listeners = Guarded(Listeners())

    private static func receive() {
        guard let symbol = dlsym(nil, "v57_android_receive_events") else { return }
        typealias Call = @convention(c) (Receiver) -> Void
        let deliver: Receiver = { _, listener, fields, count, bytes, length in
            guard let handler = AndroidServices.listeners.withLock({ $0.handlers[listener] }) else { return }
            handler(AndroidServices.message(fields, count, bytes, length))
        }
        unsafeBitCast(symbol, to: Call.self)(deliver)
    }

    private static func message(
        _ fields: UnsafePointer<UnsafePointer<CChar>?>?, _ count: Int32, _ bytes: UnsafeRawPointer?, _ length: Int64
    ) -> Message {
        Message(
            fields: (0..<Int(count)).map { fields?[$0].map { String(cString: $0) } ?? "" },
            bytes: bytes.map { Data(bytes: $0, count: Int(length)) })
    }

    private final class Guarded<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ value: Value) { self.value = value }
        func withLock<Result>(_ body: (inout Value) -> Result) -> Result { lock.withLock { body(&value) } }
    }

    /// Answers a continuation once, whichever comes first.
    private final class Once: Sendable {
        private struct State {
            var continuation: CheckedContinuation<Message?, Never>?
            var done: (@Sendable () -> Void)?
        }
        private let state: Guarded<State>

        init(_ continuation: CheckedContinuation<Message?, Never>) { state = Guarded(State(continuation: continuation)) }

        func whenDone(_ action: @escaping @Sendable () -> Void) {
            let isDone = state.withLock { state in
                if state.continuation != nil { state.done = action }
                return state.continuation == nil
            }
            if isDone { action() }
        }

        func resume(_ message: Message?) {
            let (continuation, done) = state.withLock { state in
                defer { state = State() }
                return (state.continuation, state.done)
            }
            done?()
            continuation?.resume(returning: message)
        }
    }
}
#endif
