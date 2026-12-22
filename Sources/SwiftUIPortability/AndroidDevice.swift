// What Foundation can't tell about an Android device: ProcessInfo's hostName is "localhost" there.
#if os(Android)
// Foundation brings Glibc along on Linux but not Bionic on Android: every module that gets SwiftUIPortability can call
// open, close, errno… as on the other platforms.
@_exported import Android
import Foundation

public enum AndroidDevice {
    /// The name the user gave the device in Settings, which the host activity passes on; else its model.
    public static var name: String {
        if let name = ProcessInfo.processInfo.environment["SWIFTUI_DEVICE_NAME"], !name.isEmpty { return name }
        return model
    }

    /// Whether the device is a tablet (its short side at least 600 dp), as the host activity found it.
    public static var isTablet: Bool { ProcessInfo.processInfo.environment["SWIFTUI_DEVICE_KIND"] == "tablet" }

    /// The device's model as its maker names it ("Pixel 9").
    public static var model: String { property("ro.product.model") ?? "Android" }

    /// The Android version ("15").
    public static var systemVersion: String { property("ro.build.version.release") ?? "" }

    /// Keeps the screen on, and so the device awake, while the app shows. False without the host activity.
    @discardableResult public static func keepScreenOn(_ on: Bool) -> Bool {
        // In the app's own library (CSwiftUIAndroid), which this module doesn't depend on
        // (nil: RTLD_DEFAULT).
        guard let symbol = dlsym(nil, "v57_android_keep_screen_on") else { return false }
        typealias Call = @convention(c) (Int32) -> Int32
        return unsafeBitCast(symbol, to: Call.self)(on ? 1 : 0) != 0
    }

    /// Browses the local network for DNS-SD services of `type` ("_http._tcp"): `onChange` gets the whole list each time it
    /// changes, on a thread of its own. The number stops it (`stopBrowsing`); nil without the host activity.
    public static func browseServices(type: String, onChange: @escaping @Sendable ([AndroidService]) -> Void) -> Int32? {
        guard let symbol = dlsym(nil, "v57_android_browse_start") else { return nil }
        typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void
        typealias Call = @convention(c) (UnsafePointer<CChar>, Callback, UnsafeMutableRawPointer) -> Int32
        // Kept for the process's life: an answer may still be on its way when browsing stops.
        let context = Unmanaged.passRetained(ServiceHandler(onChange)).toOpaque()
        let id = unsafeBitCast(symbol, to: Call.self)(type, { context, text in
            guard let context, let text else { return }
            Unmanaged<ServiceHandler>.fromOpaque(context).takeUnretainedValue().onChange(AndroidService.list(String(cString: text)))
        }, context)
        return id < 0 ? nil : id
    }

    public static func stopBrowsing(_ id: Int32) {
        guard let symbol = dlsym(nil, "v57_android_browse_stop") else { return }
        typealias Call = @convention(c) (Int32) -> Void
        unsafeBitCast(symbol, to: Call.self)(id)
    }

    private final class ServiceHandler: Sendable {
        let onChange: @Sendable ([AndroidService]) -> Void
        init(_ onChange: @escaping @Sendable ([AndroidService]) -> Void) { self.onChange = onChange }
    }

    private static func property(_ name: String) -> String? {
        // PROP_VALUE_MAX (<sys/system_properties.h>), a macro the Android module leaves out
        var buffer = [CChar](repeating: 0, count: 92)
        guard __system_property_get(name, &buffer) > 0 else { return nil }
        return String(cString: buffer)
    }
}

/// A service `AndroidDevice.browseServices` found, resolved.
public struct AndroidService: Sendable {
    public var name: String
    public var port: UInt16
    /// Numeric, as the system gives them.
    public var addresses: [String]
    public var txt: [String: String]

    /// ServiceDiscovery.kt's records.
    static func list(_ text: String) -> [AndroidService] {
        text.split(separator: "\u{1E}").compactMap { record in
            let fields = record.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3, let port = UInt16(fields[1]) else { return nil }
            var txt: [String: String] = [:]
            for i in stride(from: 3, to: fields.count - 1, by: 2) { txt[fields[i]] = fields[i + 1] }
            return AndroidService(name: fields[0], port: port, addresses: fields[2].split(separator: ",").map(String.init), txt: txt)
        }
    }
}
#endif
