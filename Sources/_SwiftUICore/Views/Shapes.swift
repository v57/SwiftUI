import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Path

public struct Path: Equatable, Sendable {
    public enum Element: Equatable, Sendable {
        case move(to: CGPoint)
        case line(to: CGPoint)
        case quadCurve(to: CGPoint, control: CGPoint)
        case curve(to: CGPoint, control1: CGPoint, control2: CGPoint)
        case closeSubpath
    }

    public private(set) var elements: [Element] = []

    public init() {}

    public init(_ rect: CGRect) {
        addRect(rect)
    }

    public init(roundedRect rect: CGRect, cornerRadius: CGFloat, style: RoundedCornerStyle = .continuous) {
        addRoundedRect(in: rect, cornerSize: CGSize(width: cornerRadius, height: cornerRadius), style: style)
    }

    public init(ellipseIn rect: CGRect) {
        addEllipse(in: rect)
    }

    public init(_ build: (inout Path) -> Void) {
        build(&self)
    }

    public var isEmpty: Bool { elements.isEmpty }
    public func forEach(_ body: (Element) -> Void) { elements.forEach(body) }

    public mutating func move(to point: CGPoint) { elements.append(.move(to: point)) }
    public mutating func addLine(to point: CGPoint) { elements.append(.line(to: point)) }
    public mutating func addQuadCurve(to point: CGPoint, control: CGPoint) { elements.append(.quadCurve(to: point, control: control)) }
    public mutating func addCurve(to point: CGPoint, control1: CGPoint, control2: CGPoint) {
        elements.append(.curve(to: point, control1: control1, control2: control2))
    }
    public mutating func closeSubpath() { elements.append(.closeSubpath) }

    public mutating func addLines(_ points: [CGPoint]) {
        guard let first = points.first else { return }
        move(to: first)
        for point in points.dropFirst() { addLine(to: point) }
    }

    public mutating func addRect(_ rect: CGRect) {
        move(to: CGPoint(x: rect.minX, y: rect.minY))
        addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        closeSubpath()
    }

    public mutating func addRoundedRect(in rect: CGRect, cornerSize: CGSize, style: RoundedCornerStyle, transform: CGAffineTransform = .identity) {
        // Elsewhere corners are circular whatever the style.
        #if os(iOS)
        if style == .continuous, cornerSize.width == cornerSize.height, cornerSize.width > 0, rect.width > 0, rect.height > 0 {
            let radius = min(cornerSize.width, rect.width / 2, rect.height / 2)
            return addContinuousRect(in: rect, radii: RectangleCornerRadii(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius))
        }
        #endif
        addRoundedRect(in: rect, cornerSize: cornerSize)
    }

    #if os(iOS)
    /// Corners as the system's continuous ones: each starts 1.53 radii from the corner and bends in slowly. Where a side
    /// is too short for that, its ends go over to the circle's, so a capsule's are round.
    mutating func addContinuousRect(in rect: CGRect, radii: RectangleCornerRadii) {
        let reach: CGFloat = 1.52866483
        /// How far from circular (0) to continuous (1) the end of a side `length` long is.
        func smoothness(_ length: CGFloat, _ radius: CGFloat, _ other: CGFloat) -> CGFloat {
            let total = radius + other
            guard total > 0 else { return 1 }
            return min(1, max(0, (length / total - 1) / (reach - 1)))
        }
        func mix(_ circular: CGFloat, _ continuous: CGFloat, _ t: CGFloat) -> CGFloat { circular + (continuous - circular) * t }
        /// A corner at `corner`: `from` and `to` are the unit vectors along the sides it joins, away from it.
        func add(_ corner: CGPoint, _ from: CGVector, _ to: CGVector, _ radius: CGFloat, _ first: CGFloat, _ second: CGFloat) {
            func point(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
                CGPoint(x: corner.x + (from.dx * along + to.dx * across) * radius, y: corner.y + (from.dy * along + to.dy * across) * radius)
            }
            guard radius > 0 else { return addLine(to: corner) }
            addLine(to: point(mix(1, reach, first), 0))
            addCurve(to: point(mix(0.6319, 0.63149399, first), mix(0.0702, 0.07491100, first)),
                     control1: point(mix(0.8741, 1.08849323, first), 0),
                     control2: point(mix(0.7490, 0.86840689, first), mix(0.0239, 0, first)))
            addCurve(to: point(mix(0.0702, 0.07491100, second), mix(0.6319, 0.63149399, second)),
                     control1: point(mix(0.3752, 0.37282392, first), mix(0.1718, 0.16905899, first)),
                     control2: point(mix(0.1718, 0.16905899, second), mix(0.3752, 0.37282392, second)))
            addCurve(to: point(0, mix(1, reach, second)),
                     control1: point(mix(0.0239, 0, second), mix(0.7490, 0.86840689, second)),
                     control2: point(0, mix(0.8741, 1.08849323, second)))
        }
        let left = CGVector(dx: -1, dy: 0), right = CGVector(dx: 1, dy: 0), up = CGVector(dx: 0, dy: -1), down = CGVector(dx: 0, dy: 1)
        let r = radii
        let top = smoothness(rect.width, r.topLeading, r.topTrailing), bottom = smoothness(rect.width, r.bottomLeading, r.bottomTrailing)
        let leading = smoothness(rect.height, r.topLeading, r.bottomLeading), trailing = smoothness(rect.height, r.topTrailing, r.bottomTrailing)
        // Like Apple's, from the middle of the trailing side, downwards (what `trim` starts from).
        move(to: CGPoint(x: rect.maxX, y: rect.midY))
        add(CGPoint(x: rect.maxX, y: rect.maxY), up, left, r.bottomTrailing, trailing, bottom)
        add(CGPoint(x: rect.minX, y: rect.maxY), right, up, r.bottomLeading, bottom, leading)
        add(CGPoint(x: rect.minX, y: rect.minY), down, right, r.topLeading, leading, top)
        add(CGPoint(x: rect.maxX, y: rect.minY), left, down, r.topTrailing, top, trailing)
        closeSubpath()
    }
    #endif

