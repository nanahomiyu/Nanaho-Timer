import SwiftUI

/// The actions and setup cards share the same safe-area column.
struct SetupDockPlacement: Equatable {
    static let scrollReserve: CGFloat = 72
    let leading: CGFloat
    let width: CGFloat

    init(width available: CGFloat) {
        let column = min(SetupColumns.column, available)
        leading = (SetupColumns(width: available)?.leading ?? (available - column) / 2) + SetupColumns.padding
        width = max(0, column - 2 * SetupColumns.padding)
    }

    /// Only a shoe can stand on the dock. On medium windows her hands
    /// still reach across the column long after both feet have cleared it.
    private static func carries(_ box: CGRect, dock: CGRect, manifest: MascotManifest) -> Bool {
        guard manifest.hitW > 0, let sole = manifest.rowLeft.lastIndex(where: { $0.isFinite }) else { return false }
        let cells = manifest.hitRects
        var i = 0
        while i + 3 < cells.count {
            if cells[i + 1] <= sole, sole < cells[i + 1] + cells[i + 3] {
                let centre = CGFloat(cells[i]) + CGFloat(cells[i + 2]) / 2
                let x = box.minX + box.width * centre / CGFloat(manifest.hitW)
                if x >= dock.minX, x <= dock.maxX { return true }
            }
            i += 4
        }
        return false
    }

    /// Her box over the dock, always full size. `ground`: her box with the feet on the window's
    /// bottom edge. She stands on a dock that is under a shoe, as long as her head stays below
    /// `safeTop` and the page header (`header` tall); with less room the dock (drawn over her) covers her legs.
    /// It never covers her face or the two buttons beside it.
    static func stand(_ ground: CGRect, over dock: CGRect, safeTop: CGFloat, header: CGFloat = SetupSize.control,
                      manifest: MascotManifest) -> CGRect {
        guard !dock.isEmpty else { return ground }
        var top = ground.minY
        if carries(ground, dock: dock, manifest: manifest) {
            top = max(min(top, dock.minY - ground.height), safeTop + SetupColumns.top + header)
        }
        if dock.maxX > ground.minX + ground.width * 0.7, dock.minX < ground.maxX {
            top = min(top, dock.minY - MascotLayout.controls(ground).height - ground.height * 0.03)
        }
        if dock.maxX > ground.minX + ground.width * 0.2, dock.minX < ground.maxX {
            top = min(top, dock.minY - ground.height * MascotLayout.slipFoot)
        }
        top = min(ground.minY, max(safeTop, top))
        return ground.offsetBy(dx: 0, dy: top - ground.minY)
    }

    /// Where her slip ends: beside her head, and above a dock that reaches under it.
    static func slipFoot(_ box: CGRect, over dock: CGRect, left: CGFloat) -> CGFloat {
        let foot = box.minY + box.height * MascotLayout.slipFoot
        guard !dock.isEmpty, dock.minX < box.minX + box.width * 0.2, dock.maxX > left else { return foot }
        return min(foot, dock.minY - 8)
    }

    static let bottom: CGFloat = 12

    /// The hint and larger text can make the dock taller than the usual button row.
    static func reserve(height: CGFloat) -> CGFloat {
        max(scrollReserve, height + bottom + 8)
    }
}

/// How the dock's two buttons share its width. The main one keeps every phrase of its title
/// whole on two lines at most: the second gives way first (its icon alone), and only where
/// that is not enough does the title get smaller.
struct DockPlan: Equatable {
    let expanded: Bool
    /// Of the title's size.
    let scale: CGFloat

    static let gap: CGFloat = 10
    #if os(iOS)
    /// Icon, its gap and the padding beside the title.
    static let beside: CGFloat = 60
    #else
    /// The key's own picture too.
    static let beside: CGFloat = 98
    #endif

    /// `title`: what the main title needs (``need(_:width:)``); `label`: the second button's words.
    init(width: CGFloat, title: CGFloat, label: CGFloat?) {
        guard let label else {
            expanded = false
            scale = min(1, (width - Self.beside) / max(title, 1))
            return
        }
        let open = width - Self.gap - (label + 66) - Self.beside
        expanded = width >= 432 && open >= title
        scale = expanded ? 1 : min(1, (width - Self.gap - SetupSize.main - Self.beside) / max(title, 1))
    }

