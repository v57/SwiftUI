#if os(iOS)
import UIKit
import _SwiftUICore

@MainActor
enum UIKitImages {
    /// Symbol images by what they look like: every view showing the same symbol shares one image.
    private static var symbols: [ResolvedImage: UIImage] = [:]

    static func image(_ image: ResolvedImage) -> UIImage? {
        switch image.source {
        case .system(let name):
            var key = image
            key.isResizable = false
            key.redactedColor = nil
            key.symbolEffects = []
            key.contentTransition = .interpolate
            if key.renderingMode != .hierarchical { key.tint = nil }
            if let cached = symbols[key] { return cached }
            guard let made = symbol(name, image) else { return nil }
            if symbols.count >= 512 { symbols.removeAll(keepingCapacity: true) }
            symbols[key] = made
            return made
        case .named(let name): return UIImage(named: name)
        case .platform(let platform):
            if let image = platform.object as? UIImage { return image }
            let cgImage = platform.object as! CGImage
            return UIImage(cgImage: cgImage, scale: CGFloat(cgImage.width) / max(platform.size.width, 1), orientation: .up)
        }
    }

    /// Whether the image is drawn in its view's tint (hierarchical, palette and multicolor symbols have their own colours).
    static func isTinted(_ image: ResolvedImage) -> Bool {
        guard case .system = image.source else { return image.tint != nil }
        return image.renderingMode == nil || image.renderingMode == .monochrome
    }

    private static func symbol(_ name: String, _ image: ResolvedImage) -> UIImage? {
        let scale: UIImage.SymbolScale = image.scale == .small ? .small : image.scale == .large ? .large : .medium
        var configuration = UIImage.SymbolConfiguration(pointSize: image.pointSize, weight: weight(image.weight), scale: scale)
        switch image.renderingMode {
        case .hierarchical?:
            if let color = image.paletteColors.first ?? image.tint { configuration = configuration.applying(UIImage.SymbolConfiguration(hierarchicalColor: UIColor(color))) }
        case .palette?:
            if !image.paletteColors.isEmpty { configuration = configuration.applying(UIImage.SymbolConfiguration(paletteColors: image.paletteColors.map { UIColor($0) })) }
        case .multicolor?: configuration = configuration.applying(UIImage.SymbolConfiguration.preferringMulticolor())
        case .monochrome?, nil: break
        }
        // Variants that don't exist for a symbol fall back to the closest base name.
        var candidate = name
        while true {
            let made = image.variableValue.map { UIImage(systemName: candidate, variableValue: $0, configuration: configuration) }
                ?? UIImage(systemName: candidate, withConfiguration: configuration)
            if let made { return made }
            guard let dot = candidate.lastIndex(of: ".") else { return nil }
            candidate = String(candidate[..<dot])
        }
    }

    /// The nearest weight: `symbolWeight()` rounds down, and UIKit's own values are a hair above the round ones (medium is
    /// 0.23000000417), so a medium symbol came out regular.
    static func weight(_ weight: Font.Weight) -> UIImage.SymbolWeight {
        let weights: [(UIFont.Weight, UIImage.SymbolWeight)] = [
            (.ultraLight, .ultraLight), (.thin, .thin), (.light, .light), (.regular, .regular), (.medium, .medium),
            (.semibold, .semibold), (.bold, .bold), (.heavy, .heavy), (.black, .black),
        ]
        let value = CGFloat(weight.value)
        return weights.min { abs($0.0.rawValue - value) < abs($1.0.rawValue - value) }!.1
    }
}

