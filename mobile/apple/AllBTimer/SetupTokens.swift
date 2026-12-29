import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The colours of "Court sky": `packages/shared/src/design/tokens.json`,
/// value for value. No colour is chosen anywhere else.
///
/// Every colour is a value of ``SetupPalette`` picked by `isDark`, so a theme
/// switch re-resolves the whole screen in one body pass: nothing reads a
/// dynamic system colour that would update on its own schedule.
struct SetupPalette: Equatable {
    let isDark: Bool

    /// `0xRRGGBB`, with `0xAA` apart: a token's own notation.
    static func rgb(_ hex: UInt32, _ alpha: UInt32 = 0xFF) -> Color {
        Color(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: Double(alpha) / 255,
        )
    }

    private func of(_ light: UInt32, _ dark: UInt32) -> Color { Self.rgb(isDark ? dark : light) }

    var bg: Color { of(0xEDF4FE, 0x070E22) }
    var bgSky: Color { of(0xBBDEFE, 0x0D3467) }
    /// Apple's softened blush (`ground.blush.apple`): the full one reads purple on a phone.
    var bgBlush: Color { of(0xF0E4F9, 0x171530) }
    var surf: Color { of(0xFDFDFE, 0x111C32) }
    var surf2: Color { of(0xEDF2FB, 0x1B2942) }
    var surf3: Color { of(0xD7E2F4, 0x293A59) }
    var line: Color { Self.rgb(isDark ? 0xBCD3F2 : 0x344C79, 0x21) }
    var line2: Color { isDark ? Self.rgb(0xBCD3F2, 0x42) : Self.rgb(0x344C79, 0x3D) }
    var ink: Color { of(0x14203C, 0xF2F5FB) }
    var ink2: Color { of(0x333F59, 0xD3DBE7) }
    var ink3: Color { of(0x4F5C75, 0xABB9CC) }
    var ink4: Color { of(0x758196, 0x78879F) }
    var primary: Color { of(0x2869BF, 0x96C9FF) }
    var primaryHover: Color { of(0x2461B2, 0xA6D1FF) }
    var primaryPress: Color { of(0x1F569F, 0x7FB5EE) }
    var onPrimary: Color { of(0xFDFDFE, 0x0B1936) }
    var accent: Color { of(0x2869BF, 0x8BC3FE) }
    var onAccent: Color { of(0xFDFDFE, 0x0B1936) }
    var focus: Color { of(0x054EB1, 0xBEDFFF) }
    var seal: Color { of(0xC01244, 0xF77586) }
    var sealPress: Color { of(0xA00D38, 0xE0606F) }
    var onSeal: Color { of(0xFEFBFB, 0x23060A) }
    var ok: Color { of(0x036946, 0x75DCAC) }
    var okBg: Color { of(0xD2F5E2, 0x0E3929) }
    var warn: Color { of(0x8A5601, 0xF2C777) }
    var warnBg: Color { of(0xFEEBC4, 0x403012) }
    var soft: Color { of(0xA24019, 0xF5AE8E) }
    var softBg: Color { of(0xFFE5DC, 0x46271C) }
    var idle: Color { of(0x404D66, 0xB5C2D5) }
    var idleBg: Color { of(0xDDE5F2, 0x283347) }
    var well: Color { of(0xE0E9F7, 0x22314C) }
    var wellHover: Color { of(0xD5E1F4, 0x2A3B5A) }
    var slab: Color { of(0xFFFFFF, 0x4B6A96) }
    var onSlab: Color { of(0x2869BF, 0xF2F5FB) }
    var pick: Color { of(0xD8E7FB, 0x2A4567) }
    var switchOn: Color { of(0x2869BF, 0x3F82D6) }
    var foe: Color { of(0xC2336F, 0xFF9AC4) }

    /// Increase Contrast: secondary ink and hairlines move toward the main ink.
    func hint(_ increased: Bool) -> Color { increased ? ink2 : ink3 }
    func hairline(_ increased: Bool) -> Color { increased ? line2 : line }
    func fieldLine(_ increased: Bool) -> Color { increased ? ink3 : line2 }

