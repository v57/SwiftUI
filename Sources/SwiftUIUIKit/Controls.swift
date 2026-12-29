#if os(iOS)
import UIKit
import _SwiftUICore

/// A button: its bezel, press state and label (the children).
final class ButtonNodeView: NodeView {
    private var info: ResolvedButton?
    private var glass: BackdropView?
    /// The platter of a circle around a wider label: it is only as wide as the button is high.
    private var disc: UIView?
    private var fill: UIColor?
    override var showsPress: Bool { true }
    override func showPressed(_ pressed: Bool) { isPressed = pressed }
    private var isPressed = false {
        didSet {
            guard isPressed != oldValue else { return }
            if fillsRow { row?.setRowPressed(isPressed) }
            updateLook()
            layoutContents()
        }
    }
    /// Touches anywhere on its list row press it.
    var fillsRow: Bool { info?.fillsRow == true && info?.isEnabled == true && canTakeTouches }
    private var row: EffectNodeView? {
        var view = superview
        while let current = view {
            if let effect = current as? EffectNodeView, effect.isListRow { return effect }
            view = current.superview
        }
        return nil
    }
    private var touch: UITouch?
    private var start = CGPoint.zero
    private var repeatTimer: Timer?

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .button(let button) = content else { return }
        info = button
        updateLook()
        layoutContents()
        updateAccessibility()
    }

    override func setDefaultAccessibility() {
        isAccessibilityElement = true
        accessibilityTraits = info?.isEnabled == false ? [.button, .notEnabled] : info?.isOn == true ? [.button, .selected] : .button
    }

    override var underlay: UIView? { glass ?? disc }

    private var hasBezel: Bool { info.map { ![.plain, .borderless, .link].contains($0.style) } ?? false }

    private func updateLook() {
        guard let info else { return }
        var fill: UIColor?
        switch info.style {
        case .automatic, .bordered: fill = (info.isEnabled ? info.tint : nil).map { UIColor(filtered($0)).withAlphaComponent(0.25) } ?? .secondarySystemFill
        case .borderedProminent: fill = !info.isEnabled ? .secondarySystemFill : info.tint.map { UIColor(filtered($0)) } ?? tintColor
        case .plain, .borderless, .link: fill = nil
        }
        if #available(iOS 26.0, *), info.isGlass {
            let view = glass ?? BackdropView()
            if glass == nil {
                insertSubview(view, at: 0)
                glass = view
            }
            let isProminent = info.style == .borderedProminent && info.isEnabled
            var tint = info.tint.map(filtered)
            if isProminent, tint == nil {
                var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
                tintColor.resolvedColor(with: traitCollection).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
                tint = Color.Resolved(red: Float(red), green: Float(green), blue: Float(blue), opacity: Float(alpha))
            }
            view.show(ResolvedBackdrop(kind: .glass, isDark: traitCollection.userInterfaceStyle == .dark, tint: isProminent ? tint : nil))
            fill = nil
        } else {
            glass?.removeFromSuperview()
            glass = nil
        }
        fill = fill?.resolvedColor(with: traitCollection)
        // Disabled, the label is fainter and the platter isn't.
        if !info.isEnabled, let color = fill { fill = color.withAlphaComponent(min(color.cgColor.alpha / 0.75, 1)) }
        self.fill = fill
        baseAlpha = !info.isEnabled ? (info.style == .plain ? 0.5 : hasBezel && !info.isGlass ? 0.75 : 1) : isPressed && !(fillsRow && row != nil) ? (hasBezel ? 0.75 : 0.45) : 1
    }

    private func filtered(_ color: Color.Resolved) -> Color.Resolved { colorFilter?.apply(color) ?? color }

    override func layoutContents() {
        guard let info, hasBezel else {
            layer.cornerRadius = 0
            layer.backgroundColor = nil
            disc?.removeFromSuperview()
            disc = nil
            return
        }
        let half = min(bounds.width, bounds.height) / 2
        layer.cornerCurve = .continuous
        switch info.borderShape._kind {
        case .circle where bounds.width != bounds.height:
            let frame = CGRect(x: bounds.midX - half, y: bounds.midY - half, width: half * 2, height: half * 2)
            layer.backgroundColor = nil
            layer.cornerRadius = 0
            if let glass { return glass.layAsBezel(in: frame, radius: half) }
            let disc = self.disc ?? UIView()
            if self.disc == nil {
                disc.isUserInteractionEnabled = false
                insertSubview(disc, at: 0)
                self.disc = disc
            }
            disc.frame = frame
            disc.layer.cornerRadius = half
            disc.backgroundColor = fill
            return
        case .capsule, .circle, .automatic: layer.cornerRadius = half
        case .roundedRectangle(let radius): layer.cornerRadius = min(radius ?? 10, half)
        }
        disc?.removeFromSuperview()
        disc = nil
        layer.backgroundColor = fill?.cgColor
        glass?.layAsBezel(in: bounds, radius: layer.cornerRadius)
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        updateLook()
        layoutContents()
    }

    /// The label takes no touches of its own.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        canTakeTouches && bounds.contains(point) ? self : nil
    }

    private func isInside(_ touch: UITouch) -> Bool {
        let slop: CGFloat = touch.type == .indirectPointer ? 0 : 60
        if fillsRow, let row { return row.bounds.insetBy(dx: 0, dy: -slop / 3).contains(touch.location(in: row)) }
        return bounds.insetBy(dx: -slop, dy: -slop).contains(touch.location(in: self))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touch == nil, let info, info.isEnabled, let first = touches.first else { return }
        touch = first
        start = first.location(in: nil)
        isPressed = true
        send(.began, first)
        guard info.repeats else { return }
        // Fires now, then repeats while held.
        node?.actions.primary?()
        repeatTimer = .scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.repeatTimer = .scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { if self?.isPressed == true { self?.node?.actions.primary?() } }
                }
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let adopter { return adopter.touchesMoved(touches, with: event) }
        guard let touch else { return }
        send(.moved, touch)
        if handOver(touch, from: start) { return endTouch() }
        isPressed = isInside(touch)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let adopter {
            self.adopter = nil
            return adopter.touchesEnded(touches, with: event)
        }
        guard let touch, touches.contains(touch) else { return }
        send(.ended, touch)
        let inside = isInside(touch)
        let repeated = repeatTimer != nil
        endTouch()
        if inside, !repeated { _ = activate() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let adopter {
            self.adopter = nil
            return adopter.touchesCancelled(touches, with: event)
        }
        if let touch { send(.cancelled, touch) }
        endTouch()
    }

    /// A `simultaneousGesture` around the button hears its touches too.
    private func send(_ phase: PointerEvent.Phase, _ touch: UITouch) {
        node?.actions.pointer?(PointerEvent(phase: phase, location: touch.location(in: self), timestamp: touch.timestamp))
    }

    private func endTouch() {
        touch = nil
        isPressed = false
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    override var canActivate: Bool { true }

    override func activate() -> Bool {
        guard info?.isEnabled == true, let primary = node?.actions.primary else { return false }
        primary()
        return true
    }
}

