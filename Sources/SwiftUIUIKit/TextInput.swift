#if os(iOS)
import UIKit
import _SwiftUICore

/// Text fields, secure fields and editors.
final class TextFieldNodeView: ControlNodeView, UITextFieldDelegate, UITextViewDelegate {
    private var model: ResolvedTextField?
    private var wantsFocus = false
    /// Selection changes the model asked for aren't reported back.
    private var isApplying = false

    private var field: KeyTextField? { control as? KeyTextField }
    private var editor: KeyTextView? { control as? KeyTextView }

    override func apply(_ content: RenderContent, backend: UIKitBackend) {
        guard case .textField(let model) = content else { return }
        let previous = self.model
        self.model = model
        isApplying = true
        defer { isApplying = false }
        if model.isMultiline || model.wraps {
            applyEditor(model, previous: previous)
        } else {
            applyField(model)
        }
        updateFocus(model)
    }

    private func typed(_ text: String) {
        node?.actions.setText?(text)
        // The app may keep another text than the typed one (a limit on its length), which changes nothing it shows.
        guard let kept = node?.actions.currentText?(), kept != text else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Every view around has the new text by then, the outermost first.
            var hosts: [GraphHostingView] = [], view = self.superview
            while let current = view {
                if let host = current as? GraphHostingView { hosts.append(host) }
                view = current.superview
            }
            for host in hosts.reversed() where host.graph.needsUpdate && !host.graph.isUpdating { host.graph.update() }
            guard let model = self.model, let backend = self.backend else { return }
            self.apply(.textField(model), backend: backend)
        }
    }

    /// Whether the model has the text the app holds now. UIKit types waiting keys whenever its text is asked for, also
    /// while views update: what they show then is older than the typing, and must not replace it. An update with the
    /// newer text follows.
    private func isCurrent(_ model: ResolvedTextField) -> Bool {
        guard let text = node?.actions.currentText?() else { return true }
        return text == model.text
    }

    private func updateFocus(_ model: ResolvedTextField) {
        guard model.wantsFocus != wantsFocus else { return }
        wantsFocus = model.wantsFocus
        DispatchQueue.main.async { [weak self] in
            guard let self, let control = self.control, self.wantsFocus == model.wantsFocus, control.window != nil else { return }
            if model.wantsFocus, !control.isFirstResponder { control.becomeFirstResponder() } else if !model.wantsFocus, control.isFirstResponder { control.resignFirstResponder() }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Focus asked for before the view was up
        guard window != nil, wantsFocus else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.wantsFocus, let control = self.control, !control.isFirstResponder else { return }
            control.becomeFirstResponder()
        }
    }

    private func color(_ color: Color.Resolved) -> UIColor { UIColor(colorFilter?.apply(color) ?? color) }

    // MARK: Fields

    private func applyField(_ model: ResolvedTextField) {
        let field = self.field ?? {
            let field = KeyTextField()
            field.delegate = self
            field.addTarget(self, action: #selector(edited), for: .editingChanged)
            control = field
            return field
        }()
        let font = UIKitText.font(model.font)
        if field.font != font { field.font = font }
        field.textColor = color(model.color)
        // Text being composed (Japanese, Chinese) stays until it's done.
        if case let selection = field.selectedTextRange, field.markedTextRange == nil, field.text != model.text, isCurrent(model) {
            field.text = model.text
            if let selection, field.isFirstResponder { field.selectedTextRange = selection }
        }
        field.attributedPlaceholder = model.placeholder.isEmpty ? nil : NSAttributedString(string: model.placeholder, attributes: [.foregroundColor: model.placeholderColor.map(UIColor.init) ?? .placeholderText, .font: font])
        field.isEnabled = model.isEnabled
        if field.isSecureTextEntry != model.isSecure { field.isSecureTextEntry = model.isSecure }
        field.textAlignment = UIKitText.alignment(model.alignment)
        field.borderStyle = model.style == .roundedBorder ? .roundedRect : model.style == .squareBorder ? .bezel : .none
        Self.applyTraits(model, to: field)
    }

    /// A dialog's field
    static func configure(_ field: UITextField, _ model: ResolvedTextField) {
        field.text = model.text
        field.placeholder = model.placeholder
        field.isSecureTextEntry = model.isSecure
        field.isEnabled = model.isEnabled
        Self.applyTraits(model, to: field)
    }

    private static func applyTraits(_ model: ResolvedTextField, to input: some TextTraits) {
        let correction: UITextAutocorrectionType = model.isAutocorrectionDisabled ? .no : .default
        let capitals: UITextAutocapitalizationType = switch model.autocapitalization {
        case 0?: .none
        case 1?: .words
        case 3?: .allCharacters
        default: .sentences
        }
        let keyboard = UIKeyboardType(rawValue: model.keyboardType) ?? .default
        let returnKey = UIReturnKeyType(rawValue: model.returnKey) ?? .default
        let changes = input.autocorrectionType != correction || input.autocapitalizationType != capitals || input.keyboardType != keyboard || input.returnKeyType != returnKey
        input.autocorrectionType = correction
        input.spellCheckingType = model.isAutocorrectionDisabled ? .no : .default
        input.smartQuotesType = model.isAutocorrectionDisabled ? .no : .default
        input.smartDashesType = model.isAutocorrectionDisabled ? .no : .default
        input.autocapitalizationType = capitals
        input.keyboardType = keyboard
        input.returnKeyType = returnKey
        let contentType = model.contentType.map { UITextContentType(rawValue: $0) }
        if input.textContentType != contentType { input.textContentType = contentType }
        if changes, input.isFirstResponder { input.reloadInputViews() }
    }

    @objc private func edited() {
        guard let field else { return }
        typed(field.text ?? "")
    }

    func textFieldDidBeginEditing(_ textField: UITextField) { focusChanged(true) }
    func textFieldDidEndEditing(_ textField: UITextField) { focusChanged(false) }

    private func focusChanged(_ focused: Bool) {
        let host = graphHost
        if let node { host?.graph.setFocusedNode(focused ? node : nil) }
        node?.actions.focusChanged?(focused)
        if focused { revealInScrollView() }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        node?.actions.submit?()
        // As SwiftUI's, a submitted field lets the keyboard go; one the action moved the focus to keeps it.
        DispatchQueue.main.async { if textField.isFirstResponder { textField.resignFirstResponder() } }
        return false
    }

    /// Brings the field above the keyboard, which has cut the scroll view by then.
    private func revealInScrollView() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, let control = self.control, control.isFirstResponder else { return }
            var rect = self.bounds
            if let editor = self.editor, let end = editor.selectedTextRange?.end { rect = self.convert(editor.caretRect(for: end), from: editor) }
            guard rect.origin.y.isFinite else { return }
            self.firstAncestor(ScrollNodeView.self)?.reveal(self.convert(rect.insetBy(dx: 0, dy: -12), to: self.firstAncestor(ScrollNodeView.self)))
        }
    }

    // MARK: Editors

    private var placeholderLabel: UILabel?
    private var styledText: (font: Font.Resolved, color: Color.Resolved, runs: [ResolvedTextField.ForegroundRun], styles: [ResolvedTextField.StyleRun], spacing: CGFloat, alignment: TextAlignment)?

    private func applyEditor(_ model: ResolvedTextField, previous: ResolvedTextField?) {
        let editor = self.editor ?? {
            let editor = KeyTextView()
            editor.delegate = self
            editor.backgroundColor = .clear
            editor.adjustsFontForContentSizeCategory = false
            editor.textContainer.lineFragmentPadding = 0
            control = editor
            return editor
        }()
        editor.isScrollEnabled = model.isMultiline
        let inset: CGFloat = model.isMultiline ? 8 : model.style == .roundedBorder ? 7 : 0
        let insets = UIEdgeInsets(top: inset, left: model.isMultiline ? 5 : inset, bottom: inset, right: model.isMultiline ? 5 : inset)
        if editor.textContainerInset != insets { editor.textContainerInset = insets }
        editor.isEditable = model.isEnabled
        let isBordered = model.wraps && model.style == .roundedBorder
        editor.layer.borderWidth = isBordered ? 1 / UIKitText.pixelScale : 0
        editor.layer.borderColor = isBordered ? UIColor.separator.resolvedColor(with: traitCollection).cgColor : nil
        editor.layer.cornerRadius = isBordered ? 6 : 0
        editor.isFindInteractionEnabled = model.isMultiline && model.isFindEnabled
        if model.showsFindNavigator != (previous?.showsFindNavigator ?? false) {
            if model.showsFindNavigator { editor.findInteraction?.presentFindNavigator(showingReplace: false) } else { editor.findInteraction?.dismissFindNavigator() }
        }
        Self.applyTraits(model, to: editor)
        let selected = editor.selectedRange
        let changed = editor.markedTextRange == nil && editor.text != model.text && isCurrent(model)
        if changed {
            editor.text = model.text
            editor.selectedRange = NSRange(location: min(selected.location, editor.textStorage.length), length: 0)
        }
        let isStyled = styledText.map {
            $0.font == model.font && $0.color == model.color && $0.runs == model.foregroundRuns && $0.styles == model.styleRuns && $0.spacing == model.lineSpacing && $0.alignment == model.alignment
        } ?? false
        if changed || !isStyled, isCurrent(model) {
            styledText = (model.font, model.color, model.foregroundRuns, model.styleRuns, model.lineSpacing, model.alignment)
            style(editor, model)
        }
        if let selection = model.selection, isCurrent(model) {
            let range = NSRange(location: selection.lowerBound, length: selection.count)
            if editor.selectedRange != range, range.upperBound <= editor.textStorage.length { editor.selectedRange = range }
        }
        applyPlaceholder(model, in: editor)
    }

    private func style(_ editor: UITextView, _ model: ResolvedTextField) {
        guard editor.markedTextRange == nil else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = model.lineSpacing
        paragraph.alignment = UIKitText.alignment(model.alignment)
        let base: [NSAttributedString.Key: Any] = [.font: UIKitText.font(model.font), .foregroundColor: color(model.color), .paragraphStyle: paragraph]
        let storage = editor.textStorage
        let length = storage.length
        storage.beginEditing()
        storage.setAttributes(base, range: NSRange(location: 0, length: length))
        if !model.foregroundRuns.isEmpty {
            // Unicode scalar offsets → UTF-16
            let scalars = model.text.unicodeScalars
            var index = scalars.startIndex, scalar = 0, utf16 = 0
            func offset(_ target: Int) -> Int {
                if target < scalar { index = scalars.startIndex; scalar = 0; utf16 = 0 }
                while scalar < target, index < scalars.endIndex {
                    utf16 += UTF16.width(scalars[index])
                    index = scalars.index(after: index)
                    scalar += 1
                }
                return utf16
            }
            for run in model.foregroundRuns {
                let start = offset(run.range.lowerBound), end = min(offset(run.range.upperBound), length)
                if start < end { storage.addAttribute(.foregroundColor, value: color(run.color), range: NSRange(location: start, length: end - start)) }
            }
        }
        for run in model.styleRuns where run.preview == nil && run.range.lowerBound < run.range.upperBound && run.range.upperBound <= length {
            let range = NSRange(location: run.range.lowerBound, length: run.range.count)
            var font = model.font
            font.size *= run.scale
            if run.isBold { font.weight = .bold }
            if run.isItalic { font.italic = true }
            if run.isMonospaced { font.design = .monospaced }
            storage.addAttribute(.font, value: UIKitText.font(font), range: range)
            if let background = run.background { storage.addAttribute(.backgroundColor, value: color(background), range: range) }
            if run.isStruckThrough { storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
        }
        storage.endEditing()
        editor.typingAttributes = base
    }

    private func applyPlaceholder(_ model: ResolvedTextField, in editor: UITextView) {
        guard !model.placeholder.isEmpty else {
            placeholderLabel?.removeFromSuperview()
            placeholderLabel = nil
            return
        }
        let label = placeholderLabel ?? UILabel()
        if placeholderLabel == nil {
            label.numberOfLines = 0
            label.textColor = .placeholderText
            label.isUserInteractionEnabled = false
            label.isAccessibilityElement = false
            editor.addSubview(label)
            placeholderLabel = label
        }
        label.text = model.placeholder
        label.textColor = model.placeholderColor.map(UIColor.init) ?? .placeholderText
        label.font = UIKitText.font(model.font)
        label.textAlignment = UIKitText.alignment(model.alignment)
        label.isHidden = !editor.text.isEmpty
        layoutPlaceholder()
    }

    private func layoutPlaceholder() {
        guard let placeholderLabel, let editor else { return }
        let area = CGRect(origin: .zero, size: bounds.size).inset(by: editor.textContainerInset)
        placeholderLabel.frame = CGRect(origin: area.origin, size: CGSize(width: area.width, height: min(area.height, placeholderLabel.sizeThatFits(area.size).height)))
    }

    override func layoutContents() {
        super.layoutContents()
        layoutPlaceholder()
    }

    func textViewDidBeginEditing(_ textView: UITextView) { focusChanged(true) }
    func textViewDidEndEditing(_ textView: UITextView) { focusChanged(false) }

    func textViewDidChange(_ textView: UITextView) {
        placeholderLabel?.isHidden = !textView.text.isEmpty
        // A new line's height comes with the next measurement: no scrolling meanwhile.
        typed(textView.text)
        if isApplying { reportSelection(textView) }
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        if !isApplying { reportSelection(textView) }
    }

    private func reportSelection(_ textView: UITextView) {
        guard model?.tracksSelection == true else { return }
        let range = textView.selectedRange
        node?.actions.setSelection?(range.location..<(range.location + range.length))
    }

    /// Return submits a vertical-axis field that has a submit action's return key.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard text == "\n", model?.isMultiline == false, model?.returnKey != 0 else { return true }
        node?.actions.submit?()
        return false
    }
}