    public mutating func addRoundedRect(in rect: CGRect, cornerSize: CGSize) {
        var rx = min(cornerSize.width, rect.width / 2)
        var ry = min(cornerSize.height, rect.height / 2)
        // Round corners stay round: a radius larger than the rectangle gives a capsule, not an ellipse.
        if cornerSize.width == cornerSize.height { rx = min(rx, ry); ry = rx }
        guard rx > 0, ry > 0 else { return addRect(rect) }
        let k: CGFloat = 0.5523 // circle approximation constant
        // Like Apple's, from the middle of the trailing side, downwards (what `trim` starts from).
        move(to: CGPoint(x: rect.maxX, y: rect.midY))
        addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - ry))
        addCurve(to: CGPoint(x: rect.maxX - rx, y: rect.maxY), control1: CGPoint(x: rect.maxX, y: rect.maxY - ry + ry * k), control2: CGPoint(x: rect.maxX - rx + rx * k, y: rect.maxY))
        addLine(to: CGPoint(x: rect.minX + rx, y: rect.maxY))
        addCurve(to: CGPoint(x: rect.minX, y: rect.maxY - ry), control1: CGPoint(x: rect.minX + rx - rx * k, y: rect.maxY), control2: CGPoint(x: rect.minX, y: rect.maxY - ry + ry * k))
        addLine(to: CGPoint(x: rect.minX, y: rect.minY + ry))
        addCurve(to: CGPoint(x: rect.minX + rx, y: rect.minY), control1: CGPoint(x: rect.minX, y: rect.minY + ry - ry * k), control2: CGPoint(x: rect.minX + rx - rx * k, y: rect.minY))
        addLine(to: CGPoint(x: rect.maxX - rx, y: rect.minY))
        addCurve(to: CGPoint(x: rect.maxX, y: rect.minY + ry), control1: CGPoint(x: rect.maxX - rx + rx * k, y: rect.minY), control2: CGPoint(x: rect.maxX, y: rect.minY + ry - ry * k))
        closeSubpath()
    }

    public mutating func addEllipse(in rect: CGRect) {
        addRoundedRect(in: rect, cornerSize: CGSize(width: rect.width / 2, height: rect.height / 2))
    }

    public mutating func addArc(center: CGPoint, radius: CGFloat, startAngle: Angle, endAngle: Angle, clockwise: Bool) {
        // Approximated with line segments (SwiftUI's y-down "clockwise" convention).
        var start = startAngle.radians
        var end = endAngle.radians
        if clockwise {
            while end > start { end -= 2 * .pi }
        } else {
            while end < start { end += 2 * .pi }
        }
        let segments = max(4, Int(abs(end - start) / (.pi / 16)))
        for index in 0...segments {
            let angle = start + (end - start) * Double(index) / Double(segments)
            let point = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            if index == 0 && elements.isEmpty { move(to: point) } else { addLine(to: point) }
        }
        start = end
    }

    public mutating func addPath(_ path: Path) { elements.append(contentsOf: path.elements) }

    public var boundingRect: CGRect {
        var points: [CGPoint] = []
        for element in elements {
            switch element {
            case .move(let p), .line(let p): points.append(p)
            case let .quadCurve(p, c): points += [p, c]
            case let .curve(p, c1, c2): points += [p, c1, c2]
            case .closeSubpath: break
            }
        }
        guard let first = points.first else { return .zero }
        var rect = CGRect(origin: first, size: .zero)
        for point in points.dropFirst() { rect = rect.union(CGRect(origin: point, size: .zero)) }
        return rect
    }

    public func applying(_ transform: CGAffineTransform) -> Path {
        func map(_ p: CGPoint) -> CGPoint { p.applying(transform) }
        var copy = Path()
        copy.elements = elements.map {
            switch $0 {
            case .move(let p): return .move(to: map(p))
            case .line(let p): return .line(to: map(p))
            case let .quadCurve(p, c): return .quadCurve(to: map(p), control: map(c))
            case let .curve(p, c1, c2): return .curve(to: map(p), control1: map(c1), control2: map(c2))
            case .closeSubpath: return .closeSubpath
            }
        }
        return copy
    }

    /// Polyline approximation (curves subdivided), grouped by subpath.
    func flattened() -> [[CGPoint]] {
        var subpaths: [[CGPoint]] = []
        var current: [CGPoint] = []
        var start = CGPoint.zero
        func last() -> CGPoint { current.last ?? start }
        for element in elements {
            switch element {
            case .move(let p):
                if current.count > 1 { subpaths.append(current) }
                current = [p]
                start = p
            case .line(let p):
                current.append(p)
            case let .quadCurve(p, c):
                let p0 = last()
                for step in 1...12 {
                    let t = CGFloat(step) / 12
                    let x = (1 - t) * (1 - t) * p0.x + 2 * (1 - t) * t * c.x + t * t * p.x
                    let y = (1 - t) * (1 - t) * p0.y + 2 * (1 - t) * t * c.y + t * t * p.y
                    current.append(CGPoint(x: x, y: y))
                }
            case let .curve(p, c1, c2):
                let p0 = last()
                for step in 1...16 {
                    let t = CGFloat(step) / 16
                    let u = 1 - t
                    let x = u * u * u * p0.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * p.x
                    let y = u * u * u * p0.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * p.y
                    current.append(CGPoint(x: x, y: y))
                }
            case .closeSubpath:
                current.append(start)
            }
        }
        if current.count > 1 { subpaths.append(current) }
        return subpaths
    }

    /// The portion of the path between fractions `from` and `to` of its length.
    public func trimmedPath(from: CGFloat, to: CGFloat) -> Path {
        let from = max(0, min(1, from)), to = max(0, min(1, to))
        guard to > from else { return Path() }
        if from == 0, to == 1 { return self }
        let polylines = flattened()
        func length(_ a: CGPoint, _ b: CGPoint) -> CGFloat { ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot() }
        let total = polylines.reduce(CGFloat(0)) { sum, line in sum + zip(line, line.dropFirst()).reduce(0) { $0 + length($1.0, $1.1) } }
        guard total > 0 else { return Path() }
        let startDistance = from * total, endDistance = to * total
        var result = Path()
        var travelled: CGFloat = 0
        for line in polylines {
            var started = false
            for (a, b) in zip(line, line.dropFirst()) {
                let segment = length(a, b)
                let segStart = travelled, segEnd = travelled + segment
                travelled = segEnd
                guard segEnd >= startDistance, segStart <= endDistance, segment > 0 else { continue }
                let t0 = max(0, (startDistance - segStart) / segment)
                let t1 = min(1, (endDistance - segStart) / segment)
                let p0 = CGPoint(x: a.x + (b.x - a.x) * t0, y: a.y + (b.y - a.y) * t0)
                let p1 = CGPoint(x: a.x + (b.x - a.x) * t1, y: a.y + (b.y - a.y) * t1)
                if !started {
                    result.move(to: p0)
                    started = true
                }
                result.addLine(to: p1)
            }
        }
        return result
    }

    public func offsetBy(dx: CGFloat, dy: CGFloat) -> Path {
        func shift(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + dx, y: p.y + dy) }
        var copy = Path()
        copy.elements = elements.map {
            switch $0 {
            case .move(let p): return .move(to: shift(p))
            case .line(let p): return .line(to: shift(p))
            case let .quadCurve(p, c): return .quadCurve(to: shift(p), control: shift(c))
            case let .curve(p, c1, c2): return .curve(to: shift(p), control1: shift(c1), control2: shift(c2))
            case .closeSubpath: return .closeSubpath
            }
        }
        return copy
    }
}