final class ImageNodeView: NodeView {
    /// An image drawn a fraction of a pixel larger would blur.
    override var roundsSize: Bool { false }
    private let imageView = UIImageView()
    private var resolved: ResolvedImage?
    private var placeholder: CALayer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .image(var image) = content else { return }
        if let filter = colorFilter { image = filter.apply(image) }
        let previous = resolved
        resolved = image
        let isSame = previous.map {
            $0.source == image.source && $0.pointSize == image.pointSize && $0.weight == image.weight && $0.scale == image.scale
                && $0.renderingMode == image.renderingMode && $0.paletteColors == image.paletteColors && $0.variableValue == image.variableValue
                && (image.renderingMode != .hierarchical || $0.tint == image.tint)
        } ?? false
        if !isSame || appliedFilter != colorFilter {
            appliedFilter = colorFilter
            var made = UIKitImages.image(image)
            if case .system = image.source {} else if let filter = colorFilter { made = made.map(filter.apply) }
            // A picture in a colour (`renderingMode(.template)`)
            if case .system = image.source {} else if UIKitImages.isTinted(image) { made = made?.withRenderingMode(.alwaysTemplate) }
            show(made, replacing: previous, with: image)
        }
        imageView.contentMode = image.isResizable ? .scaleToFill : .scaleAspectFit
        imageView.tintColor = UIKitImages.isTinted(image) ? image.tint.map { UIColor($0) } : nil
        // Symbol animations only run on views in a window (added again on attach).
        if window != nil { SymbolEffects.update(imageView, from: previous?.symbolEffects ?? [], to: image.symbolEffects) }
        updateAccessibility()
        imageView.isHidden = image.redactedColor != nil
        showPlaceholder(image.redactedColor)
        layoutContents()
    }

    /// Like SwiftUI's, an image is an element named by its symbol or file.
    override func setDefaultAccessibility() {
        guard let resolved, !resolved.isDecorative else { return super.setDefaultAccessibility() }
        isAccessibilityElement = true
        accessibilityTraits = .image
        // UIKit looks a symbol's name up only once a screen reader asks.
        accessibilityLabel = resolved.label
        if case .system(let name) = resolved.source { accessibilityIdentifier = name }
    }

    override var accessibilityLabel: String? {
        get {
            if let label = super.accessibilityLabel { return label }
            if case .named(let name)? = resolved?.source { return name }
            // UIKit names symbols in lower case.
            guard case .system? = resolved?.source else { return imageView.image?.accessibilityLabel }
            return imageView.image?.accessibilityLabel?.capitalized
        }
        set { super.accessibilityLabel = newValue }
    }

    private var appliedFilter: ColorFilterChain?

    private func show(_ image: UIImage?, replacing previous: ResolvedImage?, with next: ResolvedImage) {
        guard let previous, let image, let animation = node?.contentAnimation else {
            imageView.image = image
            return
        }
        // Animated image change: symbols replace, others cross-fade.
        switch next.contentTransition._kind {
        case .identity: imageView.image = image
        case .symbolEffect, .interpolate where next.source.isSymbol && previous.source.isSymbol:
            SymbolEffects.replace(imageView, with: image, effect: next.contentTransition._kind)
        default:
            ContentTransitions.fade(layer, duration: animation._effectiveDuration)
            imageView.image = image
        }
    }

    /// Redacted: a square of the image's smaller side.
    private func showPlaceholder(_ color: Color.Resolved?) {
        guard let color else {
            placeholder?.removeFromSuperlayer()
            placeholder = nil
            return
        }
        let square = placeholder ?? CALayer()
        if placeholder == nil { layer.addSublayer(square) }
        placeholder = square
        square.backgroundColor = UIColor(color).withAlphaComponent(CGFloat(color.opacity) * 0.16).cgColor
    }

    override func layoutContents() {
        imageView.frame = bounds
        if let placeholder {
            let side = min(bounds.width, bounds.height)
            placeholder.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
            placeholder.cornerRadius = side / 6
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, let effects = resolved?.symbolEffects.filter({ $0.trigger == nil }), !effects.isEmpty else { return }
        SymbolEffects.update(imageView, from: [], to: effects)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}

// MARK: - Colour filters

/// `grayscale`, `saturation`, … UIKit's layers take no public filters, so the views inside take the filters over their
/// own colours and pictures. Embedded UIKit views keep theirs.
struct ColorFilterChain: Hashable {
    /// Innermost first
    var filters: [ColorFilter]

    func apply(_ color: Color.Resolved) -> Color.Resolved { filters.reduce(color) { Self.apply($1, to: $0) } }

    func apply(_ image: ResolvedImage) -> ResolvedImage {
        var image = image
        image.tint = image.tint.map(apply)
        image.paletteColors = image.paletteColors.map(apply)
        return image
    }

    func apply(_ gradient: ResolvedGradient) -> ResolvedGradient {
        var gradient = gradient
        // Filters aren't linear (they clamp): the colours between two stops are filtered too.
        var stops: [ResolvedGradient.Stop] = []
        for (index, stop) in gradient.stops.enumerated() {
            if index > 0, gradient.stops[index - 1].color != stop.color {
                let from = gradient.stops[index - 1]
                for step in 1..<16 {
                    let t = CGFloat(step) / 16
                    var between = stop
                    between.location = from.location + (stop.location - from.location) * t
                    let f = Float(t), a = from.color, b = stop.color
                    between.color = Color.Resolved(red: a.red + (b.red - a.red) * f, green: a.green + (b.green - a.green) * f,
                                                   blue: a.blue + (b.blue - a.blue) * f, opacity: a.opacity + (b.opacity - a.opacity) * f)
                    stops.append(between)
                }
            }
            stops.append(stop)
        }
        for index in stops.indices { stops[index].color = apply(stops[index].color) }
        gradient.stops = stops
        return gradient
    }

    func apply(_ text: ResolvedText) -> ResolvedText {
        var text = text
        text.color = apply(text.color)
        text.background = text.background.map(apply)
        text.gradient = text.gradient.map(apply)
        for index in text.runs.indices {
            text.runs[index].color = apply(text.runs[index].color)
            text.runs[index].background = text.runs[index].background.map(apply)
            text.runs[index].image = text.runs[index].image.map(apply)
        }
        return text
    }

    func apply(_ shape: ResolvedShape) -> ResolvedShape {
        var shape = shape
        shape.fill = shape.fill.map(apply)
        shape.stroke = shape.stroke.map(apply)
        shape.gradient = shape.gradient.map(apply)
        if let color = shape.shadow?.color { shape.shadow?.color = apply(color) }
        return shape
    }

    func apply(_ image: UIImage) -> UIImage {
        guard let cgImage = image.cgImage else { return image }
        var output = CIImage(cgImage: cgImage)
        for filter in filters {
            // The filters are affine in the colour: where black, red, green and blue go says it all.
            let zero = Self.apply(filter, to: .init(red: 0, green: 0, blue: 0)), red = Self.apply(filter, to: .init(red: 1, green: 0, blue: 0))
            let green = Self.apply(filter, to: .init(red: 0, green: 1, blue: 0)), blue = Self.apply(filter, to: .init(red: 0, green: 0, blue: 1))
            func row(_ channel: KeyPath<Color.Resolved, Float>) -> CIVector {
                CIVector(x: CGFloat(red[keyPath: channel] - zero[keyPath: channel]), y: CGFloat(green[keyPath: channel] - zero[keyPath: channel]),
                         z: CGFloat(blue[keyPath: channel] - zero[keyPath: channel]), w: 0)
            }
            output = output.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": row(\.red), "inputGVector": row(\.green), "inputBVector": row(\.blue), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(zero.opacity)),
                "inputBiasVector": CIVector(x: CGFloat(zero.red), y: CGFloat(zero.green), z: CGFloat(zero.blue), w: 0),
            ])
        }
        guard let made = Self.context.createCGImage(output, from: output.extent) else { return image }
        return UIImage(cgImage: made, scale: image.scale, orientation: image.imageOrientation)
    }

    private nonisolated(unsafe) static let context = CIContext(options: [.workingColorSpace: NSNull()])

    /// Not clamped: a chain's middle values may leave the range, and `CIColorMatrix` needs the exact slopes.
    private static func apply(_ filter: ColorFilter, to color: Color.Resolved) -> Color.Resolved {
        var color = color
        func map(_ change: (Float) -> Float) { color.red = change(color.red); color.green = change(color.green); color.blue = change(color.blue) }
        func saturate(_ amount: Double) {
            let gray = 0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue
            map { gray + ($0 - gray) * Float(amount) }
        }
        switch filter {
        case .grayscale(let amount): saturate(max(0, 1 - amount))
        case .saturation(let amount): saturate(amount)
        case .brightness(let amount): map { $0 + Float(amount) }
        case .contrast(let amount): map { ($0 - 0.5) * Float(amount) + 0.5 }
        case .invert: map { 1 - $0 }
        case .multiply(let other):
            color.red *= other.red; color.green *= other.green; color.blue *= other.blue; color.opacity *= other.opacity
        case .hueRotation(let radians):
            // The standard luminance-preserving rotation
            let c = Float(cos(radians)), s = Float(sin(radians)), r = color.red, g = color.green, b = color.blue
            color.red = (0.213 + c * 0.787 - s * 0.213) * r + (0.715 - c * 0.715 - s * 0.715) * g + (0.072 - c * 0.072 + s * 0.928) * b
            color.green = (0.213 - c * 0.213 + s * 0.143) * r + (0.715 + c * 0.285 + s * 0.140) * g + (0.072 - c * 0.072 - s * 0.283) * b
            color.blue = (0.213 - c * 0.213 - s * 0.787) * r + (0.715 - c * 0.715 + s * 0.715) * g + (0.072 + c * 0.928 + s * 0.072) * b
        case .luminanceToAlpha:
            color.opacity *= 0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue
            map { _ in 0 }
        }
        return color
    }
}

