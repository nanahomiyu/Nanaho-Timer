import Foundation
import SwiftUI

/// In-app appearance override for Nanaho Timer (iOS / iPadOS).
///
/// Mirrors the Windows `AppSettings.theme` and Android
/// `ConfigStore.themeMode` contracts so all three platforms persist the
/// same three-way option (light / dark / system) under their respective
/// store keys. Applied to the SwiftUI tree via the `preferredColorScheme`
/// modifier — `system` returns ``nil`` to defer to iOS.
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
    }

    func setMode(_ mode: Mode) {
        guard mode != self.mode else { return }
        self.mode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: defaultsKey)
    }

    var preferredColorScheme: ColorScheme? {
        switch mode {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }

    var iconName: String {
        switch mode {
        case .light: return "sun.max"
        case .dark: return "moon"
        case .system: return "circle.lefthalf.filled"
        }
    }
}
