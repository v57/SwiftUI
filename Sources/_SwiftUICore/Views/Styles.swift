import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Style infrastructure

/// A type-erased style in the environment. Compared structurally, so a style whose parameters
/// change re-renders the views using it.
public struct _AnyStyle<Configuration>: @unchecked Sendable {
    let style: Any
    let make: @MainActor (Configuration) -> AnyView

    init(_ style: Any, make: @escaping @MainActor (Configuration) -> AnyView) {
        self.style = style
        self.make = make
    }
}

extension _AnyStyle: _GraphComparable {
    public static func _isIdentical(_ lhs: _AnyStyle, _ rhs: _AnyStyle) -> Bool { GraphComparison.compareAny(lhs.style, rhs.style) }
}

struct _StyleKey<Configuration>: EnvironmentKey {
    static var defaultValue: _AnyStyle<Configuration>? { nil }
}

extension EnvironmentValues {
    subscript<Configuration>(style configuration: Configuration.Type) -> _AnyStyle<Configuration>? {
        get { self[_StyleKey<Configuration>.self] }
        set { self[_StyleKey<Configuration>.self] = newValue }
    }
}

extension View {
    func _setStyle<Configuration>(_: Configuration.Type, _ style: _AnyStyle<Configuration>) -> some View {
        transformEnvironment(\.self) { $0[style: Configuration.self] = style }
    }
}

/// A style configuration's label or content (an erased view).
public struct _StyleContent: View {
    let content: AnyView
    init(_ content: some View) { self.content = AnyView(content) }
    public var body: some View { content }
}

extension _StyleContent: _MenuLabelConvertible {
    var _menuLabel: (String, String?) { MenuItems.title(of: content) }
}

/// Reads the style for `Configuration` from the environment and renders `configuration` with it
/// (or with `fallback` when no style was set).
struct _StyledView<Configuration>: View {
    let configuration: Configuration
    let fallback: @MainActor (Configuration) -> AnyView
    @Environment(\.self) private var environment

    var body: some View {
        if let style = environment[style: Configuration.self] {
            style.make(configuration)
        } else {
            fallback(configuration)
        }
    }
}

// MARK: - GroupBox

public struct GroupBoxStyleConfiguration {
    public typealias Label = _StyleContent
    public typealias Content = _StyleContent
    public let label: Label
    public let content: Content
}

@MainActor @preconcurrency
public protocol GroupBoxStyle {
    associatedtype Body: View
    typealias Configuration = GroupBoxStyleConfiguration
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
}

/// macOS group box (measured, classic design): an 11pt label 10pt in from the leading edge, 3pt
/// above a rounded box with a hairline border; content 5pt inside the box, leading. The box hugs
/// its content (or its label, if wider) rather than filling the offered width.
public struct DefaultGroupBoxStyle: GroupBoxStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        _TouchGroupBox(configuration: configuration)
        #else
        _GroupBoxLayout {
            configuration.label.font(.system(size: 11))
            RoundedRectangle(cornerRadius: 5).fill(Color.groupBoxFill)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.groupBoxBorder, lineWidth: 0.5))
                .padding(0.5)
            VStack(alignment: .leading) { configuration.content }
        }
        #endif
    }
}

/// Label (absent for unlabeled boxes), box and content of a group box (see
/// `DefaultGroupBoxStyle`).
struct _GroupBoxLayout: Layout {
    private struct Metrics {
        var label: CGSize
        var top: CGFloat
        var content: CGSize
    }

