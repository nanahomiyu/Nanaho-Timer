#if os(macOS)
import AppKit
import SwiftUI

/// Whether the window a view is in is on screen: not minimised, not hidden
/// with its app (Command-H), not fully covered by other windows (AppKit's
/// occlusion state). `scenePhase` misses all three on macOS, so Nanaho
/// (she pauses only when the setup screen is not on screen) reads this.
struct WindowVisibilityReader: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = { visible = $0 }
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.onChange = { visible = $0 }
    }

    static func dismantleNSView(_ view: ProbeView, coordinator: ()) { view.stop() }

    /// On screen: occlusion says visible and the window is not minimised.
    static func onScreen(_ window: NSWindow) -> Bool {
        window.occlusionState.contains(.visible) && !window.isMiniaturized
    }

    final class ProbeView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var last: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            let center = NotificationCenter.default
            for name in [
                NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
            ] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
            }
            report()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func report() {
            guard let window else { return }
            let now = WindowVisibilityReader.onScreen(window)
            guard now != last else { return }
            last = now
            // Never inside a SwiftUI update.
            DispatchQueue.main.async { [weak self] in self?.onChange?(now) }
        }

        func stop() {
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers = []
            last = nil
        }
    }
}
#endif
