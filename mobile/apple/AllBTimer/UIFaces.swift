import CoreText
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The same rounded UI faces as the desktop app
/// (`assets/fonts/ttf/NanahoUI-*.ttf`) for every word of the
/// setup screen.
///
/// Each locale draws through the stack of `assets/fonts/manifest.json`
/// (`stacks`): the Latin face first, then the CJK face(s). A SwiftUI
/// `.custom(name)` font has no fallback list, so a CJK glyph would fall to the
/// system face (PingFang / Hiragino); here the Latin face carries a Core Text
/// cascade list instead, and every glyph of every catalogue string lands in
/// a Nanaho face.
///
/// Only Regular and Bold ship (no synthesised weights). Faces register lazily,
/// process scope, per stack: an English screen never maps a CJK file.
enum UIFaces {
    enum Face: String, CaseIterable {
        case latin = "Latin"
        case tc = "TC"
        case sc = "SC"
        case jp = "JP"
    }

    /// `manifest.json` `stacks`, in order.
    static func stack(_ locale: AppLocale) -> [Face] {
        switch locale {
        case .english: return [.latin, .tc, .sc, .jp]
        case .traditionalChinese: return [.latin, .tc]
        case .simplifiedChinese: return [.latin, .sc]
        case .japanese: return [.latin, .jp]
        }
    }

    /// The face a language name draws in (`endonymFace`): each picker row in
    /// its own language, so 体 / 體 and 語 get their regional forms.
    static func endonymFace(_ locale: AppLocale) -> Face {
        switch locale {
        case .english: return .latin
        case .traditionalChinese: return .tc
        case .simplifiedChinese: return .sc
        case .japanese: return .jp
        }
    }

    static func postScriptName(_ face: Face, bold: Bool) -> String {
        "NanahoUI\(face.rawValue)-\(bold ? "Bold" : "Regular")"
    }

    private static let lock = NSLock()
    private static var registered: [String: Bool] = [:]

    /// Registers one face file (idempotent; "already registered" counts as
    /// success). False when the file is missing from the bundle.
    @discardableResult
    static func register(_ face: Face, bold: Bool) -> Bool {
        let name = postScriptName(face, bold: bold)
        lock.lock()
        defer { lock.unlock() }
        if let ok = registered[name] { return ok }
        var ok = false
        let file = "NanahoUI-\(face.rawValue)-\(bold ? "Bold" : "Regular")"
        if let url = Bundle.main.url(forResource: file, withExtension: "ttf") {
            var error: Unmanaged<CFError>?
            ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
            if !ok, let err = error?.takeRetainedValue(),
               CFErrorGetCode(err) == CTFontManagerError.alreadyRegistered.rawValue {
                ok = true
            }
        }
        registered[name] = ok
        return ok
    }

    private struct Key: Hashable {
        let locale: AppLocale
        let bold: Bool
        let size: CGFloat
    }

    private static var cache: [Key: CTFont] = [:]
    private static var fontCache: [Key: Font] = [:]
    private static var numberCache: [Key: CTFont] = [:]
    private static var numberFontCache: [Key: Font] = [:]
    #if canImport(UIKit)
    private struct ScaleKey: Hashable {
        let size: CGFloat
        let style: Font.TextStyle
        let dynamicTypeSize: DynamicTypeSize
    }
    private static var scaleCache: [ScaleKey: CGFloat] = [:]
    #endif

    /// The stack's Latin face at `size` with the rest of the stack as its
    /// cascade list, or nil when the Latin face is missing (the caller falls
    /// back to the system font).
    static func ctFont(locale: AppLocale, bold: Bool, size: CGFloat) -> CTFont? {
        let key = Key(locale: locale, bold: bold, size: (size * 4).rounded() / 4)
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let faces = stack(locale)
        guard faces.allSatisfy({ register($0, bold: bold) }) else { return nil }
        let cascade = faces.dropFirst().map {
            CTFontDescriptorCreateWithNameAndSize(postScriptName($0, bold: bold) as CFString, key.size)
        }
        let attributes: [CFString: Any] = [
            kCTFontNameAttribute: postScriptName(faces[0], bold: bold),
            kCTFontCascadeListAttribute: cascade,
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, key.size, nil)
        lock.lock()
        cache[key] = font
        lock.unlock()
        return font
    }