    private func metrics(_ proposal: ProposedViewSize, _ subviews: Subviews) -> Metrics {
        let label = subviews.count == 3 ? subviews[0].sizeThatFits(.unspecified) : .zero
        let hasLabel = label.width > 0 || label.height > 0
        let top = hasLabel ? label.height + 3 : 0
        let content = subviews[subviews.count - 1].sizeThatFits(ProposedViewSize(
            width: proposal.width.map { max(0, $0 - 10) },
            height: proposal.height.map { max(0, $0 - top - 10) }
        ))
        return Metrics(label: hasLabel ? label : .zero, top: top, content: content)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        guard subviews.count >= 2 else { return .zero }
        let m = metrics(proposal, subviews)
        let width = max(m.content.width + 10, m.label.width > 0 ? m.label.width + 10 : 0)
        return CGSize(width: width, height: m.top + m.content.height + 10)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        guard subviews.count >= 2 else { return }
        let m = metrics(ProposedViewSize(bounds.size), subviews)
        if subviews.count == 3 {
            subviews[0].place(at: CGPoint(x: bounds.minX + 10, y: bounds.minY), proposal: ProposedViewSize(m.label))
        }
        subviews[subviews.count - 2].place(at: CGPoint(x: bounds.minX, y: bounds.minY + m.top), proposal: ProposedViewSize(width: bounds.width, height: bounds.height - m.top))
        subviews[subviews.count - 1].place(at: CGPoint(x: bounds.minX + 5, y: bounds.minY + m.top + 5), proposal: ProposedViewSize(width: bounds.width - 10, height: bounds.height - m.top - 10))
    }
}

public typealias AutomaticGroupBoxStyle = DefaultGroupBoxStyle
extension GroupBoxStyle where Self == DefaultGroupBoxStyle { public static var automatic: DefaultGroupBoxStyle { .init() } }

extension View {
    public func groupBoxStyle<S: GroupBoxStyle>(_ style: S) -> some View {
        _setStyle(GroupBoxStyleConfiguration.self, _AnyStyle(style) { AnyView(style.makeBody(configuration: $0)) })
    }
}

// MARK: - LabeledContent

public struct LabeledContentStyleConfiguration {
    public typealias Label = _StyleContent
    public typealias Content = _StyleContent
    public let label: Label
    public let content: Content
}

@MainActor @preconcurrency
public protocol LabeledContentStyle {
    associatedtype Body: View
    typealias Configuration = LabeledContentStyleConfiguration
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
}

/// Label then (secondary) value; in forms the value is pushed to the trailing edge.
public struct AutomaticLabeledContentStyle: LabeledContentStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { _AutomaticLabeledContent(configuration: configuration) }
}

struct _AutomaticLabeledContent: View {
    let configuration: LabeledContentStyleConfiguration
    @Environment(\.labelsHidden) private var labelsHidden
    @Environment(\.isInForm) private var isInForm
    var body: some View {
        #if os(iOS)
        if labelsHidden {
            configuration.content.foregroundStyle(.secondary)
        } else {
            _FormLabeledRow { _TouchLabel(content: configuration.label) } control: { configuration.content.foregroundStyle(.secondary) }
        }
        #else
        if isInForm, !labelsHidden {
            _FormLabeledRow { configuration.label } control: { configuration.content.foregroundStyle(.secondary) }
        } else {
            // Spaces like a control, not like its texts (measured).
            HStack(alignment: .firstTextBaseline) {
                if !labelsHidden { configuration.label }
                if isInForm { Spacer(minLength: 8) }
                configuration.content.foregroundStyle(.secondary)
            }
            .modifier(_ControlSpacingLayout())
        }
        #endif
    }
}

extension LabeledContentStyle where Self == AutomaticLabeledContentStyle { public static var automatic: AutomaticLabeledContentStyle { .init() } }

extension View {
    public func labeledContentStyle<S: LabeledContentStyle>(_ style: S) -> some View {
        _setStyle(LabeledContentStyleConfiguration.self, _AnyStyle(style) { AnyView(style.makeBody(configuration: $0)) })
    }
}

extension LabeledContent where Label == LabeledContentStyleConfiguration.Label, Content == LabeledContentStyleConfiguration.Content {
    /// Re-creates labeled content from a style configuration (inside custom styles).
    public init(_ configuration: LabeledContentStyleConfiguration) {
        self.init(content: { configuration.content }, label: { configuration.label })
    }
}

// MARK: - DisclosureGroup

