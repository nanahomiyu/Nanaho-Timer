import CoreText
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Registers the bundled Inter Bold font so SwiftUI and UIKit can resolve
/// it by family name ("Inter"). If the bundle does not contain
/// `Inter-Bold.ttf` (because the font asset was never staged) we
/// gracefully fall back to `.system` monospaced digits.
///
/// Call sites should use `FontLoader.timerFont(size:)` rather than
/// `.custom("Inter", size: ...)` directly so fallback is consistent.
enum FontLoader {
    private static let lock = NSLock()
    private static var registered: Bool = false
    private static var bundledFontIsAvailable: Bool = false

    /// Attempts to register Inter-Bold.ttf shipped inside the app bundle.
    /// Safe to call repeatedly; only the first call does work.
    static func registerBundledFonts() {
        lock.lock()
        defer { lock.unlock() }
        if registered { return }
        registered = true
        guard let url = Bundle.main.url(forResource: "Inter-Bold", withExtension: "ttf") else {
            bundledFontIsAvailable = false
            return
        }
        var errorRef: Unmanaged<CFError>?
        let ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &errorRef)
        if !ok {
            bundledFontIsAvailable = false
            return
        }
        bundledFontIsAvailable = true
    }

    /// True if Inter registered successfully, so the UI badge can read
    /// "Font: Inter (bundled)" vs "Font: system fallback".
    static var bundledFontAvailable: Bool {
        registerBundledFonts()
        return bundledFontIsAvailable
    }

    /// Ink boxes and cue anchors measure unscaled points, including in a preview.
    /// The preferred live-timer font. Drops to `.system` monospaced digits
    /// if the bundled asset is missing — still fixed-width, still readable.
    static func timerFont(size: CGFloat) -> Font {
        registerBundledFonts()
        if bundledFontIsAvailable {
            return .custom("Inter", fixedSize: size).weight(.bold).monospacedDigit()
        }
        return .system(size: size, weight: .bold, design: .default).monospacedDigit()
    }

    /// The UI body font. Matches the timer face at a smaller size so the
    /// setup screen and the live timer feel typographically unified.
    ///
    /// Scales with the user's Dynamic Type setting (`relativeTo:`), so the
    /// setup chrome honours Larger Text. The live-timer faces stay on
    /// ``timerFont(size:)`` / ``uiKitTimerFont(size:weight:)`` on purpose:
    /// the PiP buffer, floating overlay, and fullscreen digits are
    /// instrument surfaces whose size the user controls directly (scale /
    /// W+H sliders), not reading text.
    static func uiFont(
        size: CGFloat,
        weight: Font.Weight = .regular,
        relativeTo style: Font.TextStyle = .body,
    ) -> Font {
        registerBundledFonts()
        if bundledFontIsAvailable {
            return .custom("Inter", size: size, relativeTo: style).weight(weight)
        }
        #if canImport(UIKit)
        // No `Font.system(size:relativeTo:)` exists; route the fallback
        // through UIFontMetrics so it tracks Dynamic Type like the custom
        // path (same `style`, so both paths scale identically). SwiftUI
        // re-evaluates view bodies on a type-size change, so the scaled
        // value refreshes with them.
        let scaled = UIFontMetrics(forTextStyle: uiKitTextStyle(style)).scaledValue(for: size)
        return .system(size: scaled, weight: weight)
        #else
        return .system(size: size, weight: weight)
        #endif
    }

    #if canImport(UIKit)
    private static func uiKitTextStyle(_ style: Font.TextStyle) -> UIFont.TextStyle {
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

    #if canImport(UIKit)
    /// UIKit-flavoured timer font for code paths that draw via Core
    /// Text directly (e.g. the PiP render pipeline, which cannot use
    /// SwiftUI's ``Font`` type because it draws into a CVPixelBuffer
    /// CGContext). Falls back to ``.systemFont(weight:)`` when the
    /// bundled Inter is unavailable.
    ///
    /// ``UIFont(name:size:)`` takes a PostScript name, *not* a family
    /// name — SwiftUI's ``.custom("Inter", …).weight(.bold)`` resolves
    /// via the family + style chain, but UIKit needs the exact glyph
    /// table name. The Inter 4.0 binary registers as ``"Inter-Bold"``;
    /// older Inter 3.x builds used ``"Inter Bold"`` (with a space).
    /// Try both, then fall back to the family-only form on the slim
    /// chance an even older Inter shipped a different convention.
    ///
    /// UIKit-only: the macOS overlay draws its timer through SwiftUI's
    /// ``Font`` (``timerFont(size:)``) so it never needs the Core Text
    /// glyph-table path the iOS PiP pipeline relies on.
    static func uiKitTimerFont(size: CGFloat, weight: UIFont.Weight = .bold) -> UIFont {
        registerBundledFonts()
        if bundledFontIsAvailable {
            for candidate in ["Inter-Bold", "Inter Bold", "Inter"] {
                if let inter = UIFont(name: candidate, size: size) {
                    return inter
                }
            }
        }
        return UIFont.systemFont(ofSize: size, weight: weight)
    }

    /// ``uiKitTimerFont(size:weight:)`` in timer face [id]; Inter (and an
    /// unknown or missing face) is exactly the 1.2.x font.
    static func uiKitTimerFont(id: String, size: CGFloat) -> UIFont {
        if let name = timerFaceName(id), let font = UIFont(name: name, size: size) {
            return font
        }
        return uiKitTimerFont(size: size, weight: .bold)
    }
    #endif

    // MARK: - Timer faces

    /// The seven non-Inter timer faces: digit subsets from `assets/fonts/ttf`
    /// (the font build, ~4-17 KB each, OFL notices kept in their
    /// name tables), bundled as resources. Each is a single Bold face named
    /// by PostScript name, so no weight is synthesised. Registered lazily on
    /// first use: a user who never picks a face never loads one.
    private static let timerFaces: [String: (file: String, postScript: String)] = [
        "flex": ("NanahoTimer-Flex", "NanahoTimerFlex-Bold"),
        "chiron": ("NanahoTimer-Chiron", "NanahoTimerChiron-Bold"),
        "atkinson": ("NanahoTimer-Atkinson", "NanahoTimerAtkinson-Bold"),
        "b612": ("NanahoTimer-B612", "NanahoTimerB612-Bold"),
        "overpass": ("NanahoTimer-Overpass", "NanahoTimerOverpass-Bold"),
        "jetbrains": ("NanahoTimer-JetBrains", "NanahoTimerJetBrains-Bold"),
        "seg7": ("NanahoTimer-Seg7", "NanahoTimerSeg7-Bold"),
    ]
    private static var registeredFaces: [String: Bool] = [:]

    /// PostScript name of timer face [id] once registered, or nil for Inter,
    /// an unknown id or a face missing from the bundle.
    static func timerFaceName(_ id: String) -> String? {
        guard let face = timerFaces[id] else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let ok = registeredFaces[id] { return ok ? face.postScript : nil }
        var ok = false
        if let url = Bundle.main.url(forResource: face.file, withExtension: "ttf") {
            var errorRef: Unmanaged<CFError>?
            ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &errorRef)
            if !ok, let error = errorRef?.takeRetainedValue(),
               CFErrorGetCode(error) == CTFontManagerError.alreadyRegistered.rawValue {
                ok = true
            }
        }
        registeredFaces[id] = ok
        return ok ? face.postScript : nil
    }

    /// ``timerFont(size:)`` in timer face [id]. Inter (and an unknown or
    /// missing face) is exactly the 1.2.x font.
    static func timerFont(id: String, size: CGFloat) -> Font {
        if let name = timerFaceName(id) {
            return .custom(name, fixedSize: size)
        }
        return timerFont(size: size)
    }

    #if os(macOS)
    /// AppKit tabular-digit timer font for timer face `id`, matching ``timerFont(id:size:)``.
    static func appKitTimerFont(id: String, size: CGFloat) -> NSFont {
        registerBundledFonts()
        let base: NSFont
        if let name = timerFaceName(id), let f = NSFont(name: name, size: size) {
            base = f
        } else if bundledFontIsAvailable,
                  let inter = NSFont(name: "Inter-Bold", size: size) ?? NSFont(name: "Inter Bold", size: size) {
            base = inter
        } else {
            base = NSFont.systemFont(ofSize: size, weight: .bold)
        }
        let feature: [NSFontDescriptor.FeatureKey: Any] = [
            .typeIdentifier: kNumberSpacingType,
            .selectorIdentifier: kMonospacedNumbersSelector,
        ]
        let desc = base.fontDescriptor.addingAttributes([.featureSettings: [feature]])
        return NSFont(descriptor: desc, size: size) ?? base
    }
    #endif
}