    /// One face, no cascade (a language name in its own face).
    static func singleFace(_ face: Face, bold: Bool, size: CGFloat) -> Font {
        if register(face, bold: bold) {
            return .custom(postScriptName(face, bold: bold), fixedSize: size)
        }
        return .system(size: size, weight: bold ? .bold : .regular)
    }

    /// `size` scaled for the Dynamic Type setting the way `relativeTo:` scales
    /// a text style (iOS); macOS has no Dynamic Type.
    static func scaled(_ size: CGFloat, relativeTo style: Font.TextStyle, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        #if canImport(UIKit)
        let key = ScaleKey(size: size, style: style, dynamicTypeSize: dynamicTypeSize)
        lock.lock()
        if let hit = scaleCache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let value = UIFontMetrics(forTextStyle: uiKitTextStyle(style)).scaledValue(for: size, compatibleWith: traits)
        lock.lock()
        scaleCache[key] = value
        lock.unlock()
        return value
        #else
        return size
        #endif
    }

    static func font(locale: AppLocale, size: CGFloat, bold: Bool) -> Font {
        let key = Key(locale: locale, bold: bold, size: (size * 4).rounded() / 4)
        lock.lock()
        if let hit = fontCache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let resolved: Font
        if let ct = ctFont(locale: locale, bold: bold, size: key.size) {
            resolved = Font(ct)
        } else {
            resolved = .system(size: key.size, weight: bold ? .bold : .regular)
        }
        lock.lock()
        fontCache[key] = resolved
        lock.unlock()
        return resolved
    }

    /// Inter Bold (monospaced digits) at `size` with the locale's bold UI face
    /// stack as its Core Text cascade list: digits stay Inter, while non-ASCII
    /// units (such as `毫秒`, `秒`) draw from the app language's UI face
    /// (Simplified Chinese: WenYuan Rounded SC).
    static func numberCTFont(locale: AppLocale, size: CGFloat) -> CTFont? {
        let key = Key(locale: locale, bold: true, size: (size * 4).rounded() / 4)
        lock.lock()
        if let hit = numberCache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        FontLoader.registerBundledFonts()
        guard FontLoader.bundledFontAvailable else { return nil }
        let faces = stack(locale)
        let cascade: [CTFontDescriptor] = faces.compactMap { face in
            guard register(face, bold: true) else { return nil }
            return CTFontDescriptorCreateWithNameAndSize(postScriptName(face, bold: true) as CFString, key.size)
        }
        let feature: [CFString: Any] = [
            kCTFontFeatureTypeIdentifierKey: kNumberSpacingType,
            kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector,
        ]
        var attributes: [CFString: Any] = [
            kCTFontNameAttribute: "Inter-Bold",
            kCTFontFeatureSettingsAttribute: [feature],
        ]
        if !cascade.isEmpty {
            attributes[kCTFontCascadeListAttribute] = cascade
        }
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        let font = CTFontCreateWithFontDescriptor(descriptor, key.size, nil)
        lock.lock()
        numberCache[key] = font
        lock.unlock()
        return font
    }

    static func numberFont(locale: AppLocale, size: CGFloat) -> Font {
        let key = Key(locale: locale, bold: true, size: (size * 4).rounded() / 4)
        lock.lock()
        if let hit = numberFontCache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let resolved: Font
        if let ct = numberCTFont(locale: locale, size: key.size) {
            resolved = Font(ct)
        } else {
            resolved = FontLoader.timerFont(size: key.size)
        }
        lock.lock()
        numberFontCache[key] = resolved
        lock.unlock()
        return resolved
    }