// MARK: - Shape

@MainActor @preconcurrency
public protocol Shape: View, Animatable {
    func path(in rect: CGRect) -> Path
    func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize
}

/// Shapes that can be inset (needed by `strokeBorder`).
@MainActor @preconcurrency
public protocol InsettableShape: Shape {
    associatedtype InsetShape: InsettableShape
    func inset(by amount: CGFloat) -> InsetShape
}

extension Shape {
    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    public var body: _ShapeView<Self, ForegroundStyle> { _ShapeView(shape: self, style: ForegroundStyle(), stroke: nil) }

    public func fill<S: ShapeStyle>(_ style: S, style fillStyle: FillStyle = FillStyle()) -> _ShapeView<Self, S> {
        _ShapeView(shape: self, style: style, stroke: nil)
    }

    public func fill(style fillStyle: FillStyle = FillStyle()) -> _ShapeView<Self, ForegroundStyle> {
        _ShapeView(shape: self, style: ForegroundStyle(), stroke: nil)
    }

    public func stroke<S: ShapeStyle>(_ style: S, lineWidth: CGFloat = 1) -> _ShapeView<Self, S> {
        _ShapeView(shape: self, style: style, stroke: StrokeStyle(lineWidth: lineWidth))
    }

    public func stroke<S: ShapeStyle>(_ style: S, style strokeStyle: StrokeStyle) -> _ShapeView<Self, S> {
        _ShapeView(shape: self, style: style, stroke: strokeStyle)
    }

