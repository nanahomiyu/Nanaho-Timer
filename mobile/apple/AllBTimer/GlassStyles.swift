import SwiftUI

/// Literals the glass fallback and the live surfaces share.
enum GlassPalette {
    /// The muted blue-grey shared by every offset readout (PiP card via
    /// ``PiPCardLayout.offsetReadoutColor``, fullscreen corners, PiP setup
    /// preview, macOS overlay). One definition: the value used to live as
    /// four separate literals that could drift.
    static let offsetReadout = Color(red: 0.61, green: 0.69, blue: 0.83)

    /// The lit edge of the material fallback: bright on the light-source
    /// corner, nearly invisible diagonally opposite.
    static func edge(isDark: Bool) -> LinearGradient {
        LinearGradient(
            colors: isDark
                ? [Color.white.opacity(0.30), Color.white.opacity(0.04), Color.white.opacity(0.12)]
                : [Color.white.opacity(0.95), Color.white.opacity(0.30), Color.white.opacity(0.65)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing,
        )
    }
}

/// Shared identity key for every glass/material surface: recreate when the
/// in-app override flips (immediate) and again when the resolved environment
/// scheme settles (authoritative). Liquid Glass resolves light or dark when
/// the effect is created and never re-tints it.
func themeRebuildKey(isDark: Bool, colorScheme: ColorScheme) -> String {
    "\(isDark ? "d" : "l")-\(colorScheme == .dark ? "d" : "l")"
}
