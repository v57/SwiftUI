import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import _SwiftUICore

// A Swift Charts subset for SwiftUI: line / area / bar / point / rule marks with numeric, date or
// categorical values, explicit scales and simple axes, drawn with Canvas.

// MARK: - Values

public protocol Plottable {
    /// The value on a continuous axis (categorical values return nil).
    var _chartNumber: Double? { get }
    var _chartCategory: String { get }
}

extension Plottable {
    public var _chartCategory: String { "\(self)" }
}

extension Int: Plottable { public var _chartNumber: Double? { Double(self) } }
extension Double: Plottable { public var _chartNumber: Double? { self } }
extension Float: Plottable { public var _chartNumber: Double? { Double(self) } }
extension CGFloat: Plottable { public var _chartNumber: Double? { Double(self) } }
extension Date: Plottable { public var _chartNumber: Double? { timeIntervalSinceReferenceDate } }
extension String: Plottable { public var _chartNumber: Double? { nil } }

public struct PlottableValue<Value: Plottable> {
    let label: String
    let value: Value

    public static func value(_ label: String, _ value: Value) -> PlottableValue { PlottableValue(label: label, value: value) }
    public static func value(_ label: LocalizedStringKey, _ value: Value) -> PlottableValue { PlottableValue(label: Text(label).plainString, value: value) }
}

/// A plotted coordinate: a number on a continuous axis, or a category.
enum ChartCoordinate: Hashable {
    case number(Double)
    case category(String)

    init<V: Plottable>(_ value: V) {
        if let number = value._chartNumber { self = .number(number) } else { self = .category(value._chartCategory) }
    }
}

// MARK: - Marks

public enum InterpolationMethod: Sendable {
    case linear, catmullRom, cardinal, monotone, stepStart, stepCenter, stepEnd
    public static func cardinal(tension: Double) -> InterpolationMethod { .cardinal }
    public static func catmullRom(alpha: Double) -> InterpolationMethod { .catmullRom }
}

/// One mark (opaque outside the module).
@MainActor
public struct ChartMark {
    enum Kind { case line, area, bar, point, rule, sector }
    var kind: Kind
    var x: ChartCoordinate?
    var y: ChartCoordinate?
    var yStart: ChartCoordinate?
    /// Its x is a date.
    var isDate = false
    var series: String = ""
    /// Styled by its series (`foregroundStyle(by:)`): the chart's color scale colors it and the legend names it.
    var isStyledBySeries = false
    var style: AnyShapeStyle?
    var interpolation: InterpolationMethod = .linear
    var lineStyle = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
    var opacity: Double = 1
    var stacking: MarkStackingMethod = .standard
    /// The bars of one category side by side (`position(by:)`).
    var position: String?
    var width: MarkDimension = .automatic
    var cornerRadius: CGFloat?
    var symbolArea: CGFloat = 28
    // A sector's.
    var innerRadius: MarkDimension = .automatic
    var outerRadius: MarkDimension = .automatic
    var angularInset: CGFloat = 0
}

@MainActor @preconcurrency
public protocol ChartContent {
    func _marks(into marks: inout [ChartMark])
}

/// Shared mark modifiers.
@MainActor
public protocol _ChartMarkContent: ChartContent {
    var mark: ChartMark { get set }
}

extension _ChartMarkContent {
    public func _marks(into marks: inout [ChartMark]) { marks.append(mark) }

    public func foregroundStyle<S: ShapeStyle>(_ style: S) -> Self {
        var copy = self
        copy.mark.style = AnyShapeStyle(style)
        return copy
    }

    public func foregroundStyle<V: Plottable>(by value: PlottableValue<V>) -> Self {
        var copy = self
        copy.mark.series = value.value._chartCategory
        copy.mark.isStyledBySeries = true
        return copy
    }

    public func position<V: Plottable>(by value: PlottableValue<V>) -> Self {
        var copy = self
        copy.mark.position = value.value._chartCategory
        return copy
    }

    public func interpolationMethod(_ method: InterpolationMethod) -> Self {
        var copy = self
        copy.mark.interpolation = method
        return copy
    }

    public func lineStyle(_ style: StrokeStyle) -> Self {
        var copy = self
        copy.mark.lineStyle = style
        return copy
    }

    public func opacity(_ value: Double) -> Self {
        var copy = self
        copy.mark.opacity = value
        return copy
    }

    public func symbol<S>(_ symbol: S) -> Self { self }
    public func symbolSize(_ size: CGFloat) -> Self {
        var copy = self
        copy.mark.symbolArea = size
        return copy
    }
    public func annotation<C: View>(position: AnnotationPosition = .automatic, alignment: Alignment = .center, spacing: CGFloat? = nil, @ViewBuilder content: () -> C) -> Self { self }
    public func cornerRadius(_ radius: CGFloat) -> Self {
        var copy = self
        copy.mark.cornerRadius = radius
        return copy
    }
}

public enum MarkStackingMethod: Sendable { case standard, normalized, center, unstacked }

public enum AnnotationPosition: Sendable { case automatic, top, bottom, leading, trailing, overlay }