public struct DisclosureGroupStyleConfiguration {
    public typealias Label = _StyleContent
    public typealias Content = _StyleContent
    public let label: Label
    public let content: Content
    @Binding public var isExpanded: Bool
}

@MainActor @preconcurrency
public protocol DisclosureGroupStyle {
    associatedtype Body: View
    typealias Configuration = DisclosureGroupStyleConfiguration
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
}

/// A chevron button toggling indented content.
public struct AutomaticDisclosureGroupStyle: DisclosureGroupStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        _TouchDisclosureGroup(configuration: configuration)
        #else
        let expanded = configuration.$isExpanded
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                    configuration.label
                }
            }
            .buttonStyle(.plain)
            if configuration.isExpanded {
                VStack(alignment: .leading) { configuration.content }
                    .padding(.leading, 16)
            }
        }
        #endif
    }
}

extension DisclosureGroupStyle where Self == AutomaticDisclosureGroupStyle { public static var automatic: AutomaticDisclosureGroupStyle { .init() } }

extension View {
    public func disclosureGroupStyle<S: DisclosureGroupStyle>(_ style: S) -> some View {
        _setStyle(DisclosureGroupStyleConfiguration.self, _AnyStyle(style) { AnyView(style.makeBody(configuration: $0)) })
    }
}

// MARK: - ProgressView

public struct ProgressViewStyleConfiguration {
    public typealias Label = _StyleContent
    public typealias CurrentValueLabel = _StyleContent
    public let fractionCompleted: Double?
    public var label: Label?
    public var currentValueLabel: CurrentValueLabel?
}

@MainActor @preconcurrency
public protocol ProgressViewStyle {
    associatedtype Body: View
    typealias Configuration = ProgressViewStyleConfiguration
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
}

public struct LinearProgressViewStyle: ProgressViewStyle {
    public init() {}
    public init(tint: Color) {}
    public func makeBody(configuration: Configuration) -> some View { _DefaultProgressView(configuration: configuration, circular: false) }
}

public struct CircularProgressViewStyle: ProgressViewStyle {
    public init() {}
    public init(tint: Color) {}
    public func makeBody(configuration: Configuration) -> some View { _DefaultProgressView(configuration: configuration, circular: true) }
}

/// macOS: determinate progress is a bar, indeterminate a spinner.
public struct DefaultProgressViewStyle: ProgressViewStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View { _DefaultProgressView(configuration: configuration, circular: false) }
}

extension ProgressViewStyle where Self == LinearProgressViewStyle { public static var linear: LinearProgressViewStyle { .init() } }
extension ProgressViewStyle where Self == CircularProgressViewStyle { public static var circular: CircularProgressViewStyle { .init() } }
extension ProgressViewStyle where Self == DefaultProgressViewStyle { public static var automatic: DefaultProgressViewStyle { .init() } }

struct _DefaultProgressView: View {
    let configuration: ProgressViewStyleConfiguration
    let circular: Bool
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        #if os(iOS)
        _TouchProgressView(configuration: configuration, circular: circular)
        #else
        bar
        #endif
    }

    private var bar: some View {
        let small = controlSize == .small || controlSize == .mini
        let linear = configuration.fractionCompleted != nil && !circular
        // Measured (linear): label, 18pt bar and an 11pt current value label without gaps.
        return VStack(alignment: .leading, spacing: linear ? 0 : 4) {
            if let label = configuration.label { label }
            if let fraction = configuration.fractionCompleted, !circular {
                _LinearProgressBar(fraction: fraction, height: small ? 12 : 18)
            } else if let fraction = configuration.fractionCompleted {
                _CircularProgress(fraction: fraction, size: small ? 16 : 32)
            } else {
                _Spinner(size: small ? 16 : 32)
            }
            if let currentValueLabel = configuration.currentValueLabel { currentValueLabel.font(.subheadline).foregroundStyle(.secondary) }
        }
    }
}

