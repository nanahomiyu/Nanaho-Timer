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
        if let stored = UserDefaults.standard.string(forKey: defaultsKey),
           let parsed = AppLocale(rawValue: stored)
        {
            self.locale = parsed
        } else {
            self.locale = AppLocale.fromSystem()
        }
    }

    func setLocale(_ locale: AppLocale) {
        guard locale != self.locale else { return }
        self.locale = locale
        UserDefaults.standard.set(locale.rawValue, forKey: defaultsKey)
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

    static func fromSystem() -> AppLocale {
        let preferred = Locale.preferredLanguages.first ?? "en"
        if preferred.hasPrefix("zh-Hant") || preferred.hasPrefix("zh-TW") || preferred.hasPrefix("zh-HK") {
            return .traditionalChinese
        }
        if preferred.hasPrefix("zh-Hans") || preferred.hasPrefix("zh-CN") || preferred.hasPrefix("zh") {
            return .simplifiedChinese
        }
        if preferred.hasPrefix("ja") {
            return .japanese
        }
        return .english
    }
}