    /// The outline of the line along the shape: a shape itself, to trim, fill or clip with.
    public func stroke(lineWidth: CGFloat = 1) -> _StrokedShape<Self> { _StrokedShape(base: self, style: StrokeStyle(lineWidth: lineWidth)) }
    public func stroke(style strokeStyle: StrokeStyle) -> _StrokedShape<Self> { _StrokedShape(base: self, style: strokeStyle) }

    public func trim(from: CGFloat = 0, to: CGFloat = 1) -> _TrimmedShape<Self> { _TrimmedShape(base: self, from: from, to: to) }
    public func offset(_ offset: CGSize) -> _OffsetShape<Self> { _OffsetShape(base: self, offset: offset) }
    public func offset(x: CGFloat = 0, y: CGFloat = 0) -> _OffsetShape<Self> { _OffsetShape(base: self, offset: CGSize(width: x, height: y)) }
    public func rotation(_ angle: Angle, anchor: UnitPoint = .center) -> _RotatedShape<Self> { _RotatedShape(base: self, angle: angle, anchor: anchor) }
    public func scale(_ scale: CGFloat, anchor: UnitPoint = .center) -> _ScaledShape<Self> { _ScaledShape(base: self, scale: CGSize(width: scale, height: scale), anchor: anchor) }
    public func scale(x: CGFloat = 1, y: CGFloat = 1, anchor: UnitPoint = .center) -> _ScaledShape<Self> { _ScaledShape(base: self, scale: CGSize(width: x, height: y), anchor: anchor) }
}

extension Shape {
    public func strokeBorder<S: ShapeStyle>(_ style: S, lineWidth: CGFloat = 1) -> _ShapeView<_InsetShape<Self>, S> {
        _ShapeView(shape: _InsetShape(base: self, inset: lineWidth / 2), style: style, stroke: StrokeStyle(lineWidth: lineWidth))
    }

    public func strokeBorder(lineWidth: CGFloat = 1) -> _ShapeView<_InsetShape<Self>, ForegroundStyle> {
        _ShapeView(shape: _InsetShape(base: self, inset: lineWidth / 2), style: ForegroundStyle(), stroke: StrokeStyle(lineWidth: lineWidth))
    }

    public func strokeBorder<S: ShapeStyle>(_ style: S, style strokeStyle: StrokeStyle) -> _ShapeView<_InsetShape<Self>, S> {
        _ShapeView(shape: _InsetShape(base: self, inset: strokeStyle.lineWidth / 2), style: style, stroke: strokeStyle)
    }
}

