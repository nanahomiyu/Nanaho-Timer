import Foundation
import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

/// In-app appearance override for Nanaho Timer (iOS / iPadOS + macOS).
///
/// Mirrors the Windows `AppSettings.theme` and Android
/// `ConfigStore.themeMode` contracts so all three platforms persist the
/// same three-way option (light / dark / system) under their respective
/// store keys. On iOS the SwiftUI tree applies the resolved
/// `preferredColorScheme` - `system` returns ``nil`` to defer to iOS -
/// and ``applyUIKitAppearance()`` additionally sets the window-level
/// `overrideUserInterfaceStyle` + force-redraws the window tree on every
/// switch (glass backdrops have the same draw-time laziness as macOS).
/// On macOS the override is applied at the AppKit level instead
/// (``applyAppKitAppearance()``): `preferredColorScheme` only *requests*
/// a window appearance, and the window's `effectiveAppearance` re-resolves
/// lazily - AppKit-backed backdrops (material / Liquid Glass cards) kept
/// the stale appearance until the window happened to redraw, and reverting
/// to `system` did not take effect until the window lost/regained key
/// status. `NSApplication.appearance` re-resolves every window (setup +
/// floating overlay panel) in one pass, the macOS analogue of Android's
/// `AppCompatDelegate.setDefaultNightMode`; ``applyAppKitAppearance()``
/// then force-redraws each window's view tree because backdrop rendering
/// is resolved lazily at draw time (see the inline comment there).
@MainActor
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    enum Mode: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }

        var iconName: String {
            switch self {
            case .system: return "desktopcomputer"
            case .light: return "sun.max"
            case .dark: return "moon"
            }
        }
    }

    @Published private(set) var mode: Mode

    private let defaultsKey = "NanahoTimer.theme"

    private init() {
        let stored = AppDefaults.store.string(forKey: defaultsKey).flatMap(Mode.init(rawValue:)) ?? .system
        mode = stored
        pending = stored
        #if os(macOS)
        applyAppKitAppearance(stored)
        #elseif os(iOS)
        applyUIKitAppearance(stored)
        #endif
    }

    /// `animated`: the setup screen's theme picker cross-fades the whole
    /// window from the old look to the new one (one 220 ms fade); never under
    /// Reduce Motion.
    ///
    /// Publishing the mode before the next run-loop turn would change the
    /// SwiftUI palette ahead of the system chrome and glass. In that turn,
    /// start the fade or cover the old look, apply the platform appearance,
    /// then publish the mode so all three change together.
    func setMode(_ mode: Mode, animated: Bool = false) {
        guard mode != pending else { return }
        pending = mode
        AppDefaults.store.set(mode.rawValue, forKey: defaultsKey)
        #if os(macOS)
        let fade = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #elseif os(iOS)
        let fade = animated && !UIAccessibility.isReduceMotionEnabled
        #else
        let fade = false
        #endif
        // One turn later: `setMode` may run inside a SwiftUI update.
        Task { @MainActor in
            guard self.pending == mode, self.mode != mode else { return }
            #if os(macOS)
            self.applyAppKitAppearance(mode, fade: fade)
            #elseif os(iOS)
            self.applyUIKitAppearance(mode, cover: true, fade: fade)
            #endif
            self.mode = mode
            #if os(macOS)
            // Draw the new palette in this same pass, with the new appearance.
            for window in NSApplication.shared.windows where window.isVisible {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            #elseif os(iOS)
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                for window in scene.windows where !window.isHidden {
                    window.layoutIfNeeded()
                }
            }
            #endif
        }
    }

    /// The mode last asked for (``mode`` follows it one turn later).
    private var pending: Mode

    /// Cross-fade length (the desktop `--t-theme`).
    static let fadeDuration: Double = 0.22

    var preferredColorScheme: ColorScheme? {
        #if os(macOS)
        // AppKit owns the macOS override (see class doc). Returning nil keeps
        // SwiftUI from layering its own window-appearance request on top -
        // the two mechanisms racing is exactly what left stale-dark cards.
        return nil
        #else
        switch mode {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
        #endif
    }

    #if os(macOS)
    /// Window-layer crossfade works on pre-26 material windows, but on macOS 26+
    /// `CATransition` blanks `GlassEffectContainer` content during identity
    /// rebuilds (flashing blank header and dock controls).
    static var usesWindowFadeTransition: Bool {
        if #available(macOS 26, *) {
            return false
        }
        return true
    }

    /// The AppKit half of a switch, now (``setMode`` runs it one turn after
    /// the request, outside any SwiftUI update). Every window's view tree is
    /// marked dirty so AppKit-drawn chrome (scrollers, native controls)
    /// repaints in the same pass. NOTE: not sufficient for glass / material
    /// backdrops - Liquid Glass resolves its scheme at effect creation and
    /// ignores redraws; those are rebuilt via the `themeRebuildKey` identity
    /// keying in GlassStyles / AdaptiveGlass, from the mode published right
    /// after this.
    private func applyAppKitAppearance(_ mode: Mode, fade: Bool = false) {
        let appearance: NSAppearance?
        switch mode {
        case .light: appearance = NSAppearance(named: .aqua)
        case .dark: appearance = NSAppearance(named: .darkAqua)
        case .system: appearance = nil
        }
        if fade && Self.usesWindowFadeTransition {
            // A fade transition on each window's root layer: this commit
            // (the appearance and the palette together) cross-fades as one image.
            for window in NSApplication.shared.windows where window.isVisible {
                guard let layer = window.contentView?.superview?.layer ?? window.contentView?.layer else { continue }
                let transition = CATransition()
                transition.type = .fade
                transition.duration = Self.fadeDuration
                transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(transition, forKey: "nanaho.theme")
            }
        }
        NSApplication.shared.appearance = appearance
        for window in NSApplication.shared.windows {
            if let content = window.contentView {
                Self.markNeedsDisplay(content)
            }
            window.invalidateShadow()
        }
    }

    private static func markNeedsDisplay(_ view: NSView) {
        view.needsDisplay = true
        for subview in view.subviews {
            markNeedsDisplay(subview)
        }
    }
    #endif

    #if os(iOS)
    /// UIKit mirror of ``applyAppKitAppearance(_:fade:)``, now (one turn
    /// after the request). `preferredColorScheme` stays in place on iOS (it
    /// keeps future presentations covered declaratively); the window-level
    /// `overrideUserInterfaceStyle` makes the new traits current app-wide and
    /// the dirty-walk repaints UIKit-drawn chrome. On iOS 16-25 a snapshot
    /// cover cross-fades the window (220 ms, or instant under Reduce Motion);
    /// on iOS 26+ Liquid Glass switches atomically in one `layoutIfNeeded()`
    /// pass because UIKit window snapshots drop glass backdrop blur (flashing
    /// unblurred reflections) and `CATransition` blanks `GlassEffectContainer`
    /// content during identity rebuilds. NOTE: glass / material backdrops
    /// rebuild via the `themeRebuildKey` identity keying.
    ///
    /// Whether switching a window from `current` to `target` changes its
    /// resolved light/dark appearance (e.g. Dark -> System on a Dark device
    /// keeps the same appearance and needs no repaint or cover).
    static func appearanceChanges(
        current: UIUserInterfaceStyle,
        target: UIUserInterfaceStyle,
        system: UIUserInterfaceStyle
    ) -> Bool {
        let resolvedTarget = target == .unspecified ? system : target
        guard current != .unspecified, resolvedTarget != .unspecified else { return true }
        return current != resolvedTarget
    }

    /// Snapshot covers work on pre-26 material windows, but on iOS 26+
    /// `UIView.snapshotView` / `drawHierarchy` bypass live Liquid Glass blur
    /// and flash raw reflections across cards and pills.
    static var usesSnapshotCover: Bool {
        if #available(iOS 26, *) {
            return false
        }
        return true
    }

    static func style(_ mode: Mode) -> UIUserInterfaceStyle {
        switch mode {
        case .light: return .light
        case .dark: return .dark
        case .system: return .unspecified
        }
    }

    private func applyUIKitAppearance(_ mode: Mode, cover: Bool = false, fade: Bool = false) {
        let style = Self.style(mode)
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            let systemStyle = scene.traitCollection.userInterfaceStyle
            for window in scene.windows {
                let changed = Self.appearanceChanges(
                    current: window.traitCollection.userInterfaceStyle,
                    target: style,
                    system: systemStyle
                )
                if Self.usesSnapshotCover, cover, changed, window.isKeyWindow,
                   let picture = window.snapshotView(afterScreenUpdates: false) {
                    picture.isUserInteractionEnabled = false
                    window.addSubview(picture)
                    UIView.animate(
                        withDuration: fade ? Self.fadeDuration : 0, delay: Self.coverSettle,
                        options: [.curveEaseInOut, .beginFromCurrentState],
                        animations: { picture.alpha = 0 },
                        completion: { _ in picture.removeFromSuperview() }
                    )
                }
                window.overrideUserInterfaceStyle = style
                if changed { Self.markNeedsDisplay(window) }
            }
        }
    }

    /// How long the old look's cover waits for the new look to draw under it
    /// (SwiftUI's pass, then the glass rebuilt by identity).
    static let coverSettle: Double = 0.05

    private static func markNeedsDisplay(_ view: UIView) {
        view.setNeedsDisplay()
        for subview in view.subviews {
            markNeedsDisplay(subview)
        }
    }
    #endif
}
