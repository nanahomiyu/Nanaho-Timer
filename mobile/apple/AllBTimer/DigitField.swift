import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

extension String {
    /// Hardware keyboards and input methods can deliver full-width digits.
    var decimalDigits: [Int] {
        unicodeScalars.compactMap { scalar in
            guard scalar.properties.numericType == .decimal else { return nil }
            return Character(scalar).wholeNumberValue
        }
    }
}

/// A pair moves focus synchronously. In particular the next keystroke after
/// the completed hour belongs to the minute, even before SwiftUI redraws.
@MainActor
final class DigitPair: ObservableObject {
    /// The active field's `first` flag, or nil while neither field has focus.
    /// Routing needs it at once; the platform can also move the first
    /// responder inside a layout pass, where publishing is not allowed.
    var active: Bool? {
        didSet {
            guard active != oldValue else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, shown != active else { return }
                shown = active
            }
        }
    }
    /// The same flag for drawing the focus, one main turn later.
    @Published private(set) var shown: Bool?
    weak var left: DigitTextField?
    weak var right: DigitTextField?

    func focus(first: Bool) {
        guard active != first, let field = first ? left : right else { return }
        #if os(iOS)
        field.becomeFirstResponder()
        #else
        field.window?.makeFirstResponder(field)
        #endif
    }
}

/// Native text fields keep selection, copy/paste, IME and the system
/// keyboard. A time segment handles each insertion as type-ahead, whereas
/// a window field reports the edited string with its native selection.
struct DigitField {
    enum Event {
        case type(String), paste(String), delete, step(Int), submit, cancel, blur
    }

    let pair: DigitPair
    let first: Bool
    let time: Bool
    let label: String
    let id: String
    let text: String
    let size: CGFloat
    var error: String? = nil
    let send: (Event) -> Void
    @Environment(\.setupEditing) var editing
    @Environment(\.setupPalette) var palette
    @EnvironmentObject var localization: LocalizationManager

    @MainActor func attach(_ field: DigitTextField) {
        field.input = self
        if first { pair.left = field } else { pair.right = field }
    }

    @MainActor func began(_ field: DigitTextField) {
        pair.active = first
        editing?.begin(id) { [weak field] in field?.cancelEdit() }
    }

    @MainActor func ended() {
        editing?.end(id)
        if pair.active == first { pair.active = nil }
        send(.blur)
    }

    /// Input methods can also insert a complete time without going through
    /// the Paste menu. Never strip a colon and reinterpret it as keystrokes.
    func insertTime(_ value: String) {
        if value.isEmpty { send(.delete) }
        else if value.contains(":") { send(.paste(value)) }
        else { send(.type(value)) }
    }

    /// Reject non-digits before they can delete a selected value.
    func windowText(_ raw: String) -> String {
        let digits = raw.decimalDigits
        if !raw.isEmpty && digits.isEmpty { return text }
        return digits.prefix(2).map(String.init).joined()
    }
}

