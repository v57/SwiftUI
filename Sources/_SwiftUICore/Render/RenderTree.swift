import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Platform-independent description of what a platform node shows. Backends switch over it.
///
/// Its layout is fixed: payloads holding Foundation's resilient types (`URL` in text, `Date` in date
/// pickers) are boxed (`indirect`). Otherwise the size of every type storing a `RenderContent` is known
/// only at run time, and the field offsets of classes like `RenderNode` and `NodeAnimation` come from
/// globals the runtime fills in when the class is first used; in the AppKit catalog the first
/// `NodeAnimation` was stored through one of them still zero, which overwrote its class pointer, and
/// releasing it crashed in `Renderer.tick`.
/// The big payloads are boxed: every node of the tree holds two contents, and most hold nothing.
public enum RenderContent: Equatable {
    case empty
    indirect case text(ResolvedText)
    case color(Color.Resolved)
    indirect case shape(ResolvedShape)
    indirect case image(ResolvedImage)
    /// Container: children are the label.
    indirect case button(ResolvedButton)
    case toggle(ResolvedToggle)
    indirect case textField(ResolvedTextField)
    indirect case slider(ResolvedSlider)
    /// Container: children are the scrollable content.
    indirect case scrollView(ResolvedScrollView)
    /// Container applying a display effect to its children.
    indirect case effect(DisplayEffect)
    indirect case datePicker(ResolvedDatePicker)
    case colorWell(Color.Resolved)
    /// Canvas drawing commands, in the node's local coordinates.
    case drawing([DrawCommand])
    /// An embedded native view (representables).
    case platformView(PlatformViewToken)
    #if os(iOS)
    case stepper(ResolvedStepper)
    case tabBar(ResolvedTabBar)
    /// Its size and color (nil: gray)
    case activityIndicator(CGFloat, Color.Resolved?)
    #endif
}

public struct ResolvedDatePicker: Equatable, Sendable {
    public var date: Date
    public var components: DatePickerComponents
    public var isEnabled: Bool
    public var style: DatePickerStyleKind = .automatic
    public var range: ClosedRange<Date>?
}

/// Date picker presentations (`datePickerStyle`).
public enum DatePickerStyleKind: Hashable, Sendable {
    case automatic, compact, field, stepperField, graphical
    #if os(iOS)
    case wheel
    #endif
}

public struct ResolvedShape: Equatable, Sendable {
    public var path: Path
    public var fill: Color.Resolved?
    public var stroke: Color.Resolved?
    public var lineWidth: CGFloat
    /// Gradient paint replacing `fill` / `stroke` color when set.
    public var gradient: ResolvedGradient?
    public var strokeStyle: StrokeStyle?
    public var shadow: ResolvedShadow?
    /// Size the path was built for; backends scale it to the node's current (possibly animating)
    /// frame. Zero means "draw as is".
    public var pathSize: CGSize = .zero
    #if os(iOS)
    /// The shape is filled with a blur of what is behind it, or with glass.
    public var backdrop: ResolvedBackdrop?
    #endif
}

#if os(iOS)
public struct ResolvedBackdrop: Equatable, Sendable {
    public enum Kind: Hashable, Sendable { case ultraThin, thin, regular, thick, bar, glass, clearGlass }
    public var kind: Kind
    public var isDark: Bool
    public var tint: Color.Resolved?
    public var isInteractive = false
    /// Nil: the shape isn't a rounded rectangle.
    public var corners: RectangleCornerRadii?

    public init(kind: Kind, isDark: Bool, tint: Color.Resolved? = nil, isInteractive: Bool = false, corners: RectangleCornerRadii? = nil) {
        (self.kind, self.isDark, self.tint, self.isInteractive, self.corners) = (kind, isDark, tint, isInteractive, corners)
    }
}
#endif

public struct ResolvedButton: Equatable, Sendable {
    public var style: ButtonStyleKind
    public var isEnabled: Bool
    public var tint: Color.Resolved?
    /// The action repeats while the button is held (`buttonRepeatBehavior(.enabled)`).
    public var repeats = false
    public var borderShape = ButtonBorderShape.automatic
    /// A `.button`-style toggle that is on: drawn with the selected (darker) bezel.
    public var isOn = false
    #if os(iOS)
    /// Touches anywhere on its list row press it.
    public var fillsRow = false
    /// The bezel is glass (`buttonStyle(.glass)`).
    public var isGlass = false
    #endif
}