extension View {
    public func progressViewStyle<S: ProgressViewStyle>(_ style: S) -> some View {
        _setStyle(ProgressViewStyleConfiguration.self, _AnyStyle(style) { AnyView(style.makeBody(configuration: $0)) })
    }
}

extension ProgressView where Label == ProgressViewStyleConfiguration.Label, CurrentValueLabel == ProgressViewStyleConfiguration.CurrentValueLabel {
    /// Re-creates a progress view from a style configuration (inside custom styles).
    public init(_ configuration: ProgressViewStyleConfiguration) {
        self.init(fraction: configuration.fractionCompleted, label: configuration.label, currentValueLabel: configuration.currentValueLabel)
    }
}

// MARK: - Gauge

public struct GaugeStyleConfiguration {
    public typealias Label = _StyleContent
    public typealias CurrentValueLabel = _StyleContent
    public typealias MarkedValueLabel = _StyleContent
    public typealias MinimumValueLabel = _StyleContent
    public typealias MaximumValueLabel = _StyleContent
    /// The value's position in the gauge's range, 0...1.
    public var value: Double
    public var label: Label
    public var currentValueLabel: CurrentValueLabel?
    public var minimumValueLabel: MinimumValueLabel?
    public var maximumValueLabel: MaximumValueLabel?
}

@MainActor @preconcurrency
public protocol GaugeStyle {
    associatedtype Body: View
    typealias Configuration = GaugeStyleConfiguration
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
}

/// macOS gauge (measured): the label centered above a 16pt level-indicator bar (range labels
/// 8pt beside it), the current value centered below; stack spacing between them.
public struct DefaultGaugeStyle: GaugeStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _LinearCapacityGauge(configuration: configuration)
    }
}

public typealias LinearCapacityGaugeStyle = AccessoryLinearCapacityGaugeStyle

/// On macOS the same as the automatic style (a capacity level indicator).
public struct AccessoryLinearCapacityGaugeStyle: GaugeStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _LinearCapacityGauge(configuration: configuration)
    }
}

struct _LinearCapacityGauge: View {
    let configuration: GaugeStyleConfiguration
    var body: some View {
        #if os(iOS)
        _TouchBarGauge(configuration: configuration)
        #else
        VStack {
            configuration.label
            HStack(spacing: 8) {
                if let minimum = configuration.minimumValueLabel { minimum }
                _LevelIndicatorBar(fraction: configuration.value)
                if let maximum = configuration.maximumValueLabel { maximum }
            }
            if let current = configuration.currentValueLabel { current }
        }
        #endif
    }
}

/// NSLevelIndicator's continuous capacity bar: a green fill in a light track with a hairline.
struct _LevelIndicatorBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.levelTrack)
                Rectangle().fill(Color.levelFill)
                    .frame(width: proxy.size.width * CGFloat(min(max(fraction, 0), 1)))
            }
            .clipShape(RoundedRectangle(cornerRadius: 2.5))
            .overlay(RoundedRectangle(cornerRadius: 2.5).strokeBorder(Color.levelBorder, lineWidth: 0.5))
        }
        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, minHeight: 16, maxHeight: 16)
    }
}

/// A bar with a marker at the value.
public struct AccessoryLinearGaugeStyle: GaugeStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        _TouchLineGauge(configuration: configuration)
        #else
        HStack(spacing: 4) {
            if let minimum = configuration.minimumValueLabel { minimum.font(.caption) }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.3)).frame(height: 4)
                    Circle().fill(Color.primary).frame(width: 8, height: 8)
                        .offset(x: max(0, min(1, configuration.value)) * max(0, proxy.size.width - 8))
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 8)
            if let maximum = configuration.maximumValueLabel { maximum.font(.caption) }
        }
        #endif
    }
}

