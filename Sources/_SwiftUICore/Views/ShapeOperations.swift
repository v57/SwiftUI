import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

#if canImport(ObjectiveC)
extension Path {
    /// The path as a Core Graphics path.
    public var cgPath: CGPath {
        let path = CGMutablePath()
        for element in elements {
            switch element {
            case .move(let p): path.move(to: p)
            case .line(let p): path.addLine(to: p)
            case let .quadCurve(p, c): path.addQuadCurve(to: p, control: c)
            case let .curve(p, c1, c2): path.addCurve(to: p, control1: c1, control2: c2)
            case .closeSubpath: path.closeSubpath()
            }
        }
        return path
    }

    public init(_ path: CGPath) {
        self.init()
        var result = Path()
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            let points = element.points
            switch element.type {
            case .moveToPoint: result.move(to: points[0])
            case .addLineToPoint: result.addLine(to: points[0])
            case .addQuadCurveToPoint: result.addQuadCurve(to: points[1], control: points[0])
            case .addCurveToPoint: result.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .closeSubpath: result.closeSubpath()
            @unknown default: break
            }
        }
        self = result
    }

    /// The outline of a line drawn along the path.
    public func strokedPath(_ style: StrokeStyle) -> Path {
        var path = cgPath
        if !style.dash.isEmpty { path = path.copy(dashingWithPhase: style.dashPhase, lengths: style.dash) }
        let cap: CGLineCap = switch style.lineCap { case .butt: .butt; case .round: .round; case .square: .square }
        let join: CGLineJoin = switch style.lineJoin { case .miter: .miter; case .round: .round; case .bevel: .bevel }
        return Path(path.copy(strokingWithWidth: style.lineWidth, lineCap: cap, lineJoin: join, miterLimit: style.miterLimit))
    }

    // Boolean operations (macOS 14 Core Graphics; fill rule from `eoFill`).

    public func union(_ other: Path, eoFill: Bool = false) -> Path {
        Path(cgPath.union(other.cgPath, using: eoFill ? .evenOdd : .winding))
    }

    public func intersection(_ other: Path, eoFill: Bool = false) -> Path {
        Path(cgPath.intersection(other.cgPath, using: eoFill ? .evenOdd : .winding))
    }

    public func subtracting(_ other: Path, eoFill: Bool = false) -> Path {
        Path(cgPath.subtracting(other.cgPath, using: eoFill ? .evenOdd : .winding))
    }

    public func symmetricDifference(_ other: Path, eoFill: Bool = false) -> Path {
        Path(cgPath.symmetricDifference(other.cgPath, using: eoFill ? .evenOdd : .winding))
    }

    public func lineIntersection(_ other: Path, eoFill: Bool = false) -> Path {
        Path(cgPath.lineIntersection(other.cgPath, using: eoFill ? .evenOdd : .winding))
    }

    public func lineSubtraction(_ other: Path, eoFill: Bool = false) -> Path {
        Path(cgPath.lineSubtracting(other.cgPath, using: eoFill ? .evenOdd : .winding))
    }
}
#else
#if canImport(CoreGraphics)
extension Path {
    /// The path as a (stand-in) Core Graphics path.
    public var cgPath: CGPath {
        let path = CGMutablePath()
        for element in elements {
            switch element {
            case .move(let p): path.move(to: p)
            case .line(let p): path.addLine(to: p)
            case let .quadCurve(p, c): path.addQuadCurve(to: p, control: c)
            case let .curve(p, c1, c2): path.addCurve(to: p, control1: c1, control2: c2)
            case .closeSubpath: path.closeSubpath()
            }
        }
        return path
    }

    public init(_ path: CGPath) {
        var result = Path()
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            let points = element.points
            switch element.type {
            case .moveToPoint: result.move(to: points[0])
            case .addLineToPoint: result.addLine(to: points[0])
            case .addQuadCurveToPoint: result.addQuadCurve(to: points[1], control: points[0])
            case .addCurveToPoint: result.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .closeSubpath: result.closeSubpath()
            }
        }
        self = result
    }
}
#endif

extension Path {
    /// The outline of a line drawn along the path.
    public func strokedPath(_ style: StrokeStyle) -> Path { _outline(style) }
}

extension Path {
    /// Path boolean operations on platforms without Core Graphics, provided by the backend
    /// (Android: `android.graphics.Path.op`). Without one, operations return `self`.
    nonisolated(unsafe) public static var _platformOperation: ((_ a: Path, _ b: Path, _ operation: _PathOperation, _ eoFill: Bool) -> Path)?

