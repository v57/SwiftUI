#if os(iOS)
import UIKit
import CoreText
import _SwiftUICore

@MainActor
enum UIKitText {
    static let pixelScale: CGFloat = {
        let scale = UITraitCollection.current.displayScale
        return scale > 0 ? scale : 3
    }()

    static func ceilToPixel(_ value: CGFloat) -> CGFloat { (value * pixelScale - 0.0001).rounded(.up) / pixelScale }

    /// UIKit's text styles at the standard size (core scales them with the Dynamic Type size).
    static func install() {
        let traits = UITraitCollection(preferredContentSizeCategory: .large)
        var metrics: [Font.TextStyle: (size: CGFloat, weight: Font.Weight)] = [:]
        for style in Font.TextStyle.allCases {
            metrics[style] = (UIFont.preferredFont(forTextStyle: textStyle(style), compatibleWith: traits).pointSize, style == .headline ? .semibold : .regular)
        }
        let resolved = metrics
        Font.platformStyleMetrics = { resolved[$0] ?? (17, .regular) }
        Font.platformControlFont = { size in
            switch size {
            case .mini, .small: .system(size: 15)
            default: nil
            }
        }
    }

    static func textStyle(_ style: Font.TextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        }
    }

    // MARK: Fonts

    private static var fonts: [Font.Resolved: UIFont] = [:]

    static func font(_ font: Font.Resolved) -> UIFont {
        if let cached = fonts[font] { return cached }
        let made = makeFont(font)
        if fonts.count >= 512 { fonts.removeAll(keepingCapacity: true) }
        fonts[font] = made
        return made
    }

    private static func makeFont(_ font: Font.Resolved) -> UIFont {
        let weight = UIFont.Weight(rawValue: CGFloat(font.weight.value))
        var result: UIFont
        if let name = font.name, let named = UIFont(name: name, size: font.size) {
            result = named
            if font.weight.value >= Font.Weight.semibold.value { result = adding(.traitBold, to: result) }
            if font.italic { result = adding(.traitItalic, to: result) }
            return adjusted(result, font)
        }
        switch font.design {
        case .monospaced: result = .monospacedSystemFont(ofSize: font.size, weight: weight)
        default: result = font.monospacedDigit ? .monospacedDigitSystemFont(ofSize: font.size, weight: weight) : .systemFont(ofSize: font.size, weight: weight)
        }
        if font.design == .serif || font.design == .rounded,
           let descriptor = result.fontDescriptor.withDesign(font.design == .serif ? .serif : .rounded) {
            result = UIFont(descriptor: descriptor, size: font.size)
        }
        if font.italic { result = adding(.traitItalic, to: result) }
        return adjusted(result, font)
    }

    private static func adding(_ trait: UIFontDescriptor.SymbolicTraits, to font: UIFont) -> UIFont {
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(trait)) else { return font }
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    /// Width axis and small caps.
    private static func adjusted(_ base: UIFont, _ font: Font.Resolved) -> UIFont {
        var descriptor = base.fontDescriptor
        if font.width != 0 {
            descriptor = descriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.width: font.width]])
        }
        let lower: [UIFontDescriptor.FeatureKey: Int] = [.type: kLowerCaseType, .selector: kLowerCaseSmallCapsSelector]
        let upper: [UIFontDescriptor.FeatureKey: Int] = [.type: kUpperCaseType, .selector: kUpperCaseSmallCapsSelector]
        switch font.caps {
        case .none: break
        case .smallCaps, .lowercaseSmallCaps: descriptor = descriptor.addingAttributes([.featureSettings: [lower]])
        case .uppercaseSmallCaps: descriptor = descriptor.addingAttributes([.featureSettings: [upper]])
        }
        return descriptor == base.fontDescriptor ? base : UIFont(descriptor: descriptor, size: font.size)
    }

    // MARK: Attributed strings

    static let inlineImageKey = NSAttributedString.Key("SwiftUIInlineImage")
    private static let emptyImage = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }

    /// Inline images take their width but no height (SwiftUI doesn't let them grow the line); the view draws them over
    /// their placeholders (`inlineImageKey`).
    static func attributedString(_ text: ResolvedText) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        if text.lineLimit == 1 {
            // Single lines truncate where the text asks (multi-line text ends its last line in "…").
            switch text.truncationMode {
            case .head: paragraph.lineBreakMode = .byTruncatingHead
            case .middle: paragraph.lineBreakMode = .byTruncatingMiddle
            case .tail: paragraph.lineBreakMode = .byTruncatingTail
            }
        }
        // No word alone on the last line, as in SwiftUI on iOS
        paragraph.lineBreakStrategy = .standard
        paragraph.lineSpacing = text.lineSpacing + styleLeading(text.font)
        paragraph.allowsDefaultTighteningForTruncation = text.allowsTightening
        paragraph.alignment = alignment(text.alignment)
        let result = NSMutableAttributedString()
        for run in text.effectiveRuns {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(run.font), .foregroundColor: UIColor(run.color), .paragraphStyle: paragraph,
            ]
            if run.strikethrough {
                attributes[.strikethroughStyle] = lineStyle(run.strikethroughStyle?.pattern).rawValue
                if let color = run.strikethroughStyle?.color { attributes[.strikethroughColor] = UIColor(color) }
            }
            if run.underline {
                attributes[.underlineStyle] = lineStyle(run.underlineStyle?.pattern).rawValue
                if let color = run.underlineStyle?.color { attributes[.underlineColor] = UIColor(color) }
            }
            if run.tracking != 0 { attributes[.kern] = run.tracking }
            if run.baselineOffset != 0 { attributes[.baselineOffset] = run.baselineOffset }
            if let background = run.background { attributes[.backgroundColor] = UIColor(background) }
            if let link = run.link { attributes[.link] = link }
            if let image = run.image, let inline = inlineImage(image, font: font(run.font), color: run.color) {
                let placeholder = NSTextAttachment()
                placeholder.image = emptyImage
                placeholder.bounds = CGRect(x: 0, y: 0, width: inline.bounds.width, height: 0.001)
                attributes[inlineImageKey] = inline
                let string = NSMutableAttributedString(attachment: placeholder)
                string.addAttributes(attributes, range: NSRange(location: 0, length: string.length))
                result.append(string)
                continue
            }
            result.append(NSAttributedString(string: run.string, attributes: attributes))
        }
        return result
    }

    static func alignment(_ alignment: TextAlignment) -> NSTextAlignment {
        switch alignment {
        case .leading: .natural
        case .center: .center
        case .trailing: UIView.userInterfaceLayoutDirection(for: .unspecified) == .rightToLeft ? .left : .right
        }
    }

    private static func lineStyle(_ pattern: Text.LineStyle.Pattern?) -> NSUnderlineStyle {
        switch pattern ?? .solid {
        case .solid: .single
        case .dot: [.single, .patternDot]
        case .dash: [.single, .patternDash]
        case .dashDot: [.single, .patternDashDot]
        case .dashDotDot: [.single, .patternDashDotDot]
        }
    }

    /// An image in a line of text, and its bounds about the baseline (y up).
    final class InlineImage: NSObject {
        let image: UIImage
        let bounds: CGRect
        init(image: UIImage, bounds: CGRect) {
            self.image = image
            self.bounds = bounds
        }
    }

    private static func inlineImage(_ resolved: ResolvedImage, font: UIFont, color: Color.Resolved) -> InlineImage? {
        guard let image = UIKitImages.image(resolved) else { return nil }
        guard case .system = resolved.source else {
            return InlineImage(image: image, bounds: CGRect(x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height))
        }
        // Symbols take the text's colour and sit on its baseline.
        let tinted = UIKitImages.isTinted(resolved) ? image.withTintColor(UIColor(resolved.tint ?? color), renderingMode: .alwaysOriginal) : image
        return InlineImage(image: tinted, bounds: CGRect(origin: CGPoint(x: 0, y: -(image.baselineOffsetFromBottom ?? 0)), size: image.size))
    }

    // MARK: Measuring

    static func lineHeight(_ text: ResolvedText) -> CGFloat { font(text.font).lineHeight }

    /// The room a text style has between its lines beyond the font's own height (measured: body's lines are 22 apart at
    /// 17 points, 20.33 high). A font of a given size has none.
    static func styleLeading(_ resolved: Font.Resolved) -> CGFloat {
        guard let style = resolved.textStyle else { return 0 }
        let (size, pitch): (CGFloat, CGFloat) = switch style {
        case .largeTitle: (34, 41)
        case .title: (28, 34)
        case .title2: (22, 28)
        case .title3: (20, 25)
        case .headline, .body: (17, 22)
        case .callout: (16, 21)
        case .subheadline: (15, 20)
        case .footnote: (13, 18)
        case .caption: (12, 16)
        case .caption2: (11, 13)
        default: (17, 22)
        }
        return max(0, pitch * resolved.size / size - font(resolved).lineHeight)
    }

    static func measure(_ original: ResolvedText, width: CGFloat) -> CGSize {
        let text = original.scaled(by: fittingScale(original, width: width))
        var rect = attributedString(text).boundingRect(
            with: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil)
        if let minimumLines = text.minimumLines, minimumLines > 1 {
            rect.size.height = max(rect.height, CGFloat(minimumLines) * lineHeight(text) + CGFloat(minimumLines - 1) * (text.lineSpacing + styleLeading(text.font)))
        }
        var usedWidth = min(rect.width, width)
        if let limit = text.lineLimit {
            let maxHeight = CGFloat(limit) * lineHeight(text) + CGFloat(limit - 1) * (text.lineSpacing + styleLeading(text.font))
            if rect.height > maxHeight + 0.5 {
                // Truncated text uses the whole proposed width (the last line ends in "…").
                rect.size.height = maxHeight
                if width < .greatestFiniteMagnitude { usedWidth = width }
            }
        }
        return CGSize(width: ceilToPixel(usedWidth), height: ceilToPixel(rect.height))
    }

    /// `minimumScaleFactor`: the largest font scale (down to the factor) at which single-line text fits `width`.
    static func fittingScale(_ text: ResolvedText, width: CGFloat) -> CGFloat {
        guard text.minimumScaleFactor < 1, text.lineLimit == 1, width < .greatestFiniteMagnitude else { return 1 }
        var unlimited = text
        unlimited.lineLimit = nil
        let natural = attributedString(unlimited).size().width
        guard natural > width, natural > 0 else { return 1 }
        // Glyph widths don't scale exactly linearly; step down until it fits.
        var scale = max(text.minimumScaleFactor, width / natural)
        while scale > text.minimumScaleFactor, attributedString(unlimited.scaled(by: scale)).size().width > width {
            scale = max(text.minimumScaleFactor, scale - 0.01)
        }
        return scale
    }
}

