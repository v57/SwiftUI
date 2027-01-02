# What's Supported

What works today, on which backend, and what doesn't. The API follows Apple's names and signatures, so the question
is rarely "does it compile" and more often "does it do the same thing everywhere".

<!-- platforms: macos ios linux windows android -->

## The backends

| Platform | Backend | State |
|---|---|---|
| macOS 14+ | AppKit | The most complete one. All test suites run here, including the parity tests against Apple's SwiftUI. |
| Linux | GTK 3 | v57's apps build and run on it (tested on Ubuntu 24.04 and 26.04, arm64). Window chrome is a `GtkHeaderBar` with the toolbar; the app's commands form a menu bar. |
| Windows | WinUI 3 | v57's apps build and run on it (Windows 11, arm64 and x64), through a C# host that loads the app's DLL. |
| Android | Android views | v57's apps build and run on it (arm64, Android 9 and later), through a Kotlin host that loads the app's library. Tested on one tablet, with phone layouts in a phone-size window. |
| iOS, iPadOS 17+ | UIKit | v57's eleven iPhone and iPad apps build from their own Xcode projects and run on it, checked in the Simulator next to the same app on Apple's SwiftUI (iOS 27). Lists, bars, sheets, menus and controls look and move as Apple's; what is missing is in [BACKENDS.md](BACKENDS.md#uikit-iphone-and-ipad--swiftuiuikit). |

## The same behaviour as Apple's

Behaviour isn't checked against expectations but against Apple's SwiftUI itself: a set of scenarios is compiled
against both frameworks, Apple's update counts are recorded on macOS, and the tests require the same number of body
evaluations here (fewer would be a missed update, more wasted work) and no more layout work. All 12 scenarios match.
A large reference app (`Sources/ReferenceApp`) and an API corpus (`Tools/corpus`) compile unchanged against both.

## What works

These run on every backend, since SwiftUI lays out and draws them itself:

- **Structure and state**: `View` and `ViewBuilder`, `ForEach`, `Group`, `AnyView`, `@State`, `@Binding`,
  `@Environment`, `@Observable` and `@Bindable`, `ObservableObject` (`@ObservedObject`, `@StateObject`,
  `@EnvironmentObject`), `@FocusState`, `@GestureState`, `@Namespace`, `@AppStorage`, `@SceneStorage`, preferences,
  anchors, `onGeometryChange` and coordinate spaces.
- **Layout**: the `Layout` protocol, stacks, lazy stacks and grids (viewport-driven, with SwiftUI's row counts),
  `Grid`, `ViewThatFits`, `GeometryReader`, `ScrollView` and `ScrollViewReader`, every frame, padding, offset,
  alignment and priority modifier, overlays and backgrounds, `safeAreaInset`.
- **Controls**: `Text` (styled, dates, formats), `Image`, `Label`, `Button` and its styles, `Toggle`, `TextField`,
  `SecureField`, `TextEditor`, `Slider`, `Stepper`, `Picker` (menu, segmented, radio, inline), `DatePicker`,
  `ColorPicker`, `ProgressView`, `Gauge`, `Link`, `Menu`, `LabeledContent`, `ContentUnavailableView`, `GroupBox`,
  `DisclosureGroup`, `OutlineGroup`, `ControlGroup`, `Canvas`, `TimelineView`, `Table`.
- **Containers and navigation**: `List` (lazy, with selection), `Form` and `Section`, `TabView`, `NavigationStack`
  (with a path and `navigationDestination`), `NavigationSplitView`, toolbars, `searchable`.
- **Presentation**: sheets, alerts, confirmation dialogs, popovers, menus, context menus and `dismiss`.
- **Animation**: `withAnimation`, `.animation(_:value:)`, transactions, springs and curves, `Animatable` views and
  shapes, transitions, `matchedGeometryEffect`, `phaseAnimator`.
- **Gestures**: tap, long press, drag, their combinations, hover.
- **Styling**: colors, gradients, shapes and strokes, opacity, clipping, shadows, scale and rotation.
- **Scenes**: `WindowGroup` and `Window`; the app's `commands` become the menu bar on the desktop backends.
- **SF Symbols**: `Image(systemName:)` draws the matching Material Symbols icon on Linux, Windows and Android (the
  font ships with the app; without it a placeholder shows).

## What differs by backend

| | macOS | Linux | Windows | Android |
|---|---|---|---|---|
| `MenuBarExtra` | yes | no | no | no |
| A `Settings` scene's window | the app menu | **Edit ▸ Preferences…** (Ctrl+,) | not in a menu | no |
| `ShareLink` | the share sheet | copies to the clipboard | copies to the clipboard | the share sheet |
| Symbol effects (`symbolEffect`) | yes | no effect | no effect | no effect |
| Dropping files from other apps (`onDrop`, `dropDestination`) | yes | no | no | yes |
| `textEditorLineNumbers` (an addition) | ignored | yes | ignored | ignored |
| A native view inside SwiftUI | `NSViewRepresentable` | `GtkWidgetRepresentable` | no | no |
| Raw input for a view (an addition) | no | `onGtkInput` | `onWinUIInput` | on an `AndroidSurfaceView` |
| Script mode (drive the app from a file) | no | yes | a subset | no |
| Element channel for test tools (`SWIFTUI_INSPECT=1`) | no | yes | yes | no |

## What isn't there

- **By design:** shaders and compositing filters. `blur(radius:)` and `compositingGroup()` compile and draw the view
  unchanged, and materials are translucent fills. Apple-only views such as Maps and Photos aren't part of it.
- **Not yet:** pinned section headers in lazy stacks (`pinnedViews` is accepted and ignored).
- **Foundation's locale off Apple platforms** is always `en_001`. SwiftUI formats with the app's language
  (`AppLanguage`), but code that calls Foundation directly gets `en_001`; read `\.locale` from the environment.
- **AppKit and UIKit** don't exist off Apple platforms. See [Porting a Mac App](Porting-a-Mac-App.md#3-keep-apple-only-code-apart)
  for what replaces the common uses.

Apple frameworks beyond SwiftUI are covered by the stand-ins in this package ([CryptoKit](CryptoKit.md),
[Network](Network.md), [SwiftData](SwiftData.md), [os](os.md), [SQLite3](SQLite3.md),
[SwiftUIPortability](SwiftUIPortability.md), [SwiftUICharts](SwiftUICharts.md)), each with its own page and its own
limits.