extension Shape {
    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let shapeView = view.project(inputs) { _ShapeView(shape: $0, style: ForegroundStyle(), stroke: nil) }
        return _ShapeView<Self, ForegroundStyle>._makeView(view: shapeView, inputs: inputs)
    }

    public static func _makeViewList(view: _GraphValue<Self>, inputs: _ViewListInputs) -> _ViewListOutputs {
        .unary(view: view, inputs: inputs)
    }
}

public struct _InsetShape<Base: Shape>: InsettableShape {
    let base: Base
    let inset: CGFloat
    public func path(in rect: CGRect) -> Path {
        if let rounded = base as? RoundedRectangle {
            return RoundedRectangle(cornerSize: CGSize(width: max(0, rounded.cornerSize.width - inset), height: max(0, rounded.cornerSize.height - inset)), style: rounded.style).path(in: rect.insetBy(dx: inset, dy: inset))
        }
        return base.path(in: rect.insetBy(dx: inset, dy: inset))
    }
    public func inset(by amount: CGFloat) -> _InsetShape<Base> { _InsetShape(base: base, inset: inset + amount) }
}

extension Shape {
    public func inset(by amount: CGFloat) -> _InsetShape<Self> { _InsetShape(base: self, inset: amount) }
}

public struct _StrokedShape<Base: Shape>: Shape {
    var base: Base
    let style: StrokeStyle
    public func path(in rect: CGRect) -> Path { base.path(in: rect).strokedPath(style) }
    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { base.sizeThatFits(proposal) }
    public var animatableData: Base.AnimatableData {
        get { base.animatableData }
        set { base.animatableData = newValue }
    }

    /// Shown as it is, it is a line the backend draws.
    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        _ShapeView<Base, ForegroundStyle>._makeView(
            view: view.project(inputs) { _ShapeView(shape: $0.base, style: ForegroundStyle(), stroke: $0.style) }, inputs: inputs)
    }
}

public struct _TrimmedShape<Base: Shape>: Shape {
    let base: Base
    var from: CGFloat
    var to: CGFloat
    public func path(in rect: CGRect) -> Path { base.path(in: rect).trimmedPath(from: from, to: to) }
    public var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(from, to) }
        set { (from, to) = (newValue.first, newValue.second) }
    }
}

public struct _OffsetShape<Base: Shape>: Shape {
    let base: Base
    let offset: CGSize
    public func path(in rect: CGRect) -> Path { base.path(in: rect).offsetBy(dx: offset.width, dy: offset.height) }
}

public struct _RotatedShape<Base: Shape>: Shape {
    let base: Base
    let angle: Angle
    let anchor: UnitPoint
    public func path(in rect: CGRect) -> Path {
        let ax = rect.minX + anchor.x * rect.width, ay = rect.minY + anchor.y * rect.height
        let transform = CGAffineTransform(translationX: ax, y: ay).rotated(by: CGFloat(angle.radians)).translatedBy(x: -ax, y: -ay)
        return base.path(in: rect).applying(transform)
    }
}

public struct _ScaledShape<Base: Shape>: Shape {
    let base: Base
    let scale: CGSize
    let anchor: UnitPoint
    public func path(in rect: CGRect) -> Path {
        let ax = rect.minX + anchor.x * rect.width, ay = rect.minY + anchor.y * rect.height
        let transform = CGAffineTransform(translationX: ax, y: ay).scaledBy(x: scale.width, y: scale.height).translatedBy(x: -ax, y: -ay)
        return base.path(in: rect).applying(transform)
    }
}

/// Type-erased shape.
public struct AnyShape: Shape {
    let make: @MainActor (CGRect) -> Path
    public init<S: Shape>(_ shape: S) { make = { shape.path(in: $0) } }
    public func path(in rect: CGRect) -> Path { make(rect) }
}

extension Path: Shape {
    public func path(in rect: CGRect) -> Path { self }
}

/// Primitive view that renders a shape.
public struct _ShapeView<S: Shape, Style: ShapeStyle>: View {
    let shape: S
    let style: Style
    let stroke: StrokeStyle?

    public var body: Never { primitiveBody(Self.self) }

