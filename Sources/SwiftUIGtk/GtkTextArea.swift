#if os(Linux)
import Foundation
import CGtk3
import _SwiftUICore

/// A multi-line text editor (`TextEditor`) drawn on the canvas while it isn't being edited: its text laid out once
/// (until the text, font, colors or width change), drawn from the editor's scroll offset one visible line at a time,
/// so a long file scrolls and redraws without laying out again, with the line-number gutter
/// (`textEditorLineNumbers`) the native text view shows while editing.
///
/// The text is laid out in blocks of whole paragraphs, a Pango layout each: one layout for a whole long text costs
/// time quadratic in its paragraph count inside Pango (`pango_layout_get_iter` measuring each paragraph's offset from
/// the start), 10 s for a 1 MB note of 30,000 lines. Opening, it lays out the blocks the first screens show and the
/// rest in slices of a few milliseconds while the main loop is idle (a 10 MB file took 2.6 s before its first frame),
/// estimating the height of what isn't laid out yet; what's asked about (drawn, a caret, a line) is laid out first.
@MainActor
final class GtkTextArea {
    private struct Key: Equatable {
        var text: String
        var font: Font.Resolved
        var width: CGFloat
        var runs: [ResolvedTextField.ForegroundRun]

        static func == (a: Key, b: Key) -> Bool {
            a.width == b.width && a.font == b.font && sameUTF8(a.text, b.text) && a.runs == b.runs
        }
    }

    /// A visual line of the layout.
    struct Line {
        var line: UnsafeMutablePointer<PangoLayoutLine>
        /// Top and height in the text, in points.
        var top: CGFloat
        var height: CGFloat
        /// Baseline from the text's top.
        var baseline: CGFloat
        /// The paragraph (text line, from 0) the line belongs to.
        var paragraph: Int
        var startsParagraph: Bool
    }

    /// A Pango layout of some whole paragraphs.
    private struct Block {
        var layout: OpaquePointer
        /// Its text in the whole text's UTF-8: its paragraphs, without the line break after the last one.
        var bytes: Range<Int>
        /// Its top in the text, in points.
        var top: CGFloat
    }

    /// A block ends with the first paragraph that brings it to this many bytes.
    static let blockBytes = 4096

    /// The blocks not laid out yet, and what laying them out needs.
    private struct Pending {
        var utf8: [UInt8]
        var runs: [GtkText.ByteRun]
        var runIndex = 0
        var ranges: [Range<Int>]
        var next = 0
        var width: CGFloat
        var description: OpaquePointer
        var paragraph = -1
    }

    private var key: Key?
    nonisolated(unsafe) private var blocks: [Block] = []
    nonisolated(unsafe) private var pending: Pending?
    private(set) var lines: [Line] = []
    /// The bottom of the blocks laid out.
    private var laidBottom: CGFloat = 0
    /// The text's height (estimated from the blocks laid out until all are).
    private(set) var height: CGFloat = 0
    private(set) var paragraphCount = 1
    private var idleScheduled = false
    /// Called when the last blocks were laid out while idle (the height is final): the host draws again.
    var onProgress: (() -> Void)?

    deinit {
        for block in blocks { g_object_unref(UnsafeMutableRawPointer(block.layout)) }
        if let pending { pango_font_description_free(pending.description) }
    }

    /// Lays `field`'s text out for `width` points (text width, the gutter left out) unless it already is: the first
    /// screens now, the rest while idle.
    func update(_ field: ResolvedTextField, width: CGFloat) {
        let key = Key(text: field.text, font: field.font, width: width, runs: field.foregroundRuns)
        guard key != self.key else { return }
        self.key = key
        for block in blocks { g_object_unref(UnsafeMutableRawPointer(block.layout)) }
        blocks.removeAll(keepingCapacity: true)
        lines.removeAll(keepingCapacity: true)
        if let pending { pango_font_description_free(pending.description) }
        let utf8 = Array(field.text.utf8)
        pending = Pending(
            utf8: utf8,
            runs: field.foregroundRuns.isEmpty ? [] : GtkText.foregroundByteRuns(field.foregroundRuns, in: field.text),
            ranges: utf8.withUnsafeBufferPointer(Self.blockRanges), width: width,
            description: GtkText.fontDescription(field.font))
        laidBottom = 0
        ensureLaidOut(y: Self.firstScreens)
        if pending != nil { scheduleIdle() }
    }