/// A view wrapping one UIKit control, which takes the touches and speaks for the node.
class ControlNodeView: NodeView {
    var control: UIView? {
        didSet {
            guard control !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let control { addSubview(control) }
            layoutContents()
        }
    }

    override var accessibilityTarget: UIView { control ?? self }

    override func layoutContents() { control?.frame = bounds }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard canTakeTouches, let control else { return nil }
        return control.hitTest(control.convert(point, from: self), with: event)
    }
}

final class ToggleNodeView: ControlNodeView {
    private var model: ResolvedToggle?

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .toggle(let toggle) = content else { return }
        model = toggle
        if toggle.style == .checkbox || toggle.style == .radio {
            let button = control as? UIButton ?? {
                let button = UIButton(type: .custom)
                button.addTarget(self, action: #selector(tapped), for: .touchUpInside)
                control = button
                return button
            }()
            let name = toggle.style == .radio
                ? (toggle.isOn ? "largecircle.fill.circle" : "circle")
                : toggle.isMixed ? "minus.square.fill" : toggle.isOn ? "checkmark.square.fill" : "square"
            button.setImage(UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)), for: .normal)
            button.tintColor = toggle.isOn || toggle.isMixed ? nil : .secondaryLabel
            button.isEnabled = toggle.isEnabled
            button.accessibilityTraits = .toggleButton
            button.accessibilityValue = toggle.isOn ? "1" : "0"
        } else {
            let view = control as? UISwitch ?? {
                let view = UISwitch()
                view.addTarget(self, action: #selector(switched), for: .valueChanged)
                control = view
                return view
            }()
            if view.isOn != toggle.isOn { view.setOn(toggle.isOn, animated: window != nil) }
            view.isEnabled = toggle.isEnabled
            view.onTintColor = toggle.tint.map { UIColor(colorFilter?.apply($0) ?? $0) }
        }
    }

    override func layoutContents() {
        guard let view = control as? UISwitch else { return super.layoutContents() }
        let size = view.intrinsicContentSize
        view.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// Tapping a mixed checkbox turns everything on.
    @objc private func tapped() { node?.actions.setBool?(model?.isMixed == true || model?.isOn == false) }

    @objc private func switched(_ sender: UISwitch) {
        node?.actions.setBool?(sender.isOn)
        // The binding may not have taken it.
        DispatchQueue.main.async { [weak self] in
            if let isOn = self?.model?.isOn, sender.isOn != isOn { sender.setOn(isOn, animated: true) }
        }
    }
}

