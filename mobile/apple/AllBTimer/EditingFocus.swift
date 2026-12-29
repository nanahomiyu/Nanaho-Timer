import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// A press outside a text field ends editing so the offset field releases focus.
/// macOS: a local mouse-down monitor while the setup window has a field
/// editor; iOS: a window tap recogniser that never cancels or delays the
/// touch it sees. The press still does what it does (a button press ends the
/// edit, then acts). Put ``EditingEndsOutside`` in the setup screen's background.
enum EditingFocus {
    #if canImport(UIKit)
    /// The view being edited, if any, in `window`.
    static func editing(in window: UIWindow) -> UIView? {
        firstResponder(in: window)
    }

    private static func firstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        for sub in view.subviews {
            if let hit = firstResponder(in: sub) { return hit }
        }
        return nil
    }

    /// Whether a tap at `point` (in `root`) ends the edit of `editing`:
    /// anywhere but on a text input (the edited one or another, which takes
    /// the focus itself) or the edited row (its +/- button sits beside the
    /// field: the number pad has no minus key).
    static func ends(at point: CGPoint, editing: UIView?, in root: UIView) -> Bool {
        guard let editing, editing is UITextInput else { return false }
        let field = editing.convert(editing.bounds, to: root)
        if field.insetBy(dx: -root.bounds.width, dy: -6).contains(point) { return false }
        return !inputContains(point, in: root, root: root)
    }

    private static func inputContains(_ point: CGPoint, in view: UIView, root: UIView) -> Bool {
        if view.isHidden { return false }
        if view is UITextInput, view.convert(view.bounds, to: root).contains(point) { return true }
        return view.subviews.contains { inputContains(point, in: $0, root: root) }
    }
    #else
    /// The text field being edited in `window` (its field editor's owner), if any.
    static func editing(in window: NSWindow) -> NSView? {
        guard let editor = window.firstResponder as? NSText, editor.isFieldEditor else { return nil }
        return editor.delegate as? NSView ?? editor
    }

    /// Whether a press at `point` (window coordinates) ends the edit of
    /// `editing`: anywhere but on a text field (the edited one or another,
    /// which takes the focus itself). Geometry, not `hitTest`: the hosting
    /// view answers a hit test for its own content.
    static func ends(at point: NSPoint, editing: NSView?, in content: NSView) -> Bool {
        guard let editing else { return false }
        if editing.convert(editing.bounds, to: nil).contains(point) { return false }
        return !fieldContains(point, in: content)
    }

    private static func fieldContains(_ point: NSPoint, in view: NSView) -> Bool {
        if view.isHidden { return false }
        if view is NSTextField, view.convert(view.bounds, to: nil).contains(point) { return true }
        return view.subviews.contains { fieldContains(point, in: $0) }
    }

    /// A mouse-down in `window` at `point` (window coordinates): ends the edit when it lands outside it.
    @discardableResult
    static func pressed(in window: NSWindow, at point: NSPoint) -> Bool {
        guard let editing = editing(in: window), let content = window.contentView,
              ends(at: point, editing: editing, in: content) else { return false }
        window.makeFirstResponder(nil)
        return true
    }
    #endif
}

/// Installs ``EditingFocus`` on the window it is in, while it is in one.
struct EditingEndsOutside: View {
    var body: some View {
        Probe().frame(width: 0, height: 0).accessibilityHidden(true)
    }

    #if canImport(UIKit)
    private struct Probe: UIViewRepresentable {
        func makeUIView(context: Context) -> ProbeView { ProbeView() }
        func updateUIView(_ view: ProbeView, context: Context) {}
    }

    final class ProbeView: UIView {
        private var recognizer: UITapGestureRecognizer?

        private final class DismissTapRecognizer: UITapGestureRecognizer, MascotPassiveRecognizer {}

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let r = recognizer { r.view?.removeGestureRecognizer(r) }
            recognizer = nil
            guard let window else { return }
            let r = DismissTapRecognizer(target: self, action: #selector(tapped(_:)))
            r.cancelsTouchesInView = false
            r.delaysTouchesBegan = false
            r.delaysTouchesEnded = false
            r.delegate = Simultaneous.shared
            window.addGestureRecognizer(r)
            recognizer = r
        }

        @objc private func tapped(_ r: UITapGestureRecognizer) {
            guard let window, let editing = EditingFocus.editing(in: window) else { return }
            if EditingFocus.ends(at: r.location(in: window), editing: editing, in: window) { window.endEditing(true) }
        }
    }