// MARK: - Gradients

enum UIKitGradients {
    /// Gradient colours; transparent stops take their neighbour's (SwiftUI interpolates premultiplied, Core Animation
    /// doesn't: fading to clear black would darken the gradient).
    static func colors(_ stops: [ResolvedGradient.Stop]) -> [CGColor] {
        stops.indices.map { index in
            var color = stops[index].color
            if color.opacity == 0 {
                let neighbor = stops[..<index].last(where: { $0.color.opacity > 0 }) ?? stops[(index + 1)...].first(where: { $0.color.opacity > 0 })
                if let neighbor { color = Color.Resolved(red: neighbor.color.red, green: neighbor.color.green, blue: neighbor.color.blue, opacity: 0) }
            }
            return UIColor(color).cgColor
        }
    }

    static func draw(_ gradient: ResolvedGradient, in bounds: CGRect, context: CGContext) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let made = CGGradient(colorsSpace: space, colors: colors(gradient.stops) as CFArray, locations: gradient.stops.map(\.location)) else { return }
        func point(_ unit: UnitPoint) -> CGPoint { CGPoint(x: bounds.minX + unit.x * bounds.width, y: bounds.minY + unit.y * bounds.height) }
        let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        switch gradient.kind {
        case let .linear(start, end): context.drawLinearGradient(made, start: point(start), end: point(end), options: options)
        case let .radial(center, startRadius, endRadius):
            context.drawRadialGradient(made, startCenter: point(center), startRadius: startRadius, endCenter: point(center), endRadius: endRadius, options: options)
        default: context.drawLinearGradient(made, start: point(.leading), end: point(.trailing), options: options)
        }
    }

    static func configure(_ layer: CAGradientLayer, _ gradient: ResolvedGradient, size: CGSize) {
        layer.colors = colors(gradient.stops)
        layer.locations = gradient.stops.map { NSNumber(value: Double($0.location)) }
        switch gradient.kind {
        case let .linear(start, end):
            layer.type = .axial
            layer.startPoint = CGPoint(x: start.x, y: start.y)
            layer.endPoint = CGPoint(x: end.x, y: end.y)
        case let .radial(center, _, endRadius):
            layer.type = .radial
            layer.startPoint = CGPoint(x: center.x, y: center.y)
            layer.endPoint = CGPoint(x: center.x + endRadius / max(size.width, 1), y: center.y + endRadius / max(size.height, 1))
        case let .elliptical(center, _, endFraction):
            layer.type = .radial
            layer.startPoint = CGPoint(x: center.x, y: center.y)
            layer.endPoint = CGPoint(x: center.x + endFraction, y: center.y + endFraction)
        case let .angular(center, startAngle, _):
            layer.type = .conic
            layer.startPoint = CGPoint(x: center.x, y: center.y)
            layer.endPoint = CGPoint(x: center.x + cos(startAngle * .pi / 180), y: center.y + sin(startAngle * .pi / 180))
        }
    }
}
#endif