    private func operation(_ other: Path, _ operation: _PathOperation, _ eoFill: Bool) -> Path {
        Self._platformOperation?(self, other, operation, eoFill) ?? self
    }

    public func union(_ other: Path, eoFill: Bool = false) -> Path { operation(other, .union, eoFill) }
    public func intersection(_ other: Path, eoFill: Bool = false) -> Path { operation(other, .intersection, eoFill) }
    public func subtracting(_ other: Path, eoFill: Bool = false) -> Path { operation(other, .subtracting, eoFill) }
    public func symmetricDifference(_ other: Path, eoFill: Bool = false) -> Path { operation(other, .symmetricDifference, eoFill) }
    public func lineIntersection(_ other: Path, eoFill: Bool = false) -> Path { operation(other, .lineIntersection, eoFill) }
    public func lineSubtraction(_ other: Path, eoFill: Bool = false) -> Path { operation(other, .lineSubtraction, eoFill) }
}
#endif

extension Path {
    /// `strokedPath` without Core Graphics: a box along every piece of the line and a disc or a wedge where two meet, all
    /// turning the same way, so that filled they are one.
    func _outline(_ style: StrokeStyle) -> Path {
        let half = style.lineWidth / 2
        guard half > 0 else { return Path() }
        var result = Path()
        func add(_ points: [CGPoint]) {
            let area = zip(points, points.dropFirst() + points.prefix(1)).reduce(0) { $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y }
            result.addLines(area < 0 ? points.reversed() : points)
            result.closeSubpath()
        }
        func disc(_ center: CGPoint) {
            add((0 ..< 24).map { step in
                let angle = CGFloat(step) / 12 * .pi
                return CGPoint(x: center.x + half * cos(angle), y: center.y + half * sin(angle))
            })
        }
        for line in _dashed(style) {
            var points = line.reduce(into: [CGPoint]()) { if $0.last != $1 { $0.append($1) } }
            guard points.count > 1 else {
                if let point = points.first, style.lineCap == .round { disc(point) }
                continue
            }
            let isClosed = points.count > 2 && points.first == points.last
            func direction(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
                let length = hypot(b.x - a.x, b.y - a.y)
                return CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length)
            }
            if !isClosed {
                let first = points[0], last = points[points.count - 1]
                switch style.lineCap {
                case .butt: break
                case .round: disc(first); disc(last)
                case .square:
                    let start = direction(points[1], first), end = direction(points[points.count - 2], last)
                    points[0] = CGPoint(x: first.x + start.x * half, y: first.y + start.y * half)
                    points[points.count - 1] = CGPoint(x: last.x + end.x * half, y: last.y + end.y * half)
                }
            }
            let directions = zip(points, points.dropFirst()).map(direction)
            for (index, d) in directions.enumerated() {
                let a = points[index], b = points[index + 1], n = CGPoint(x: -d.y * half, y: d.x * half)
                add([CGPoint(x: a.x + n.x, y: a.y + n.y), CGPoint(x: b.x + n.x, y: b.y + n.y), CGPoint(x: b.x - n.x, y: b.y - n.y), CGPoint(x: a.x - n.x, y: a.y - n.y)])
                guard index + 1 < directions.count || isClosed else { continue }
                let next = directions[(index + 1) % directions.count], turn = d.x * next.y - d.y * next.x
                if abs(turn) < 1e-6 { continue }
                if style.lineJoin == .round { disc(b); continue }
                // The outer corners of the two boxes, and for a miter the point where their sides meet.
                let side: CGFloat = turn > 0 ? -half : half
                let p = CGPoint(x: b.x - d.y * side, y: b.y + d.x * side), q = CGPoint(x: b.x - next.y * side, y: b.y + next.x * side)
                let cosine = d.x * next.x + d.y * next.y, reach = 2 / (1 + cosine)
                if style.lineJoin == .miter, reach <= style.miterLimit * style.miterLimit {
                    let middle = CGPoint(x: (p.x + q.x) / 2 - b.x, y: (p.y + q.y) / 2 - b.y)
                    add([b, p, CGPoint(x: b.x + middle.x * reach, y: b.y + middle.y * reach), q])
                } else {
                    add([b, p, q])
                }
            }
        }
        return result
    }

    private func _dashed(_ style: StrokeStyle) -> [[CGPoint]] {
        let lines = flattened(), pattern = style.dash.count % 2 == 0 ? style.dash : style.dash + style.dash
        let period = pattern.reduce(0, +)
        guard period > 0 else { return lines }
        var result: [[CGPoint]] = []
        for line in lines {
            var index = 0, left = pattern[0], phase = style.dashPhase.truncatingRemainder(dividingBy: period)
            if phase < 0 { phase += period }
            while phase >= left { phase -= left; index = (index + 1) % pattern.count; left = pattern[index] }
            left -= phase
            var current: [CGPoint] = index % 2 == 0 ? Array(line.prefix(1)) : []
            for (a, b) in zip(line, line.dropFirst()) {
                let length = hypot(b.x - a.x, b.y - a.y)
                var travelled: CGFloat = 0
                while length - travelled > left {
                    travelled += left
                    let point = CGPoint(x: a.x + (b.x - a.x) * travelled / length, y: a.y + (b.y - a.y) * travelled / length)
                    if index % 2 == 0 { result.append(current + [point]); current = [] } else { current = [point] }
                    index = (index + 1) % pattern.count
                    left = pattern[index]
                }
                left -= length - travelled
                if index % 2 == 0 { current.append(b) }
            }
            if current.count > 1 { result.append(current) }
        }
        return result
    }
}

