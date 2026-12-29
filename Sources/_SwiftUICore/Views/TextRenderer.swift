import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Draws the text in a view in place of the system, line by line.
///
/// The text is measured as ever: a renderer moves, fades or skips what is drawn, not the space it takes. Lines are the
/// smallest part here; SwiftUI's runs and glyph slices are not offered.
@preconcurrency @MainActor
public protocol TextRenderer {
    func draw(layout: Text.Layout, in context: inout GraphicsContext)
}

extension Text {
    /// A text's lines as they were broken for its width.
    public struct Layout: RandomAccessCollection, Equatable, Sendable {
        let lines: [Line]

        public var startIndex: Int { lines.startIndex }
        public var endIndex: Int { lines.endIndex }
        public subscript(index: Int) -> Line { lines[index] }

        public struct Line: Equatable, Sendable {
            let text: ResolvedText
            let frame: CGRect
            let baseline: CGFloat

            /// Where the line's baseline starts.
            public var origin: CGPoint { CGPoint(x: frame.minX, y: baseline) }
            public var typographicBounds: TypographicBounds {
                TypographicBounds(origin: origin, width: frame.width, ascent: baseline - frame.minY, descent: frame.maxY - baseline, leading: 0)
            }
        }

        public struct TypographicBounds: Equatable, Sendable {
            public var origin: CGPoint
            public var width: CGFloat
            public var ascent: CGFloat
            public var descent: CGFloat
            public var leading: CGFloat
            public var rect: CGRect { CGRect(x: origin.x, y: origin.y - ascent, width: width, height: ascent + descent) }
        }
    }
}

extension GraphicsContext {
    /// Draws a line of a text where the text's layout has it, moved by the context.
    public func draw(_ line: Text.Layout.Line) {
        var text = line.text
        if opacity != 1 { text.fade(opacity) }
        recorder.commands.append(.text(text, line.frame.origin.applying(transform), .topLeading))
    }
}

/// A line of a text as a backend broke it.
public struct TextLine: Equatable, Sendable {
    /// UTF-16 offsets
    public var range: Range<Int>
    public var frame: CGRect
    /// From the top of the text
    public var baseline: CGFloat

    public init(range: Range<Int>, frame: CGRect, baseline: CGFloat) {
        self.range = range
        self.frame = frame
        self.baseline = baseline
    }
}

extension ResolvedText {
    /// The styled part of the text in a range of UTF-16 offsets, on one line.
    func part(_ range: Range<Int>) -> ResolvedText {
        func cut(_ string: String, _ range: Range<Int>) -> String { String(decoding: Array(string.utf16)[range], as: UTF16.self) }
        var copy = self
        copy.string = cut(string, range.clamped(to: 0..<string.utf16.count))
        copy.lineLimit = nil
        copy.minimumLines = nil
        var start = 0
        copy.runs = runs.compactMap { run in
            let own = start..<(start + run.string.utf16.count)
            start = own.upperBound
            let shared = own.clamped(to: range)
            guard !shared.isEmpty else { return nil }
            var run = run
            run.string = cut(run.string, (shared.lowerBound - own.lowerBound)..<(shared.upperBound - own.lowerBound))
            return run
        }
        return copy
    }

    mutating func fade(_ opacity: Double) {
        color.opacity *= Float(opacity)
        for index in runs.indices { runs[index].color.opacity *= Float(opacity) }
    }
}

private struct TextRendererKey: EnvironmentKey {
    static var defaultValue: (any TextRenderer)? { nil }
}

extension EnvironmentValues {
    var textRenderer: (any TextRenderer)? {
        get { self[TextRendererKey.self] }
        set { self[TextRendererKey.self] = newValue }
    }
}

extension View {
    /// Has `renderer` draw the text in the view.
    public func textRenderer<T: TextRenderer>(_ renderer: T) -> some View { environment(\.textRenderer, renderer) }
}