/// A 58pt ring (6pt gray track, label-colored value arc with round caps from the top) with
/// the current value, or else the label, in the middle (measured).
public struct AccessoryCircularCapacityGaugeStyle: GaugeStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        ZStack {
            Circle().stroke(Color.ringTrack, lineWidth: 6)
            Circle().trim(from: 0, to: CGFloat(min(max(configuration.value, 0), 1)))
                .stroke(Color.primary, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Group {
                if let current = configuration.currentValueLabel { current } else { configuration.label }
            }
            .font(.system(size: 24))
            .minimumScaleFactor(0.3)
            .lineLimit(1)
            .frame(width: 40)
        }
        .padding(3)
        .frame(width: 58, height: 58)
    }
}

/// An open ring (gap at the bottom) with a marker at the value.
public struct AccessoryCircularGaugeStyle: GaugeStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        _TouchRingGauge(configuration: configuration)
        #else
        ZStack {
            Circle().trim(from: 0.125, to: 0.875).stroke(Color.secondary.opacity(0.3), lineWidth: 4).rotationEffect(.degrees(90))
            Circle().trim(from: 0.125, to: 0.125 + 0.75 * max(0, min(1, configuration.value))).stroke(Color.accentColor, lineWidth: 4).rotationEffect(.degrees(90))
            configuration.currentValueLabel?.font(.caption)
        }
        .frame(width: 44, height: 44)
        #endif
    }
}

extension GaugeStyle where Self == DefaultGaugeStyle { public static var automatic: DefaultGaugeStyle { .init() } }
extension GaugeStyle where Self == AccessoryLinearCapacityGaugeStyle {
    public static var linearCapacity: AccessoryLinearCapacityGaugeStyle { .init() }
    public static var accessoryLinearCapacity: AccessoryLinearCapacityGaugeStyle { .init() }
}
extension GaugeStyle where Self == AccessoryLinearGaugeStyle { public static var accessoryLinear: AccessoryLinearGaugeStyle { .init() } }
extension GaugeStyle where Self == AccessoryCircularGaugeStyle { public static var accessoryCircular: AccessoryCircularGaugeStyle { .init() } }
extension GaugeStyle where Self == AccessoryCircularCapacityGaugeStyle { public static var accessoryCircularCapacity: AccessoryCircularCapacityGaugeStyle { .init() } }

extension View {
    public func gaugeStyle<S: GaugeStyle>(_ style: S) -> some View {
        _setStyle(GaugeStyleConfiguration.self, _AnyStyle(style) { AnyView(style.makeBody(configuration: $0)) })
    }
}

// MARK: - ControlGroup

public struct ControlGroupStyleConfiguration {
    public typealias Content = _StyleContent
    public typealias Label = _StyleContent
    public let content: Content
    public let label: Label
}

@MainActor @preconcurrency
public protocol ControlGroupStyle {
    associatedtype Body: View
    typealias Configuration = ControlGroupStyleConfiguration
    @ViewBuilder func makeBody(configuration: Configuration) -> Body
}

/// Adjacent bordered buttons.
public struct AutomaticControlGroupStyle: ControlGroupStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        _TouchControlGroup(content: configuration.content)
        #else
        HStack(spacing: 1) { configuration.content }.buttonStyle(.bordered)
        #endif
    }
}

/// Back/forward style navigation controls.
public struct NavigationControlGroupStyle: ControlGroupStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 0) { configuration.content }.buttonStyle(.borderless).labelStyle(.iconOnly)
    }
}

/// Borderless controls in a row (menus show them as a palette).
public struct PaletteControlGroupStyle: ControlGroupStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) { configuration.content }.buttonStyle(.borderless).labelStyle(.iconOnly)
    }
}

/// The controls in a menu labeled with the group's label.
public struct MenuControlGroupStyle: ControlGroupStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        Menu { configuration.content } label: { configuration.label }
    }
}

public typealias CompactMenuControlGroupStyle = MenuControlGroupStyle

