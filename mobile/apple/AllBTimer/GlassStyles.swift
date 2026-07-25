import SwiftUI

/// Shared "liquid glass" surface language for the setup screen and the
/// PiP sheet.
///
/// Built entirely from system materials (`.ultraThinMaterial`), gradient
/// hairline strokes, and soft shadows so one code path renders correctly
/// from iOS 16 through current releases — no SDK-gated APIs, no runtime
/// version branches, nothing for the CI toolchain (Xcode 16 / iOS 18
/// SDK) to choke on. The materials automatically re-blend when the
/// resolved color scheme flips, so the in-app theme override keeps
/// working without extra plumbing.
enum GlassPalette {
    /// Brand accent used across primary actions and focus states.
    static let accent = Color(red: 0.25, green: 0.52, blue: 1.0)
    static let accentDeep = Color(red: 0.13, green: 0.36, blue: 0.92)

    /// The muted blue-grey shared by every offset readout (PiP card via
    /// ``PiPCardLayout.offsetReadoutColor``, fullscreen corners, PiP sheet
    /// preview, macOS overlay). One definition — the value used to live as
    /// four separate literals that could drift.
    static let offsetReadout = Color(red: 0.61, green: 0.69, blue: 0.83)

    static func titleColor(isDark: Bool) -> Color {
        isDark
            ? Color(red: 0.93, green: 0.95, blue: 1.0)
            : Color(red: 0.08, green: 0.11, blue: 0.18)
    }

    /// Muted body ink. `increasedContrast` (the user's Increase Contrast
    /// accessibility setting) pushes it toward the title ink so secondary
    /// copy stays readable over glass.
    static func bodyColor(isDark: Bool, increasedContrast: Bool = false) -> Color {
        if increasedContrast {
            return isDark
                ? Color(red: 0.86, green: 0.90, blue: 0.98)
                : Color(red: 0.16, green: 0.20, blue: 0.30)
        }
        return isDark
            ? Color(red: 0.71, green: 0.78, blue: 0.90)
            : Color(red: 0.33, green: 0.38, blue: 0.50)
    }

    /// Hairline card divider; near-invisible by design, so Increase
    /// Contrast strengthens it sharply (0.06-0.08 opacity is exactly the
    /// kind of boundary that setting exists to rescue).
    static func divider(isDark: Bool, increasedContrast: Bool = false) -> Color {
        if increasedContrast {
            return isDark ? Color.white.opacity(0.30) : Color.black.opacity(0.26)
        }
        return isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    /// Hairline gradient stroke that sells the "lit edge" glass look —
    /// bright on the light-source corner, nearly invisible diagonally
    /// opposite.
    static func edge(isDark: Bool) -> LinearGradient {
        LinearGradient(
            colors: isDark
                ? [Color.white.opacity(0.30), Color.white.opacity(0.04), Color.white.opacity(0.12)]
                : [Color.white.opacity(0.95), Color.white.opacity(0.30), Color.white.opacity(0.65)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing,
        )
    }

    static func fieldFill(isDark: Bool) -> Color {
        isDark ? Color.white.opacity(0.06) : Color.white.opacity(0.55)
    }

    static func fieldStroke(isDark: Bool, increasedContrast: Bool = false) -> Color {
        if increasedContrast {
            return isDark ? Color.white.opacity(0.38) : Color.black.opacity(0.32)
        }
        return isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
    }
}

/// Frosted card. On iOS 26 it is a genuine Liquid Glass surface (which
/// brings its own lit edge + adaptive translucency, so we drop the manual
/// gradient stroke there and keep only a soft drop shadow); on iOS 16–25
/// it stays the material body + lit gradient edge + shadow the app
/// shipped with. The shape is identical across both so layout never
/// shifts between OS versions.
struct GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 22
    let isDark: Bool
    // Increase Contrast: the fallback material card's boundary is only its
    // lit gradient edge, which washes out exactly for the users this
    // setting serves — swap it for a solid strong stroke.
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.colorScheme) private var colorScheme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    // The if #available branches return different concrete types; the
    // enclosing Group supplies the @ViewBuilder context (ViewModifier.body
    // is not implicitly a builder) and gives the shared `.id` one anchor.
    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26, macOS 26, *) {
                content
                    .glassEffect(.regular, in: shape)
                    .shadow(
                        color: Color.black.opacity(isDark ? 0.35 : 0.10),
                        radius: 18,
                        y: 10,
                    )
            } else if colorSchemeContrast == .increased {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .overlay(
                        shape.strokeBorder(
                            GlassPalette.fieldStroke(isDark: isDark, increasedContrast: true),
                            lineWidth: 1,
                        ),
                    )
                    .shadow(
                        color: Color.black.opacity(isDark ? 0.35 : 0.10),
                        radius: 18,
                        y: 10,
                    )
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .overlay(shape.strokeBorder(GlassPalette.edge(isDark: isDark), lineWidth: 1))
                    .shadow(
                        color: Color.black.opacity(isDark ? 0.35 : 0.10),
                        radius: 18,
                        y: 10,
                    )
            }
        }
        // Liquid Glass resolves its light/dark rendering when the effect is
        // CREATED and does not re-tint an existing effect when the theme
        // flips - environment changes, trait swaps, and view-level dirty
        // marking all leave it stale (a fully static card only refreshed
        // once a content change happened to recreate it). Keying identity on
        // the theme forces SwiftUI to rebuild the effect the moment either
        // the in-app override (isDark) or the resolved environment scheme
        // changes, so every glass surface repaints in the same render pass.
        // No glass subtree holds local @State, so the reset is free.
        .id(themeRebuildKey(isDark: isDark, colorScheme: colorScheme))
    }
}