public struct LineMark: _ChartMarkContent {
    public var mark: ChartMark
    public init<X: Plottable, Y: Plottable>(x: PlottableValue<X>, y: PlottableValue<Y>) {
        mark = ChartMark(kind: .line, x: ChartCoordinate(x.value), y: ChartCoordinate(y.value))
        mark.isDate = x.value is Date
    }
    public init<X: Plottable, Y: Plottable, S: Plottable>(x: PlottableValue<X>, y: PlottableValue<Y>, series: PlottableValue<S>) {
        mark = ChartMark(kind: .line, x: ChartCoordinate(x.value), y: ChartCoordinate(y.value), series: series.value._chartCategory)
        mark.isDate = x.value is Date
    }
}

public struct AreaMark: _ChartMarkContent {
    public var mark: ChartMark
    public init<X: Plottable, Y: Plottable>(x: PlottableValue<X>, y: PlottableValue<Y>, stacking: MarkStackingMethod = .standard) {
        mark = ChartMark(kind: .area, x: ChartCoordinate(x.value), y: ChartCoordinate(y.value), stacking: stacking)
        mark.isDate = x.value is Date
    }
    public init<X: Plottable, Y: Plottable>(x: PlottableValue<X>, yStart: PlottableValue<Y>, yEnd: PlottableValue<Y>) {
        mark = ChartMark(kind: .area, x: ChartCoordinate(x.value), y: ChartCoordinate(yEnd.value), yStart: ChartCoordinate(yStart.value))
        mark.isDate = x.value is Date
    }
}

public struct BarMark: _ChartMarkContent {
    public var mark: ChartMark
    public init<X: Plottable, Y: Plottable>(x: PlottableValue<X>, y: PlottableValue<Y>, width: MarkDimension = .automatic, stacking: MarkStackingMethod = .standard) {
        mark = ChartMark(kind: .bar, x: ChartCoordinate(x.value), y: ChartCoordinate(y.value), stacking: stacking, width: width)
        mark.isDate = x.value is Date
    }
    public init<X: Plottable, Y: Plottable>(x: PlottableValue<X>, yStart: PlottableValue<Y>, yEnd: PlottableValue<Y>, width: MarkDimension = .automatic) {
        mark = ChartMark(kind: .bar, x: ChartCoordinate(x.value), y: ChartCoordinate(yEnd.value), yStart: ChartCoordinate(yStart.value), width: width)
        mark.isDate = x.value is Date
    }
}

/// A slice of a pie or donut.
public struct SectorMark: _ChartMarkContent {
    public var mark: ChartMark
    public init<A: Plottable>(angle: PlottableValue<A>, innerRadius: MarkDimension = .automatic, outerRadius: MarkDimension = .automatic, angularInset: CGFloat? = nil) {
        mark = ChartMark(kind: .sector, y: ChartCoordinate(angle.value), innerRadius: innerRadius, outerRadius: outerRadius, angularInset: angularInset ?? 0)
    }
}

public struct PointMark: _ChartMarkContent {
    public var mark: ChartMark
    public init<X: Plottable, Y: Plottable>(x: PlottableValue<X>, y: PlottableValue<Y>) {
        mark = ChartMark(kind: .point, x: ChartCoordinate(x.value), y: ChartCoordinate(y.value))
        mark.isDate = x.value is Date
    }
}

public struct RuleMark: _ChartMarkContent {
    public var mark: ChartMark
    public init<Y: Plottable>(y: PlottableValue<Y>) {
        mark = ChartMark(kind: .rule, x: nil, y: ChartCoordinate(y.value))
    }
    public init<X: Plottable>(x: PlottableValue<X>) {
        mark = ChartMark(kind: .rule, x: ChartCoordinate(x.value), y: nil)
        mark.isDate = x.value is Date
    }
}

public struct MarkDimension: Sendable, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral {
    enum Storage: Sendable { case automatic, fixed(CGFloat), ratio(CGFloat), inset(CGFloat) }
    var storage: Storage
    public init(integerLiteral value: Int) { storage = .fixed(CGFloat(value)) }
    public init(floatLiteral value: Double) { storage = .fixed(CGFloat(value)) }
    init(_ storage: Storage) { self.storage = storage }
    public static func fixed(_ value: CGFloat) -> MarkDimension { MarkDimension(.fixed(value)) }
    public static func ratio(_ value: CGFloat) -> MarkDimension { MarkDimension(.ratio(value)) }
    public static func inset(_ value: CGFloat) -> MarkDimension { MarkDimension(.inset(value)) }
    public static var automatic: MarkDimension { MarkDimension(.automatic) }

    /// Its size in `full` points; `automatic` when it's left to the chart.
    func size(in full: CGFloat, automatic: CGFloat) -> CGFloat {
        switch storage {
        case .automatic: automatic
        case .fixed(let value): value
        case .ratio(let value): full * value
        case .inset(let value): max(0, full - value)
        }
    }
}

public struct _TupleChartContent: ChartContent {
    let parts: [@MainActor (inout [ChartMark]) -> Void]
    public func _marks(into marks: inout [ChartMark]) { for part in parts { part(&marks) } }
}

public struct _EmptyChartContent: ChartContent {
    public func _marks(into marks: inout [ChartMark]) {}
}

extension Optional: ChartContent where Wrapped: ChartContent {
    public func _marks(into marks: inout [ChartMark]) { self?._marks(into: &marks) }
}