extension ControlGroupStyle where Self == AutomaticControlGroupStyle { public static var automatic: AutomaticControlGroupStyle { .init() } }
extension ControlGroupStyle where Self == NavigationControlGroupStyle { public static var navigation: NavigationControlGroupStyle { .init() } }
extension ControlGroupStyle where Self == PaletteControlGroupStyle { public static var palette: PaletteControlGroupStyle { .init() } }
extension ControlGroupStyle where Self == MenuControlGroupStyle {
    public static var menu: MenuControlGroupStyle { .init() }
    public static var compactMenu: MenuControlGroupStyle { .init() }
}

extension View {
    public func controlGroupStyle<S: ControlGroupStyle>(_ style: S) -> some View {
        _setStyle(ControlGroupStyleConfiguration.self, _AnyStyle(style) { AnyView(style.makeBody(configuration: $0)) })
    }
}

extension ControlGroup where Content == ControlGroupStyleConfiguration.Content {
    public init(_ configuration: ControlGroupStyleConfiguration) {
        self.init(_content: configuration.content, label: configuration.label)
    }
}

// MARK: - TextEditor

public enum TextEditorStyleKind: Hashable, Sendable { case automatic, plain }

public protocol TextEditorStyle { var _kind: TextEditorStyleKind { get } }
public struct AutomaticTextEditorStyle: TextEditorStyle { public init() {}; public var _kind: TextEditorStyleKind { .automatic } }
public struct PlainTextEditorStyle: TextEditorStyle { public init() {}; public var _kind: TextEditorStyleKind { .plain } }
extension TextEditorStyle where Self == AutomaticTextEditorStyle { public static var automatic: AutomaticTextEditorStyle { .init() } }
extension TextEditorStyle where Self == PlainTextEditorStyle { public static var plain: PlainTextEditorStyle { .init() } }

struct TextEditorStyleKey: EnvironmentKey { static let defaultValue = TextEditorStyleKind.automatic }
extension EnvironmentValues {
    var textEditorStyle: TextEditorStyleKind {
        get { self[TextEditorStyleKey.self] }
        set { self[TextEditorStyleKey.self] = newValue }
    }
}

extension View {
    /// `.plain` removes the editor's bezel and background.
    public func textEditorStyle<S: TextEditorStyle>(_ style: S) -> some View { environment(\.textEditorStyle, style._kind) }
}

struct TextEditorLineNumbersKey: EnvironmentKey { static let defaultValue = Visibility.automatic }
extension EnvironmentValues {
    var textEditorLineNumbers: Visibility {
        get { self[TextEditorLineNumbersKey.self] }
        set { self[TextEditorLineNumbersKey.self] = newValue }
    }
}

extension View {
    /// Not Apple API: text editors in the content number their lines in a gutter at their leading edge, drawn by the
    /// backend from the text view's own line geometry (wrapped lines get one number; the caret's line is emphasized).
    /// `.automatic` and `.hidden` show none. GTK and Android draw it; other backends ignore it so far.
    public func textEditorLineNumbers(_ visibility: Visibility) -> some View {
        environment(\.textEditorLineNumbers, visibility)
    }

    /// Not Apple API: styles the text of the text editors in the content as it's typed (syntax colors, headings), while
    /// their binding stays a plain string. `runs` is asked again when the text or `id` changes: put into `id` what else
    /// the styles depend on (the language, the theme). GTK draws the colors, Android all of it.
    public func textEditorHighlighting(_ id: some Hashable & Sendable, runs: @escaping (String) -> [TextEditorRun]) -> some View {
        environment(\.textEditorHighlighting, TextEditorHighlighting(id: AnyHashable(id), runs: runs))
    }
}

/// How a part of a text editor's text looks (`textEditorHighlighting`).
public struct TextEditorRun: Equatable, Sendable {
    /// UTF-16 offsets
    public var range: Range<Int>
    /// nil: the editor's own
    public var color: Color?
    /// Behind the text
    public var background: Color?
    public var isBold: Bool
    public var isItalic: Bool
    public var isStruckThrough: Bool
    public var isMonospaced: Bool
    /// Of the editor's font size
    public var scale: CGFloat
    /// What shows instead of the text, or what its lines are drawn with
    public var preview: TextEditorPreview?
    /// Whether the run is there for the source, for the preview (while the caret isn't in `block`), or always
    public var shows: Phase
    /// Where the caret turns a preview into the source; nil: the lines the run is on
    public var block: Range<Int>?

