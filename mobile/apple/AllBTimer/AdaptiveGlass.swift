import SwiftUI

/// Liquid Glass (iOS 26 / macOS 26) with a graceful material fallback below.
///
/// Every Liquid Glass call site in the app routes through one of these
/// helpers, so the `#available(iOS 26, macOS 26, *)` branch lives only here. On iOS 26 the native `.glassEffect(...)` renders the refractive
/// material — which auto-adapts to dark/light mode and to the
/// Reduce-Transparency / Increase-Contrast accessibility settings without
/// any extra plumbing. Below iOS 26 the call falls back to the frosted
/// `.ultraThinMaterial` look the app already shipped with, so the UI still
/// reads as intentional on iOS 16 / 18.
///
/// Requires Xcode 26 or newer (the 26 SDKs) to build: `glassEffect` /
/// `GlassEffectContainer` are 26-SDK symbols, so the file must be compiled
/// with that SDK even though the `#available` guards keep them unreachable
/// on older systems. The deployment targets stay at iOS 16.0 / macOS 13.0;
/// the fallback branches compile and run there.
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
        tint: Color? = nil,
    ) -> some View {
        modifier(AdaptiveGlassShapeModifier(shape: shape, isDark: isDark, tint: tint))
    }

    /// Capsule glass — the `.glassEffect()` default shape (chips, pills).
    func adaptiveGlassCapsule(isDark: Bool, tint: Color? = nil) -> some View {
        modifier(AdaptiveGlassShapeModifier(shape: Capsule(), isDark: isDark, tint: tint))
    }
}

/// Modifier backing for both helpers. A modifier (rather than the previous
/// plain `extension View` funcs) so it can read the resolved environment
/// scheme: Liquid Glass resolves light/dark when the effect is CREATED and
/// never re-tints an existing effect on a theme flip, so the `.id` keyed on
/// ``themeRebuildKey(isDark:colorScheme:)`` forces a rebuild the moment the
/// theme changes. No glass subtree holds local @State, so the identity reset is
/// free; hit-testing still comes from the caller's `contentShape`, which
/// sits inside the keyed subtree.
struct AdaptiveGlassShapeModifier<S: InsettableShape>: ViewModifier {
    @available(iOS 26, macOS 26, *)
    static func effect(tint: Color?) -> Glass {
        .regular.tint(tint).interactive()
    }

    let shape: S
    let isDark: Bool
    let tint: Color?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.setupFrozen) private var frozen

    func body(content: Content) -> some View {
        Group {
            if frozen != nil {
                // Snapshots: glass does not draw offscreen (stray edge
                // fragments), and the callers carry their own flat fill.
                content
            } else if #available(iOS 26, macOS 26, *) {
                content
                    .glassEffect(Self.effect(tint: tint), in: shape)
                    .glassEffectTransition(.identity)
            } else {
                content.modifier(MaterialGlass(shape: shape, isDark: isDark, tint: tint))
            }
        }
        .id(themeRebuildKey(isDark: isDark, colorScheme: colorScheme))
    }
}

/// Glass before iOS 26 / macOS 26: the tint lies over the material at its own
/// strength. Under it the material greyed the tint out (all of it under Reduce
/// Transparency), and a button's words lost their contrast.
struct MaterialGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let isDark: Bool
    var tint: Color?
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let edge = contrast == .increased
            ? AnyShapeStyle(SetupPalette(isDark: isDark).hairline(true)) : AnyShapeStyle(GlassPalette.edge(isDark: isDark))
        content
            .background { if let tint { shape.fill(tint) } }
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(edge, lineWidth: 1))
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
    @Environment(\.setupFrozen) private var frozen

    init(spacing: CGFloat? = nil, isDark: Bool, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.isDark = isDark
        self.content = content()
    }

    var body: some View {
        Group {
            if frozen != nil {
                content
            } else if #available(iOS 26, macOS 26, *) {
                GlassEffectContainer(spacing: spacing) { content }
                    .glassEffectTransition(.identity)
            } else {
                content
            }
        }
        .id(themeRebuildKey(isDark: isDark, colorScheme: colorScheme))
    }
}

extension AdaptiveGlassGroup {
    /// On iOS inserting Back in a live glass container gives Next the
    /// whole row as its accessibility frame. Rebuild only for that change.
    @ViewBuilder
    func navigationButtons(hasBack: Bool) -> some View {
        #if os(iOS)
        if #available(iOS 26, *), hasBack {
            // This branch also gives the gap its own hit area. Otherwise
            // iOS can send a tap between two correctly sized pills to Next.
            self.background {
                Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}