    /// The narrowest a title stands on two lines without a break inside a phrase.
    static func need(_ title: String, tag: String, width: (String) -> CGFloat) -> CGFloat {
        let cjk = Phrases.isCjk(tag)
        let parts = cjk ? Phrases.split(title, tag: tag) : title.components(separatedBy: " ")
        return parts.indices.map { i in
            max(width(parts[..<i].joined(separator: cjk ? "" : " ")), width(parts[i...].joined(separator: cjk ? "" : " ")))
        }.min() ?? 0
    }
}

private struct DockFrameKey: EnvironmentKey {
    static let defaultValue = Binding.constant(CGRect.zero)
}

private struct HeaderHeightKey: EnvironmentKey {
    static let defaultValue = Binding.constant(SetupSize.control)
}

/// Tells the scene how tall the page header is: large text gives it two rows.
struct SetupHeaderHeight: ViewModifier {
    @Environment(\.setupHeaderHeight) private var height

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height.wrappedValue = $0 }
    }
}

extension EnvironmentValues {
    var setupDockFrame: Binding<CGRect> {
        get { self[DockFrameKey.self] }
        set { self[DockFrameKey.self] = newValue }
    }

    var setupHeaderHeight: Binding<CGFloat> {
        get { self[HeaderHeightKey.self] }
        set { self[HeaderHeightKey.self] = newValue }
    }
}