    public enum Phase: UInt8, Sendable { case always, source, preview }

    public init(
        range: Range<Int>, color: Color? = nil, background: Color? = nil, isBold: Bool = false, isItalic: Bool = false,
        isStruckThrough: Bool = false, isMonospaced: Bool = false, scale: CGFloat = 1, preview: TextEditorPreview? = nil,
        shows: Phase = .always, block: Range<Int>? = nil
    ) {
        self.range = range
        self.color = color
        self.background = background
        self.isBold = isBold
        self.isItalic = isItalic
        self.isStruckThrough = isStruckThrough
        self.isMonospaced = isMonospaced
        self.scale = scale
        self.preview = preview
        self.shows = shows
        self.block = block
    }

    /// Whether it does more than color the text.
    var isStyled: Bool {
        background != nil || isBold || isItalic || isStruckThrough || isMonospaced || scale != 1 || preview != nil || shows != .always
    }
}

/// A live preview in a text editor (`TextEditorRun.preview`): the text stays what it is, and what stands for it shows
/// while the caret isn't there. Sizes are in points. Android draws them; elsewhere the text shows as it is.
public enum TextEditorPreview: Equatable, Sendable {
    /// Nothing, for the marks around styled text
    case hidden
    /// Another text (a bullet), centered in `mark` points after `indent`
    case text(String, indent: CGFloat, mark: CGFloat)
    /// A checkbox in the same place; a tap puts `toggled` in the place of `target`'s text
    case checkbox(isOn: Bool, target: Range<Int>, toggled: String, indent: CGFloat, mark: CGFloat)
    /// A line across the editor
    case rule
    /// What's between the cells of a table's row: the run is what comes before the cell in `column`, and the columns of
    /// the `block` line up. `alignment` is the cell's.
    case column(Int, alignment: TextAlignment)
    /// The picture in a file, as wide as it is or as fits; with a size, no larger than that. `fraction` is a part of the
    /// editor's width.
    case image(path: String, width: CGFloat? = nil, height: CGFloat? = nil, fraction: CGFloat? = nil)
    /// Whole lines: their height, whatever they hold (a code block's fences)
    case height(CGFloat)
    /// Whole lines: where each begins, and where its wrapped rows do; with the run's color, a bar at the start
    case indent(first: CGFloat, rest: CGFloat)
    /// Whole lines: the run's background as one ground across the editor, with a button on its first line that copies
    /// the text in `copies`
    case ground(cornerRadius: CGFloat, copies: Range<Int>?)
    /// Whole lines: which side they're on
    case aligned(TextAlignment)
}

struct TextEditorHighlighting: Equatable {
    var id: AnyHashable
    var runs: (String) -> [TextEditorRun]
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    /// The last text's runs: the editor's content is resolved again for its selection and focus too.
    @MainActor final class Memory {
        private var highlighting: TextEditorHighlighting?
        private var text = ""
        private var runs: [TextEditorRun] = []

        func runs(of text: String, by highlighting: TextEditorHighlighting) -> [TextEditorRun] {
            if self.highlighting != highlighting || self.text != text {
                let length = text.utf16.count
                runs = highlighting.runs(text).filter { !$0.range.isEmpty && $0.range.lowerBound >= 0 && $0.range.upperBound <= length }
                self.highlighting = highlighting
                self.text = text
            }
            return runs
        }
    }
}

struct TextEditorHighlightingKey: EnvironmentKey { static var defaultValue: TextEditorHighlighting? { nil } }
extension EnvironmentValues {
    var textEditorHighlighting: TextEditorHighlighting? {
        get { self[TextEditorHighlightingKey.self] }
        set { self[TextEditorHighlightingKey.self] = newValue }
    }
}

// MARK: - TabView