extension _ConditionalContent: ChartContent where TrueContent: ChartContent, FalseContent: ChartContent {
    public func _marks(into marks: inout [ChartMark]) {
        switch storage {
        case .trueContent(let content): content._marks(into: &marks)
        case .falseContent(let content): content._marks(into: &marks)
        }
    }
}

extension ForEach: ChartContent where Content: ChartContent {
    public func _marks(into marks: inout [ChartMark]) {
        for element in data { content(element)._marks(into: &marks) }
    }
}

@resultBuilder @MainActor
public enum ChartContentBuilder {
    public static func buildExpression<C: ChartContent>(_ content: C) -> C { content }
    public static func buildBlock() -> _EmptyChartContent { _EmptyChartContent() }
    public static func buildBlock<C: ChartContent>(_ content: C) -> C { content }
    public static func buildBlock<each C: ChartContent>(_ content: repeat each C) -> _TupleChartContent {
        var parts: [@MainActor (inout [ChartMark]) -> Void] = []
        repeat parts.append({ marks in (each content)._marks(into: &marks) })
        return _TupleChartContent(parts: parts)
    }
    public static func buildOptional<C: ChartContent>(_ content: C?) -> C? { content }
    public static func buildEither<T: ChartContent, F: ChartContent>(first: T) -> _ConditionalContent<T, F> { _ConditionalContent(storage: .trueContent(first)) }
    public static func buildEither<T: ChartContent, F: ChartContent>(second: F) -> _ConditionalContent<T, F> { _ConditionalContent(storage: .falseContent(second)) }
    public static func buildArray<C: ChartContent>(_ content: [C]) -> _TupleChartContent {
        _TupleChartContent(parts: content.map { item in { marks in item._marks(into: &marks) } })
    }
}

// MARK: - Axes and scales

public enum AxisMarkPosition: Sendable { case automatic, leading, trailing, top, bottom }

public struct AxisMarkValues {
    let explicit: [Double]?
    var desiredCount: Int?
    var step: Double?
    public static var automatic: AxisMarkValues { AxisMarkValues(explicit: nil) }
    public static func automatic(desiredCount: Int) -> AxisMarkValues { AxisMarkValues(explicit: nil, desiredCount: desiredCount) }
    public static func stride(by step: Double) -> AxisMarkValues { AxisMarkValues(explicit: nil, step: step) }
}

public struct AxisMarks: @unchecked Sendable {
    let position: AxisMarkPosition
    let values: [Double]?
    var desiredCount: Int?
    var step: Double?

    public init(position: AxisMarkPosition = .automatic, values: AxisMarkValues = .automatic) {
        self.position = position
        self.values = values.explicit
        desiredCount = values.desiredCount
        step = values.step
    }

    public init<V: Plottable>(position: AxisMarkPosition = .automatic, values: [V]) {
        self.position = position
        self.values = values.compactMap(\._chartNumber)
    }

    public init<C>(position: AxisMarkPosition = .automatic, values: AxisMarkValues = .automatic, @AxisContentBuilder content: (AxisValue) -> C) {
        self.init(position: position, values: values)
    }

    public init<V: Plottable, C>(position: AxisMarkPosition = .automatic, values: [V], @AxisContentBuilder content: (AxisValue) -> C) {
        self.init(position: position, values: values)
    }
}

public struct AxisValue {
    public let index: Int
    public let count: Int
    let number: Double
    public func `as`<V>(_ type: V.Type) -> V? {
        if V.self == Double.self { return number as? V }
        if V.self == Int.self { return Int(number) as? V }
        return nil
    }
}

public struct AxisGridLine { public init(centered: Bool? = nil, stroke: StrokeStyle? = nil) {} }
public struct AxisTick { public init(centered: Bool? = nil, length: CGFloat = 4, stroke: StrokeStyle? = nil) {} }
public struct AxisValueLabel {
    public init() {}
    public init<S: StringProtocol>(_ text: S) {}
    public init<C: View>(@ViewBuilder content: () -> C) {}
    public init<F>(format: F) {}
}

@resultBuilder
public enum AxisContentBuilder {
    public static func buildExpression<T>(_ value: T) -> [AxisMarks] { (value as? AxisMarks).map { [$0] } ?? [] }
    public static func buildBlock(_ parts: [AxisMarks]...) -> [AxisMarks] { parts.flatMap { $0 } }
    public static func buildBlock() -> [AxisMarks] { [] }
    public static func buildOptional(_ parts: [AxisMarks]?) -> [AxisMarks] { parts ?? [] }
    public static func buildEither(first: [AxisMarks]) -> [AxisMarks] { first }
    public static func buildEither(second: [AxisMarks]) -> [AxisMarks] { second }
}

struct ChartAxisConfig: @unchecked Sendable {
    var x: [AxisMarks]? = nil
    var y: [AxisMarks]? = nil
    var xDomain: ClosedRange<Double>? = nil
    var yDomain: ClosedRange<Double>? = nil
    var yIncludesZero = true
    var legend: Visibility = .automatic
    /// The series' colors (`chartForegroundStyleScale`), in the order the legend shows them.
    var colors: [(series: String, style: AnyShapeStyle)] = []
}

/// How a scale picks its domain when it isn't given one.
public struct AutomaticScaleDomain: Sendable {
    let includesZero: Bool?
    public static var automatic: AutomaticScaleDomain { AutomaticScaleDomain(includesZero: nil) }
    public static func automatic(includesZero: Bool? = nil, reversed: Bool? = nil) -> AutomaticScaleDomain { AutomaticScaleDomain(includesZero: includesZero) }
}