#if os(iOS)
extension DigitField: UIViewRepresentable {
    func makeUIView(context: Context) -> DigitTextField {
        let field = DigitTextField()
        field.textAlignment = .center
        field.borderStyle = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.keyboardType = .numbersAndPunctuation
        field.delegate = field
        field.addTarget(field, action: #selector(DigitTextField.changed), for: .editingChanged)
        if UIDevice.current.userInterfaceIdiom == .phone {
            field.keyboardType = .numberPad
            let bar = UIToolbar()
            bar.items = [.flexibleSpace(), UIBarButtonItem(title: localization.t("keyboard_done"), style: .done,
                                                           target: field, action: #selector(UIResponder.resignFirstResponder))]
            bar.items?.last?.accessibilityIdentifier = "digits_keyboard_done"
            // The filled key keeps white words in both themes, so it takes the deeper accent.
            if #available(iOS 26, *) { bar.tintColor = UIColor(SetupPalette(isDark: false).accent) }
            bar.sizeToFit()
            field.inputAccessoryView = bar
        }
        return field
    }

    func updateUIView(_ field: DigitTextField, context: Context) {
        attach(field)
        field.accessibilityIdentifier = id
        field.accessibilityLabel = label
        field.accessibilityHint = error
        field.accessibilityTraits.insert(.adjustable)
        field.font = FontLoader.uiKitTimerFont(size: size)
        field.textColor = UIColor(palette.ink)
        field.tintColor = UIColor(palette.accent)
        (field.inputAccessoryView as? UIToolbar)?.items?.last?.title = localization.t("keyboard_done")
        // Updating a first responder's text can synchronously deliver the
        // next queued keystroke. Keep it outside SwiftUI's update pass.
        guard field.text != text else { return }
        if field.isFirstResponder {
            DispatchQueue.main.async { [weak field] in field?.display() }
        } else {
            field.display()
        }
    }
}

final class DigitTextField: UITextField, UITextFieldDelegate {
    var input: DigitField!

    func display() {
        guard markedTextRange == nil, text != input.text else { return }
        text = input.text
        if isFirstResponder { selectAll(nil) }
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        input.began(self)
        // UIKit places the insertion point after the focus callback.
        DispatchQueue.main.async { [weak self] in
            guard let self, isFirstResponder, markedTextRange == nil else { return }
            selectAll(nil)
        }
    }

    func textFieldDidEndEditing(_ textField: UITextField) { input.ended() }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        resignFirstResponder()
        return false
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString text: String) -> Bool {
        guard markedTextRange == nil else { return true }
        if input.time {
            input.insertTime(text)
            return false
        }
        return text.isEmpty || !text.decimalDigits.isEmpty
    }

    override func paste(_ sender: Any?) {
        guard input.time else { super.paste(sender); return }
        if let text = UIPasteboard.general.string { input.send(.paste(text)) }
    }

    @objc func changed() {
        guard markedTextRange == nil else { return }
        let value = text ?? ""
        if input.time {
            text = input.text
            input.insertTime(value)
        } else {
            let digits = input.windowText(value)
            if value != digits { text = digits }
            input.send(.type(digits))
        }
    }

    override func accessibilityIncrement() { input.send(.step(1)) }
    override func accessibilityDecrement() { input.send(.step(-1)) }

    override var keyCommands: [UIKeyCommand]? {
        guard markedTextRange == nil, let input else { return super.keyCommands }
        var keys = [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, UIKeyCommand.inputEscape]
        if input.time { keys.append(input.first ? UIKeyCommand.inputRightArrow : UIKeyCommand.inputLeftArrow) }
        return keys.map {
            let command = UIKeyCommand(input: $0, modifierFlags: [], action: #selector(key(_:)))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    func cancelEdit() {
        guard markedTextRange == nil else { return }
        input.send(.cancel)
        resignFirstResponder()
    }

    @objc private func key(_ command: UIKeyCommand) {
        switch command.input {
        case UIKeyCommand.inputUpArrow: input.send(.step(1))
        case UIKeyCommand.inputDownArrow: input.send(.step(-1))
        case UIKeyCommand.inputEscape: cancelEdit()
        default: input.pair.focus(first: !input.first)
        }
    }
}
#else
extension DigitField: NSViewRepresentable {
    func makeNSView(context: Context) -> DigitTextField {
        let field = DigitTextField()
        field.cell = DigitCell(textCell: "")
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .center
        // AppKit's single-line mode can shift Inter above its cell.
        field.cell?.isScrollable = true
        field.delegate = field
        return field
    }

    func updateNSView(_ field: DigitTextField, context: Context) {
        attach(field)
        field.setAccessibilityIdentifier(id)
        field.setAccessibilityLabel(label)
        field.setAccessibilityHelp(error)
        FontLoader.registerBundledFonts()
        field.font = NSFont(name: "Inter-Bold", size: size) ?? .monospacedDigitSystemFont(ofSize: size, weight: .bold)
        field.textColor = NSColor(palette.ink)
        let editor = field.currentEditor() as? NSTextView
        if editor?.hasMarkedText() != true && field.stringValue != text {
            field.stringValue = text
            editor?.selectAll(nil)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DigitTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 44, height: ceil(nsView.intrinsicContentSize.height))
    }
}

final class DigitTextField: NSTextField, NSTextFieldDelegate {
    var input: DigitField!
    private var wheel: CGFloat = 0

    func cancelEdit() {
        input.send(.cancel)
        window?.makeFirstResponder(nil)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        input.began(self)
        wheel = 0
        // A paired field can take focus directly, bypassing AppKit's
        // key-view traversal. Reveal its label below the preview too.
        if !input.time { scrollToVisible(bounds.insetBy(dx: 0, dy: -40)) }
        currentEditor()?.selectAll(nil)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let entering = currentEditor() == nil
        super.mouseDown(with: event)
        if entering { currentEditor()?.selectAll(nil) }
    }

    func controlTextDidEndEditing(_ obj: Notification) { input.ended() }

    func controlTextDidChange(_ obj: Notification) {
        guard let editor = currentEditor() as? NSTextView, !editor.hasMarkedText() else { return }
        if input.time {
            let value = editor.string
            editor.string = input.text
            editor.selectAll(nil)
            input.insertTime(value)
        } else {
            let digits = input.windowText(editor.string)
            if editor.string != digits { editor.string = digits }
            input.send(.type(digits))
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard input.time, let editor = currentEditor() as? NSTextView, !editor.hasMarkedText(),
              event.scrollingDeltaY != 0, event.modifierFlags.intersection([.control, .command]).isEmpty else {
            super.scrollWheel(with: event)
            return
        }
        wheel += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 40 : (event.scrollingDeltaY < 0 ? -1 : 1)
        let steps = Int(wheel)
        wheel -= CGFloat(steps)
        if steps != 0 { input.send(.step(steps)) }
    }

    override func accessibilityPerformIncrement() -> Bool { input.send(.step(1)); return true }
    override func accessibilityPerformDecrement() -> Bool { input.send(.step(-1)); return true }
}

/// AppKit normally shares one field editor across the whole window. These
/// shortcuts and the whole-time paste must stay local to the digit fields.
private final class DigitCell: NSTextFieldCell {
    private let editor = DigitEditor()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor.isFieldEditor = true
        editor.field = controlView as? DigitTextField
        return editor
    }
}

private final class DigitEditor: NSTextView {
    weak var field: DigitTextField?

    override func paste(_ sender: Any?) {
        guard let input = field?.input, input.time else { super.paste(sender); return }
        if let text = NSPasteboard.general.string(forType: .string) { input.send(.paste(text)) }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard let input = field?.input, !hasMarkedText(),
              let text = (string as? NSAttributedString)?.string ?? string as? String else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        if input.time {
            input.insertTime(text)
        } else if !text.decimalDigits.isEmpty {
            super.insertText(string, replacementRange: replacementRange)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let field, field.input.time else { super.scrollWheel(with: event); return }
        field.scrollWheel(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { super.cancelOperation(sender) } else { field?.cancelEdit() }
    }

    /// Return and Escape also belong to the window (Start / Skip). Handle
    /// them in the editor while typing, before a default button can take them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, editCommand(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !editCommand(event) { super.keyDown(with: event) }
    }

    private func editCommand(_ event: NSEvent) -> Bool {
        guard let input = field?.input, !hasMarkedText(),
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 126: input.send(.step(1))
        case 125: input.send(.step(-1))
        case 124 where input.time && input.first: input.pair.focus(first: false)
        case 123 where input.time && !input.first: input.pair.focus(first: true)
        case 51 where input.time, 117 where input.time: input.send(.delete)
        case 36, 76: input.send(.submit)
        case 53: if !event.isARepeat { field?.cancelEdit() }
        default: return false
        }
        return true
    }
}
#endif