struct SetupDock: View {
    let size: CGSize
    let primary: () -> Void
    let secondary: () -> Void

    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupDockFrame) private var dockFrame
    @Environment(\.setupPalette) private var palette
    @Environment(\.setupFrozen) private var frozen
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject private var pip = PiPTimerController.battle
    @ObservedObject private var battleWindow = PiPTimerController.BattleWindow.shared
    private var active: Bool { frozen == nil && battleWindow.current.isActive }
    private static let start = "start_pip", stop = "pip_stop_floating"
    private var pipStatusHint: String? {
        guard frozen == nil else { return nil }
        if !supported { return localization.t("pip_unsupported") }
        return battleWindow.current.setupStartFailureKey.map { localization.t($0) }
    }
    private var supported: Bool {
        #if DEBUG
        if Self.assumesSupport { return true }
        #endif
        return frozen != nil || active || pip.isSupported
    }
    #if DEBUG
    /// Allow the PiP dock layout to be shown even where the system lacks PiP.
    static var assumesSupport = false
    #endif
    private var secondaryKey: String { "open_fullscreen" }
    private var secondarySymbol: String { "arrow.up.left.and.arrow.down.right" }
    private var secondaryAvailable: Bool { true }
    #else
    @ObservedObject private var overlay = MacOverlayController.shared
    private var supported: Bool { true }
    private var active: Bool { frozen == nil && overlay.isShowing }
    private static let start = "start_overlay", stop = "stop_overlay"
    private var secondaryKey: String { "menu_order_tracker" }
    private var secondarySymbol: String { "list.bullet.rectangle" }
    private var secondaryAvailable: Bool { OrdersTrackerController.isAvailable }
    #endif

    private var primaryKey: String { active ? Self.stop : Self.start }

    /// For the longer of Start and Stop, so nothing moves when the timer starts.
    private func plan(_ width: CGFloat) -> DockPlan {
        let locale = localization.locale, type = min(typeSize, .xxxLarge)
        func measure(_ size: CGFloat) -> (String) -> CGFloat {
            let font = UIFaces.ctFont(locale: locale, bold: true, size: UIFaces.scaled(size, relativeTo: .headline, dynamicTypeSize: type))
            return { text in
                guard let font else { return CGFloat(text.count) * size }
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
                return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            }
        }
        let main = measure(SetupType.main)
        let need = [Self.start, Self.stop].map { DockPlan.need(localization.t($0), tag: locale.rawValue, width: main) }.max() ?? 0
        return DockPlan(width: width, title: need,
                        label: secondaryAvailable ? measure(SetupType.control)(localization.t(secondaryKey)) : nil)
    }

    var body: some View {
        let place = SetupDockPlacement(width: size.width)
        let plan = plan(place.width)
        VStack(spacing: 8) {
            #if os(iOS)
            if let statusHint = pipStatusHint {
                Label(Self.hint(statusHint, localization.locale), systemImage: supported ? "exclamationmark.triangle.fill" : "pip.remove")
                    .uiText(12.5, bold: true, relativeTo: .caption)
                    .foregroundStyle(palette.ink2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background { RoundedRectangle(cornerRadius: 17, style: .continuous).fill(palette.surf).modifier(DockShadow(solid: true)) }
                    .overlay {
                        RoundedRectangle(cornerRadius: 17, style: .continuous)
                            .strokeBorder(palette.hairline(contrast == .increased), lineWidth: 1)
                    }
                    .frame(maxWidth: place.width)
                    // Uncapped, it grew to a third of the screen and pushed the figure onto the header.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .accessibilityLabel(statusHint)
                    .accessibilityIdentifier("pip_status_hint")
            }
            #endif
            AdaptiveGlassGroup(spacing: 6, isDark: palette.isDark) {
                HStack(spacing: DockPlan.gap) {
                    primaryButton(scale: plan.scale)
                    if secondaryAvailable { secondaryButton(expanded: plan.expanded) }
                }
                // Two capsules with words take the taller one's height.
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: place.width)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
        }
        // Measure the entire interactive stack, including any PiP hint, before
        // adding its margins. The silhouette recognizer uses window coordinates.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dockFrame.wrappedValue = $0 }
        .padding(.leading, place.leading)
        .padding(.bottom, SetupDockPlacement.bottom)
    }

    static func phrased(_ title: String, _ locale: AppLocale) -> String { Phrases.phrased(title, tag: locale.rawValue) }

    /// Phrases of the hints that the rule every platform shares would still cut, or tie to the one before.
    private static let hintWords = ["もう一度", "お試しください", "子母畫面", "使用中", "此裝置", "此设备"]

    /// A hint ready to draw: Japanese and Chinese lines break between phrases only.
    static func hint(_ text: String, _ locale: AppLocale) -> String {
        let joiner = String(Phrases.wordJoiner)
        return hintWords.reduce(phrased(text, locale)) { drawn, word in
            let letters = word.map(String.init)
            return drawn.replacingOccurrences(of: joiner + "?" + letters.joined(separator: joiner + "?"), with: letters.joined(separator: joiner),
                                              options: .regularExpression)
        }
    }

    // Apply interactive glass directly to each button's label (never as a
    // sibling `.background { Color.clear.glassEffect(...) }` inside
    // `GlassEffectContainer`, which promotes the glass layer above the label).
    private func primaryButton(scale: CGFloat) -> some View {
        let title = localization.t(primaryKey)
        let fill = !supported ? palette.surf3 : active ? palette.seal : palette.primary
        let ink = !supported ? palette.ink3 : active ? palette.onSeal : palette.onPrimary
        return Button(action: primary) {
            HStack(spacing: 8) {
                #if os(iOS)
                Image(systemName: active ? "pip.exit" : "pip.enter")
                    .font(.system(size: 16, weight: .semibold))
                    .accessibilityHidden(true)
                #else
                Image(systemName: active ? "stop.fill" : "play.fill").accessibilityHidden(true)
                #endif
                Text(Self.phrased(title, localization.locale))
                    .uiText(SetupType.main * scale, bold: true, relativeTo: .headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                #if os(macOS)
                Text(verbatim: active ? "esc" : "↩")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6)
                    .frame(minWidth: 26, minHeight: 22)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(lineWidth: 1).opacity(0.38))
                    .accessibilityHidden(true)
                #endif
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: SetupSize.main, maxHeight: .infinity)
            .modifier(DockCapsule(tint: fill, solid: !supported))
            .unanimated()
        }
        .setupButton(.glass, in: Capsule(), dimsDisabled: false)
        #if os(iOS)
        .disabled(!supported)
        .accessibilityLabel(title)
        .accessibilityValue(active ? localization.t("pip_active_placeholder") : "")
        .accessibilityIdentifier("start_pip_button")
        #else
        .overlayActionKeys(live: active, perform: primary)
        .accessibilityIdentifier(active ? "overlay_stop_button" : "overlay_start_button")
        .setupHelp(active ? "\(title)  esc / ⌘." : "\(title)  ↩")
        #endif
    }

    private func secondaryButton(expanded: Bool) -> some View {
        let title = localization.t(secondaryKey)
        return Button(action: secondary) {
            HStack(spacing: 8) {
                Image(systemName: secondarySymbol)
                    .font(.system(size: 17, weight: .semibold))
                if expanded {
                    Text(title).uiText(SetupType.control, bold: true, relativeTo: .headline).lineLimit(1)
                }
            }
            .padding(.horizontal, expanded ? 16 : 0)
            // The icon alone keeps its circle beside a title of two lines.
            .frame(minWidth: SetupSize.main, minHeight: SetupSize.main, maxHeight: expanded ? .infinity : nil)
            // Its own width only: the main button has the longer title and takes the rest.
            .fixedSize(horizontal: true, vertical: false)
            // Nearly the card's own surface: rows scroll under it, and through a
            // clearer glass their words stood between the icon's lines.
            .modifier(DockCapsule(tint: palette.surf.opacity(0.88)))
        }
        .setupButton(.glass, in: Capsule())
        .accessibilityLabel(title)
        .setupHelp(title)
        #if os(iOS)
        .accessibilityIdentifier("open_fullscreen_button")
        #else
        .accessibilityIdentifier("order_tracker_button")
        #endif
    }
}