    public static func _makeView(view: _GraphValue<Self>, inputs: _ViewInputs) -> _ViewOutputs {
        let inputs = inputs.with(path: typeName(S.self))
        let environment = inputs.environment
        let geometry = inputs.geometry
        // Animatable shapes (trim, custom animatableData) interpolate per frame.
        // Layout measures the target shape; drawing uses the animated one (the same attribute when
        // the shape doesn't animate).
        let layoutShape = Attribute<S>(inputs.subgraph) { view.attribute.value.shape }
        let shape = animatedIfNeeded(layoutShape, host: inputs.host, scope: inputs.animationScope, subgraph: inputs.subgraph)
        inputs.makeLeafPlatformNode { () -> RenderContent in
            let shapeView = view.attribute.value
            let size = geometry.value.size
            let paint = shapeView.style._resolvePaint(in: environment.value)
            var path = shape.value.path(in: CGRect(origin: .zero, size: size))
            if shape.value is ContainerRelativeShape || (shape.value as? _InsetShape<ContainerRelativeShape>) != nil,
               let container = environment.value._containerShape {
                let inset = (shape.value as? _InsetShape<ContainerRelativeShape>)?.inset ?? 0
                path = container(CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset))
            }
            var gradient: ResolvedGradient?
            var color: Color.Resolved?
            switch paint {
            case .color(let c): color = c
            case .gradient(let g): gradient = g
            }
            let shadow = shapeView.style._resolveShadow(in: environment.value)
            #if os(iOS)
            if shapeView.stroke == nil, var backdrop = shapeView.style._resolveBackdrop(in: environment.value) {
                backdrop.corners = _cornerRadii(of: shape.value, size: size)
                var resolved = ResolvedShape(path: path, fill: nil, stroke: nil, lineWidth: 0, shadow: shadow, pathSize: size)
                resolved.backdrop = backdrop
                return .shape(resolved)
            }
            #endif
            if let stroke = shapeView.stroke {
                return .shape(ResolvedShape(path: path, fill: nil, stroke: color, lineWidth: stroke.lineWidth, gradient: gradient, strokeStyle: stroke, shadow: shadow, pathSize: size))
            }
            return .shape(ResolvedShape(path: path, fill: color, stroke: nil, lineWidth: 0, gradient: gradient, shadow: shadow, pathSize: size))
        }
        let tracer = inputs.tracer
        let path = inputs.path
        let layout = inputs.makeLayoutAttribute { ShapeLayoutComputer(shape: layoutShape.value, path: path, tracer: tracer) }
        return _ViewOutputs(layout: layout)
    }
}

#if os(iOS)
/// The corners of a shape that is a rounded rectangle: effects draw those themselves, other shapes need a mask.
func _cornerRadii(of shape: any Shape, size: CGSize) -> RectangleCornerRadii? {
    func uniform(_ radius: CGFloat) -> RectangleCornerRadii {
        let radius = min(radius, size.width / 2, size.height / 2)
        return RectangleCornerRadii(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius)
    }
    switch shape {
    case is Rectangle: return RectangleCornerRadii()
    case is Capsule: return uniform(.infinity)
    case is Circle where abs(size.width - size.height) < 0.5: return uniform(.infinity)
    case let shape as RoundedRectangle where shape.cornerSize.width == shape.cornerSize.height: return uniform(shape.cornerSize.width)
    case let shape as UnevenRoundedRectangle: return shape.cornerRadii
    case let shape as ConcentricRectangle: return shape.corners
    default: return nil
    }
}
#endif

final class ShapeLayoutComputer<S: Shape>: LayoutComputer {
    let shape: S
    init(shape: S, path: ViewPath, tracer: UpdateTracer) {
        self.shape = shape
        super.init(path: path, tracer: tracer)
    }

    override func computeSize(_ proposal: ProposedViewSize) -> CGSize { shape.sizeThatFits(proposal) }

    override func isEquivalent(to other: LayoutComputer) -> Bool {
        guard let other = other as? ShapeLayoutComputer<S> else { return false }
        return GraphComparison.isIdentical(other.shape, shape)
    }
}

public struct Rectangle: InsettableShape {
    public init() {}
    public func path(in rect: CGRect) -> Path { Path(rect) }
    public func inset(by amount: CGFloat) -> _InsetShape<Rectangle> { _InsetShape(base: self, inset: amount) }
}

public struct RoundedRectangle: InsettableShape {
    public var cornerSize: CGSize
    public var style: RoundedCornerStyle
    public init(cornerRadius: CGFloat, style: RoundedCornerStyle = .continuous) {
        cornerSize = CGSize(width: cornerRadius, height: cornerRadius)
        self.style = style
    }
    public init(cornerSize: CGSize, style: RoundedCornerStyle = .continuous) {
        self.cornerSize = cornerSize
        self.style = style
    }
    public func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRoundedRect(in: rect, cornerSize: cornerSize, style: style)
        return path
    }
    public var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(cornerSize.width, cornerSize.height) }
        set { cornerSize = CGSize(width: newValue.first, height: newValue.second) }
    }
    public func inset(by amount: CGFloat) -> _InsetShape<RoundedRectangle> { _InsetShape(base: self, inset: amount) }
}