public struct ResolvedToggle: Equatable, Sendable {
    public var isOn: Bool
    public var style: ToggleStyleKind
    public var isEnabled: Bool
    /// A checkbox showing the mixed state (`Toggle(sources:isOn:)`).
    public var isMixed = false
    public var controlSize: ControlSize = .regular
    /// A switch's color while on (`tint(_:)`, iOS); nil for the system's.
    public var tint: Color.Resolved?
}

public struct ResolvedTextField: Equatable, Sendable {
    public var text: String
    public var placeholder: String
    /// The prompt's own colour (`prompt: Text("…").foregroundStyle(…)`); nil: the platform's.
    public var placeholderColor: Color.Resolved?
    public var isEnabled: Bool
    public var font: Font.Resolved
    public var isSecure = false
    public var isMultiline = false
    public var style: TextFieldStyleKind = .automatic
    /// Requested focus state from `@FocusState` (backends make the field first responder).
    public var wantsFocus = false
    public var color: Color.Resolved = Color.Resolved(red: 0, green: 0, blue: 0)
    /// Vertical-axis text field: a bezeled field whose text wraps.
    public var wraps = false
    /// Text editors: the find bar is available (`findDisabled`) / shown (`findNavigator`).
    public var isFindEnabled = true
    public var showsFindNavigator = false
    /// `autocorrectionDisabled`.
    public var isAutocorrectionDisabled = false
    /// `textContentType` (an autofill content type identifier).
    public var contentType: String?
    /// `writingToolsBehavior` (text editors).
    public var writingTools = WritingToolsBehavior.automatic
    /// Text editors offer the rich-text formatting bar (`textInputFormattingControlVisibility`).
    public var showsFormattingControls = false
    /// Text alignment (`multilineTextAlignment`).
    public var alignment: TextAlignment = .leading
    /// Soft keyboard (`keyboardType`; UIKeyboardType raw value, 0 = default).
    public var keyboardType = 0
    /// `textInputAutocapitalization`: nil default, 0 never, 1 words, 2 sentences, 3 characters.
    public var autocapitalization: Int?
    /// `submitLabel` (UIReturnKeyType raw value, 0 = default). Only UIKit's backend shows it.
    public var returnKey = 0
    /// A `TextEditor(text:selection:)`: the backend reports selection changes (`setSelection`).
    public var tracksSelection = false
    /// The selection the binding holds, in UTF-16 offsets (nil: none set).
    public var selection: Range<Int>?
    /// Text editors: a gutter numbers the lines (`textEditorLineNumbers`).
    public var showsLineNumbers = false
    /// Text editors: `lineSpacing`
    public var lineSpacing: CGFloat = 0
    /// `TextEditor(text: Binding<AttributedString>)`: the text's foreground colors, by Unicode scalar offsets.
    public var foregroundRuns: [ForegroundRun] = []
    /// `textEditorHighlighting`: weights, slants, sizes and grounds besides the colors, by UTF-16 offsets.
    public var styleRuns: [StyleRun] = []

    public struct StyleRun: Equatable, Sendable {
        /// UTF-16 offsets
        public var range: Range<Int>
        public var background: Color.Resolved?
        public var isBold: Bool, isItalic: Bool, isStruckThrough: Bool, isMonospaced: Bool
        public var scale: CGFloat
        /// A live preview, with the run's color
        public var preview: TextEditorPreview?
        public var color: Color.Resolved?
        public var shows: TextEditorRun.Phase
        /// Where the caret turns the preview into the source
        public var block: Range<Int>?
    }

    /// A range of the text drawn in one color.
    public struct ForegroundRun: Equatable, Sendable {
        public var range: Range<Int>
        public var color: Color.Resolved
        public init(range: Range<Int>, color: Color.Resolved) {
            self.range = range
            self.color = color
        }
    }
}

public struct ResolvedSlider: Equatable, Sendable {
    public var controlSize: ControlSize = .regular
    /// `sliderThumbVisibility(.hidden)`: the track only.
    public var showsThumb = true
    public var value: Double
    public var range: ClosedRange<Double>
    public var isEnabled: Bool
}