public enum TabViewStyleKind: Hashable, Sendable {
    case automatic, grouped, tabBarOnly, sidebarAdaptable
    #if os(iOS)
    case page(PageIndexDisplay)
    #endif
}

public protocol TabViewStyle { var _kind: TabViewStyleKind { get } }
public struct DefaultTabViewStyle: TabViewStyle { public init() {}; public var _kind: TabViewStyleKind { .automatic } }
public struct GroupedTabViewStyle: TabViewStyle { public init() {}; public var _kind: TabViewStyleKind { .grouped } }
public struct TabBarOnlyTabViewStyle: TabViewStyle { public init() {}; public var _kind: TabViewStyleKind { .tabBarOnly } }
public struct SidebarAdaptableTabViewStyle: TabViewStyle { public init() {}; public var _kind: TabViewStyleKind { .sidebarAdaptable } }
extension TabViewStyle where Self == DefaultTabViewStyle { public static var automatic: DefaultTabViewStyle { .init() } }
extension TabViewStyle where Self == GroupedTabViewStyle { public static var grouped: GroupedTabViewStyle { .init() } }
extension TabViewStyle where Self == TabBarOnlyTabViewStyle { public static var tabBarOnly: TabBarOnlyTabViewStyle { .init() } }
extension TabViewStyle where Self == SidebarAdaptableTabViewStyle { public static var sidebarAdaptable: SidebarAdaptableTabViewStyle { .init() } }

struct TabViewStyleKey: EnvironmentKey { static let defaultValue = TabViewStyleKind.automatic }
extension EnvironmentValues {
    var tabViewStyle: TabViewStyleKind {
        get { self[TabViewStyleKey.self] }
        set { self[TabViewStyleKey.self] = newValue }
    }
}

extension View {
    /// `.sidebarAdaptable` lists the tabs in a sidebar; `.grouped` centers the tab bar.
    public func tabViewStyle<S: TabViewStyle>(_ style: S) -> some View { environment(\.tabViewStyle, style._kind) }
}

// MARK: - NavigationSplitView

public enum NavigationSplitViewStyleKind: Hashable, Sendable { case automatic, balanced, prominentDetail }

/// How split view columns share space. On macOS columns sit side by side for every style
/// (overlaying columns are an iPad behavior), so the style is recorded only.
public protocol NavigationSplitViewStyle { var _kind: NavigationSplitViewStyleKind { get } }
public struct AutomaticNavigationSplitViewStyle: NavigationSplitViewStyle { public init() {}; public var _kind: NavigationSplitViewStyleKind { .automatic } }
public struct BalancedNavigationSplitViewStyle: NavigationSplitViewStyle { public init() {}; public var _kind: NavigationSplitViewStyleKind { .balanced } }
public struct ProminentDetailNavigationSplitViewStyle: NavigationSplitViewStyle { public init() {}; public var _kind: NavigationSplitViewStyleKind { .prominentDetail } }
extension NavigationSplitViewStyle where Self == AutomaticNavigationSplitViewStyle { public static var automatic: AutomaticNavigationSplitViewStyle { .init() } }
extension NavigationSplitViewStyle where Self == BalancedNavigationSplitViewStyle { public static var balanced: BalancedNavigationSplitViewStyle { .init() } }
extension NavigationSplitViewStyle where Self == ProminentDetailNavigationSplitViewStyle { public static var prominentDetail: ProminentDetailNavigationSplitViewStyle { .init() } }

struct NavigationSplitViewStyleKey: EnvironmentKey { static let defaultValue = NavigationSplitViewStyleKind.automatic }
extension EnvironmentValues {
    var navigationSplitViewStyle: NavigationSplitViewStyleKind {
        get { self[NavigationSplitViewStyleKey.self] }
        set { self[NavigationSplitViewStyleKey.self] = newValue }
    }
}

extension View {
    public func navigationSplitViewStyle<S: NavigationSplitViewStyle>(_ style: S) -> some View { environment(\.navigationSplitViewStyle, style._kind) }
}