public struct UnevenRoundedRectangle: Shape {
    public var cornerRadii: RectangleCornerRadii
    public var style: RoundedCornerStyle
    public init(cornerRadii: RectangleCornerRadii, style: RoundedCornerStyle = .continuous) {
        self.cornerRadii = cornerRadii
        self.style = style
    }
    public init(topLeadingRadius: CGFloat = 0, bottomLeadingRadius: CGFloat = 0, bottomTrailingRadius: CGFloat = 0, topTrailingRadius: CGFloat = 0, style: RoundedCornerStyle = .continuous) {
        cornerRadii = RectangleCornerRadii(topLeading: topLeadingRadius, bottomLeading: bottomLeadingRadius, bottomTrailing: bottomTrailingRadius, topTrailing: topTrailingRadius)
        self.style = style
    }
    public func path(in rect: CGRect) -> Path {
        let r = cornerRadii
        #if os(iOS)
        if style == .continuous, rect.width > 0, rect.height > 0 {
            var path = Path()
            // Radii that don't fit their side share it.
            let sides = [(rect.width, r.topLeading + r.topTrailing), (rect.width, r.bottomLeading + r.bottomTrailing),
                         (rect.height, r.topLeading + r.bottomLeading), (rect.height, r.topTrailing + r.bottomTrailing)]
            let scale = sides.reduce(1) { min($0, $1.1 > 0 ? $1.0 / $1.1 : 1) }
            path.addContinuousRect(in: rect, radii: RectangleCornerRadii(
                topLeading: r.topLeading * scale, bottomLeading: r.bottomLeading * scale, bottomTrailing: r.bottomTrailing * scale, topTrailing: r.topTrailing * scale))
            return path
        }
        #endif
        let k: CGFloat = 0.5523
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + r.topLeading, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r.topTrailing, y: rect.minY))
        path.addCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r.topTrailing), control1: CGPoint(x: rect.maxX - r.topTrailing * (1 - k), y: rect.minY), control2: CGPoint(x: rect.maxX, y: rect.minY + r.topTrailing * (1 - k)))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r.bottomTrailing))
        path.addCurve(to: CGPoint(x: rect.maxX - r.bottomTrailing, y: rect.maxY), control1: CGPoint(x: rect.maxX, y: rect.maxY - r.bottomTrailing * (1 - k)), control2: CGPoint(x: rect.maxX - r.bottomTrailing * (1 - k), y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r.bottomLeading, y: rect.maxY))
        path.addCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r.bottomLeading), control1: CGPoint(x: rect.minX + r.bottomLeading * (1 - k), y: rect.maxY), control2: CGPoint(x: rect.minX, y: rect.maxY - r.bottomLeading * (1 - k)))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r.topLeading))
        path.addCurve(to: CGPoint(x: rect.minX + r.topLeading, y: rect.minY), control1: CGPoint(x: rect.minX, y: rect.minY + r.topLeading * (1 - k)), control2: CGPoint(x: rect.minX + r.topLeading * (1 - k), y: rect.minY))
        path.closeSubpath()
        return path
    }
}

public struct RectangleCornerRadii: Hashable, Sendable {
    public var topLeading, bottomLeading, bottomTrailing, topTrailing: CGFloat
    public init(topLeading: CGFloat = 0, bottomLeading: CGFloat = 0, bottomTrailing: CGFloat = 0, topTrailing: CGFloat = 0) {
        self.topLeading = topLeading
        self.bottomLeading = bottomLeading
        self.bottomTrailing = bottomTrailing
        self.topTrailing = topTrailing
    }
}

public enum RoundedCornerStyle: Hashable, Sendable { case circular, continuous }

public struct Capsule: InsettableShape {
    public init(style: RoundedCornerStyle = .continuous) {}
    public func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2
        return Path(roundedRect: rect, cornerRadius: radius)
    }
    public func inset(by amount: CGFloat) -> _InsetShape<Capsule> { _InsetShape(base: self, inset: amount) }
}

