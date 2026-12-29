import CoreGraphics
import Foundation
import SwiftUI

/// What a live timer surface paints, resolved once per
/// settings change, never per frame. The core decides every resolved field
/// (``Customization/SurfaceLook/resolved(surface:host:)``: face, digits,
/// ground with its effective alpha, outline); the colours the core does not
/// encode follow the desktop rule (`ui/src/lib/look.ts` `lookVars`): with
/// custom digits the colons, offset readouts and tags are the digit colour
/// mixed with the opaque ground at 72 / 78 / 62 %; with the built-in digits
/// each surface keeps its own 1.2.x colours. Same rule as Android's
/// `LiveLook.kt`.
///
/// Colours are core `0xRRGGBBAA` values (sRGB).
struct LiveLook: Equatable {
    var font: String
    var digitRgba: UInt32
    var colonRgba: UInt32
    var offsetRgba: UInt32
    var tagRgba: UInt32
    /// Background with the effective opacity in its alpha byte.
    var groundRgba: UInt32
    var opacityPct: Int
    /// Digit halo below the core outline threshold, else nil.
    var haloRgba: UInt32?
    /// Every stored field unset: the 1.2.x look, drawn by the 1.2.x path.
    var isBuiltIn: Bool

    /// The colons need their own colour (custom digits only).
    var tintsColons: Bool { colonRgba != digitRgba }

    /// Faces without tabular figures of their own (the monos are tabular).
    var usesTnum: Bool { font == "inter" || font == "flex" }

    /// 1.2.x offset readout tint (``GlassPalette/offsetReadout``,
    /// ``PiPCardLayout/offsetReadoutColor``): 0.61 / 0.69 / 0.83.
    static let builtInOffsetRgba: UInt32 = 0x9CB0_D4FF

    static func resolve(
        _ stored: Customization.SurfaceLook,
        surface: Customization.Surface,
        host: Customization.HostLook,
    ) -> LiveLook {
        let r = stored.resolved(surface: surface, host: host)
        let digit = r.digit_rgba
        let opaqueGround = r.ground_rgba | 0xFF
        let custom = stored.digitRgba != Customization.unset
        return LiveLook(
            font: Customization.timerFontIds[Int(r.font)],
            digitRgba: digit,
            colonRgba: custom ? mix(digit, opaqueGround, 72) : digit,
            offsetRgba: custom ? mix(digit, opaqueGround, 78) : builtInOffsetRgba,
            tagRgba: mix(custom ? digit : builtInOffsetRgba, opaqueGround, 62),
            groundRgba: r.ground_rgba,
            opacityPct: Int(r.opacity_pct),
            haloRgba: r.outline ? haloFor(digit) : nil,
            isBuiltIn: stored == Customization.SurfaceLook(),
        )
    }

    static func builtIn(_ surface: Customization.Surface) -> LiveLook {
        let host: Customization.HostLook
        switch surface {
        case .pip: host = Customization.pipHostLook
        case .fullscreen: host = Customization.fullscreenHostLook
        case .overlay: host = Customization.macOverlayHostLook
        }
        return resolve(Customization.SurfaceLook(), surface: surface, host: host)
    }

    /// sRGB mix like CSS `color-mix(in srgb, a p%, b)`, opaque.
    static func mix(_ a: UInt32, _ b: UInt32, _ pct: Int) -> UInt32 {
        func ch(_ shift: UInt32) -> UInt32 {
            let x = Double((a >> shift) & 0xFF)
            let y = Double((b >> shift) & 0xFF)
            return UInt32(min(255, max(0, ((x * Double(pct) + y * Double(100 - pct)) / 100).rounded())))
        }
        return (ch(24) << 24) | (ch(16) << 16) | (ch(8) << 8) | 0xFF
    }

    /// WCAG relative luminance of the RGB part.
    static func luminance(_ rgba: UInt32) -> Double {
        func lin(_ c: UInt32) -> Double {
            let s = Double(c) / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin((rgba >> 24) & 0xFF) + 0.7152 * lin((rgba >> 16) & 0xFF) + 0.0722 * lin((rgba >> 8) & 0xFF)
    }

    /// `oklch(10% 0.03 266 / 0.9)` around light digits, `oklch(99% 0 0 / 0.9)` around dark.
    static let haloDark: UInt32 = 0x0103_0CE6
    static let haloLight: UInt32 = 0xFCFC_FCE6

    static func haloFor(_ digit: UInt32) -> UInt32 { luminance(digit) > 0.4 ? haloDark : haloLight }

    /// A see-through ground composited over black (opaque windows: iOS
    /// fullscreen).
    static func overBlack(_ rgba: UInt32) -> UInt32 {
        let a = rgba & 0xFF
        func ch(_ shift: UInt32) -> UInt32 { ((rgba >> shift) & 0xFF) * a / 255 }
        return (ch(24) << 24) | (ch(16) << 16) | (ch(8) << 8) | 0xFF
    }

    static func cgColor(_ rgba: UInt32) -> CGColor {
        CGColor(
            srgbRed: CGFloat((rgba >> 24) & 0xFF) / 255,
            green: CGFloat((rgba >> 16) & 0xFF) / 255,
            blue: CGFloat((rgba >> 8) & 0xFF) / 255,
            alpha: CGFloat(rgba & 0xFF) / 255,
        )
    }

    static func color(_ rgba: UInt32) -> Color { Color(cgColor: cgColor(rgba)) }

    /// Offset tag text (`+8s`, `-1.5s`): how far ahead of the timer the readout is.
    static func offsetTag(_ ms: Int64) -> String {
        let sign = ms < 0 ? "-" : "+"
        let hundredths = (ms.magnitude + 5) / 10
        let whole = hundredths / 100
        let frac = Int(hundredths % 100)
        let body: String
        if frac == 0 {
            body = "\(whole)"
        } else if frac % 10 == 0 {
            body = "\(whole).\(frac / 10)"
        } else {
            body = "\(whole)." + (frac < 10 ? "0\(frac)" : "\(frac)")
        }
        return "\(sign)\(body)s"
    }

    /// The tag texts for [offsetsMs] on [surface], or nil when the core hides them.
    static func tagTexts(_ offsetsMs: [Int64], setting: Int, surface: Customization.Surface) -> [String]? {
        guard NanahoCore.offsetTagsVisible(setting: Int64(setting), offsetCount: Int64(offsetsMs.count), surface: surface.rawValue)
        else { return nil }
        return offsetsMs.map(offsetTag)
    }
}