public struct ResolvedScrollView: Equatable, Sendable {
    public var axes: Axis.Set
    public var contentSize: CGSize
    public var contentOrigin: CGPoint
    public var showsIndicators: Bool
    /// Programmatic scroll request (ScrollViewReader); applied when `scrollRequestID` changes.
    public var requestedOffset: CGPoint? = nil
    public var scrollRequestID: Int = 0
    public var isScrollEnabled = true
    public var verticalIndicator = ScrollIndicatorVisibility.automatic
    public var horizontalIndicator = ScrollIndicatorVisibility.automatic
    public var verticalBounce = ScrollBounceBehavior.automatic
    public var horizontalBounce = ScrollBounceBehavior.automatic
    public var clipsContent = true
    /// Where the content starts (`defaultScrollAnchor`), applied once the content has a size.
    public var initialAnchor: UnitPoint?
    /// Incremented to flash the scroll indicators.
    public var flashCount = 0
    /// Whether it rests only where `scrollTargetBehavior` says (`RenderActions.scrollSnapTarget`)
    public var snaps = false
    /// Whether dragging the content puts the on-screen keyboard away (`scrollDismissesKeyboard`)
    public var dismissesKeyboard = false
    public var edgeEffects = ScrollEdgeEffects()
}

public enum DisplayEffect: Equatable, Sendable {
    case opacity(Double)
    case clip(Path)
    case tapTarget
    /// Scale and rotation about `anchor` (unit point of the view), then the offset.
    case transform(offset: CGSize, scale: CGSize, rotationDegrees: Double, anchor: UnitPoint)
    /// A projective transform in the view's coordinates (`GeometryEffect`, 3D rotation).
    case projection(ProjectionTransform)
    case shadow(ResolvedShadow)
    /// The container is masked by its last child, a `.maskSource` node (`.mask { ... }`).
    case mask
    /// The mask content: drawn only as the alpha mask of its `.mask` parent.
    case maskSource
    /// A plain container (e.g. an accessibility element grouping its children).
    case group
    /// A view that can take keyboard focus (`focusable`).
    case focusable(wantsFocus: Bool, showsFocusRing: Bool)
    /// Mouse pointer over the view (`pointerStyle`, `pointerVisibility`).
    case pointer(PointerStyle?, hidden: Bool)
    /// A color filter on the view's rendering (`grayscale`, `saturation`, `colorInvert`, ...).
    case colorFilter(ColorFilter)
    /// How the view composites with what is behind it.
    case blendMode(BlendMode)
    /// A Gaussian blur of the view's rendering (`blur`); an opaque one keeps the view's edges.
    case blur(radius: CGFloat, isOpaque: Bool)
    /// The hit-testing area of the content (`contentShape`), in the view's coordinates.
    case contentShape(Path)
    #if os(iOS)
    /// The content shows in the platform's popover, pointing at the anchor.
    case popover(ResolvedPopover)
    /// The view has a menu (`RenderActions.menu`).
    case menu(opensOnTap: Bool, isEnabled: Bool)
    #endif
    #if os(iOS)
    /// A bar at an edge that content scrolls under (`safeAreaBar`): the content fades there.
    case scrollEdgeBar(Edge)
    /// A list row: touches anywhere on it reach the button that fills it.
    case listRow(ListRowShape)
    #endif
}

public struct ResolvedShadow: Equatable, Sendable {
    public var color: Color.Resolved
    public var radius: CGFloat
    public var offset: CGSize

    static func interpolate(_ a: ResolvedShadow, _ b: ResolvedShadow, _ t: Double) -> ResolvedShadow {
        ResolvedShadow(color: .interpolate(a.color, b.color, t), radius: lerp(a.radius, b.radius, t),
                       offset: CGSize(width: lerp(a.offset.width, b.offset.width, t), height: lerp(a.offset.height, b.offset.height, t)))
    }
}

/// Event handlers attached to a platform node. Handlers read the latest view value when they fire.
#if os(iOS)
public struct ResolvedPopover: Equatable, Sendable {
    /// In the host's root
    public var anchor: CGRect
    public var edge: Edge
    public var background: Color.Resolved?
    public var item: PopoverItem
    public var isDismissDisabled = false
}
#endif