struct ChartAxisKey: EnvironmentKey { static let defaultValue = ChartAxisConfig() }

extension EnvironmentValues {
    var chartAxis: ChartAxisConfig {
        get { self[ChartAxisKey.self] }
        set { self[ChartAxisKey.self] = newValue }
    }
}

extension View {
    public func chartXAxis(@AxisContentBuilder content: () -> [AxisMarks]) -> some View {
        let marks = content()
        return transformEnvironment(\.chartAxis) { $0.x = marks }
    }

    public func chartYAxis(@AxisContentBuilder content: () -> [AxisMarks]) -> some View {
        let marks = content()
        return transformEnvironment(\.chartAxis) { $0.y = marks }
    }

    public func chartXAxis(_ visibility: Visibility) -> some View {
        transformEnvironment(\.chartAxis) { if visibility == .hidden { $0.x = [] } }
    }

    public func chartYAxis(_ visibility: Visibility) -> some View {
        transformEnvironment(\.chartAxis) { if visibility == .hidden { $0.y = [] } }
    }

    public func chartXScale(domain: ClosedRange<Double>) -> some View {
        transformEnvironment(\.chartAxis) { $0.xDomain = domain }
    }

    public func chartYScale(domain: ClosedRange<Double>) -> some View {
        transformEnvironment(\.chartAxis) { $0.yDomain = domain }
    }

    public func chartXScale(domain: ClosedRange<Int>) -> some View {
        chartXScale(domain: Double(domain.lowerBound)...Double(domain.upperBound))
    }

    public func chartYScale(domain: ClosedRange<Int>) -> some View {
        chartYScale(domain: Double(domain.lowerBound)...Double(domain.upperBound))
    }

    public func chartYScale(domain: AutomaticScaleDomain) -> some View {
        transformEnvironment(\.chartAxis) { $0.yIncludesZero = domain.includesZero ?? true }
    }

    public func chartForegroundStyleScale<V: Plottable, S: ShapeStyle>(domain: [V], range: [S]) -> some View {
        transformEnvironment(\.chartAxis) { axis in
            guard !range.isEmpty else { return }
            axis.colors = domain.enumerated().map { ($1._chartCategory, AnyShapeStyle(range[$0 % range.count])) }
        }
    }

    public func chartForegroundStyleScale<V: Plottable, S: ShapeStyle>(_ mapping: KeyValuePairs<V, S>) -> some View {
        transformEnvironment(\.chartAxis) { $0.colors = mapping.map { ($0.key._chartCategory, AnyShapeStyle($0.value)) } }
    }

    public func chartLegend(_ visibility: Visibility) -> some View {
        transformEnvironment(\.chartAxis) { $0.legend = visibility }
    }
    public func chartPlotStyle<C: View>(content: @escaping (ChartPlotContent) -> C) -> some View { self }
}

public struct ChartPlotContent: View {
    public var body: some View { EmptyView() }
}

// MARK: - Chart

public struct Chart<Content: ChartContent>: View {
    let content: Content
    @Environment(\.chartAxis) private var axis

    public init(@ChartContentBuilder content: () -> Content) {
        self.content = content()
    }

    public init<Data: RandomAccessCollection, C: ChartContent>(_ data: Data, @ChartContentBuilder content: @escaping (Data.Element) -> C) where Content == ForEach<Data, Data.Element.ID, C>, Data.Element: Identifiable {
        self.content = ForEach(_chartData: data, id: \.id, content: content)
    }

    public init<Data: RandomAccessCollection, ID: Hashable, C: ChartContent>(_ data: Data, id: KeyPath<Data.Element, ID>, @ChartContentBuilder content: @escaping (Data.Element) -> C) where Content == ForEach<Data, ID, C> {
        self.content = ForEach(_chartData: data, id: id, content: content)
    }

    public var body: some View {
        var marks: [ChartMark] = []
        content._marks(into: &marks)
        let layout = ChartLayout(marks: marks, axis: axis)
        return VStack(alignment: .leading, spacing: 6) {
            Canvas { context, size in
                layout.draw(in: &context, size: size)
            }
            .frame(minHeight: 40)
            if axis.legend != .hidden, !layout.legend.isEmpty { ChartLegend(entries: layout.legend) }
        }
    }
}

/// The series' names beside their colors, wrapping onto more lines.
struct ChartLegend: View {
    let entries: [(series: String, style: AnyShapeStyle)]

    var body: some View {
        ChartLegendLayout {
            ForEach(entries.indices, id: \.self) { index in
                HStack(spacing: 4) {
                    Circle().fill(entries[index].style).frame(width: 7, height: 7)
                    Text(entries[index].series).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}

struct ChartLegendLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let origins = place(subviews, width: proposal.width ?? .infinity)
        return origins.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, origin) in zip(subviews, place(subviews, width: bounds.width).origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + 4; line = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + 10
            line = max(line, size.height)
            widest = max(widest, x - 10)
        }
        return (origins, CGSize(width: widest, height: y + line))
    }
}

extension ForEach where Content: ChartContent {
    init(_chartData data: Data, id: KeyPath<Data.Element, ID>, content: @escaping (Data.Element) -> Content) {
        self.init(_unchecked: data, id: id, content: content)
    }

