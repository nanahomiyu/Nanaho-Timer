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
        case light, dark, system
        var id: String { rawValue }
    }

    @Published private(set) var mode: Mode

    private let defaultsKey = "NanahoTimer.theme"

    private init() {
        if let stored = UserDefaults.standard.string(forKey: defaultsKey),
           let parsed = Mode(rawValue: stored)
        {
            self.mode = parsed
        } else {
            self.mode = .system
        }
        #if os(macOS)
        applyAppKitAppearance()
        #elseif os(iOS)
        applyUIKitAppearance()
        #endif
    }

    func setMode(_ mode: Mode) {
        guard mode != self.mode else { return }
        self.mode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: defaultsKey)
        #if os(macOS)
        applyAppKitAppearance()
        #elseif os(iOS)
        applyUIKitAppearance()
        #endif
    }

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
    private func applyAppKitAppearance() {
        let appearance: NSAppearance?
        switch mode {
        case .light: appearance = NSAppearance(named: .aqua)
        case .dark: appearance = NSAppearance(named: .darkAqua)
        case .system: appearance = nil
        }
        // Deferred one runloop turn: `setMode` runs inside a SwiftUI update
        // (the theme Menu action mutates the @Published mode), and swapping
        // the app appearance mid-update left part of the hierarchy on the
        // old appearance. After the swap, every window's view tree is marked
        // dirty so AppKit-drawn chrome (scrollers, native controls) repaints
        // in the same pass. NOTE: this walk is NOT sufficient for glass /
        // material backdrops - Liquid Glass resolves its scheme at effect
        // creation and ignores redraws; those are rebuilt via the
        // `themeRebuildKey` identity keying in GlassStyles / AdaptiveGlass.
        Task { @MainActor in
            NSApplication.shared.appearance = appearance
            for window in NSApplication.shared.windows {
                if let content = window.contentView {
                    Self.markNeedsDisplay(content)
                }
                window.invalidateShadow()
            }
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
    /// UIKit mirror of ``applyAppKitAppearance()``. `preferredColorScheme`
    /// stays in place on iOS (it keeps future presentations covered
    /// declaratively); the window-level `overrideUserInterfaceStyle` makes
    /// the new traits current app-wide and the dirty-walk repaints
    /// UIKit-drawn chrome. Same one-turn deferral: `setMode` runs inside a
    /// SwiftUI update. NOTE: neither step refreshes glass / material
    /// backdrops - Liquid Glass resolves its scheme at effect creation and
    /// ignores redraws; those are rebuilt via the `themeRebuildKey`
    /// identity keying in GlassStyles / AdaptiveGlass.
    private func applyUIKitAppearance() {
        let style: UIUserInterfaceStyle
        switch mode {
        case .light: style = .light
        case .dark: style = .dark
        case .system: style = .unspecified
        }
        Task { @MainActor in
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                for window in scene.windows {
                    window.overrideUserInterfaceStyle = style
                    Self.markNeedsDisplay(window)
                }
            }
        }
    }

    private static func markNeedsDisplay(_ view: UIView) {
        view.setNeedsDisplay()
        for subview in view.subviews {
            markNeedsDisplay(subview)
        }
    }
    #endif

    var iconName: String {
        switch mode {
        case .light: return "sun.max"
        case .dark: return "moon"
        case .system: return "circle.lefthalf.filled"
        }
    }
}