    #if canImport(UIKit)
    static func uiKitTextStyle(_ style: Font.TextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: return .largeTitle
        case .title: return .title1
        case .title2: return .title2
        case .title3: return .title3
        case .headline: return .headline
        case .subheadline: return .subheadline
        case .callout: return .callout
        case .footnote: return .footnote
        case .caption: return .caption1
        case .caption2: return .caption2
        default: return .body
        }
    }
    #endif
}

#if canImport(UIKit)
private extension UIContentSizeCategory {
    init(_ size: DynamicTypeSize) {
        switch size {
        case .xSmall: self = .extraSmall
        case .small: self = .small
        case .medium: self = .medium
        case .large: self = .large
        case .xLarge: self = .extraLarge
        case .xxLarge: self = .extraExtraLarge
        case .xxxLarge: self = .extraExtraExtraLarge
        case .accessibility1: self = .accessibilityMedium
        case .accessibility2: self = .accessibilityLarge
        case .accessibility3: self = .accessibilityExtraLarge
        case .accessibility4: self = .accessibilityExtraExtraLarge
        case .accessibility5: self = .accessibilityExtraExtraExtraLarge
        @unknown default: self = .large
        }
    }
}
#endif

/// The UI locale for fonts, set once at the setup screen's root so a language
/// switch re-resolves every ``uiText`` modifier.
private struct UILocaleKey: EnvironmentKey {
    static let defaultValue: AppLocale = .english
}

extension EnvironmentValues {
    var uiLocale: AppLocale {
        get { self[UILocaleKey.self] }
        set { self[UILocaleKey.self] = newValue }
    }
}

extension View {
    /// The in-app language for every word below: the UI faces' stack
    /// (``uiText``) and the typesetting language, so a locale shapes its own
    /// way whatever the device's language (a zh-Hant screen on a Japanese
    /// device drew Japanese Han forms and compressed its full-width
    /// punctuation: Traditional Chinese keeps every mark full width). The
    /// typesetting language needs iOS 17 / macOS 14; earlier systems keep the
    /// device's.
    @ViewBuilder
    func uiLanguage(_ locale: AppLocale) -> some View {
        let base = environment(\.uiLocale, locale)
        if #available(iOS 17, macOS 14, *) {
            base.typesettingLanguage(Locale.Language(identifier: locale.rawValue))
        } else {
            base
        }
    }
}

/// Applies the locale's UI stack at `size` (points at the default text size),
/// scaled with Dynamic Type relative to `style`. Reads the size category and
/// the UI locale from the environment, so a change to either re-renders the
/// text that uses it (a fixed-size `Font(CTFont)` alone would not).
struct UIText: ViewModifier {
    let size: CGFloat
    let bold: Bool
    let style: Font.TextStyle
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.uiLocale) private var locale

    func body(content: Content) -> some View {
        let scaled = UIFaces.scaled(size, relativeTo: style, dynamicTypeSize: dynamicTypeSize)
        return content.font(UIFaces.font(locale: locale, size: scaled, bold: bold))
    }
}

/// Applies Inter Bold for digits with the active locale's bold UI face stack
/// behind it for units (such as `毫秒`, `秒`), without touching live timer faces.
struct UINumber: ViewModifier {
    let size: CGFloat
    @Environment(\.uiLocale) private var locale

    func body(content: Content) -> some View {
        content.font(UIFaces.numberFont(locale: locale, size: size)).monospacedDigit()
    }
}

extension View {
    /// The rounded UI face for this text (see ``UIFaces``).
    func uiText(_ size: CGFloat, bold: Bool = false, relativeTo style: Font.TextStyle = .body) -> some View {
        modifier(UIText(size: size, bold: bold, style: style))
    }

    /// Inter Bold for digits with the active locale's UI face stack behind it for units.
    func uiNumber(_ size: CGFloat) -> some View {
        modifier(UINumber(size: size))
    }
}