    public init(_ data: Data, @ChartContentBuilder content: @escaping (Data.Element) -> Content) where Data.Element: Identifiable, ID == Data.Element.ID {
        self.init(_unchecked: data, id: \.id, content: content)
    }

    public init(_ data: Data, id: KeyPath<Data.Element, ID>, @ChartContentBuilder content: @escaping (Data.Element) -> Content) {
        self.init(_unchecked: data, id: id, content: content)
    }
}

/// Domains, scales and drawing.
@MainActor
struct ChartLayout {
    let marks: [ChartMark]
    let axis: ChartAxisConfig
    let categories: [String]
    /// The x values are dates, so its labels are.
    let hasDates: Bool
    let xDomain: ClosedRange<Double>
    let yDomain: ClosedRange<Double>
    /// The bottom and top of each bar and area mark once stacked, by its index in `marks`.
    let spans: [Int: (low: Double, high: Double)]
    /// The bars that stand side by side in one category, in order.
    let positions: [String]
    /// What the legend shows: the series marks are styled by.
    let legend: [(series: String, style: AnyShapeStyle)]

    /// Swift Charts' colors for series that name none.
    static let palette: [Color] = [.blue, .green, .orange, .purple, .red, .cyan, .yellow]

    init(marks: [ChartMark], axis: ChartAxisConfig) {
        self.marks = marks
        self.axis = axis
        var categories: [String] = [], seen: Set<String> = []
        var positions: [String] = [], series: [String] = axis.colors.map(\.series)
        for mark in marks {
            if case .category(let name)? = mark.x, seen.insert(name).inserted { categories.append(name) }
            if let position = mark.position, !positions.contains(position) { positions.append(position) }
            if mark.isStyledBySeries, !series.contains(mark.series) { series.append(mark.series) }
        }
        self.categories = categories
        self.positions = positions
        hasDates = marks.contains { $0.isDate }
        let colors = axis.colors
        let shown = Set(marks.filter(\.isStyledBySeries).map(\.series))
        legend = series.enumerated().compactMap { index, name in
            guard shown.contains(name) else { return nil }
            return (name, colors.first { $0.series == name }?.style ?? AnyShapeStyle(Self.palette[index % Self.palette.count]))
        }
        let indexes = Dictionary(uniqueKeysWithValues: categories.enumerated().map { ($1, Double($0)) })
        func number(_ coordinate: ChartCoordinate?) -> Double? {
            switch coordinate {
            case .number(let value)?: value
            case .category(let name)?: indexes[name]
            case nil: nil
            }
        }

        // Bars and areas at one x stand on each other, up from zero and down from it.
        struct Stack: Hashable { let kind: ChartMark.Kind; let x: ChartCoordinate?; let position: String? }
        var totals: [Stack: Double] = [:], heights: [Stack: (up: Double, down: Double)] = [:]
        for mark in marks where mark.stacking == .normalized {
            totals[Stack(kind: mark.kind, x: mark.x, position: mark.position), default: 0] += abs(number(mark.y) ?? 0)
        }
        var spans: [Int: (low: Double, high: Double)] = [:]
        for (index, mark) in marks.enumerated() where mark.kind == .bar || mark.kind == .area {
            guard var value = number(mark.y) else { continue }
            if let start = number(mark.yStart) { spans[index] = (start, value); continue }
            guard mark.stacking != .unstacked else { spans[index] = (0, value); continue }
            let stack = Stack(kind: mark.kind, x: mark.x, position: mark.position)
            if mark.stacking == .normalized, let total = totals[stack], total > 0 { value /= total }
            var height = heights[stack] ?? (0, 0)
            if value >= 0 { spans[index] = (height.up, height.up + value); height.up += value }
            else { spans[index] = (height.down, height.down + value); height.down += value }
            heights[stack] = height
        }
        self.spans = spans

        let xs = marks.compactMap { number($0.x) }
        var ys = marks.enumerated().compactMap { spans[$0] == nil && $1.kind != .sector ? number($1.y) : nil }
        for span in spans.values { ys.append(span.low); ys.append(span.high) }
        let xLow = xs.min() ?? 0, xHigh = xs.max() ?? 1
        let yLow = ys.min() ?? 0, yHigh = ys.max() ?? 1
        // Bars on a continuous axis need half a bar of room at each end.
        let isBars = marks.contains { $0.kind == .bar }
        let room = isBars && categories.isEmpty ? (xHigh > xLow ? (xHigh - xLow) / Double(max(1, Set(xs).count - 1)) / 2 : 0.5) : 0
        xDomain = axis.xDomain ?? (categories.isEmpty ? xLow - room...(xHigh > xLow ? xHigh : xLow + (room > 0 ? 0 : 1)) + room : -0.5...(Double(categories.count) - 0.5))
        let range = axis.yIncludesZero || !spans.isEmpty ? min(yLow, 0)...max(yHigh, 0) : yLow...yHigh
        yDomain = axis.yDomain ?? Self.niceDomain(range.upperBound > range.lowerBound ? range : range.lowerBound...range.lowerBound + 1)
    }

    static func niceDomain(_ range: ClosedRange<Double>) -> ClosedRange<Double> {
        let step = niceStep(range.upperBound - range.lowerBound)
        return (range.lowerBound / step).rounded(.down) * step...(range.upperBound / step).rounded(.up) * step
    }