public enum _PathOperation: Sendable { case union, intersection, subtracting, symmetricDifference, lineIntersection, lineSubtraction }

/// A shape combining two shapes with a path operation.
public struct _ShapeOperation<A: Shape, B: Shape>: Shape {
    typealias Operation = _PathOperation
    let first: A
    let second: B
    let operation: Operation
    let eoFill: Bool

    public func path(in rect: CGRect) -> Path {
        let a = first.path(in: rect), b = second.path(in: rect)
        switch operation {
        case .union: return a.union(b, eoFill: eoFill)
        case .intersection: return a.intersection(b, eoFill: eoFill)
        case .subtracting: return a.subtracting(b, eoFill: eoFill)
        case .symmetricDifference: return a.symmetricDifference(b, eoFill: eoFill)
        case .lineIntersection: return a.lineIntersection(b, eoFill: eoFill)
        case .lineSubtraction: return a.lineSubtraction(b, eoFill: eoFill)
        }
    }
}

extension Shape {
    public func union<T: Shape>(_ other: T, eoFill: Bool = false) -> some Shape { _ShapeOperation(first: self, second: other, operation: .union, eoFill: eoFill) }
    public func intersection<T: Shape>(_ other: T, eoFill: Bool = false) -> some Shape { _ShapeOperation(first: self, second: other, operation: .intersection, eoFill: eoFill) }
    public func subtracting<T: Shape>(_ other: T, eoFill: Bool = false) -> some Shape { _ShapeOperation(first: self, second: other, operation: .subtracting, eoFill: eoFill) }
    public func symmetricDifference<T: Shape>(_ other: T, eoFill: Bool = false) -> some Shape { _ShapeOperation(first: self, second: other, operation: .symmetricDifference, eoFill: eoFill) }
    public func lineIntersection<T: Shape>(_ other: T, eoFill: Bool = false) -> some Shape { _ShapeOperation(first: self, second: other, operation: .lineIntersection, eoFill: eoFill) }
    public func lineSubtraction<T: Shape>(_ other: T, eoFill: Bool = false) -> some Shape { _ShapeOperation(first: self, second: other, operation: .lineSubtraction, eoFill: eoFill) }
}

// MARK: - Hierarchical lists

extension List where SelectionValue == Never {
    public init<Data: RandomAccessCollection, RowContent: View>(_ data: Data, children: KeyPath<Data.Element, Data?>, @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent) where Content == OutlineGroup<Data, Data.Element.ID, RowContent>, Data.Element: Identifiable {
        self.init { OutlineGroup(data, children: children, content: rowContent) }
    }
}

extension List {
    public init<Data: RandomAccessCollection, RowContent: View>(_ data: Data, children: KeyPath<Data.Element, Data?>, selection: Binding<Set<SelectionValue>>?, @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent) where Content == OutlineGroup<Data, Data.Element.ID, RowContent>, Data.Element: Identifiable {
        self.init(selection: selection) { OutlineGroup(data, children: children, content: rowContent) }
    }

    public init<Data: RandomAccessCollection, RowContent: View>(_ data: Data, children: KeyPath<Data.Element, Data?>, selection: Binding<SelectionValue?>?, @ViewBuilder rowContent: @escaping (Data.Element) -> RowContent) where Content == OutlineGroup<Data, Data.Element.ID, RowContent>, Data.Element: Identifiable {
        self.init(selection: selection) { OutlineGroup(data, children: children, content: rowContent) }
    }
}
