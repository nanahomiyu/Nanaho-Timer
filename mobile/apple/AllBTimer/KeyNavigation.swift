import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Was the last input a navigation key? Only then does the control with the
/// focus draw a ring: a person who tapped or clicked sees none, whatever opens,
/// closes or takes the focus afterwards, and one who used the keyboard sees
/// where they are.
///
/// Tab, the arrows, Home, End and Page Up / Down turn it on (not inside a text
/// field, where the same keys move the caret), any touch, pen, button or wheel
/// turns it off, every other key leaves it alone.
@MainActor
final class KeyNavigation: ObservableObject {
    static let shared = KeyNavigation()
    @Published private(set) var on = false

    func moved() { if !on { on = true } }
    func pointed() { if on { on = false } }

    #if os(macOS)
    /// Tab, the four arrows, Home, End, Page Up, Page Down.
    private static let tab: UInt16 = 48
    private static let movers: Set<UInt16> = [123, 124, 125, 126, 115, 119, 116, 121]

    func saw(_ event: NSEvent) {
        guard event.type == .keyDown else { return pointed() }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return }
        if event.keyCode == Self.tab { return moved() }
        if Self.movers.contains(event.keyCode), !(event.window?.firstResponder is NSText) { moved() }
    }

    private var monitor: Any?
    private var windows = 0

    /// One monitor while any of our windows is up; it only looks.
    fileprivate func watch() {
        windows += 1
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { event in
            MainActor.assumeIsolated { KeyNavigation.shared.saw(event) }
            return event
        }
    }

    fileprivate func unwatch() {
        windows -= 1
        guard windows == 0, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        pointed()
    }
    #else
    /// The system names the way the focus went only when a key moved it: a
    /// sheet that opens or closes hands the focus over without a heading.
    func focusWent(_ heading: UIFocusHeading) {
        if !heading.isEmpty { moved() }
    }

    private init() {
        NotificationCenter.default.addObserver(forName: UIFocusSystem.didUpdateNotification, object: nil, queue: nil) { note in
            guard let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext else { return }
            MainActor.assumeIsolated { KeyNavigation.shared.focusWent(context.focusHeading) }
        }
    }
    #endif
}

/// Keeps ``KeyNavigation`` told while it is in a window (every sheet and
/// popover of an iPhone or iPad window is in that window too).
struct KeyNavigationWatch: View {
    var body: some View { Probe().frame(width: 0, height: 0).accessibilityHidden(true) }

    #if canImport(UIKit)
    private struct Probe: UIViewRepresentable {
        func makeUIView(context: Context) -> ProbeView { ProbeView() }
        func updateUIView(_ view: ProbeView, context: Context) {}
    }

    /// Sees every touch go down, never claims, cancels or delays one.
    final class TouchDown: UIGestureRecognizer, MascotPassiveRecognizer {
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            KeyNavigation.shared.pointed()
            state = .failed
        }
    }

    final class ProbeView: UIView {
        private var recognizer: TouchDown?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Listening from now on: made with the first ring, it missed the Tab that asked for it.
            _ = KeyNavigation.shared
            if let r = recognizer { r.view?.removeGestureRecognizer(r) }
            recognizer = nil
            guard let window else { return }
            let r = TouchDown()
            r.cancelsTouchesInView = false
            r.delaysTouchesEnded = false
            window.addGestureRecognizer(r)
            recognizer = r
        }
    }
    #else
    private struct Probe: NSViewRepresentable {
        func makeNSView(context: Context) -> ProbeView { ProbeView() }
        func updateNSView(_ view: ProbeView, context: Context) {}
        static func dismantleNSView(_ view: ProbeView, coordinator: ()) { view.watching = false }
    }

    final class ProbeView: NSView {
        var watching = false {
            didSet {
                guard watching != oldValue else { return }
                watching ? KeyNavigation.shared.watch() : KeyNavigation.shared.unwatch()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watching = window != nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    #endif
}

/// The keyboard ring: 2 wide, 2 outside the control's own shape, or 2 inside
/// where the parent clips (rows, segments, menu items, stepper halves).
struct KeyRing<S: InsettableShape>: View {
    let shape: S
    var inside = false
    @ObservedObject private var keys = KeyNavigation.shared
    @Environment(\.setupPalette) private var palette

    var body: some View {
        if keys.on {
            shape.inset(by: inside ? 3 : -3).stroke(palette.focus, lineWidth: 2).allowsHitTesting(false)
        }
    }
}