final class SliderNodeView: ControlNodeView {
    private let slider = UISlider()

    override init(frame: CGRect) {
        super.init(frame: frame)
        slider.addTarget(self, action: #selector(changed), for: .valueChanged)
        slider.addTarget(self, action: #selector(began), for: .touchDown)
        slider.addTarget(self, action: #selector(ended), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        control = slider
    }

    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .slider(let model) = content else { return }
        slider.minimumValue = Float(model.range.lowerBound)
        slider.maximumValue = Float(model.range.upperBound)
        if slider.value != Float(model.value) { slider.value = Float(model.value) }
        slider.isEnabled = model.isEnabled
        slider.setThumbImage(model.showsThumb ? nil : UIImage(), for: .normal)
    }

    @objc private func changed() { node?.actions.setDouble?(Double(slider.value)) }
    @objc private func began() { node?.actions.editingChanged?(true) }
    @objc private func ended() { node?.actions.editingChanged?(false) }
}

final class StepperNodeView: ControlNodeView {
    private let stepper = UIStepper()

    override init(frame: CGRect) {
        super.init(frame: frame)
        stepper.stepValue = 1
        stepper.addTarget(self, action: #selector(changed), for: .valueChanged)
        control = stepper
    }

    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .stepper(let model) = content else { return }
        // It stands at 0 and says only which half was pressed.
        stepper.minimumValue = model.canDecrement ? -1 : 0
        stepper.maximumValue = model.canIncrement ? 1 : 0
        stepper.isEnabled = model.isEnabled
    }

    override func layoutContents() {
        let size = stepper.intrinsicContentSize
        stepper.frame = CGRect(x: bounds.width - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    @objc private func changed() {
        let change = stepper.value
        stepper.value = 0
        if change != 0 { node?.actions.setDouble?(change) }
    }
}

/// The tab bar along the bottom edge: the node goes to the end of the screen, behind the keyboard too.
final class TabBarNodeView: ControlNodeView, UITabBarDelegate {
    private let bar = UITabBar()
    private var model: ResolvedTabBar?

    override init(frame: CGRect) {
        super.init(frame: frame)
        bar.delegate = self
        control = bar
    }

    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .tabBar(let model) = content else { return }
        if model.items.map(\.title) != self.model?.items.map(\.title) || model.items.map(\.systemImage) != self.model?.items.map(\.systemImage) || model.items.map(\.image) != self.model?.items.map(\.image) {
            bar.setItems(model.items.map(Self.item), animated: false)
        }
        self.model = model
        for (item, resolved) in zip(bar.items ?? [], model.items) where item.badgeValue != resolved.badge { item.badgeValue = resolved.badge }
        bar.tintColor = model.tint.map { UIColor(colorFilter?.apply($0) ?? $0) }
        showSelection()
    }

    private static func item(_ item: ResolvedTabBar.Item) -> UITabBarItem {
        // The bar shows filled symbols.
        let symbol = item.systemImage.flatMap { UIImage(systemName: $0 + ".fill") ?? UIImage(systemName: $0) }
        return UITabBarItem(title: item.title.isEmpty ? nil : item.title, image: symbol ?? item.image.flatMap { UIImage(named: $0) }, selectedImage: nil)
    }

    private func showSelection() {
        let items = bar.items ?? []
        let selected = model?.selected.flatMap { items.indices.contains($0) ? items[$0] : nil }
        if bar.selectedItem !== selected { bar.selectedItem = selected }
    }

    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
        guard let index = tabBar.items?.firstIndex(of: item) else { return }
        node?.actions.setDouble?(Double(index))
        // The app may have refused.
        DispatchQueue.main.async { [weak self] in self?.showSelection() }
    }

    override func layoutContents() {
        let below = window.map { max(0, min($0.safeAreaInsets.bottom, convert(bounds, to: $0).maxY - ($0.bounds.maxY - $0.safeAreaInsets.bottom))) } ?? 0
        let height = min(bounds.height, 49 + below)
        bar.frame = CGRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        layoutContents()
    }
}

final class ActivityNodeView: ControlNodeView {
    private let indicator = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        indicator.hidesWhenStopped = false
        control = indicator
    }

    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case let .activityIndicator(size, tint) = content else { return }
        let style: UIActivityIndicatorView.Style = size > 20 ? .large : .medium
        if indicator.style != style { indicator.style = style }
        indicator.color = tint.map { UIColor(colorFilter?.apply($0) ?? $0) } ?? .secondaryLabel
        indicator.transform = size < 20 ? CGAffineTransform(scaleX: size / 20, y: size / 20) : .identity
        if !indicator.isAnimating { indicator.startAnimating() }
    }