    static func niceStep(_ span: Double, count: Int = 4) -> Double {
        guard span > 0 else { return 1 }
        let raw = span / Double(max(1, count))
        let magnitude = pow(10, floor(log10(raw)))
        let normalized = raw / magnitude
        let nice: Double = normalized < 1.5 ? 1 : normalized < 3 ? 2 : normalized < 7 ? 5 : 10
        return nice * magnitude
    }

    func value(_ coordinate: ChartCoordinate?) -> Double? {
        switch coordinate {
        case .number(let value)?: return value
        case .category(let name)?: return categories.firstIndex(of: name).map(Double.init)
        case nil: return nil
        }
    }

    func shading(_ mark: ChartMark) -> GraphicsContext.Shading {
        let series = mark.isStyledBySeries ? legend.first { $0.series == mark.series }?.style : nil
        return .style(mark.style ?? series ?? AnyShapeStyle(Color.accentColor))
    }

    /// Where an axis is marked: the values it was given, or round ones across its domain.
    private func ticks(_ marks: AxisMarks?, _ domain: ClosedRange<Double>) -> [Double] {
        if let values = marks?.values { return values.filter(domain.contains) }
        let count = max(1, (marks?.desiredCount ?? 5) - 1)
        let step = marks?.step ?? Self.niceStep(domain.upperBound - domain.lowerBound, count: count)
        guard step > 0 else { return [] }
        return Array(stride(from: (domain.lowerBound / step).rounded(.up) * step, through: domain.upperBound + step * 0.001, by: step))
    }