    /// How much of the text is laid out at once when it changes.
    static let firstScreens: CGFloat = 3000

    /// Lays out blocks until the text down to `y` is.
    private func ensureLaidOut(y: CGFloat) {
        while pending != nil, laidBottom <= y { layOutNextBlock() }
    }

    /// Lays out blocks until the one holding UTF-8 offset `byte` is.
    private func ensureLaidOut(byte: Int) {
        while let pending, pending.next < pending.ranges.count, pending.ranges[pending.next].lowerBound <= byte {
            layOutNextBlock()
        }
    }

    private func layOutNextBlock() {
        guard var state = pending else { return }
        pending = nil  // one copy of the text while this block is laid out
        let bytes = state.ranges[state.next]
        let layout = pango_layout_new(GtkText.context)!
        pango_layout_set_font_description(layout, state.description)
        if bytes.isEmpty {
            pango_layout_set_text(layout, "", 0)
        } else {
            state.utf8.withUnsafeBufferPointer { buffer in
                buffer.withMemoryRebound(to: CChar.self) { text in
                    pango_layout_set_text(layout, text.baseAddress! + bytes.lowerBound, Int32(bytes.count))
                }
            }
        }
        let runs = state.runs
        while state.runIndex < runs.count, runs[state.runIndex].bytes.upperBound <= bytes.lowerBound { state.runIndex += 1 }
        if state.runIndex < runs.count, runs[state.runIndex].bytes.lowerBound < bytes.upperBound {
            var last = state.runIndex
            while last < runs.count, runs[last].bytes.lowerBound < bytes.upperBound { last += 1 }
            let attributes = GtkText.foregroundAttributes(runs[state.runIndex..<last], within: bytes)
            pango_layout_set_attributes(layout, attributes)
            pango_attr_list_unref(attributes)
        }
        let scale = CGFloat(PANGO_SCALE)
        pango_layout_set_width(layout, Int32(max(1, state.width) * scale))
        pango_layout_set_wrap(layout, PANGO_WRAP_WORD_CHAR)
        let top = laidBottom
        blocks.append(Block(layout: layout, bytes: bytes, top: top))
        let iter = pango_layout_get_iter(layout)!
        var bottom = top
        repeat {
            guard let line = pango_layout_iter_get_line_readonly(iter) else { continue }
            var y0: Int32 = 0, y1: Int32 = 0
            pango_layout_iter_get_line_yrange(iter, &y0, &y1)
            let starts = pango_layout_line_is_paragraph_start(line) != 0 || state.paragraph < 0
            if starts { state.paragraph += 1 }
            lines.append(Line(
                line: line, top: top + CGFloat(y0) / scale, height: CGFloat(y1 - y0) / scale,
                baseline: top + CGFloat(pango_layout_iter_get_baseline(iter)) / scale, paragraph: state.paragraph,
                startsParagraph: starts))
            bottom = top + CGFloat(y1) / scale
        } while pango_layout_iter_next_line(iter) != 0
        pango_layout_iter_free(iter)
        laidBottom = bottom
        state.next += 1
        if state.next < state.ranges.count {
            // The rest estimated at the height per byte so far.
            let laid = CGFloat(max(1, bytes.upperBound)), total = CGFloat(state.utf8.count)
            height = (bottom * max(1, total / laid)).rounded(.up)
            paragraphCount = state.paragraph + 1
            pending = state
        } else {
            pango_font_description_free(state.description)
            // Pango ends a text that ends with a newline with an empty line, as text views show it.
            paragraphCount = max(1, state.paragraph + 1)
            height = (lines.last.map { $0.top + $0.height } ?? 0).rounded(.up)
        }
    }

