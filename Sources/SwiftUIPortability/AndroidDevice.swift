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

    private static func property(_ name: String) -> String? {
        // PROP_VALUE_MAX (<sys/system_properties.h>), a macro the Android module leaves out
        var buffer = [CChar](repeating: 0, count: 92)
        guard __system_property_get(name, &buffer) > 0 else { return nil }
        return String(cString: buffer)
    }
}
#endif
