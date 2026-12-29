import AppKit
import SwiftUI

/// Only the setup window owns these keys. Keep Return and Escape with a
/// focused control, and every editing key with the field editor (including IME).
struct MacSetupShortcuts: NSViewRepresentable {
    let live: Bool
    let start: () -> Void
    let stop: () -> Void
    var isPopoverOpen: () -> Bool = { MascotPopovers.shared.hasOpenPresentation }
    var dismissPopover: () -> Bool = { MascotPopovers.shared.dismissOpenPopovers() }

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.keys = self
    }

    static func dismantleNSView(_ view: Probe, coordinator: ()) {
        view.detach()
    }

    @discardableResult
    func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown, event.window === window, window.attachedSheet == nil,
              !event.isARepeat, !(window.firstResponder is NSText), !(window.firstResponder is NSTextField)
        else { return false }

        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if isPopoverOpen() {
            if flags.isEmpty, event.keyCode == 53 {
                _ = dismissPopover()
                return true
            }
            return false
        }
        if live, flags == .command, event.charactersIgnoringModifiers == "." {
            stop()
            return true
        }
        guard flags.isEmpty, window.firstResponder === window || window.firstResponder === window.contentView
        else { return false }
        switch (live, event.keyCode) {
        case (false, 36), (false, 76): start() // Return and keypad Enter
        case (true, 53): stop() // Escape
        default: return false
        }
        return true
    }

    /// Clear AppKit's automatic initial first responder on non-text controls
    /// (e.g. header theme segments) when the setup window first opens, while
    /// never disturbing active text fields or later keyboard/pointer focus.
    @discardableResult
    static func clearInitialFocusIfNeeded(in window: NSWindow) -> Bool {
        guard window.attachedSheet == nil,
              let responder = window.firstResponder,
              responder !== window,
              responder !== window.contentView,
              !(responder is NSText),
              !(responder is NSTextField)
        else { return false }
        return window.makeFirstResponder(nil)
    }

    final class Probe: NSView {
        var keys: MacSetupShortcuts?
        private var monitor: Any?
        private var keyObserver: NSObjectProtocol?
        private var clearedInitialFocus = false
        private var sawUserInput = false
        /// Open menus own their keys: Return and Escape never reach the overlay.
        private var menuDepth = 0
        private var menuObservers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            _ = MascotPopovers.shared
            clearedInitialFocus = false
            sawUserInput = false
            menuObservers = [(NSMenu.didBeginTrackingNotification, 1), (NSMenu.didEndTrackingNotification, -1)].map { name, change in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.menuDepth = max(0, self.menuDepth + change)
                    }
                }
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window else { return event }
                if event.window === window { self.sawUserInput = true }
                guard window.isKeyWindow, NSApp.modalWindow == nil, self.menuDepth == 0,
                      self.keys?.handle(event, in: window) == true else { return event }
                return nil
            }
            if window.isKeyWindow {
                clearInitialFocusOnce(in: window)
            } else {
                keyObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
                ) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window else { return }
                        self.clearInitialFocusOnce(in: window)
                    }
                }
            }
        }

        private func clearInitialFocusOnce(in window: NSWindow) {
            guard !clearedInitialFocus else { return }
            clearedInitialFocus = true
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
            keyObserver = nil
            guard !sawUserInput else { return }
            _ = MacSetupShortcuts.clearInitialFocusIfNeeded(in: window)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, !self.sawUserInput else { return }
                _ = MacSetupShortcuts.clearInitialFocusIfNeeded(in: window)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
            keyObserver = nil
            menuObservers.forEach(NotificationCenter.default.removeObserver)
            menuObservers = []
            menuDepth = 0
        }
    }
}

/// Defers keyboard-triggered overlay mutations onto the next main run-loop
/// turn (outside SwiftUI's view update pass) and coalesces duplicate triggers
/// within the same turn so focused Space/Return cannot double-fire.
@MainActor
final class OverlayActionDispatcher: ObservableObject {
    private var pending = false

    func dispatch(_ action: @escaping () -> Void) {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pending = false
            action()
        }
    }
}

@available(macOS 14, *)
extension MacSetupShortcuts {
    static func handleOverlayActionKey(
        _ key: KeyEquivalent,
        modifiers: EventModifiers,
        live: Bool,
        popoverOpen: Bool,
        dismissPopover: () -> Void,
        dispatch: () -> Void
    ) -> KeyPress.Result {
        guard modifiers.intersection([.shift, .option, .control, .command]).isEmpty else {
            return .ignored
        }
        if popoverOpen {
            if key == .escape {
                dismissPopover()
                return .handled
            }
            return .ignored
        }
        guard key == .space || key == (live ? .escape : .return) else {
            return .ignored
        }
        dispatch()
        return .handled
    }
}

@available(macOS 14, *)
private struct OverlayActionKeysModifier: ViewModifier {
    let live: Bool
    let action: () -> Void
    @StateObject private var dispatcher = OverlayActionDispatcher()

    func body(content: Content) -> some View {
        content
            .focusable()
            // SetupPressStyle draws the keyboard ring.
            .ownFocusRing()
            .onKeyPress(keys: [.space, .return, .escape], phases: .down) { key in
                MacSetupShortcuts.handleOverlayActionKey(
                    key.key,
                    modifiers: key.modifiers,
                    live: live,
                    popoverOpen: MascotPopovers.shared.hasOpenPresentation,
                    dismissPopover: { _ = MascotPopovers.shared.dismissOpenPopovers() },
                    dispatch: { dispatcher.dispatch(action) }
                )
            }
    }
}

// Tab also needs to reach the action when the system skips ordinary
// buttons. This focus target owns its own activation, never a field's.
extension View {
    @ViewBuilder
    func overlayActionKeys(live: Bool, perform action: @escaping () -> Void) -> some View {
        if #available(macOS 14, *) {
            modifier(OverlayActionKeysModifier(live: live, action: action))
        } else {
            self
        }
    }
}