    override func layoutContents() { indicator.center = CGPoint(x: bounds.midX, y: bounds.midY) }

    /// Animations stop with the window.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, !indicator.isAnimating { indicator.startAnimating() }
    }
}

final class DatePickerNodeView: ControlNodeView {
    private let picker = UIDatePicker()

    override init(frame: CGRect) {
        super.init(frame: frame)
        picker.addTarget(self, action: #selector(changed), for: .valueChanged)
        control = picker
    }

    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .datePicker(let model) = content else { return }
        let style = Self.nativeStyle(model.style)
        if picker.preferredDatePickerStyle != style { picker.preferredDatePickerStyle = style }
        let date = model.components.contains(.date), time = model.components.contains(.hourAndMinute)
        picker.datePickerMode = date && time ? .dateAndTime : date ? .date : .time
        picker.minimumDate = model.range?.lowerBound
        picker.maximumDate = model.range?.upperBound
        if picker.date != model.date { picker.date = model.date }
        picker.isEnabled = model.isEnabled
        // A picker takes its own size with a new style.
        layoutContents()
    }

    @objc private func changed() { node?.actions.setDate?(picker.date) }

    static func nativeStyle(_ style: DatePickerStyleKind) -> UIDatePickerStyle { style == .graphical ? .inline : style == .wheel ? .wheels : .compact }
}

final class ColorWellNodeView: ControlNodeView {
    private let well = UIColorWell()

    override init(frame: CGRect) {
        super.init(frame: frame)
        well.addTarget(self, action: #selector(changed), for: .valueChanged)
        control = well
    }

    required init?(coder: NSCoder) { fatalError() }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .colorWell(let color) = content else { return }
        let shown = UIColor(color)
        if well.selectedColor != shown { well.selectedColor = shown }
    }

    @objc private func changed() {
        guard let color = well.selectedColor else { return }
        node?.actions.setColor?(Color.Resolved(color))
    }
}

extension Color.Resolved {
    init(_ color: UIColor) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        if !color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            var white: CGFloat = 0
            color.getWhite(&white, alpha: &alpha)
            (red, green, blue) = (white, white, white)
        }
        self.init(red: Float(red), green: Float(green), blue: Float(blue), opacity: Float(alpha))
    }
}
#endif