    /// Lays out the remaining blocks a few milliseconds at a time while the main loop is idle.
    private func scheduleIdle() {
        guard !idleScheduled else { return }
        idleScheduled = true
        let step: @convention(c) (gpointer?) -> gboolean = { data in
            let area = Unmanaged<GtkTextArea>.fromOpaque(data!).takeUnretainedValue()
            return MainActor.assumeIsolated { area.idleStep() } ? 1 : 0
        }
        let release: @convention(c) (gpointer?) -> Void = { data in
            Unmanaged<GtkTextArea>.fromOpaque(data!).release()
        }
        g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, step, Unmanaged.passRetained(self).toOpaque(), release)
    }

    private func idleStep() -> Bool {
        let deadline = g_get_monotonic_time() + 5000
        while pending != nil, g_get_monotonic_time() < deadline { layOutNextBlock() }
        guard pending == nil else { return true }
        idleScheduled = false
        onProgress?()
        return false
    }

    /// The text's blocks: runs of whole paragraphs of about `blockBytes`, split at a line break (`\n`, or `\r\n`
    /// left out whole). A text ending with a line break ends with an empty block (Pango's empty last line).
    private static func blockRanges(_ utf8: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        for i in 0..<utf8.count where utf8[i] == 10 && i + 1 - start >= blockBytes {
            ranges.append(start..<(i > start && utf8[i - 1] == 13 ? i - 1 : i))
            start = i + 1
        }
        ranges.append(start..<utf8.count)
        return ranges
    }

    /// The block at `y` (text coordinates).
    private func block(atY y: CGFloat) -> Int {
        var low = 0, high = blocks.count
        while low < high {
            let mid = (low + high) / 2
            if blocks[mid].top <= y { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    /// The block holding UTF-8 offset `byte` of the text, and the offset in it (a line break between two blocks
    /// counts as the end of the first).
    private func block(atByte byte: Int) -> (block: Int, offset: Int) {
        var low = 0, high = blocks.count
        while low < high {
            let mid = (low + high) / 2
            if blocks[mid].bytes.lowerBound <= byte { low = mid + 1 } else { high = mid }
        }
        let index = max(0, low - 1)
        let bytes = blocks[index].bytes
        return (index, min(max(0, byte - bytes.lowerBound), bytes.count))
    }

    /// The character (Unicode scalar) offset of the text at `point` (layout coordinates).
    func characterOffset(at point: CGPoint) -> Int {
        ensureLaidOut(y: point.y)
        guard !blocks.isEmpty, let key else { return 0 }
        let block = blocks[block(atY: point.y)]
        var index: Int32 = 0, trailing: Int32 = 0
        let scale = CGFloat(PANGO_SCALE)
        _ = pango_layout_xy_to_index(block.layout, Int32(point.x * scale), Int32((point.y - block.top) * scale), &index, &trailing)
        let utf8 = key.text.utf8
        let byte = utf8.index(utf8.startIndex, offsetBy: min(max(0, block.bytes.lowerBound + Int(index)), utf8.count))
        let scalars = key.text.unicodeScalars
        let scalarIndex = byte.samePosition(in: scalars) ?? scalars.endIndex
        return scalars.distance(from: scalars.startIndex, to: scalarIndex) + Int(trailing)
    }

    /// The UTF-8 offset of the character (Unicode scalar) `offset`.
    private func byteOffset(ofCharacter offset: Int, in text: String) -> Int {
        let scalars = text.unicodeScalars
        let index = scalars.index(scalars.startIndex, offsetBy: min(max(0, offset), scalars.count))
        return text.utf8.distance(from: text.utf8.startIndex, to: index)
    }

    /// The caret's rectangle before the character (Unicode scalar) `offset` (layout coordinates, zero width).
    func caretRect(ofCharacter offset: Int) -> CGRect {
        guard let key else { return .zero }
        let target = byteOffset(ofCharacter: offset, in: key.text)
        ensureLaidOut(byte: target)
        guard !blocks.isEmpty else { return .zero }
        let (index, byte) = block(atByte: target)
        var rect = PangoRectangle()
        pango_layout_get_cursor_pos(blocks[index].layout, Int32(byte), &rect, nil)
        let scale = CGFloat(PANGO_SCALE)
        return CGRect(
            x: CGFloat(rect.x) / scale, y: blocks[index].top + CGFloat(rect.y) / scale, width: 0,
            height: CGFloat(rect.height) / scale)
    }

    /// The top of the line holding the character (Unicode scalar) `offset`, and its height (layout coordinates).
    func lineRect(ofCharacter offset: Int) -> (top: CGFloat, height: CGFloat) {
        guard let key else { return (0, 0) }
        let target = byteOffset(ofCharacter: offset, in: key.text)
        ensureLaidOut(byte: target)
        guard !blocks.isEmpty else { return (0, 0) }
        let (index, byte) = block(atByte: target)
        var rect = PangoRectangle()
        pango_layout_index_to_pos(blocks[index].layout, Int32(byte), &rect)
        let scale = CGFloat(PANGO_SCALE)
        return (blocks[index].top + CGFloat(rect.y) / scale, max(1, CGFloat(rect.height) / scale))
    }

    /// The first line starting at or below `y` (layout coordinates): its first character (a Unicode scalar offset),
    /// top and height.
    func lineTop(below y: CGFloat) -> (offset: Int, y: CGFloat, height: CGFloat) {
        ensureLaidOut(y: y + 1000)
        guard !lines.isEmpty else { return (0, 0, 0) }
        var index = min(firstLine(below: y), lines.count - 1)
        if lines[index].top < y, index + 1 < lines.count { index += 1 }
        let line = lines[index]
        return (characterOffset(at: CGPoint(x: 0, y: line.top + line.height / 2)), line.top, line.height)
    }

    /// The first line at or below `y` (layout coordinates).
    private func firstLine(below y: CGFloat) -> Int {
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].top + lines[mid].height <= y { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Draws the lines between `scroll` and `scroll + visibleHeight` at `origin` (the text's top left when unscrolled).
    func draw(in cr: Cairo, origin: CGPoint, scroll: CGFloat, visibleHeight: CGFloat, color: Color.Resolved, opacity: Double) {
        ensureLaidOut(y: scroll + visibleHeight)
        guard !lines.isEmpty else { return }
        color.set(cr, opacity: opacity)
        var index = firstLine(below: scroll)
        while index < lines.count, lines[index].top < scroll + visibleHeight {
            let line = lines[index]
            cairo_move_to(cr, Double(origin.x), Double(origin.y + line.baseline - scroll))
            pango_cairo_show_layout_line(cr, line.line)
            index += 1
        }
    }

    /// Draws the numbers of the paragraphs starting between `scroll` and `scroll + visibleHeight`.
    func drawLineNumbers(
        in cr: Cairo, font: Font.Resolved, gutterWidth: CGFloat, top: CGFloat, scroll: CGFloat, visibleHeight: CGFloat,
        color: Color.Resolved, currentLine: Int?
    ) {
        ensureLaidOut(y: scroll + visibleHeight)
        let numbers = GtkLineNumbers(font: font)
        var index = firstLine(below: scroll)
        while index < lines.count, lines[index].top < scroll + visibleHeight {
            let line = lines[index]
            if line.startsParagraph {
                numbers.draw(
                    line.paragraph + 1, in: cr, rightEdge: gutterWidth, baseline: top + line.baseline - scroll, color: color,
                    current: line.paragraph == currentLine)
            }
            index += 1
        }
    }
}

/// The line-number gutter of a text editor (`textEditorLineNumbers`), the same on the canvas and beside GTK's text view.
@MainActor
struct GtkLineNumbers {
    let font: Font.Resolved
    /// Space between the numbers and the text.
    static let trailingGap: CGFloat = 12
    static let leadingGap: CGFloat = 8

    private static var digitWidths: [Font.Resolved: CGFloat] = [:]

    /// The gutter's width for `lineCount` lines (at least three digits, so it rarely grows while typing).
    static func width(font: Font.Resolved, lineCount: Int) -> CGFloat {
        let digits = max(3, String(max(1, lineCount)).count)
        return (CGFloat(digits) * digitWidth(GtkLineNumbers(font: font).numberFont) + leadingGap + trailingGap).rounded(.up)
    }

    private static func digitWidth(_ font: Font.Resolved) -> CGFloat {
        if let width = digitWidths[font] { return width }
        let layout = pango_layout_new(GtkText.context)!
        defer { g_object_unref(UnsafeMutableRawPointer(layout)) }
        let description = GtkText.fontDescription(font)
        pango_layout_set_font_description(layout, description)
        pango_font_description_free(description)
        pango_layout_set_text(layout, "0000000000", -1)
        var logical = PangoRectangle()
        pango_layout_get_extents(layout, nil, &logical)
        let width = CGFloat(logical.width) / CGFloat(PANGO_SCALE) / 10
        digitWidths[font] = width
        return width
    }

    /// The numbers' font: the text's, with tabular digits.
    var numberFont: Font.Resolved { font }

    /// Draws `number` right-aligned at `rightEdge - trailingGap` on `baseline` (or with its top at `top`).
    func draw(_ number: Int, in cr: Cairo, rightEdge: CGFloat, baseline: CGFloat? = nil, top: CGFloat = 0, color: Color.Resolved, current: Bool) {
        let layout = pango_cairo_create_layout(cr)!
        defer { g_object_unref(UnsafeMutableRawPointer(layout)) }
        let description = GtkText.fontDescription(numberFont)
        pango_layout_set_font_description(layout, description)
        pango_font_description_free(description)
        pango_layout_set_text(layout, String(number), -1)
        var logical = PangoRectangle()
        pango_layout_get_extents(layout, nil, &logical)
        let width = CGFloat(logical.width) / CGFloat(PANGO_SCALE)
        let ascent = CGFloat(pango_layout_get_baseline(layout)) / CGFloat(PANGO_SCALE)
        cairo_move_to(cr, Double(rightEdge - Self.trailingGap - width), Double(baseline.map { $0 - ascent } ?? top))
        color.set(cr, opacity: current ? 0.85 : 0.4)
        pango_cairo_show_layout(cr, layout)
    }
}

extension ResolvedTextField {
    /// A `TextEditor` (not a vertical text field): drawn by `GtkTextArea`, scrolled by the backend.
    var isTextArea: Bool { isMultiline && !wraps && !isSecure }

    /// The selection's start as a character (Unicode scalar) offset.
    var selectionCharacterOffset: Int? {
        guard let selection else { return nil }
        return Self.characterOffset(ofUTF16: selection.lowerBound, in: text)
    }

    /// The Unicode scalar offset of the UTF-16 offset `offset` in `text`.
    static func characterOffset(ofUTF16 offset: Int, in text: String) -> Int {
        let utf16 = text.utf16
        let index = utf16.index(utf16.startIndex, offsetBy: min(max(0, offset), utf16.count))
        let scalars = text.unicodeScalars
        let scalar = index.samePosition(in: scalars) ?? scalars.index(before: index)
        return scalars.distance(from: scalars.startIndex, to: scalar)
    }

    /// The paragraph (from 0) the selection starts in.
    var selectionLine: Int? {
        guard let selection else { return nil }
        var line = 0, offset = 0
        for unit in text.utf16 {
            guard offset < selection.lowerBound else { break }
            if unit == 0x0A { line += 1 }
            offset += 1
        }
        return line
    }
}
#endif