// MARK: - Text view

final class TextNodeView: NodeView {
    override var roundsSize: Bool { false }
    private var string = NSAttributedString()
    private var resolved: ResolvedText?
    private var fittedWidth: CGFloat?
    private var hasLinks = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .text(var text) = content else { return }
        if let filter = colorFilter { text = filter.apply(text) }
        if let previous = resolved, previous.string != text.string, let animation = node?.contentAnimation {
            switch text.contentTransition._kind {
            case .identity: break
            case .numericText(let countsDown):
                // Digits roll: the new text pushes in from below (above when counting down).
                ContentTransitions.push(layer, duration: animation._effectiveDuration, fromTop: countsDown)
            default: ContentTransitions.fade(layer, duration: animation._effectiveDuration)
            }
        }
        resolved = text
        fittedWidth = nil
        string = UIKitText.attributedString(text)
        hasLinks = text.link != nil || text.runs.contains { $0.link != nil }
        updateAccessibility()
        setNeedsDisplay()
    }

    /// Like SwiftUI's, text is a static text element (modifiers may override).
    override func setDefaultAccessibility() {
        isAccessibilityElement = !(resolved?.string.isEmpty ?? true)
        accessibilityLabel = resolved?.string
        accessibilityTraits = hasLinks ? .link : .staticText
    }

    override func draw(_ rect: CGRect) {
        guard let resolved else { return }
        // `minimumScaleFactor`: shrink to the frame's width, as measured.
        if resolved.minimumScaleFactor < 1, fittedWidth != bounds.width {
            fittedWidth = bounds.width
            string = UIKitText.attributedString(resolved.scaled(by: UIKitText.fittingScale(resolved, width: bounds.width)))
        }
        if resolved.isRedacted { return drawPlaceholders(resolved) }
        if let gradient = resolved.gradient { return drawGradientText(gradient) }
        drawString()
        drawInlineImages()
    }

    private func drawString() {
        // Measured heights round to pixels: without the slack a last line that just fits is cut.
        let area = CGRect(x: 0, y: 0, width: bounds.width + 0.01, height: bounds.height + 0.5)
        string.draw(with: area, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }

    /// Text filled with a gradient: the glyphs mask the gradient.
    private func drawGradientText(_ gradient: ResolvedGradient) {
        guard let context = UIGraphicsGetCurrentContext(), bounds.width > 0, bounds.height > 0 else { return }
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        drawString()
        context.setBlendMode(.sourceIn)
        UIKitGradients.draw(gradient, in: bounds, context: context)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private func makeLayout(size: CGSize) -> (NSTextStorage, NSLayoutManager, NSTextContainer) {
        let storage = NSTextStorage(attributedString: string)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: size)
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        return (storage, layout, container)
    }

    /// Redacted text: a rounded bar per line, in the text's colour (faded).
    private func drawPlaceholders(_ text: ResolvedText) {
        let (storage, layout, container) = makeLayout(size: CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
        let font = UIKitText.font(text.font)
        UIColor(text.color).withAlphaComponent(CGFloat(text.color.opacity) * 0.16).setFill()
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, used, _, _, _ in
            guard used.minY < self.bounds.height else { return }
            let height = (font.capHeight * 2).rounded(.up) / 2
            UIBezierPath(roundedRect: CGRect(x: used.minX, y: used.midY - height / 2, width: used.width, height: height), cornerRadius: height / 4).fill()
        }
        withExtendedLifetime(storage) {}
    }

    /// Draws inline images over their zero-height placeholders, on the line's baseline.
    private func drawInlineImages() {
        guard resolved?.runs.contains(where: { $0.image != nil }) == true else { return }
        let (storage, layout, _) = makeLayout(size: CGSize(width: bounds.width + 0.01, height: .greatestFiniteMagnitude))
        string.enumerateAttribute(UIKitText.inlineImageKey, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            guard let inline = value as? UIKitText.InlineImage else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            guard line.minY < bounds.height else { return }
            let location = layout.location(forGlyphAt: glyphs.location)
            // Lines holding only placeholders report no glyph baseline: the font's then.
            let font = string.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont ?? .systemFont(ofSize: 17)
            let baseline = line.minY + max(location.y, font.ascender)
            inline.image.draw(in: CGRect(x: line.minX + location.x, y: baseline - inline.bounds.maxY, width: inline.bounds.width, height: inline.bounds.height))
        }
        withExtendedLifetime(storage) {}
    }

    // MARK: Links

    private func link(at point: CGPoint) -> URL? {
        guard hasLinks, bounds.contains(point) else { return nil }
        let (storage, layout, container) = makeLayout(size: CGSize(width: bounds.width + 0.01, height: bounds.height + 1))
        let index = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
        guard index < storage.length else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        // A finger is wider than a letter.
        guard layout.boundingRect(forGlyphRange: glyphs, in: container).insetBy(dx: -6, dy: -4).contains(point) else { return nil }
        return storage.attribute(.link, at: index, effectiveRange: nil) as? URL
    }

    /// Touches go through text unless it has a link there.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        canTakeTouches && link(at: point) != nil ? self : nil
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let point = touches.first?.location(in: self), let url = link(at: point) else { return }
        if let open = node?.actions.openURL { open(url) } else { firstAncestor(GraphHostingView.self)?.backend.openURL(url) }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}
}
#endif