    /// Soft depth: one analytic shadow under a card, one under a slab, a deep one under a floating slip.
    var cardShadow: Color { isDark ? Self.rgb(0x01040D, 0x80) : Self.rgb(0x14203C, 0x1C) }
    var slabShadow: Color { isDark ? Self.rgb(0x01040D, 0x66) : Self.rgb(0x14203C, 0x24) }
    var popShadow: Color { isDark ? Self.rgb(0x01040D, 0x8C) : Self.rgb(0x14203C, 0x4D) }
}

/// Pictures behind content that keep to the tokens: the timer preview's scene
/// (one in both themes) and the veil over the court on the Practice pages.
enum SetupScene {
    static let base = Gradient(stops: [
        .init(color: SetupPalette.rgb(0x7FB2EC), location: 0),
        .init(color: SetupPalette.rgb(0x6A93DE), location: 0.55),
        .init(color: SetupPalette.rgb(0xA9A7DC), location: 1),
    ])
    static let fadeBottom = SetupPalette.rgb(0x0A1830, 0x80)
    static let veilLight = Gradient(stops: [
        .init(color: SetupPalette.rgb(0xEDF4FF, 0xA6), location: 0),
        .init(color: SetupPalette.rgb(0xE4EEFF, 0x80), location: 0.6),
        .init(color: SetupPalette.rgb(0xDFE9FF, 0xA6), location: 1),
    ])
    static let veilDark = Gradient(stops: [
        .init(color: SetupPalette.rgb(0x0A1530, 0xC4), location: 0),
        .init(color: SetupPalette.rgb(0x0C1A3A, 0x99), location: 0.55),
        .init(color: SetupPalette.rgb(0x0A1530, 0xCC), location: 1),
    ])
    static let headerAlpha = 0.92
}

/// Type scale of the redesign (`--fs-*`), in points at the default text size.
enum SetupType {
    static let display: CGFloat = 26
    static let title: CGFloat = 17
    static let row: CGFloat = 15
    static let body: CGFloat = 14.5
    static let control: CGFloat = 14.5
    static let main: CGFloat = 16
    static let label: CGFloat = 13
    static let hint: CGFloat = 13
    static let chip: CGFloat = 12.5
}

/// Heights of the controls (`size.*.apple`).
enum SetupSize {
    static let control: CGFloat = 44
    static let main: CGFloat = 52
    static let row: CGFloat = 48
    static let segmentInset: CGFloat = 3
    static let check: CGFloat = 18
    static let chip: CGFloat = 30
    static let cardGap: CGFloat = 14
    #if os(iOS)
    /// 16 on phones, 20 elsewhere.
    static var card: CGFloat { UIDevice.current.userInterfaceIdiom == .phone ? 16 : 20 }
    #else
    static let card: CGFloat = 20
    #endif
}

/// Motion of the redesign: one short transition per interaction, nothing
/// loops; Reduce Motion turns every one of them off.
enum SetupMotion {
    /// Disclosure open (long, decelerating) and close (shorter ease in-out),
    /// the desktop `--t-expand` / `--t-collapse` pair.
    static let expand = Animation.timingCurve(0.25, 1, 0.5, 1, duration: 0.30)
    static let collapse = Animation.timingCurve(0.45, 0, 0.3, 1, duration: 0.22)
    /// The slab sliding to another segment, a switch, a row that comes or goes.
    static let state = Animation.spring(response: 0.32, dampingFraction: 0.82)
    static let press = Animation.spring(response: 0.25, dampingFraction: 0.7)
    static let colour = Animation.easeOut(duration: 0.16)
    static let hover = Animation.linear(duration: 0.12)

    static func disclosure(opening: Bool, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : (opening ? expand : collapse)
    }

    static func stateChange(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : state
    }
}

/// Radii (`radius`); a pill is half its height.
enum SetupRadius {
    static let card: CGFloat = 20
    static let tile: CGFloat = 14
    static let field: CGFloat = 12
    static let row: CGFloat = 12
    static let menuItem: CGFloat = 10
}