    private final class Simultaneous: NSObject, UIGestureRecognizerDelegate {
        static let shared = Simultaneous()
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
    #else
    private struct Probe: NSViewRepresentable {
        func makeNSView(context: Context) -> ProbeView { ProbeView() }
        func updateNSView(_ view: ProbeView, context: Context) {}
        static func dismantleNSView(_ view: ProbeView, coordinator: ()) { view.stop() }
    }

    final class ProbeView: NSView {
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                if let window = self?.window, event.window === window {
                    EditingFocus.pressed(in: window, at: event.locationInWindow)
                }
                return event
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
    #endif
}

/// What stands in a field but is not stored yet, with the stored value it was typed over. Once
/// anything else changes that value (Reset, a swatch, a preset) the draft is void: a field settles
/// whenever it goes, long after the edit, and an old draft would undo the newer choice.
struct FieldDraft<Edit, Stored: Equatable> {
    let edit: Edit
    let over: Stored

    func current(_ stored: Stored) -> Edit? { over == stored ? edit : nil }
}

/// Focus belongs to one guide or attached sheet. Ignore the delayed blur
/// of a responder which has already handed off to its partner.
@MainActor
final class SetupEditing: ObservableObject {
    @Published private(set) var active = false
    private var owner: String?
    private var cancel: (() -> Void)?

    func begin(_ id: String, cancel: @escaping () -> Void) {
        owner = id
        self.cancel = cancel
        if !active { active = true }
    }

    func end(_ id: String) {
        guard owner == id else { return }
        owner = nil
        cancel = nil
        DispatchQueue.main.async { [weak self] in
            guard let self, owner == nil, active else { return }
            active = false
        }
    }

    @discardableResult
    func escape() -> Bool {
        guard active else { return false }
        let action = cancel
        cancel = nil
        action?()
        return true
    }
}

private struct SetupEditingKey: EnvironmentKey {
    static let defaultValue: SetupEditing? = nil
}

extension EnvironmentValues {
    var setupEditing: SetupEditing? {
        get { self[SetupEditingKey.self] }
        set { self[SetupEditingKey.self] = newValue }
    }
}

struct FieldEscape: ViewModifier {
    var focused: Bool
    let cancel: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 17, macOS 14, *) {
            content.onKeyPress(.escape, phases: [.down, .repeat]) { press in
                guard focused else { return .ignored }
                if press.phase == .down { cancel() }
                return .handled
            }
        } else {
            content.background {
                if focused {
                    Button(action: cancel) { EmptyView() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

#if os(macOS)
/// Dismisses a macOS sheet or popover when the user clicks outside it on its
/// parent window, consuming the click so nothing underneath is pressed.
/// Modal confirmations (`NSApp.modalWindow != nil`) are never dismissed.
enum MacPopupDismiss {
    @MainActor
    static func shouldDismiss(
        eventWindow: NSWindow?,
        screenPoint: NSPoint,
        popup: NSWindow,
        parent: NSWindow?,
        colorPanelVisible: Bool? = nil,
        colorPanelFrame: NSRect? = nil,
        hasModal: Bool? = nil
    ) -> Bool {
        let modal = hasModal ?? (NSApp.modalWindow != nil)
        guard !modal, popup.attachedSheet == nil else { return false }
        if eventWindow === popup { return false }
        let cpVisible = colorPanelVisible ?? NSColorPanel.shared.isVisible
        let cpFrame = colorPanelFrame ?? NSColorPanel.shared.frame
        if cpVisible, cpFrame.contains(screenPoint) { return false }
        if let children = popup.childWindows, children.contains(where: { $0 === eventWindow && $0.isVisible }) {
            return false
        }
        if popup.frame.contains(screenPoint) { return false }
        if let parent, eventWindow === parent { return true }
        if parent == nil, eventWindow != nil { return true }
        return false
    }
}

/// Attaches a local mouse-down monitor to a macOS sheet or popover window so
/// clicking empty space or any control outside the popup closes it and consumes
/// the click without activating what lies underneath.
struct MacOutsideClickDismiss: NSViewRepresentable {
    let dismiss: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        MonitorView(dismiss: dismiss)
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.dismiss = dismiss
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stop()
    }

    final class MonitorView: NSView {
        var dismiss: () -> Void
        private var monitor: Any?

        init(dismiss: @escaping () -> Void) {
            self.dismiss = dismiss
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let popup = self.window else { return event }
                let parent = popup.sheetParent ?? popup.parent
                let screenPoint = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
                guard MacPopupDismiss.shouldDismiss(
                    eventWindow: event.window,
                    screenPoint: screenPoint,
                    popup: popup,
                    parent: parent
                ) else { return event }
                self.dismiss()
                return nil
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
#endif