public struct RenderActions {
    public var primary: (@MainActor () -> Void)?
    /// Opens a link clicked in text (Markdown links), through the environment's `openURL`.
    public var openURL: (@MainActor (URL) -> Void)?
    public var setBool: (@MainActor (Bool) -> Void)?
    public var setText: (@MainActor (String) -> Void)?
    /// The text the binding holds now, newer than the content's while an update runs.
    public var currentText: (@MainActor () -> String?)?
    /// The text view's selection changed (UTF-16 offsets).
    public var setSelection: (@MainActor (Range<Int>) -> Void)?
    public var setDouble: (@MainActor (Double) -> Void)?
    /// A continuous control's interaction began (true) or ended (false).
    public var editingChanged: (@MainActor (Bool) -> Void)?
    public var setDate: (@MainActor (Date) -> Void)?
    public var setColor: (@MainActor (Color.Resolved) -> Void)?
    /// Press state for tap targets (custom ButtonStyles).
    public var pressed: (@MainActor (Bool) -> Void)?
    /// Return key in text fields.
    public var submit: (@MainActor () -> Void)?
    public var focusChanged: (@MainActor (Bool) -> Void)?
    public var hover: (@MainActor (Bool) -> Void)?
    /// The pointer location while it is over the view (local coordinates), nil when it leaves.
    public var hoverLocation: (@MainActor (CGPoint?) -> Void)?
    /// Raw pointer events in the node's local coordinates (gestures).
    public var pointer: (@MainActor (PointerEvent) -> Void)?
    /// Whether a tap alone does something in `pointer` (a drag or a pinch doesn't): what a screen reader can do too.
    public var pointerTakesTap = false
    /// Whether `pointer` follows a moving finger (a drag, a pinch): a touch on a button or a tap target inside the view
    /// goes over to it once it moves (UIKit).
    public var pointerTakesDrag = false
    /// How far the finger that is down, or one that comes down now, has to go for `pointer` to follow it; nil when a
    /// scroll view around the view may take it.
    public var dragDistance: (@MainActor () -> CGFloat?)?
    /// The button's `.keyboardShortcut` now; nil without one or while the button is disabled.
    public var keyboardShortcut: (@MainActor () -> KeyboardShortcut?)?
    /// Right click / long press (context menus).
    /// At the click or the long press in the view, where the backend knows it.
    public var secondaryClick: (@MainActor (CGPoint?) -> Void)?
    /// Scroll views report their content offset.
    public var scrolled: (@MainActor (CGPoint) -> Void)?
    /// Responder-chain actions handled by the view (selector name → handler; false = not handled).
    public var commands: [String: @MainActor () -> Bool] = [:]
    /// Scroll views: the user's scroll phase changed (backends report tracking/interacting/idle).
    public var scrollPhase: (@MainActor (ScrollPhase) -> Void)?
    /// Scroll views: where a user scroll that ended at the given offset should settle (paging,
    /// view-aligned targets); nil keeps the offset.
    public var scrollSnapTarget: (@MainActor (CGPoint) -> CGPoint?)?
    /// Drop destination: accepted type identifiers (UTType identifiers on Apple platforms).
    public var dropTypes: [String] = []
    /// Drag enters (`true`) / leaves (`false`) the node.
    public var dropTargeted: (@MainActor (Bool) -> Void)?
    /// Drag moved over the node (local coordinates).
    public var dropUpdated: (@MainActor (CGPoint) -> Void)?
    /// Items dropped (platform item providers, e.g. `NSItemProvider`) at a local location.
    /// Returns whether the drop was accepted.
    public var drop: (@MainActor (_ providers: [AnyObject], _ location: CGPoint) -> Bool)?
    /// Drag source: makes the item provider (`NSItemProvider` on Apple platforms) for a drag.
    public var dragItem: (@MainActor () -> AnyObject?)?
    /// Tooltip (`.help`).
    public var toolTip: String?
    /// Key presses (`onKeyPress`, `onExitCommand`, ...).
    public var keyPress: (@MainActor (KeyPress) -> KeyPress.Result)?
    /// Edit > Paste (`onPasteCommand`): accepted type identifiers and the handler.
    public var pasteTypes: [String] = []
    public var paste: (@MainActor ([AnyObject]) -> Void)?
    /// The backend's raw input over the view (`_onPlatformInput`; GTK: `GtkInputEvent`): every button, the wheel, and
    /// keys while it has focus. Returns whether the view took it.
    public var platformInput: (@MainActor (Any) -> Bool)?
    /// Called once with the node's platform view when the backend has made it (UIKit: a gesture recognizer is added).
    public var attached: (@MainActor (AnyObject) -> Void)?
    #if os(iOS)
    /// A scroll view in a sheet's card, at its top, moves the card instead
    public var sheetDrag: (@MainActor (SheetDrag) -> SheetDrag.Answer)?
    /// A finger held on a list's row and moved: its way up or down
    public var heldDrag: (@MainActor (HeldDrag) -> Void)?
    /// The view's menu (`DisplayEffect.menu`)
    public var menu: (@MainActor () -> NativeMenu?)?
    /// A finger moving sideways (swipe actions).
    public var horizontalPan: (@MainActor (HorizontalPan) -> Void)?
    #endif
    public init() {}
}