public struct Circle: InsettableShape {
    public init() {}
    public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        return Path(ellipseIn: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side))
    }

    public func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize {
        let size = proposal.replacingUnspecifiedDimensions()
        let side = min(size.width, size.height)
        return CGSize(width: side, height: side)
    }
    public func inset(by amount: CGFloat) -> _InsetShape<Circle> { _InsetShape(base: self, inset: amount) }
}

public struct Ellipse: InsettableShape {
    public init() {}
    public func path(in rect: CGRect) -> Path { Path(ellipseIn: rect) }
    public func inset(by amount: CGFloat) -> _InsetShape<Ellipse> { _InsetShape(base: self, inset: amount) }
}

/// The shape of the enclosing container (`containerShape(_:)`), else a rectangle.
public struct ContainerRelativeShape: InsettableShape {
    public init() {}
    public func path(in rect: CGRect) -> Path { Path(rect) }
    public func inset(by amount: CGFloat) -> _InsetShape<ContainerRelativeShape> { _InsetShape(base: self, inset: amount) }
}

extension Edge {
    /// A corner of a rectangle (`ConcentricRectangle`).
    public enum Corner: Hashable, Sendable {
        case topLeading, topTrailing, bottomLeading, bottomTrailing

        /// How a corner is rounded: a fixed radius, or concentric with the container's corner (off Apple's devices
        /// there is no display corner to follow, so a concentric corner takes its minimum).
        public struct Style: Hashable, Sendable {
            var radius: CGFloat
            public static var concentric: Style { Style(radius: 0) }
            public static func concentric(minimum: Style) -> Style { minimum }
            public static func concentric(minimum: CGFloat) -> Style { Style(radius: minimum) }
            public static func fixed(_ radius: CGFloat) -> Style { Style(radius: radius) }
        }
    }
}

/// A rectangle whose corners are concentric with its container's (iOS 26): here the corners' minimum radii, as no
/// display corner is known.
public struct ConcentricRectangle: Shape {
    var corners: RectangleCornerRadii

    public init(corners: Edge.Corner.Style = .concentric, isUniform: Bool = false) {
        let r = corners.radius
        self.corners = RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r)
    }

    public init(topLeadingCorner: Edge.Corner.Style = .concentric, topTrailingCorner: Edge.Corner.Style = .concentric,
                bottomLeadingCorner: Edge.Corner.Style = .concentric, bottomTrailingCorner: Edge.Corner.Style = .concentric) {
        corners = RectangleCornerRadii(topLeading: topLeadingCorner.radius, bottomLeading: bottomLeadingCorner.radius,
                                       bottomTrailing: bottomTrailingCorner.radius, topTrailing: topTrailingCorner.radius)
    }

    public func path(in rect: CGRect) -> Path {
        UnevenRoundedRectangle(cornerRadii: corners).path(in: rect)
    }
}

// MARK: - Filled shape + stroke (`fill(...).stroke(...)`, macOS 14)

extension _ShapeView {
    public func stroke<S2: ShapeStyle>(_ content: S2, lineWidth: CGFloat = 1, antialiased: Bool = true) -> some View {
        overlay { shape.stroke(content, lineWidth: lineWidth) }
    }

    public func stroke<S2: ShapeStyle>(_ content: S2, style strokeStyle: StrokeStyle, antialiased: Bool = true) -> some View {
        overlay { shape.stroke(content, style: strokeStyle) }
    }

    public func strokeBorder<S2: ShapeStyle>(_ content: S2 = .foreground, lineWidth: CGFloat = 1, antialiased: Bool = true) -> some View {
        overlay { shape.strokeBorder(content, lineWidth: lineWidth) }
    }

    public func strokeBorder<S2: ShapeStyle>(_ content: S2 = .foreground, style strokeStyle: StrokeStyle, antialiased: Bool = true) -> some View {
        overlay { shape.strokeBorder(content, style: strokeStyle) }
    }
}

struct ContainerShapeKey: EnvironmentKey { static let defaultValue: (@Sendable (CGRect) -> Path)? = nil }

extension EnvironmentValues {
    var _containerShape: (@Sendable (CGRect) -> Path)? {
        get { self[ContainerShapeKey.self] }
        set { self[ContainerShapeKey.self] = newValue }
    }
}

extension View {
    /// The shape `ContainerRelativeShape` takes inside this view.
    public func containerShape<T: InsettableShape>(_ shape: T) -> some View {
        let box = UncheckedSendableBox(shape)
        return environment(\._containerShape) { rect in box.value.path(in: rect) }
    }
}

struct UncheckedSendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
