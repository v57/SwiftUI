// Whether a type can conform to a protocol, without the runtime's search.
//
// `type as? any P.Type` is quick for a type that conforms. For one that doesn't, Swift reads every conformance in the
// program, once per type and protocol: tens of thousands of records, about a millisecond each time on a tablet. The
// graph asks that of every view type it meets, and most answers are no: a quarter of an app's start on Android. Apple's
// systems have the answers precomputed (dyld), the others get this: one reading per protocol, which notes the types. So
// does the iOS Simulator, whose dyld has them for none of the thousand images an app loads there: two thirds of a start.

#if os(iOS) && targetEnvironment(simulator)
import MachO
import Foundation

/// The images loaded so far that were read: frameworks load at any time, and their types ask then.
private final class SimulatorImages: @unchecked Sendable {
    private let lock = NSLock()
    private let target: UnsafeRawPointer
    private var types: Set<UInt> = []
    private var count: UInt32 = 0

    init(target: UnsafeRawPointer) { self.target = target }

    func contains(_ descriptor: UnsafeRawPointer) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let loaded = _dyld_image_count()
        if loaded > count {
            var reading = ConformanceIndex.Reading(target: target, types: types)
            types = []
            for index in count..<loaded {
                guard let header = _dyld_get_image_header(index) else { continue }
                var length: UInt = 0
                let mach = UnsafeRawPointer(header).assumingMemoryBound(to: mach_header_64.self)
                if let start = getsectiondata(mach, "__TEXT", "__swift5_proto", &length) {
                    reading.read(UnsafeRawPointer(start), length: Int(length))
                }
            }
            types = reading.types
            count = loaded
        }
        return types.contains(UInt(bitPattern: descriptor))
    }
}
#endif

#if os(Android) || os(Linux)
/// The runtime's list of each loaded image's sections; also what Swift Testing finds its tests with.
@_silgen_name("swift_enumerateAllMetadataSections")
private func _swift_enumerateAllMetadataSections(
    _ body: @convention(c) (UnsafeRawPointer, UnsafeMutableRawPointer) -> Bool, _ context: UnsafeMutableRawPointer)
#endif

public struct ConformanceIndex: Sendable {
    #if os(iOS) && targetEnvironment(simulator)
    private let images: SimulatorImages
    #endif
    #if os(Android) || os(Linux)
    /// The descriptors of the types with a conformance in some image, conditional ones included.
    private let types: Set<UInt>
    #endif

    /// `existential`: `(any P).self`, for a protocol without a superclass or other protocols beside it.
    public init(_ existential: Any.Type) {
        #if os(Android) || os(Linux)
        // Existential metadata: kind, flags and count (32 bits each), then the protocols' descriptors.
        let metadata = unsafeBitCast(existential, to: UnsafeRawPointer.self)
        precondition(RuntimeReflection.kind(of: existential) == .existential)
        var reading = Reading(target: metadata.load(fromByteOffset: 16, as: UnsafeRawPointer.self))
        withUnsafeMutablePointer(to: &reading) { pointer in
            _swift_enumerateAllMetadataSections({ sections, context in
                // MetadataSections: version, base address, two unused words, then a start and a length for each
                // section: the protocols, the conformances, …
                let start = sections.load(fromByteOffset: 48, as: UnsafeRawPointer?.self)
                let length = sections.load(fromByteOffset: 56, as: Int.self)
                if let start { context.assumingMemoryBound(to: Reading.self).pointee.read(start, length: length) }
                return true
            }, pointer)
        }
        types = reading.types
        #elseif os(iOS) && targetEnvironment(simulator)
        precondition(RuntimeReflection.kind(of: existential) == .existential)
        images = SimulatorImages(target: unsafeBitCast(existential, to: UnsafeRawPointer.self).load(fromByteOffset: 16, as: UnsafeRawPointer.self))
        #endif
    }

    /// False only when `type as? any P.Type` is nil for certain.
    public func mayContain(_ type: Any.Type) -> Bool {
        #if os(Android) || os(Linux) || (os(iOS) && targetEnvironment(simulator))
        switch RuntimeReflection.kind(of: type) {
        case .struct, .enum, .optional:
            // Value metadata: kind, then the type's descriptor.
            let metadata = unsafeBitCast(type, to: UnsafeRawPointer.self)
            let descriptor = metadata.load(fromByteOffset: 8, as: UnsafeRawPointer.self)
            // C's types have a descriptor in every module that uses them: only the runtime knows they're one.
            let isUnique = descriptor.load(as: UInt32.self) & 0x40 != 0
            #if os(iOS)
            return !isUnique || images.contains(descriptor)
            #else
            return !isUnique || types.contains(UInt(bitPattern: descriptor))
            #endif
        case .function:
            return false
        default:
            return true
        }
        #else
        return true
        #endif
    }

    #if os(Android) || os(Linux) || (os(iOS) && targetEnvironment(simulator))
    fileprivate struct Reading {
        let target: UnsafeRawPointer
        var types: Set<UInt> = []

        /// The section's records are 32-bit offsets to descriptors: protocol, type, witness table, flags.
        mutating func read(_ start: UnsafeRawPointer, length: Int) {
            for entry in stride(from: 0, to: length, by: 4) {
                let record = start + entry
                let conformance = record + Int(record.load(as: Int32.self))
                guard Self.indirectable(conformance) == target else { continue }
                let offset = Int((conformance + 4).load(as: Int32.self))
                switch (conformance + 12).load(as: UInt32.self) >> 3 & 7 {
                case 0: types.insert(UInt(bitPattern: conformance + 4 + offset))
                case 1: types.insert((conformance + 4 + offset).load(as: UInt.self))
                default: break // Objective-C classes
                }
            }
        }

        /// An offset to a descriptor, or with its low bit set, to a pointer to one in another image.
        private static func indirectable(_ field: UnsafeRawPointer) -> UnsafeRawPointer? {
            let offset = Int(field.load(as: Int32.self))
            let target = field + (offset & ~1)
            return offset & 1 == 0 ? target : target.load(as: UnsafeRawPointer?.self)
        }
    }
    #endif
}