public struct PointerEvent: Sendable {
    public enum Phase: Sendable { case began, moved, ended, cancelled }
    public var phase: Phase
    public var location: CGPoint
    public var timestamp: Double
    /// Two fingers on the view: how far they have spread and turned since the second came down. Nil with one finger,
    /// and always with a mouse.
    public var pinch: Pinch?

    public struct Pinch: Hashable, Sendable {
        public var magnification: CGFloat
        public var degrees: Double
        /// Between the two fingers when the second came down.
        public var startLocation: CGPoint
        public init(magnification: CGFloat, degrees: Double, startLocation: CGPoint) {
            self.magnification = magnification
            self.degrees = degrees
            self.startLocation = startLocation
        }
    }

    public init(phase: Phase, location: CGPoint, timestamp: Double, pinch: Pinch? = nil) {
        self.phase = phase
        self.location = location
        self.timestamp = timestamp
        self.pinch = pinch
    }
}

// RenderNode and Renderer live in Renderer.swift.

/// Measurement services a backend provides to layout.
@MainActor
public protocol PlatformServices: AnyObject {
    func measureText(_ text: ResolvedText, proposal: ProposedViewSize) -> CGSize
    /// Distance from the top of the text to its first baseline.
    func firstBaseline(of text: ResolvedText) -> CGFloat
    func imageSize(_ image: ResolvedImage) -> CGSize
    /// The height of a font's capital letters.
    func capHeight(_ font: Font.Resolved) -> CGFloat
    /// Where a symbol sits on a line of text: its baseline and the middle of the capitals beside it, from its top (nil: the
    /// backend's symbols have no baseline, and stand by their middle).
    func symbolLine(_ image: ResolvedImage) -> (baseline: CGFloat, center: CGFloat)?
    func controlMetrics(_ control: ControlKind) -> ControlMetrics
    /// Font-dependent vertical spacing of text (nil: plain default spacing).
    func textSpacing(_ font: Font.Resolved) -> TextSpacing?
    /// Exact (not pixel-rounded) width of a single line of text, e.g. a text field's prompt.
    func unroundedTextWidth(_ text: ResolvedText) -> CGFloat
    /// The text broken into lines at a width, for text renderers. Backends that don't say give one line.
    func textLines(_ text: ResolvedText, width: CGFloat) -> [TextLine]
}

extension PlatformServices {
    public func capHeight(_ font: Font.Resolved) -> CGFloat { font.size * 0.7 }
    public func symbolLine(_ image: ResolvedImage) -> (baseline: CGFloat, center: CGFloat)? { nil }
    public func textSpacing(_ font: Font.Resolved) -> TextSpacing? { nil }
    public func textLines(_ text: ResolvedText, width: CGFloat) -> [TextLine] {
        let size = measureText(text, proposal: ProposedViewSize(width: width, height: nil))
        return [TextLine(range: 0..<text.string.utf16.count, frame: CGRect(origin: .zero, size: size), baseline: firstBaseline(of: text))]
    }
    public func unroundedTextWidth(_ text: ResolvedText) -> CGFloat { measureText(text, proposal: .unspecified).width }
}

public enum ControlKind: Hashable, Sendable {
    case button(ButtonStyleKind)
    case checkbox
    case `switch`
    /// Text fields: `contentInsets` surround one text line (or a `fixedHeight`).
    case textField(TextFieldStyleKind)
    case slider
    /// A field-style date picker showing the date and/or the time.
    case datePicker(date: Bool, time: Bool, style: DatePickerStyleKind)
}

/// The control design SwiftUI uses: apps targeting macOS 26 or later get the taller, rounder
/// controls; earlier deployment targets keep the classic ones (as Apple's SwiftUI decides).
public enum ControlDesign: Hashable, Sendable { case classic, modern }