/// What a field and a text view have in common (UIKit's own protocol makes each of these optional).
@MainActor
private protocol TextTraits: UIView {
    var autocorrectionType: UITextAutocorrectionType { get set }
    var spellCheckingType: UITextSpellCheckingType { get set }
    var smartQuotesType: UITextSmartQuotesType { get set }
    var smartDashesType: UITextSmartDashesType { get set }
    var autocapitalizationType: UITextAutocapitalizationType { get set }
    var keyboardType: UIKeyboardType { get set }
    var returnKeyType: UIReturnKeyType { get set }
    var textContentType: UITextContentType! { get set }
}
extension UITextField: TextTraits {}
extension KeyTextView: TextTraits {}

/// Keys go to the view's `onKeyPress` handlers before they type.
final class KeyTextField: UITextField {
    override var inputAccessoryView: UIView? {
        get { graphHost?.keyboardBar ?? super.inputAccessoryView }
        set { super.inputAccessoryView = newValue }
    }
    override func becomeFirstResponder() -> Bool {
        graphHost?.typedIn = self
        return super.becomeFirstResponder()
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if graphHost?.handleKeys(presses, phase: .down, inText: true) != true { super.pressesBegan(presses, with: event) }
    }

    /// The text starts where the frame does, in the plain style too.
    override func textRect(forBounds bounds: CGRect) -> CGRect { borderStyle == .none ? bounds : super.textRect(forBounds: bounds) }
}