/// One dock button's surface: tinted Liquid Glass, a solid pill before 26 and in snapshots.
/// AppKit drains the tint from glass in a window that is not in front, which would leave the
/// words on whatever is behind them, so there the capsule is filled. `solid`: a button that
/// cannot be pressed is no glass, or the picture under it colours it like one that can.
private struct DockCapsule: ViewModifier {
    let tint: Color
    var solid = false
    @Environment(\.setupPalette) private var palette
    @Environment(\.setupFrozen) private var frozen
    @Environment(\.colorSchemeContrast) private var contrast
    #if os(macOS)
    @Environment(\.controlActiveState) private var activation
    private var filled: Bool { activation == .inactive }
    #else
    private var filled: Bool { false }
    #endif

    func body(content: Content) -> some View {
        let glass = DockShadow.systemGlass && frozen == nil && !solid
        content
            .background {
                if !glass || filled {
                    Capsule(style: .circular).fill(palette.surf).modifier(DockShadow(solid: solid))
                        .overlay(Capsule(style: .circular).fill(tint))
                        .overlay {
                            if solid { Capsule(style: .circular).strokeBorder(palette.hairline(contrast == .increased), lineWidth: 1) }
                        }
                }
            }
            .contentShape(Capsule())
            .modifier(Glass(on: glass, isDark: palette.isDark, tint: tint))
    }

    private struct Glass: ViewModifier {
        let on: Bool, isDark: Bool, tint: Color
        func body(content: Content) -> some View {
            if on { content.adaptiveGlassCapsule(isDark: isDark, tint: tint) } else { content }
        }
    }
}

/// The lift under a solid pill; Liquid Glass brings its own. Cast by the shape alone: on the
/// whole button the words and the icon cast one too, a dark smudge on their own ground.
private struct DockShadow: ViewModifier {
    /// No glass on any system.
    var solid = false
    @Environment(\.setupPalette) private var palette
    @Environment(\.setupFrozen) private var frozen

    static var systemGlass: Bool {
        if #available(iOS 26, macOS 26, *) { return true }
        return false
    }

    func body(content: Content) -> some View {
        let on = solid || !Self.systemGlass || frozen != nil
        content.shadow(color: on ? palette.cardShadow : .clear, radius: on ? 10 : 0, y: on ? 4 : 0)
    }
}