/// Shared identity key for every glass/material surface: recreate when the
/// in-app override flips (immediate) and again when the resolved environment
/// scheme settles (authoritative), so a rebuild can never capture a stale
/// trait state.
func themeRebuildKey(isDark: Bool, colorScheme: ColorScheme) -> String {
    "\(isDark ? "d" : "l")-\(colorScheme == .dark ? "d" : "l")"
}

extension View {
    func glassCard(cornerRadius: CGFloat = 22, isDark: Bool) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius, isDark: isDark))
    }
}

/// Springy pressed state so the custom buttons feel physical instead of
/// the dead `.plain` default. Honours Reduce Motion: the press still dims
/// (state feedback) but the scale spring is dropped.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressableBody(configuration: configuration)
    }

    // @Environment needs a View context to resolve; ButtonStyle itself is
    // not a DynamicProperty host across all supported OS versions.
    private struct PressableBody: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let configuration: Configuration

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)
                .opacity(configuration.isPressed ? 0.88 : 1.0)
                .animation(
                    reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.75),
                    value: configuration.isPressed,
                )
        }
    }
}

/// Static layered background: a base vertical gradient plus two large
/// blurred color fields ("aurora blobs") that give the glass surfaces
/// something to refract. Deliberately animation-free — the setup screen
/// already hosts 100 Hz text ticks in leaf views, and an animated
/// background would invalidate the whole tree for pure decoration.
struct AuroraBackground: View {
    let isDark: Bool

    var body: some View {
        ZStack {
            baseGradient.ignoresSafeArea()
            GeometryReader { proxy in
                let size = proxy.size
                Circle()
                    .fill(blobOneColor)
                    .frame(width: size.width * 0.9, height: size.width * 0.9)
                    .blur(radius: 90)
                    .offset(x: -size.width * 0.35, y: -size.height * 0.18)
                Circle()
                    .fill(blobTwoColor)
                    .frame(width: size.width * 0.8, height: size.width * 0.8)
                    .blur(radius: 100)
                    .offset(x: size.width * 0.45, y: size.height * 0.55)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }

    private var baseGradient: LinearGradient {
        if isDark {
            return LinearGradient(
                colors: [
                    Color(red: 0.04, green: 0.06, blue: 0.11),
                    Color(red: 0.07, green: 0.05, blue: 0.12),
                ],
                startPoint: .top,
                endPoint: .bottom,
            )
        }
        return LinearGradient(
            colors: [
                Color(red: 0.92, green: 0.95, blue: 1.0),
                Color(red: 0.96, green: 0.93, blue: 0.99),
            ],
            startPoint: .top,
            endPoint: .bottom,
        )
    }

    private var blobOneColor: Color {
        isDark
            ? Color(red: 0.12, green: 0.25, blue: 0.55).opacity(0.55)
            : Color(red: 0.55, green: 0.72, blue: 1.0).opacity(0.45)
    }

    private var blobTwoColor: Color {
        isDark
            ? Color(red: 0.30, green: 0.16, blue: 0.45).opacity(0.45)
            : Color(red: 0.85, green: 0.70, blue: 1.0).opacity(0.40)
    }
}
