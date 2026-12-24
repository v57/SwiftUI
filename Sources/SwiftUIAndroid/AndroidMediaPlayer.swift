#if os(Android)
import CSwiftUIAndroid
import Foundation
import _SwiftUICore

/// A file the system's player reads through the app: one on another device, for example. Read on the player's threads, one
/// call after another, and never on the main thread.
public protocol AndroidMediaSource: AnyObject, Sendable {
    var size: Int64 { get }
    /// Up to `length` bytes from `offset`; fewer at the end, none past it.
    func read(at offset: Int64, length: Int) throws -> Data
}

/// The sources playing, by the number Kotlin asks with.
private enum MediaSources {
    static let lock = NSLock()
    nonisolated(unsafe) static var sources: [Int64: any AndroidMediaSource] = [:]
    nonisolated(unsafe) static var last: Int64 = 0

    static func add(_ source: any AndroidMediaSource) -> Int64 {
        lock.withLock {
            last += 1
            sources[last] = source
            return last
        }
    }
    static func remove(_ id: Int64?) { if let id { _ = lock.withLock { sources.removeValue(forKey: id) } } }
    static subscript(id: Int64) -> (any AndroidMediaSource)? { lock.withLock { sources[id] } }
}

/// The system's media player (`android.media.MediaPlayer`), which plays what the device has decoders for, straight into
/// the view `AndroidMediaView` shows. For the kits (Platform's `PlatformPlayer`); apps use those.
@MainActor
public final class AndroidMediaPlayer {
    public struct Track: Sendable {
        /// "video", "audio" or "subtitle".
        public let kind: String
        public let isSelected: Bool
        public let codec: String?
        public let language: String?
        public let channelCount: Int?
        public let sampleRate: Int?
    }

    public enum Event: Sendable {
        /// Opened, paused on the first picture.
        case ready(duration: Double, tracks: [Track])
        case videoSize(CGSize)
        case seeked
        case ended
        case failed(String)
        /// Paused from outside: a call, another app's sound, headphones pulled, the app left.
        case interrupted
        /// The subtitle to show, empty for none.
        case text(String)
    }

    public var onEvent: ((Event) -> Void)?

    fileprivate let view: AndroidPlatformView
    private var id: Int32 { view.id }
    private var source: Int64? { didSet { MediaSources.remove(oldValue) } }

    private struct Reference { weak var player: AndroidMediaPlayer? }
    private static var players: [Int32: Reference] = [:]

    public init() {
        view = AndroidPlatformView(id: sui_media_create())
        Self.players[view.id] = Reference(player: self)
    }

    deinit {
        let id = view.id
        MediaSources.remove(source)
        DispatchQueue.main.async {
            sui_media_command(id, Command.release.rawValue, 0)
            MainActor.assumeIsolated { AndroidMediaPlayer.players[id] = nil }
        }
    }

    private enum Command: Int32 {
        case play = 1, pause, seek, seekExactly, volume, rate, audio, subtitle, close, release
    }

    private func send(_ command: Command, _ value: Double = 0) { sui_media_command(id, command.rawValue, value) }

    /// In seconds.
    public var position: Double { sui_media_position(id) }
    public func open(_ url: URL) {
        source = nil
        sui_media_open(id, url.isFileURL ? url.path : url.absoluteString)
    }
    public func open(_ source: any AndroidMediaSource) {
        let number = MediaSources.add(source)
        self.source = number
        sui_media_open(id, "source:\(number)")
    }
    public func play(rate: Double) { send(.play, rate) }
    public func pause() { send(.pause) }
    /// To the keyframe before or after `seconds`, or with `exactly` to the picture there.
    public func seek(to seconds: Double, exactly: Bool) { send(exactly ? .seekExactly : .seek, seconds) }
    public func setVolume(_ volume: Double) { send(.volume, volume) }
    public func setRate(_ rate: Double) { send(.rate, rate) }
    /// The number of the track among the audio tracks.
    public func selectAudio(_ index: Int) { send(.audio, Double(index)) }
    /// The number of the track among the subtitle tracks; nil shows none.
    public func selectSubtitle(_ index: Int?) { send(.subtitle, Double(index ?? -1)) }
    public func close() {
        send(.close)
        source = nil
    }

    fileprivate static func handle(id: Int32, kind: Int32, a: Double, b: Double, text: String) {
        guard let player = players[id]?.player else { return }
        let event: Event? =
            switch kind {
            case 1: .ready(duration: a, tracks: text.split(separator: "\n").map(track))
            case 2: .videoSize(CGSize(width: a, height: b))
            case 3: .seeked
            case 4: .ended
            case 5: .failed(text)
            case 6: .interrupted
            case 7: .text(text)
            default: nil
            }
        if let event { player.onEvent?(event) }
    }

    private static func track(_ line: Substring) -> Track {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        func field(_ index: Int) -> String? { index < fields.count && !fields[index].isEmpty ? fields[index] : nil }
        return Track(
            kind: field(0) ?? "", isSelected: field(1) == "1", codec: field(2), language: field(3),
            channelCount: field(4).flatMap { Int($0) }, sampleRate: field(5).flatMap { Int($0) })
    }
}

/// The picture of an `AndroidMediaPlayer`, stretched to the size it is given.
public struct AndroidMediaView: View {
    let player: AndroidMediaPlayer

    public init(player: AndroidMediaPlayer) { self.player = player }

    public var body: some View { AndroidNativeView(view: player.view) }
}

@_cdecl("swiftui_media_size")
public func swiftui_media_size(source: Int64) -> Int64 { MediaSources[source]?.size ?? -1 }

@_cdecl("swiftui_media_read")
public func swiftui_media_read(source: Int64, position: Int64, buffer: UnsafeMutableRawPointer?, count: Int32) -> Int32 {
    guard let buffer, let source = MediaSources[source], let data = try? source.read(at: position, length: Int(count)) else { return -1 }
    let length = min(data.count, Int(count))
    data.withUnsafeBytes { if let start = $0.baseAddress { buffer.copyMemory(from: start, byteCount: length) } }
    return Int32(length)
}

@_cdecl("swiftui_media_event")
public func swiftui_media_event(id: Int32, kind: Int32, a: Double, b: Double, text: UnsafePointer<CChar>?) {
    let text = text.map { String(cString: $0) } ?? ""
    MainActor.assumeIsolated { AndroidMediaPlayer.handle(id: id, kind: kind, a: a, b: b, text: text) }
}
#endif