public struct ControlMetrics: Hashable, Sendable {
    /// The design these metrics are for (control sizes scale differently).
    public var design: ControlDesign = .classic
    /// Insets around a container control's label.
    public var contentInsets: EdgeInsets
    /// Fixed or minimum size of the control chrome.
    public var minSize: CGSize
    /// A button is its label with the insets around it, however small the label (iOS); `minSize` is a usual one's.
    public var fitsLabel = false
    /// Ideal width for controls without intrinsic width (text fields, sliders).
    public var idealWidth: CGFloat
    /// Height independent of the content's font (e.g. rounded-border text fields).
    public var fixedHeight: CGFloat?
    /// The backend's own control-size table (height, horizontal inset); nil uses SwiftUI's
    /// macOS sizes for the design.
    public var sizeTable: [ControlSize: SizeVariant]?
    /// Switches: the size of the compact (mini) switch grouped forms use; nil uses SwiftUI's
    /// macOS size (26 × 16). Backends whose native switch can't shrink set their own.
    public var compactSize: CGSize?
    /// Check boxes: the size of a radio group's buttons; nil uses SwiftUI's macOS size (14 × 14).
    public var radioSize: CGSize?

    public struct SizeVariant: Hashable, Sendable {
        public var height: CGFloat
        public var horizontalInset: CGFloat
        /// Above and below the label; nil: the regular size's, scaled with the height.
        public var verticalInset: CGFloat?
        public init(height: CGFloat, horizontalInset: CGFloat, verticalInset: CGFloat? = nil) {
            self.height = height
            self.horizontalInset = horizontalInset
            self.verticalInset = verticalInset
        }
    }

    public init(contentInsets: EdgeInsets = EdgeInsets(), minSize: CGSize = .zero, idealWidth: CGFloat = 0, fixedHeight: CGFloat? = nil) {
        self.contentInsets = contentInsets
        self.minSize = minSize
        self.idealWidth = idealWidth
        self.fixedHeight = fixedHeight
    }
}

/// A rendering backend: creates/updates platform views for render nodes.
@MainActor
public protocol RenderBackend: PlatformServices {
    /// Whether the host's window goes on past the root's space, under bars (`ViewGraph.setSafeArea`).
    var tracksSafeArea: Bool { get }
    /// A native navigation bar for a navigation container (iOS); nil: the window's toolbar shows what it asks for.
    func makeNavigationBar() -> (any NavigationBarHost)?
    /// The view that hosts the root of the tree.
    var rootHandle: AnyObject { get }
    /// Creates a view for a platform node, configured with its current content, frame and actions.
    func makeView(for node: RenderNode) -> AnyObject
    func updateContent(of view: AnyObject, node: RenderNode)
    func setFrame(of view: AnyObject, node: RenderNode)
    /// Replaces the platform children of a container view (z-order: first is bottom-most).
    func setChildren(of view: AnyObject, node: RenderNode, to children: [AnyObject])
    /// Replaces the children in `range` of the list last given to the container with `children`
    /// (`all` is the whole new list). The renderer sends only the range that changed, so building
    /// one view in a container of thousands touches that view; the default sets the whole list.
    func replaceChildren(of view: AnyObject, node: RenderNode, range: Range<Int>, with children: [AnyObject], all: [AnyObject])
    /// Applies `node.presentation` (transition opacity / transform), relative to the view's frame.
    func setPresentation(of view: AnyObject, node: RenderNode)
    /// Opens a URL with the platform's default handler (`Link`, `openURL`).
    func openURL(_ url: URL)
    /// Shows a file in its folder in the system's file manager (`SystemFiles.reveal`).
    func revealFile(_ url: URL)
    /// Shows a native open/save panel; `completion` gets the chosen URLs, or nil when cancelled.
    func presentFileDialog(_ request: FileDialogRequest, completion: @escaping @MainActor ([URL]?) -> Void)
    /// Shows the platform share sheet (`ShareLink`) for URLs, strings or other platform items.
    func share(_ items: [Any])
    /// Writes items (strings, URLs, attributed strings, item providers, images) to the pasteboard.
    func writeToPasteboard(_ items: [Any])
    /// Plays haptic feedback.
    func performHapticFeedback(_ feedback: SensoryFeedback)
    /// The pasteboard's items as item providers.
    func readPasteboard() -> [NSItemProvider]
    /// The pasteboard's text, read now (nil when it holds none).
    func readPasteboardString() -> String?
    /// Decodes image data (PNG, JPEG, ...) into a platform image.
    func decodeImage(_ data: Data, scale: CGFloat) -> PlatformImage?
    /// The same cut to `maxPixelSize` on its long side, without holding up the main thread where the backend can.
    func decodeImage(_ data: Data, maxPixelSize: Int?) async -> PlatformImage?
    /// Called before the renderer applies a batch of changes (a commit or an animation frame); every
    /// call until `didCommit()` belongs to it (AppKit opens one Core Animation transaction for it).
    func willCommit()
    /// Called after the renderer applied a batch of changes (e.g. to refresh view masks).
    func didCommit()
    /// Applies `node.accessibility` to the node's view.
    func updateAccessibility(of view: AnyObject, node: RenderNode)
}

