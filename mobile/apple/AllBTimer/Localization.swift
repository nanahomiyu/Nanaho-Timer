import Foundation
import SwiftUI

/// In-app language override for Nanaho Timer.
///
/// Why a manual override instead of plain ``NSLocalizedString`` only?
/// Users asked for an in-app language switcher that does not require
/// leaving the app for the iOS Settings pane. We keep standard
/// ``Localizable.strings`` files in ``en.lproj`` / ``zh-Hant.lproj`` /
/// ``zh-Hans.lproj`` / ``ja.lproj`` and look the chosen bundle up at
/// call time — that keeps the translations discoverable via Xcode's
/// normal localization tooling while still allowing a live switch.
@MainActor
final class LocalizationManager: ObservableObject {
    static let shared = LocalizationManager()

    @Published private(set) var locale: AppLocale

    private let defaultsKey = "NanahoTimer.locale"

    private init() {
        if let stored = AppDefaults.store.string(forKey: defaultsKey),
           let parsed = AppLocale(rawValue: stored)
        {
            self.locale = parsed
        } else {
            // An XCTest host needs a deterministic initial language.
            self.locale = AppDefaults.underTests ? .english : AppLocale.fromSystem()
        }
    }

    func setLocale(_ locale: AppLocale) {
        guard locale != self.locale else { return }
        self.locale = locale
        AppDefaults.store.set(locale.rawValue, forKey: defaultsKey)
    }

    func t(_ key: String) -> String {
        guard let bundle = locale.localizedBundle() else {
            return NSLocalizedString(key, comment: "")
        }
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }
}

enum AppLocale: String, CaseIterable, Identifiable {
    case english = "en"
    case traditionalChinese = "zh-Hant"
    case simplifiedChinese = "zh-Hans"
    case japanese = "ja"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: return "English"
        case .traditionalChinese: return "繁體中文"
        case .simplifiedChinese: return "简体中文"
        case .japanese: return "日本語"
        }
    }

    var appName: String {
        switch self {
        case .english: return "Nanaho Timer"
        case .traditionalChinese: return "七保計時器"
        case .simplifiedChinese: return "七保计时器"
        case .japanese: return "七保タイマー"
        }
    }

    func localizedBundle() -> Bundle? {
        guard let path = Bundle.main.path(forResource: rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path)
        else {
            return nil
        }
        return bundle
    }

    /// The first of the user's languages the app speaks.
    static func fromSystem(_ preferred: [String] = Locale.preferredLanguages) -> AppLocale {
        for tag in preferred {
            let parts = tag.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
            switch parts.first {
            case "zh":
                if parts.contains("Hans") { return .simplifiedChinese }
                return parts.contains { ["Hant", "TW", "HK", "MO"].contains($0) } ? .traditionalChinese : .simplifiedChinese
            case "ja": return .japanese
            case "en": return .english
            default: continue
            }
        }
        return .english
    }
}


