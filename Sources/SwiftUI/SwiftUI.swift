// Umbrella module: `import SwiftUI` gives the SwiftUI API plus the backend for the current
// platform. App code should only ever import this module.
@_exported import Foundation
@_exported import _SwiftUICore
@_exported import Observation
#if canImport(CoreTransferable)
@_exported import CoreTransferable
#endif
#if canImport(UniformTypeIdentifiers)
@_exported import UniformTypeIdentifiers
#endif
#if canImport(FoundationNetworking)
// URLSession and friends: part of Foundation on Apple platforms, their own module elsewhere.
@_exported import FoundationNetworking
#endif

#if canImport(AppKit)
// Like `import SwiftUI` on macOS, `import SwiftUI` also gives access to AppKit.
@_exported import AppKit
@_exported import SwiftUIAppKit
#endif
#if os(iOS)
@_exported import UIKit
@_exported import SwiftUIUIKit
#endif
#if os(Android)
@_exported import SwiftUIAndroid
#endif
#if os(Linux)
@_exported import SwiftUIGtk
#endif
#if os(Windows)
@_exported import SwiftUIWinUI
#endif
#if canImport(SwiftData)
@_exported import SwiftUISwiftData
#endif

extension App {
    @MainActor
    public static func main() {
        #if os(Windows) || os(Linux) || os(Android)
        // Before the app can format anything: the app's language, and ICU reads its data folder once (a language pack).
        AppLanguage.launch()
        #endif
        #if os(Android)
        AndroidAppRunner.prepareProcess()
        // The activity owns the main loop: register the scenes and return to the host.
        AndroidAppRunner.register(AppRuntime.prepare(Self.self))
        #elseif os(Windows)
        // The C# host owns the message loop: register the scenes and return to the host.
        WinUIAppRunner.register(AppRuntime.prepare(Self.self))
        #else
        #if canImport(AppKit)
        AppKitAppRunner.install()
        #elseif os(iOS)
        UIKitAppRunner.install()
        #elseif os(Linux)
        GtkAppRunner.install()
        #endif
        AppRuntime.run(Self.self)
        #endif
    }
}