extension RenderBackend {
    public var tracksSafeArea: Bool { false }
    public func makeNavigationBar() -> (any NavigationBarHost)? { nil }
    public func replaceChildren(of view: AnyObject, node: RenderNode, range: Range<Int>, with children: [AnyObject], all: [AnyObject]) {
        setChildren(of: view, node: node, to: all)
    }
    public func setPresentation(of view: AnyObject, node: RenderNode) {}
    public func openURL(_ url: URL) {}
    public func revealFile(_ url: URL) { openURL(url.deletingLastPathComponent()) }
    public func share(_ items: [Any]) {}
    public func writeToPasteboard(_ items: [Any]) {}
    public func performHapticFeedback(_ feedback: SensoryFeedback) {}
    public func decodeImage(_ data: Data, scale: CGFloat) -> PlatformImage? { nil }
    public func decodeImage(_ data: Data, maxPixelSize: Int?) async -> PlatformImage? { decodeImage(data, scale: 1) }
    public func readPasteboard() -> [NSItemProvider] { [] }
    public func readPasteboardString() -> String? { nil }
    public func willCommit() {}
    public func didCommit() {}
    public func updateAccessibility(of view: AnyObject, node: RenderNode) {}
    public func presentFileDialog(_ request: FileDialogRequest, completion: @escaping @MainActor ([URL]?) -> Void) {
        completion(nil)
    }
}

/// Panel customization set by `fileDialog…` modifiers.
public struct FileDialogOptions: Equatable, @unchecked Sendable {
    public var message: String?
    public var confirmationLabel: String?
    public var defaultDirectory: URL?
    public var showsHiddenFiles = false
    public var treatsPackagesAsDirectories = false
    public var showsFileExtensions: Bool?
    public var customizationID: String?
    public var importsUnresolvedAliases = false
    public var filenameLabel: String?
    /// Which URLs can be chosen (`fileDialogURLEnabled`).
    public var isURLEnabled: (@Sendable (URL) -> Bool)?

    public init() {}

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.confirmationLabel == rhs.confirmationLabel && lhs.defaultDirectory == rhs.defaultDirectory
            && lhs.showsHiddenFiles == rhs.showsHiddenFiles && lhs.treatsPackagesAsDirectories == rhs.treatsPackagesAsDirectories
            && lhs.showsFileExtensions == rhs.showsFileExtensions && lhs.customizationID == rhs.customizationID
            && lhs.importsUnresolvedAliases == rhs.importsUnresolvedAliases && lhs.filenameLabel == rhs.filenameLabel
            && (lhs.isURLEnabled == nil) == (rhs.isURLEnabled == nil)
    }
}

/// A native file panel request (`fileImporter` / `fileExporter`).
public struct FileDialogRequest: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case open, save }
    public var kind: Kind
    /// Allowed content type identifiers (empty: anything).
    public var contentTypes: [String]
    public var allowsMultipleSelection = false
    public var canChooseDirectories = false
    public var defaultFilename: String?
    /// Options from `fileDialogMessage`, `fileDialogDefaultDirectory`, ...
    public var options = FileDialogOptions()

    public init(kind: Kind, contentTypes: [String], allowsMultipleSelection: Bool = false, canChooseDirectories: Bool = false, defaultFilename: String? = nil) {
        self.kind = kind
        self.contentTypes = contentTypes
        self.allowsMultipleSelection = allowsMultipleSelection
        self.canChooseDirectories = canChooseDirectories
        self.defaultFilename = defaultFilename
    }
}

struct ControlDesignKey: EnvironmentKey { static let defaultValue = ControlDesign.classic }

extension EnvironmentValues {
    /// Set by the backend from the app's deployment target.
    public var _controlDesign: ControlDesign {
        get { self[ControlDesignKey.self] }
        set { self[ControlDesignKey.self] = newValue }
    }
}
