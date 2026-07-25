import SwiftUI

/// Liquid Glass (iOS 26) with a graceful iOS 16–25 fallback.
///
/// Every Liquid Glass call site in the app routes through one of these
/// helpers, so the `#available(iOS 26, *)` branch lives in exactly one
/// file. On iOS 26 the native `.glassEffect(...)` renders the refractive
/// material — which auto-adapts to dark/light mode and to the
/// Reduce-Transparency / Increase-Contrast accessibility settings without
/// any extra plumbing. Below iOS 26 the call falls back to the frosted
/// `.ultraThinMaterial` look the app already shipped with, so the UI still
/// reads as intentional on iOS 16 / 18.
///
/// Requires Xcode 26 (the iOS 26 SDK) to build — `glassEffect` /
/// `GlassEffectContainer` are iOS-26 SDK symbols, so the file must be
/// compiled with that SDK even though the `#available` guards keep them
/// unreachable on older systems. CI builds on `macos-26` (see
/// `.github/workflows/apple-build.yml`). The deployment target stays at
/// 16.0; the fallback branches compile and run on iOS 16+.
///
/// Design rule (Apple HIG): glass belongs on the navigation / control
/// layer that floats above content — never on the content itself (timer
/// digits, body text) and never stacked glass-on-glass. Controls placed
/// inside an already-glass card therefore keep a plain material fill, not
/// another glass layer. The lit hairline edge is drawn ONLY on the
/// fallback path — on iOS 26 Liquid Glass renders its own specular edge,
/// so stacking a manual stroke would double-stroke the control.
extension View {
    /// Frosted glass in an explicit shape (cards, pills, round buttons).
    func adaptiveGlass(
        in shape: some InsettableShape,
        isDark: Bool,
        interactive: Bool = false,
    ) -> some View {
        modifier(AdaptiveGlassShapeModifier(shape: shape, isDark: isDark, interactive: interactive))
    }

    /// Capsule glass — the `.glassEffect()` default shape (chips, pills).
    func adaptiveGlassCapsule(isDark: Bool, interactive: Bool = false) -> some View {
        modifier(AdaptiveGlassShapeModifier(shape: Capsule(), isDark: isDark, interactive: interactive))
    }
}

/// Modifier backing for both helpers. A modifier (rather than the previous
/// plain `extension View` funcs) so it can read the resolved environment
/// scheme: Liquid Glass resolves light/dark when the effect is CREATED and
/// never re-tints an existing effect on a theme flip, so the `.id` keyed on
/// ``themeRebuildKey(isDark:colorScheme:)`` forces a rebuild the moment the
/// theme changes (same invariant as ``GlassCardModifier`` - keep them
/// aligned). No glass subtree holds local @State, so the identity reset is
/// free; hit-testing still comes from the caller's `contentShape`, which
/// sits inside the keyed subtree.
private struct AdaptiveGlassShapeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let isDark: Bool
    let interactive: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26, macOS 26, *) {
                content.glassEffect(
                    interactive ? .regular.interactive() : .regular,
                    in: shape,
                )
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .overlay(shape.strokeBorder(GlassPalette.edge(isDark: isDark), lineWidth: 1))
            }
        }
        .id(themeRebuildKey(isDark: isDark, colorScheme: colorScheme))
    }
}

/// Groups co-located glass elements so they share one sampling region
/// (Liquid Glass cannot sample another glass surface — uncontained
/// adjacent glass produces artifacts). A transparent passthrough on
/// iOS < 26, where there is no glass to coordinate.
///
/// Carries the same ``themeRebuildKey(isDark:colorScheme:)`` identity as
/// the glass modifiers: the container OWNS the merged glass rendering of
/// its children, so rebuilding the children alone is not enough - the
/// grouped header circles stayed on the old scheme (updating only lazily)
/// until the container itself was recreated. Every group must take
/// `isDark` for this reason.
struct AdaptiveGlassGroup<Content: View>: View {
    private let spacing: CGFloat?
    private let isDark: Bool
    private let content: Content
    @Environment(\.colorScheme) private var colorScheme

    init(spacing: CGFloat? = nil, isDark: Bool, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.isDark = isDark
        self.content = content()
    }

    var body: some View {
        Group {
            if #available(iOS 26, macOS 26, *) {
                GlassEffectContainer(spacing: spacing) { content }
            } else {
                content
            }
        }
        .id(themeRebuildKey(isDark: isDark, colorScheme: colorScheme))
    }
}