    func draw(in context: inout GraphicsContext, size: CGSize) {
        if marks.contains(where: { $0.kind == .sector }) { return drawSectors(in: &context, size: size) }
        let yAxis = axis.y ?? [AxisMarks(position: .trailing)]
        let xAxis = axis.x ?? [AxisMarks(position: .bottom)]
        let yLabelWidth: CGFloat = yAxis.isEmpty ? 0 : 34
        let xLabelHeight: CGFloat = xAxis.isEmpty ? 0 : 18
        let trailingLabels = yAxis.contains { $0.position == .trailing || $0.position == .automatic }
        let plot = CGRect(
            x: trailingLabels ? 0 : yLabelWidth, y: 4,
            width: max(1, size.width - yLabelWidth), height: max(1, size.height - xLabelHeight - 4)
        )
        func point(_ x: Double, _ y: Double) -> CGPoint {
            let xSpan = xDomain.upperBound - xDomain.lowerBound
            let ySpan = yDomain.upperBound - yDomain.lowerBound
            return CGPoint(
                x: plot.minX + CGFloat((x - xDomain.lowerBound) / (xSpan == 0 ? 1 : xSpan)) * plot.width,
                y: plot.maxY - CGFloat((y - yDomain.lowerBound) / (ySpan == 0 ? 1 : ySpan)) * plot.height
            )
        }
        let gridColor = GraphicsContext.Shading.color(Color.gray.opacity(0.3))
        let dashes = StrokeStyle(lineWidth: 0.5, dash: [2, 2])
        func line(_ from: CGPoint, _ to: CGPoint) -> Path {
            var path = Path()
            path.move(to: from)
            path.addLine(to: to)
            return path
        }
        func label(_ text: String) -> Text { Text(text).font(.caption2).foregroundColor(.secondary) }

        for tick in yAxis.isEmpty ? [] : ticks(yAxis.first, yDomain) {
            let y = point(xDomain.lowerBound, tick).y
            context.stroke(line(CGPoint(x: plot.minX, y: y), CGPoint(x: plot.maxX, y: y)), with: gridColor, style: dashes)
            if trailingLabels {
                context.draw(label(Self.format(tick)), at: CGPoint(x: plot.maxX + 4, y: y), anchor: .leading)
            } else {
                context.draw(label(Self.format(tick)), at: CGPoint(x: plot.minX - 4, y: y), anchor: .trailing)
            }
        }
        if !xAxis.isEmpty, !marks.isEmpty {
            if !categories.isEmpty {
                // Every category has a label while they fit, else every second one, every third…
                let widest = categories.map(\.count).max() ?? 0
                let every = max(1, Int((CGFloat(widest * 6 + 8) * CGFloat(categories.count) / plot.width).rounded(.up)))
                for index in stride(from: 0, to: categories.count, by: every) {
                    let x = point(Double(index), yDomain.lowerBound).x
                    context.draw(label(categories[index]), at: CGPoint(x: x, y: plot.maxY + 3), anchor: .top)
                }
            } else {
                let dates = hasDates && xAxis.first?.values == nil ? ChartDateTicks(xDomain, count: max(2, min(6, Int(plot.width / 70)))) : nil
                let values = dates?.values ?? ticks(xAxis.first, xDomain)
                for tick in values {
                    let x = point(tick, yDomain.lowerBound).x
                    context.stroke(line(CGPoint(x: x, y: plot.minY), CGPoint(x: x, y: plot.maxY + 4)), with: gridColor, style: dashes)
                    let text = dates?.label(tick) ?? (hasDates ? ChartDateTicks(xDomain, count: 4).label(tick) : Self.format(tick))
                    // A label at the end of the axis would be cut there.
                    guard x + CGFloat(text.count) * 6 + 3 <= size.width else { continue }
                    context.draw(label(text), at: CGPoint(x: x + 3, y: plot.maxY + 3), anchor: .topLeading)
                }
            }
        }

        // Series of continuous marks, in data order.
        var seriesOrder: [String] = []
        var groups: [String: [(index: Int, mark: ChartMark)]] = [:]
        for (index, mark) in marks.enumerated() where mark.kind == .line || mark.kind == .area {
            let key = "\(mark.kind)|\(mark.series)"
            if groups[key] == nil { seriesOrder.append(key) }
            groups[key, default: []].append((index, mark))
        }
        for key in seriesOrder {
            let group = groups[key]!.sorted { (value($0.mark.x) ?? 0) < (value($1.mark.x) ?? 0) }
            guard group.count > 1, let first = group.first?.mark else { continue }
            context.opacity = first.opacity
            if first.kind == .area {
                let edges = group.compactMap { item -> (top: CGPoint, bottom: CGPoint)? in
                    guard let x = value(item.mark.x), let span = spans[item.index] else { return nil }
                    return (point(x, span.high), point(x, span.low))
                }
                guard edges.count > 1 else { continue }
                var area = Self.curve(through: edges.map(\.top), method: first.interpolation)
                Self.addCurve(through: edges.reversed().map(\.bottom), method: first.interpolation, to: &area)
                area.closeSubpath()
                context.fill(area, with: shading(first))
            } else {
                let points = group.compactMap { item -> CGPoint? in
                    guard let x = value(item.mark.x), let y = value(item.mark.y) else { return nil }
                    return point(x, y)
                }
                guard points.count > 1 else { continue }
                context.stroke(Self.curve(through: points, method: first.interpolation), with: shading(first), style: first.lineStyle)
            }
        }

        // Discrete marks.
        let slots = categories.isEmpty ? max(1, Set(marks.compactMap { value($0.x) }).count) : categories.count
        let slot = plot.width / CGFloat(slots)
        let barWidth = max(1, slot * (positions.count > 1 ? 0.8 : 0.6))
        let yRange = yDomain
        for (index, mark) in marks.enumerated() {
            context.opacity = mark.opacity
            switch mark.kind {
            case .bar:
                guard let x = value(mark.x), let span = spans[index] else { continue }
                let from = point(x, min(max(span.low, yRange.lowerBound), yRange.upperBound))
                let to = point(x, min(max(span.high, yRange.lowerBound), yRange.upperBound))
                var width = max(1, mark.width.size(in: slot, automatic: barWidth))
                var middle = to.x
                if let position = mark.position, positions.count > 1, let place = positions.firstIndex(of: position) {
                    let part = width / CGFloat(positions.count)
                    middle += (CGFloat(place) + 0.5) * part - width / 2
                    width = max(1, part - 1)
                }
                let rect = CGRect(x: middle - width / 2, y: min(from.y, to.y), width: width, height: abs(from.y - to.y))
                context.fill(Path(roundedRect: rect, cornerRadius: min(mark.cornerRadius ?? 2, width / 2, rect.height / 2)), with: shading(mark))
            case .point:
                guard let x = value(mark.x), let y = value(mark.y) else { continue }
                let center = point(x, y), side = max(2, sqrt(mark.symbolArea))
                context.fill(Path(ellipseIn: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)), with: shading(mark))
            case .rule:
                var style = mark.lineStyle
                if style.lineWidth == 2 { style.lineWidth = 1 }
                if let y = value(mark.y) {
                    let at = point(xDomain.lowerBound, y).y
                    context.stroke(line(CGPoint(x: plot.minX, y: at), CGPoint(x: plot.maxX, y: at)), with: shading(mark), style: style)
                } else if let x = value(mark.x) {
                    let at = point(x, yDomain.lowerBound).x
                    context.stroke(line(CGPoint(x: at, y: plot.minY), CGPoint(x: at, y: plot.maxY)), with: shading(mark), style: style)
                }
            case .line, .area, .sector:
                break
            }
        }
        context.opacity = 1
    }

    /// A pie, or a donut when its sectors leave the middle empty: clockwise from the top.
    private func drawSectors(in context: inout GraphicsContext, size: CGSize) {
        let sectors = marks.filter { $0.kind == .sector }
        let total = sectors.reduce(0) { $0 + max(0, value($1.y) ?? 0) }
        guard total > 0 else { return }
        let full = min(size.width, size.height) / 2
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        var angle = -Double.pi / 2
        for mark in sectors {
            let sweep = max(0, value(mark.y) ?? 0) / total * 2 * .pi
            defer { angle += sweep }
            guard sweep > 0 else { continue }
            let outer = mark.outerRadius.size(in: full, automatic: full)
            let inner = mark.innerRadius.size(in: full, automatic: 0)
            context.opacity = mark.opacity
            // The inset is a distance, the same along the whole edge: a smaller angle further out.
            let inset = sectors.count > 1 ? Double(mark.angularInset) : 0
            let path = Self.sector(center: center, inner: inner, outer: outer, from: angle, to: angle + sweep, inset: inset)
            context.fill(path, with: shading(mark))
        }
        context.opacity = 1
    }

