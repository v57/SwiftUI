# Porting a Mac App

How to take a SwiftUI app that runs on the Mac and build the same code for Linux and Windows. The v57 apps are built
this way; Get's [`App/Package.swift`](https://github.com/v57/Get/blob/main/App/Package.swift) is the model this page
follows.

<!-- platforms: linux windows -->

The idea: the Mac app keeps Apple's SwiftUI and its Xcode project, unchanged. The app's code moves into a SwiftPM
library. On Linux and Windows the same library builds against this package's `SwiftUI` instead, and a small target
holds the `@main` entry point there. Nothing in the app picks a backend: on Linux it's GTK 3, on Windows WinUI 3.

## 1. Move the app's code into a package

Put the app in a package of its own, for example an `App/` folder next to the Xcode project:

```text
MyApp.xcodeproj           builds MyApp.app on macOS (and iOS)
App/
  Package.swift           package "MyAppKit"
  Sources/MyAppKit/       all of the app but its entry point
  Sources/MyApp/MyAppMain.swift
```

`MyAppMain.swift` is only the entry point, so every platform builds the same one:

```swift
import MyAppKit
import SwiftUI

@main struct MyAppMain {
  static func main() { MyApp.main() }   // MyApp: the App struct, public, in MyAppKit
}
```

The Xcode project links the `MyAppKit` library from the local package and compiles `MyAppMain.swift` with the app's
resources (icon, Info.plist, entitlements) into the bundle.

## 2. Add SwiftUI only off Apple platforms

A manifest runs on the build machine, so `#if os(...)` in it names the host. Add this package and the stand-ins the
app imports only inside `#if os(Windows) || os(Linux)`: on a Mac, Xcode then never fetches it, and `import SwiftUI`
finds Apple's.

```swift
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "MyAppKit", platforms: [.macOS(.v14)],
  products: [.library(name: "MyAppKit", targets: ["MyAppKit"])],
  targets: [.target(name: "MyAppKit")]
)

#if os(Windows) || os(Linux)
package.dependencies += [.package(url: "https://github.com/v57/SwiftUI.git", branch: "main")]

// On Apple platforms `import Foundation` brings Combine and URLSession along, and `import SwiftUI` brings Observation:
// import them into every file here too, so the sources need no #if.
#if os(Windows)
let implicit = ["Combine", "FoundationNetworking", "SwiftUIPortability"]
#else
let implicit = ["Combine", "FoundationNetworking", "Observation", "SwiftUIPortability"]
#endif
let settings: [SwiftSetting] = [
  .unsafeFlags(implicit.flatMap { ["-Xfrontend", "-import-module", "-Xfrontend", $0] })
]

for target in package.targets where target.name == "MyAppKit" {
  // SwiftUI, plus the stand-ins for the Apple frameworks the app imports.
  target.dependencies += ["SwiftUI", "SwiftUIPortability", "CryptoKit", "os"].map {
    .product(name: $0, package: "SwiftUI")
  }
  target.swiftSettings = settings
}

// The entry point: an executable on Linux, a DLL the WinUI host loads on Windows.
let entry: [Target.Dependency] = ["MyAppKit", .product(name: "SwiftUI", package: "SwiftUI")]
#if os(Windows)
package.targets.append(.target(name: "MyApp", dependencies: entry, swiftSettings: settings))
package.products.append(.library(name: "MyAppWinUI", type: .dynamic, targets: ["MyApp"]))
#else
package.targets.append(.executableTarget(name: "MyApp", dependencies: entry, swiftSettings: settings))
package.products.append(.executable(name: "MyApp", targets: ["MyApp"]))
#endif
#endif
```

The stand-ins are listed in the [README's table](../README.md#libraries): `CryptoKit`, `Network`, `os`, `SwiftData`,
`SQLite3`, `Charts` and `SwiftUIPortability`. Add the ones the app imports; on Apple platforms the real frameworks
are used. `import SwiftUI` already brings Combine, UniformTypeIdentifiers, CoreTransferable and CoreGraphics
([SwiftUI](SwiftUI.md#modules-that-come-with-import-swiftui)).

## 3. Keep Apple-only code apart

Off Apple platforms there is no AppKit or UIKit, and `import SwiftUI` doesn't bring AppKit with it. Most of what an
app reaches AppKit for has a SwiftUI way that works everywhere here:

| On the Mac | Everywhere |
|---|---|
| `Color(nsColor:)` for an appearance-dependent color | `Color(light:dark:)` |
| An `NSWindow` opened from code | `HostingWindow(title:defaultSize:content:)`, then `show()` |
| Measuring text with AppKit | `TextMeasurer.measure(_:in:)` |
| `NSImage(data:)` for an image from bytes | `Image(_platformData:scale:)` |

These are additions of this package, not Apple API (the full list is in
[SwiftUI](SwiftUI.md#additions)). Code that has no such equivalent goes behind `#if canImport(AppKit)` or
`#if os(macOS)`. On Linux a GTK widget goes into the view hierarchy with `GtkWidgetRepresentable`, as an `NSView` does
with `NSViewRepresentable`.

An Apple framework the stand-ins don't cover (AVFoundation, UserNotifications, Foundation Models…) has to be
replaced by something with a backend per platform; v57's [Platform](https://github.com/v57/Platform) libraries are
built for that.

## 4. Build and run

**Linux** (GTK 3; Ubuntu 24.04 and later). Install the dev packages (`libgtk-3-dev`, plus `libsecret-1-dev`,
`libsqlite3-dev` or `libssl-dev` for the stand-ins that need them), then from `App/`:

```bash
swift build --product MyApp
swift package resolve
.build/checkouts/SwiftUI/Linux/scripts/build-app --package . -c release --run MyApp
```

`build-app` stages a runnable folder in `.build/linux/MyApp/` with the executable, its resource bundles, the Material
Symbols font that draws `Image(systemName:)`, an `Info.plist` and a `.desktop` file (`--install` adds it to your
applications, `--static` links the Swift runtime in). It reads the bundle identifier and version from the Xcode
project, in the package or, for an `App/` folder, next to it; `UserDefaults` then belong to the app's identifier.

**Windows** (WinUI 3; Windows 11, arm64 or x64). `Windows/scripts/setup-toolchain.ps1` installs Swift, the Visual
Studio Build Tools, Git and the .NET SDK. Then from `App\`:

```powershell
swift package resolve
.build\checkouts\SwiftUI\Windows\scripts\build-app.ps1 -PackagePath . -Product MyAppWinUI -Run
```

It builds the DLL and the WinUI host and stages both, with the Swift runtime, in `.build\winui\MyAppWinUI`.
`-Configuration release` cuts the folder for size, `-Icon MyApp.ico` gives it the app's icon, `-Arch x64` or
`-Arch arm64` builds for the other architecture.

The scripts' other options are in [SwiftUI](SwiftUI.md#building-and-running-an-app).

## 5. Check what differs

- **Dates, numbers and languages.** Off Apple platforms Foundation's `Locale.current` is always `en_001`. SwiftUI's
  own formatting uses the app's language, but code that calls Foundation directly (`Date.formatted()`) doesn't: read
  the environment's `\.locale` instead.
- **Menus and windows.** The app's commands become a menu bar in the window (Ctrl shortcuts on Linux). Settings,
  `MenuBarExtra` and other scenes are worth checking one by one: [What's Supported](Supported.md) lists what each
  backend does.
- **Run it under a script.** On Linux `MyApp --script <file>` and on Windows `SwiftUIHost.exe --script <file>` click
  through the app and take screenshots, one command per line, so a port can be checked without a person at the
  screen.