final class KeyTextView: UITextView {
    override var inputAccessoryView: UIView? {
        get { graphHost?.keyboardBar ?? super.inputAccessoryView }
        set { super.inputAccessoryView = newValue }
    }
    override func becomeFirstResponder() -> Bool {
        graphHost?.typedIn = self
        return super.becomeFirstResponder()
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if graphHost?.handleKeys(presses, phase: .down, inText: true) != true { super.pressesBegan(presses, with: event) }
    }
}

// MARK: - Modifiers

public struct TextInputAutocapitalization: Hashable, Sendable {
    let rawValue: Int
    public static let never = TextInputAutocapitalization(rawValue: 0)
    public static let words = TextInputAutocapitalization(rawValue: 1)
    public static let sentences = TextInputAutocapitalization(rawValue: 2)
    public static let characters = TextInputAutocapitalization(rawValue: 3)

    init(rawValue: Int) { self.rawValue = rawValue }

    public init?(_ type: UITextAutocapitalizationType) {
        switch type {
        case .none: self = .never
        case .words: self = .words
        case .sentences: self = .sentences
        case .allCharacters: self = .characters
        @unknown default: return nil
        }
    }
}

extension View {
    public nonisolated func keyboardType(_ type: UIKeyboardType) -> some View { environment(\._keyboardType, type.rawValue) }
    public nonisolated func textInputAutocapitalization(_ autocapitalization: TextInputAutocapitalization?) -> some View {
        environment(\._autocapitalization, autocapitalization?.rawValue)
    }
    public nonisolated func autocapitalization(_ style: UITextAutocapitalizationType) -> some View {
        environment(\._autocapitalization, TextInputAutocapitalization(style)?.rawValue)
    }
    /// Autofill hints for text fields (username, password, one-time code, …).
    public nonisolated func textContentType(_ type: UITextContentType?) -> some View { environment(\._textContentType, type?.rawValue) }
    public nonisolated func submitLabel(_ label: SubmitLabel) -> some View { environment(\._returnKey, UIReturnKeyType(label).rawValue) }
}

extension UIReturnKeyType {
    fileprivate init(_ label: SubmitLabel) {
        self = switch label {
        case .done: .done
        case .go: .go
        case .send: .send
        case .join: .join
        case .route: .route
        case .search: .search
        case .next: .next
        case .continue: .continue
        default: .default
        }
    }
}
#endif