    static func sector(center: CGPoint, inner: CGFloat, outer: CGFloat, from: Double, to: Double, inset: Double) -> Path {
        func at(_ radius: CGFloat, _ angle: Double) -> CGPoint {
            CGPoint(x: center.x + radius * CGFloat(cos(angle)), y: center.y + radius * CGFloat(sin(angle)))
        }
        let half = (to - from) / 2
        let outerCut = min(half * 0.9, inset / Double(max(outer, 1)))
        let innerCut = inner > 0 ? min(half * 0.9, inset / Double(inner)) : 0
        var path = Path()
        func arc(_ radius: CGFloat, _ start: Double, _ end: Double) {
            let steps = max(2, Int((abs(end - start) * Double(radius) / 3).rounded(.up)))
            for step in 0...steps { 
                let to = at(radius, start + (end - start) * Double(step) / Double(steps))
                if path.isEmpty { path.move(to: to) } else { path.addLine(to: to) }
            }
        }
        arc(outer, from + outerCut, to - outerCut)
        if inner > 0 {
            arc(inner, to - innerCut, from + innerCut)
        } else {
            // The slices of a pie start as far from the middle as they stand apart.
            let apart = half < .pi / 2 ? CGFloat(min(inset / max(sin(half), 0.05), Double(outer) / 2)) : CGFloat(inset)
            path.addLine(to: at(apart, from + half))
        }
        path.closeSubpath()
        return path
    }

    static func format(_ value: Double) -> String {
        for (size, unit) in [(1e9, "B"), (1e6, "M"), (1e4, "K")] where abs(value) >= size {
            return short(value / (unit == "K" ? 1e3 : size)) + unit
        }
        return short(value)
    }

    private static func short(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: abs(value) < 0.1 ? "%.3f" : abs(value) < 1 ? "%.2f" : "%.1f", value)
    }

    /// Straight segments, or a Catmull-Rom spline for smooth interpolation methods.
    static func curve(through points: [CGPoint], method: InterpolationMethod) -> Path {
        var path = Path()
        addCurve(through: points, method: method, to: &path)
        return path
    }

    /// Continues `path` along the points, with a line to the first one unless the path starts there.
    static func addCurve(through points: [CGPoint], method: InterpolationMethod, to path: inout Path) {
        if path.isEmpty { path.move(to: points[0]) } else { path.addLine(to: points[0]) }
        switch method {
        case .catmullRom, .cardinal, .monotone:
            for index in 0..<(points.count - 1) {
                let p0 = points[max(index - 1, 0)], p1 = points[index], p2 = points[index + 1], p3 = points[min(index + 2, points.count - 1)]
                let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
                let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                path.addCurve(to: p2, control1: c1, control2: c2)
            }
        case .stepStart, .stepCenter, .stepEnd:
            for index in 1..<points.count {
                path.addLine(to: CGPoint(x: points[index].x, y: points[index - 1].y))
                path.addLine(to: points[index])
            }
        case .linear:
            for point in points.dropFirst() { path.addLine(to: point) }
        }
    }
}

/// Round times across a range of dates (whole minutes, hours, days, months or years), and how they read.
struct ChartDateTicks {
    let values: [Double]
    private let formatter: DateFormatter

    init(_ domain: ClosedRange<Double>, count: Int) {
        let steps: [(seconds: Double, unit: Calendar.Component, every: Int, format: String)] = [
            (1, .second, 1, "jms"), (5, .second, 5, "jms"), (15, .second, 15, "jms"), (30, .second, 30, "jms"),
            (60, .minute, 1, "jm"), (300, .minute, 5, "jm"), (900, .minute, 15, "jm"), (1800, .minute, 30, "jm"),
            (3600, .hour, 1, "j"), (10800, .hour, 3, "j"), (21600, .hour, 6, "j"), (43200, .hour, 12, "j"),
            (86400, .day, 1, "MMMd"), (172_800, .day, 2, "MMMd"), (604_800, .day, 7, "MMMd"), (1_209_600, .day, 14, "MMMd"),
            (2_629_800, .month, 1, "MMM"), (7_889_400, .month, 3, "MMMyyyy"), (31_557_600, .year, 1, "yyyy"),
            (157_788_000, .year, 5, "yyyy"), (315_576_000, .year, 10, "yyyy"),
        ]
        let span = domain.upperBound - domain.lowerBound
        let step = steps.first { span / $0.seconds <= Double(count) } ?? steps[steps.count - 1]
        let calendar = Calendar.current
        let start = Date(timeIntervalSinceReferenceDate: domain.lowerBound)
        // From the last whole one before the range: midnight for hours and days, January for months and years.
        let whole: Set<Calendar.Component> = switch step.unit {
        case .second, .minute: [.year, .month, .day, .hour]
        case .hour: [.year, .month, .day]
        case .day: [.year, .month]
        default: [.year]
        }
        var values: [Double] = []
        if let origin = calendar.date(from: calendar.dateComponents(whole, from: start)) {
            for index in 0..<2000 {
                guard let next = calendar.date(byAdding: step.unit, value: step.every * index, to: origin) else { break }
                let time = next.timeIntervalSinceReferenceDate
                if time > domain.upperBound { break }
                if time >= domain.lowerBound { values.append(time) }
            }
        }
        self.values = values
        formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(step.format)
    }

    func label(_ value: Double) -> String { formatter.string(from: Date(timeIntervalSinceReferenceDate: value)) }
}
