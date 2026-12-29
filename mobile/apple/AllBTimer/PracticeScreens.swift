import SwiftUI
#if os(iOS)
import UIKit
#endif

/// The practice pages over the persistent court, in the setup screen's own
/// controls and colours, light and dark. The veil behind them fades instead of
/// cutting, and page changes cross-fade, so no white or black frame ever shows
/// between them.
private struct PracticeVeil: View {
    @Environment(\.setupPalette) private var palette

    var body: some View {
        LinearGradient(gradient: palette.isDark ? SetupScene.veilDark : SetupScene.veilLight, startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false)
    }
}

/// Hook for a guide (the native mascot) next to the introduction text.
/// nil draws the step's own picture; the text reads complete either way.
typealias PracticeGuide = (Int) -> AnyView

private let fadeDuration = 0.22

struct PracticeScreensView: View {
    @ObservedObject var controller: PracticeController
    var guide: PracticeGuide?
    @StateObject private var localization = LocalizationManager.shared
    @Environment(\.colorScheme) private var scheme
    @State private var bar = PracticeBar()
    @State private var words = PracticeBarWords()

    var body: some View {
        let _ = words.follow(controller.screen)
        let playing = controller.screen == .playing
        let hasBar = PracticeBar(page: controller.screen).shows
        ZStack {
            PracticeVeil()
                .opacity(playing ? 0 : 1)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: fadeDuration), value: playing)
            // One ground under the bars of every page: a ground in each page let the scene
            // shine through while two of them crossed, and the bar flashed.
            PracticeBarGround()
                .frame(height: bar.height)
                .frame(maxHeight: .infinity, alignment: .top)
                .opacity(hasBar ? 1 : 0)
                .animation(.easeInOut(duration: fadeDuration), value: hasBar)
                .allowsHitTesting(false)
            ZStack {
                switch controller.screen {
                case .home: PracticeHomeScreen(controller: controller).transition(turn(.home))
                case .intro: PracticeIntroScreen(controller: controller, guide: guide).transition(.opacity)
                case .report: PracticeReportScreen(actions: controller, data: controller.report).transition(turn(.report))
                case .history: PracticeHistoryScreen(controller: controller).transition(turn(.history))
                case .playing: Color.clear
                }
            }
            .environment(\.practiceBarShared, true)
            .transformPreference(PracticeBarKey.self) { $0.page = controller.screen }
            .onPreferenceChange(PracticeBarKey.self) { next in
                // Soft only from one page's bar to another's (two rows, one row). In a new size the
                // buttons move at once, and after a round or how to play it fades in as it stays.
                let soft = bar.shows && next.page != bar.page
                withAnimation(soft ? .easeInOut(duration: fadeDuration) : nil) {
                    bar = PracticeBar(page: next.page, height: next.height > 0 ? next.height : bar.height)
                }
            }
            .animation(.easeInOut(duration: fadeDuration), value: controller.screen)
            .allowsHitTesting(!controller.portrait)
            .accessibilityHidden(controller.portrait)
            if controller.portrait {
                PracticeLandscapeCover(constrained: controller.constrained, back: controller.finishPractice)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: fadeDuration), value: controller.portrait)
        .background(KeyNavigationWatch())
        .background(StageWindowControls(stage: controller.stage))
        .modifier(ReadsWindowControls())
        .environment(\.setupPalette, SetupPalette(isDark: scheme == .dark))
        .tint(SetupPalette(isDark: scheme == .dark).accent)
        .environmentObject(localization)
        .uiLanguage(localization.locale)
    }
}

private extension PracticeScreensView {
    func turn(_ page: PracticeController.Screen) -> AnyTransition {
        .modifier(active: PracticePageFade(shown: 0, page: page, words: words, controller: controller),
                  identity: PracticePageFade(shown: 1, page: page, words: words, controller: controller))
    }
}

/// Which page's words stand in the bar. Every page has its heading and buttons in the same places,
/// so from one bar to another they change at once: crossing, two titles lay on the same letters.
/// Read in a body, so it keeps its answer until the page changes again.
@MainActor
private final class PracticeBarWords {
    private var page = PracticeController.Screen.playing
    private var owner: PracticeController.Screen?
    private var atOnce = false

    func follow(_ next: PracticeController.Screen) {
        guard next != page else { return }
        if PracticeBar(page: next).shows {
            atOnce = PracticeBar(page: page).shows
            owner = next
        } else {
            atOnce = false
        }
        page = next
    }

    /// `shown`: how far `page` has faded in. After a round or how to play the bar comes with it.
    func opacity(_ page: PracticeController.Screen, shown: Double) -> Double {
        page != owner ? 0 : atOnce ? 1 : shown
    }
}

/// A page with a bar fading in or out: its bar's words and the rest of it apart.
private struct PracticePageFade: ViewModifier, Animatable {
    var shown: Double
    let page: PracticeController.Screen
    let words: PracticeBarWords
    let controller: PracticeController

    var animatableData: Double {
        get { shown }
        set { shown = newValue }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.practicePageShown, shown)
            .environment(\.practiceBarTurn, PracticeBarTurn(shown: shown, page: page, words: words, controller: controller))
    }
}

/// What a page's bar needs to know of the change that runs (nil: a page on its own).
private struct PracticeBarTurn {
    let shown: Double
    let page: PracticeController.Screen
    let words: PracticeBarWords
    let controller: PracticeController
}

/// Leaves under ``PracticePageFade``: a running fade evaluates them, never the page.
private struct PracticePageFades: ViewModifier {
    @Environment(\.practicePageShown) private var shown

    func body(content: Content) -> some View { content.opacity(shown) }
}

private struct PracticeBarWordsFade: ViewModifier {
    @Environment(\.practiceBarTurn) private var turn

    func body(content: Content) -> some View {
        if let turn {
            content.modifier(Follows(controller: turn.controller, turn: turn))
        } else {
            content
        }
    }

    /// Follows the controller itself: the page that goes hears of its transition a frame after the
    /// next page stands there.
    private struct Follows: ViewModifier {
        @ObservedObject var controller: PracticeController
        let turn: PracticeBarTurn

        func body(content: Content) -> some View {
            let _ = turn.words.follow(controller.screen)
            let opacity = turn.words.opacity(turn.page, shown: turn.shown)
            content.opacity(opacity).animation(nil, value: opacity)
        }
    }
}

private struct PracticePageShownKey: EnvironmentKey {
    static let defaultValue = 1.0
}

private struct PracticeBarTurnKey: EnvironmentKey {
    static let defaultValue: PracticeBarTurn? = nil
}

/// Hands the window buttons' area to the play surface, which is no SwiftUI view.
private struct StageWindowControls: View {
    @Environment(\.windowControls) private var controls
    let stage: PracticeStage

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onAppear { stage.windowControls = WindowControls.reach(controls) }
            .modifier(MascotOnChange(value: controls) { stage.windowControls = WindowControls.reach($0) })
    }
}

/// Practice is landscape only (`PracticeController.portrait`): one plain
/// message over every screen while the stage is taller than wide. Opaque
/// enough to hide the stage, and it takes every touch / click.
struct PracticeLandscapeCover: View {
    @Environment(\.setupPalette) private var palette
    let constrained: Bool
    let back: () -> Void
    @EnvironmentObject private var localization: LocalizationManager

    var body: some View {
        ZStack {
            palette.bg.ignoresSafeArea()
            VStack(spacing: 24) {
                ViewThatFits(in: .vertical) {
                    notice.fixedSize(horizontal: false, vertical: true)
                    ScrollView { notice }
                }
                PracticeButton(label: localization.t("practice_back"), primary: true,
                               leadingSymbol: "chevron.left", action: back)
                    .accessibilityIdentifier("practice_landscape_back")
                    .practiceLayoutProbe("practice_landscape_back")
            }
            .frame(maxWidth: 360)
            .padding(24)
        }
        .contentShape(Rectangle())
        .accessibilityAction(.escape, back)
    }

    private var notice: some View {
        VStack(spacing: 24) {
            Image(systemName: constrained ? "arrow.left.and.right" : "rotate.right")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            Text(Phrases.phrased(localization.t(constrained ? "practice_landscape_widen" : "practice_landscape_rotate"), tag: localization.locale.rawValue))
                .uiText(17, bold: true, relativeTo: .headline)
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("practice_landscape_cover")
        }
    }
}

// MARK: Building blocks

/// The page and the height of its top bar, for the ground they share.
private struct PracticeBar: Equatable {
    var page = PracticeController.Screen.playing
    var height: CGFloat = 0
    var shows: Bool { page != .playing && page != .intro }
}

private struct PracticeBarKey: PreferenceKey {
    static let defaultValue = PracticeBar()
    static func reduce(value: inout PracticeBar, nextValue: () -> PracticeBar) { value.height = max(value.height, nextValue().height) }
}

private struct PracticeBarSharedKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    /// ``PracticeScreensView`` draws the bar's ground; a page on its own draws its own.
    var practiceBarShared: Bool {
        get { self[PracticeBarSharedKey.self] }
        set { self[PracticeBarSharedKey.self] = newValue }
    }

    var practicePageShown: Double {
        get { self[PracticePageShownKey.self] }
        set { self[PracticePageShownKey.self] = newValue }
    }

    var practiceBarTurn: PracticeBarTurn? {
        get { self[PracticeBarTurnKey.self] }
        set { self[PracticeBarTurnKey.self] = newValue }
    }
}

/// The bar's surface up to the edges of the screen, and the line under it.
private struct PracticeBarGround: View {
    @Environment(\.setupPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            RowDivider().ignoresSafeArea(edges: .horizontal)
        }
        .frame(maxWidth: .infinity)
        .background(palette.surf.opacity(SetupScene.headerAlpha).ignoresSafeArea(edges: [.top, .horizontal]))
    }
}

struct PracticeTopBar<Actions: View>: View {
    @Environment(\.setupPalette) private var palette
    @Environment(\.practiceBarShared) private var shared
    let title: String
    var onBack: (() -> Void)?
    @ViewBuilder var actions: () -> Actions
    @EnvironmentObject private var localization: LocalizationManager

    /// The buttons go under the title where one line does not hold them all.
    var body: some View {
        VStack(spacing: 0) {
            AdaptiveGlassGroup(spacing: 4, isDark: palette.isDark) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        heading
                        Spacer(minLength: 6)
                        actions()
                    }
                    VStack(spacing: 6) {
                        HStack(spacing: 8) {
                            heading
                            Spacer(minLength: 0)
                        }
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            actions()
                        }
                    }
                }
            }
            .lineLimit(1)
            // A bar, as the system's: larger, it took half of a phone in landscape.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .modifier(ClearsWindowControls(button: true))
            .padding(.vertical, 4)
            .practiceLayoutProbe("practice_top_bar")
            .frame(maxWidth: 1080, minHeight: 54)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14)
            // The line of the ground.
            Color.clear.frame(height: 1)
        }
        .modifier(PracticeBarWordsFade())
        .practiceLayoutProbe("practice_top_bar_ground")
        .background { if !shared { PracticeBarGround() } }
        .background(GeometryReader { Color.clear.preference(key: PracticeBarKey.self, value: PracticeBar(height: $0.size.height)) })
    }

    @ViewBuilder private var heading: some View {
        if let onBack {
            PracticeButton(label: localization.t("practice_back"), leadingSymbol: "chevron.left", action: onBack)
                .practiceLayoutProbe("practice_back")
        }
        Text(title)
            .uiText(19, bold: true, relativeTo: .headline)
            .foregroundStyle(palette.ink)
            .accessibilityAddTraits(.isHeader)
            .minimumScaleFactor(0.8)
            .padding(.leading, 4)
    }
}

/// The height a side-by-side panel may take (its column), nil when the
/// panels stack in one page scroll.
private struct PracticePanelHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var practicePanelHeight: CGFloat? {
        get { self[PracticePanelHeightKey.self] }
        set { self[PracticePanelHeightKey.self] = newValue }
    }
}

/// The natural height of a bounded panel, its pinned button included.
private struct PracticePanelHeightNeedKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension View {
    /// No bounce when the content fits (iOS 16.4+).
    @ViewBuilder
    func practiceScrollsOnlyWhenNeeded() -> some View {
        if #available(iOS 16.4, macOS 13.3, *) { scrollBounceBehavior(.basedOnSize) } else { self }
    }
}

/// Frames of tagged practice views in global coordinates.
struct PracticeLayoutFramesKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Publishes this view's frame under `id` (``PracticeLayoutFramesKey``).
    func practiceLayoutProbe(_ id: String) -> some View {
        background(GeometryReader { g in Color.clear.preference(key: PracticeLayoutFramesKey.self, value: [id: g.frame(in: .global)]) })
    }
}

/// A page's card. Side by side (a bounded height) its whole frame stays on
/// screen: it hugs its content up to the bound, content taller than that
/// scrolls inside it, fading out at the edge, and its main button stands below
/// the scroll, always visible. Measured, not `ViewThatFits`: that judged the
/// content by its ideal size, where the counts row is one line, then laid it out
/// wrapped and squeezed the chart over it.
struct PracticePanel<Content: View>: View {
    var probe: String?
    /// The taller card's need, so two cards beside each other end together.
    var matchHeight: CGFloat = 0
    var button: PracticeStartButton?
    @ViewBuilder var content: () -> Content
    @Environment(\.practicePanelHeight) private var bound
    @State private var contentHeight: CGFloat = 0

    private var tight: Bool { (bound ?? .infinity) < 400 }
    private var fade: CGFloat { tight ? 12 : 22 }

    var body: some View {
        if let bound {
            let footer = button == nil ? 0 : PracticeStartButton.height + 2 * PracticeStartButton.margin
            let room = max(1, bound - footer)
            let overflows = contentHeight > room + 0.5
            let height = contentHeight > 0 ? min(max(contentHeight, matchHeight - footer), room) : room
            framed(
                VStack(spacing: 0) {
                    ScrollView {
                        stack
                            .background(GeometryReader { g in
                                Color.clear
                                    .preference(key: PracticePanelHeightNeedKey.self, value: g.size.height + footer)
                                    .modifier(MascotOnChange(value: g.size.height) { contentHeight = $0 })
                                    .onAppear { contentHeight = g.size.height }
                            })
                            .padding(.bottom, overflows ? fade : 0)
                    }
                    .practiceScrollsOnlyWhenNeeded()
                    .mask(VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, overflows ? .clear : .black], startPoint: .top, endPoint: .bottom).frame(height: fade)
                    })
                    .frame(height: height)
                    if let button {
                        button.practiceLayoutProbe(PracticeReportTags.mainButton)
                            .padding(.horizontal, SetupSize.card)
                            .padding(.vertical, PracticeStartButton.margin)
                    }
                }
            )
        } else {
            framed(stack)
        }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: tight ? 8 : 12) { content() }
            .padding(.horizontal, SetupSize.card)
            .padding(.top, tight ? 12 : SetupSize.card)
            .padding(.bottom, button == nil ? (tight ? 12 : SetupSize.card) : 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func framed(_ v: some View) -> some View {
        let card = v
            .clipShape(RoundedRectangle(cornerRadius: SetupRadius.card, style: .continuous))
            .background(SetupCardBackground())
        if let probe { card.practiceLayoutProbe(probe) } else { card }
    }
}

/// A quiet button of a page or, `primary`, its main one at the same height.
struct PracticeButton: View {
    let label: String
    var primary = false
    var wide = false
    var leadingSymbol: String?
    let action: () -> Void

    var body: some View {
        ActionButton(paint: primary ? .main : .quiet, shape: Capsule(), action: action) {
            HStack(spacing: 6) {
                if let leadingSymbol {
                    Image(systemName: leadingSymbol).font(.system(size: 13, weight: .bold)).accessibilityHidden(true)
                }
                Text(label)
                    .uiText(SetupType.control, bold: true, relativeTo: .subheadline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(minWidth: SetupSize.control, maxWidth: wide ? .infinity : nil, minHeight: SetupSize.control)
            .contentShape(Capsule())
        }
    }
}

/// Start and Play again: one hit region over the whole pill, its edges included.
struct PracticeStartButton: View {
    static let height = SetupSize.main
    static let margin: CGFloat = 10
    let label: String
    let action: () -> Void
    var replay = false

    var body: some View {
        ActionButton(paint: .main, shape: Capsule(), action: action) {
            Label(label, systemImage: replay ? "arrow.clockwise" : "play.fill")
                .uiText(SetupType.main, bold: true, relativeTo: .headline)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                // The button keeps its height, so its words stop where they fill it.
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .frame(maxWidth: .infinity)
                .frame(height: Self.height)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier(replay ? "practice_play_again" : "practice_start")
    }
}

private struct PracticeFieldRow<Content: View>: View {
    let title: String
    var hint: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RowText(label: title, hint: hint)
            content()
        }
    }
}

/// Two panels side by side in landscape (vertically balanced on tablets/desktops,
/// top-aligned on compact phones, each bounded on screen), stacked in one scroll when narrow.
private struct PracticeTwoPanels<Left: View, Right: View>: View {
    var button: PracticeStartButton?
    @ViewBuilder var left: () -> Left
    @ViewBuilder var right: () -> Right
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { geo in
            // Larger text needs wider columns, else they stack.
            if geo.size.width >= max(600, 450 * practiceTextScale(typeSize)) {
                let spacious = geo.size.height >= 540
                let contentWidth = min(geo.size.width, 1080)
                let gap = SetupSize.cardGap
                let align: Alignment = spacious ? .center : .top
                HStack(alignment: .top, spacing: gap) {
                    left().frame(width: (contentWidth - gap) * 1.06 / 2.06, alignment: .top).practiceLayoutProbe("practice_two_left")
                    right().practiceLayoutProbe("practice_two_right")
                }
                .frame(width: contentWidth)
                .frame(width: geo.size.width, height: geo.size.height, alignment: align)
                .environment(\.practicePanelHeight, geo.size.height)
            } else {
                VStack(spacing: 12) {
                    ScrollView {
                        VStack(spacing: 12) {
                            left()
                            right()
                        }
                    }
                    .practiceScrollsOnlyWhenNeeded()
                    if let button {
                        button.practiceLayoutProbe(PracticeReportTags.mainButton)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .modifier(PracticePageFades())
    }
}

/// The reader's text size, 1 at the default.
private func practiceTextScale(_ size: DynamicTypeSize) -> CGFloat {
    UIFaces.scaled(16, relativeTo: .body, dynamicTypeSize: size) / 16
}

private func signed(_ v: Int64) -> String { v > 0 ? "+\(v)" : "\(v)" }
private func pad2(_ v: Int) -> String { v < 10 && v >= 0 ? "0\(v)" : "\(v)" }

@MainActor private func effectsName(_ level: Int) -> String { PracticeController.effectsName(level) }

private func fmt(_ format: String, _ args: CVarArg...) -> String { String(format: format, locale: Locale(identifier: "en_US_POSIX"), arguments: args) }

// MARK: Home

private struct PracticeHomeScreen: View {
    @Environment(\.setupPalette) private var palette
    @ObservedObject var controller: PracticeController
    @EnvironmentObject private var localization: LocalizationManager
    @State private var plateHeight: CGFloat = 0
    @State private var minutes = PracticeStore.defaultMinutes
    @State private var effects = PracticeStore.distractionDefault
    @State private var cooldown = true
    @State private var reduced = false
    @State private var window = (startCs: 90, endCs: 80, widthMs: 100)
    @State private var history: [PracticeStore.Round] = []

    /// Japanese and Chinese break between phrases only.
    private func phrased(_ text: String) -> String { Phrases.phrased(text, tag: localization.locale.rawValue) }

    private func load() {
        let s = controller.store
        minutes = s.minutes
        effects = s.effects
        cooldown = s.cooldown
        reduced = controller.reducedMotion
        window = PracticeStore.window(rhythm: controller.model.rhythm)
        history = s.history()
    }

    var body: some View {
        let t = localization.t
        VStack(spacing: 0) {
            PracticeTopBar(title: t("practice_title"), onBack: controller.finishPractice) {
                PracticeButton(label: t("practice_how")) { controller.show(.intro) }
                PracticeButton(label: t("practice_history")) { controller.show(.history) }
            }
            let start = PracticeStartButton(label: t("practice_start"), action: controller.startRound)
            PracticeTwoPanels(button: start) {
                PracticePanel(matchHeight: plateHeight, button: start) {
                    Text(phrased(t("practice_headline")))
                        .uiText(21, bold: true, relativeTo: .title2)
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(phrased(t("practice_lead")))
                        .uiText(SetupType.body).foregroundStyle(palette.ink2).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    PracticeScale(window: window, calibration: controller.model.calibrationMs)
                    if let best = PracticeStore.best(history, minutes: minutes).first {
                        Label(phrased(fmt(t("practice_best_line"), minutes, Int(best.score))), systemImage: "star.fill")
                            .uiText(SetupType.control, bold: true, relativeTo: .subheadline)
                            .foregroundStyle(palette.warn)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    #if os(macOS)
                    PracticeExample(model: controller.model)
                    #endif
                    HintText(phrased(t("practice_timer_note")))
                }
            } right: {
                PracticePanel(matchHeight: plateHeight) {
                    CardTitle(text: t("practice_this_round"))
                    RowDivider()
                    PracticeFieldRow(title: t("practice_length")) {
                        choice(t("practice_length"), PracticeStore.lengths.map { ($0, fmt(t("practice_minutes_value"), $0)) }, minutes) {
                            minutes = $0
                            controller.store.minutes = $0
                        }
                    }
                    PracticeFieldRow(title: t("practice_effects"), hint: phrased(t("practice_effects_hint"))) {
                        choice(t("practice_effects"), (0...3).map { ($0, effectsName($0)) }, effects) {
                            effects = $0
                            controller.store.effects = $0
                        }
                    }
                    SetupSwitch(isOn: Binding(
                        get: { cooldown },
                        set: { cooldown = $0; controller.store.cooldown = $0 },
                    )) {
                        RowText(label: t("practice_rest"), hint: phrased(t("practice_rest_hint")))
                    }
                    PracticeFieldRow(title: t("practice_window"), hint: phrased(t("practice_window_hint"))) {
                        let current = WindowChoice(start: window.startCs, width: window.widthMs)
                        let presets = PracticeStore.windowPresets.map { WindowChoice(start: $0.start, width: $0.width) }
                        let all = presets.contains(current) ? presets : presets + [current]
                        choice(t("practice_window"), all.map { ($0, fmt(t("practice_window_value"), pad2($0.start), $0.width)) }, current) { c in
                            controller.setWindow(startCs: c.start, widthMs: c.width)
                            window = PracticeStore.window(rhythm: controller.model.rhythm)
                        }
                    }
                    SetupSwitch(isOn: Binding(
                        get: { reduced },
                        set: { reduced = $0; controller.store.reducedMotion = $0 },
                    )) {
                        RowText(label: t("practice_reduce_motion"), hint: phrased(t("practice_reduce_motion_hint")))
                    }
                }
            }
            .onPreferenceChange(PracticePanelHeightNeedKey.self) { plateHeight = $0 }
        }
        .onAppear(perform: load)
        .onChange(of: controller.settingsGeneration) { _ in load() }
    }

    private func choice<T: Hashable>(_ label: String, _ options: [(T, String)], _ selected: T, _ set: @escaping (T) -> Void) -> some View {
        SegmentedChoice(label: label, options: options.map { (value: $0.0, title: $0.1) }, selection: Binding(get: { selected }, set: set))
    }
}

private struct WindowChoice: Hashable {
    let start: Int
    let width: Int
}

/// The team window on the clock's hundredths, with the calibration at the other end.
private struct PracticeScale: View {
    let window: (startCs: Int, endCs: Int, widthMs: Int)
    let calibration: Int64
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.setupPalette) private var palette

    var body: some View {
        let t = localization.t
        VStack(spacing: 6) {
            // At the two ends of one line; at large sizes the second goes below.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { words(t); Spacer(minLength: 0); shift(t) }
                VStack(alignment: .leading, spacing: 2) { words(t); shift(t) }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Canvas { ctx, size in
                // A window crossing :00 occupies the two ends of the descending scale.
                let unit = size.width / 100
                let x = (100 - window.startCs) % 100
                for offset in [x - 100, x] {
                    let lo = CGFloat(max(0, offset)) * unit
                    let hi = CGFloat(min(100, offset + window.widthMs / 10)) * unit
                    guard hi > lo else { continue }
                    let path = Path(roundedRect: CGRect(x: lo, y: 0, width: hi - lo, height: size.height), cornerRadius: 2)
                    ctx.fill(path, with: .color(palette.accent.opacity(0.34)))
                    ctx.stroke(path, with: .color(palette.accent), lineWidth: 1)
                }
                var ticks = Path()
                for i in 0...100 {
                    let tickX = CGFloat(i) * unit
                    let y: CGFloat = i % 25 == 0 ? 0.15 : (i % 5 == 0 ? 0.46 : 0.69)
                    ticks.move(to: CGPoint(x: tickX, y: y * size.height))
                    ticks.addLine(to: CGPoint(x: tickX, y: 0.88 * size.height))
                }
                ctx.stroke(ticks, with: .color(palette.ink4), lineWidth: 1)
            }
            .padding(.horizontal, 9)
            .frame(height: 22)
            HStack {
                ForEach(0...4, id: \.self) { i in
                    if i > 0 { Spacer() }
                    Text(":" + pad2((100 - 25 * i) % 100))
                }
            }
            .uiNumber(11).foregroundStyle(palette.ink3)
            .accessibilityHidden(true)
        }
        .monospacedDigit()
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: SetupRadius.tile, style: .continuous).fill(palette.surf2))
    }

    private func words(_ t: (String) -> String) -> some View {
        Text(fmt(t("practice_meta_window"), pad2(window.startCs), pad2(window.endCs), window.widthMs))
            .uiText(SetupType.control, bold: true, relativeTo: .subheadline).foregroundStyle(palette.accent)
    }

    private func shift(_ t: (String) -> String) -> some View {
        Text(fmt(t("practice_summary_calibration"), signed(calibration)))
            .uiText(SetupType.hint, relativeTo: .caption).foregroundStyle(palette.ink3)
    }
}

// MARK: Introduction

private let introSteps = 4

struct PracticeIntroScreen: View {
    @Environment(\.setupPalette) private var palette
    @ObservedObject var controller: PracticeController
    var guide: PracticeGuide?
    @EnvironmentObject private var localization: LocalizationManager
    @State private var step: Int

    init(controller: PracticeController, guide: PracticeGuide? = nil, initialStep: Int? = nil) {
        self.controller = controller
        self.guide = guide
        _step = State(initialValue: initialStep ?? Self.debugStep)
    }

    /// In debug builds, `-practiceIntroStep <1-4>` opens the introduction at that step.
    private static var debugStep: Int {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-practiceIntroStep"), i + 1 < args.count, let n = Int(args[i + 1]) {
            return min(max(n - 1, 0), introSteps - 1)
        }
        #endif
        return 0
    }

    var body: some View {
        let t = localization.t
        GeometryReader { geo in
            let compact = geo.size.height < 370 || geo.size.width < 760
            let gap: CGFloat = compact ? 18 : 36
            let width = max(0, (geo.size.width - gap) * 0.44)
            HStack(spacing: gap) {
                VStack(alignment: .leading, spacing: compact ? 8 : 16) {
                    HStack(spacing: 8) {
                        Text(fmt(t("practice_step"), step + 1, introSteps))
                            .uiText(13, bold: true, relativeTo: .caption)
                            .foregroundStyle(palette.ink3)
                            .monospacedDigit()
                        Spacer(minLength: 0)
                        if step < introSteps - 1 {
                            PracticeButton(label: t("practice_skip"), action: controller.finishIntro)
                        }
                    }
                    .frame(minHeight: 44)
                    .practiceLayoutProbe("intro_progress")
                    ProgressView(value: Double(step + 1), total: Double(introSteps))
                        .tint(palette.accent)
                        .accessibilityHidden(true)
                    // Only the copy scrolls at large text sizes. Moving to another
                    // step resets the scroll without moving the navigation.
                    GeometryReader { slot in
                        ScrollView {
                            VStack(alignment: .leading, spacing: compact ? 8 : 12) {
                                Text(Phrases.phrased(t("practice_intro_\(step + 1)_title"), tag: localization.locale.rawValue))
                                    .uiText(compact ? 21 : 26, bold: true, relativeTo: .title2)
                                    .foregroundStyle(palette.ink).accessibilityAddTraits(.isHeader)
                                Text(Phrases.phrased(t("practice_intro_\(step + 1)_body"), tag: localization.locale.rawValue))
                                    .uiText(compact ? 15 : 17).foregroundStyle(palette.ink2)
                                    .lineSpacing(compact ? 3 : 5)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .practiceLayoutProbe("intro_copy")
                            .frame(maxWidth: .infinity, minHeight: slot.size.height, alignment: .leading)
                        }
                        .practiceScrollsOnlyWhenNeeded()
                        .id(step)
                    }
                    AdaptiveGlassGroup(spacing: 6, isDark: palette.isDark) {
                        HStack(spacing: 10) {
                            if step > 0 {
                                PracticeButton(label: t("practice_back"), wide: true) { step -= 1 }
                            }
                            if step < introSteps - 1 {
                                PracticeButton(label: t("practice_next"), primary: true, wide: true) { step += 1 }
                            } else {
                                PracticeButton(label: t("practice_got_it"), primary: true, wide: true, action: controller.finishIntro)
                            }
                        }
                    }
                    .navigationButtons(hasBack: step > 0)
                    .practiceLayoutProbe("intro_actions")
                }
                .frame(maxWidth: .infinity)
                Group {
                    if let guide { guide(step) } else { PracticeIntroPicture(step: step, controller: controller) }
                }
                .id(step)
                .frame(width: width, height: min(geo.size.height, width * 1.1, 370))
                .modifier(PracticeIntroClockDemand(active: step == 1 && guide == nil && !controller.reducedMotion,
                                                   fps: Int64(controller.model.pipFrameRate.rawValue)))
                .accessibilityHidden(true)
                .practiceLayoutProbe("intro_picture")
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(maxWidth: 940, maxHeight: 400)
        .background(SetupCardBackground().padding(-14))
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

/// The step's picture: abstract shapes and the user's own timer card (no game art).
private struct PracticeIntroPicture: View {
    @Environment(\.setupPalette) private var palette
    let step: Int
    @ObservedObject var controller: PracticeController
    @EnvironmentObject private var localization: LocalizationManager

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SetupRadius.tile, style: .continuous)
        GeometryReader { geo in
            let size = geo.size
            let reduced = controller.reducedMotion
            let d = PracticeIntroDemoView.cardDiameter(in: size)
            Group {
                switch step {
                case 0:
                    PracticeTimerPreview(text: "02:56:40", model: controller.model)
                        .practiceLayoutProbe("intro_timer")
                        .frame(width: size.width * 0.88, height: min(size.height * 0.65, 124))
                case 1:
                    let height = min(74, size.height * 0.34)
                    VStack(spacing: 8) {
                        HStack(spacing: 10) {
                            VStack(spacing: 1) {
                                Text(localization.t("practice_hud_call"))
                                    .uiText(11, bold: true, relativeTo: .caption2)
                                    .foregroundStyle(palette.ink3)
                                Text("56").font(FontLoader.timerFont(size: height * 0.47))
                                    .foregroundStyle(palette.ink)
                            }
                            .dynamicTypeSize(.large)
                            .frame(width: height, height: height)
                            .background(RoundedRectangle(cornerRadius: SetupRadius.tile).fill(palette.surf))
                            PracticeIntroCallTimer(model: controller.model, reduced: reduced)
                                .frame(maxWidth: max(1, size.width - height - 10), maxHeight: height)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        PracticeIntroDemo(mode: .call, reduced: reduced, word: localization.t("practice_judge_perfect"),
                                          diameter: d, room: CGSize(width: size.width, height: max(1, size.height - height - 8)))
                    }
                case 2:
                    PracticeIntroDemo(mode: .rest, reduced: reduced, word: "", diameter: d, room: size)
                default:
                    PracticeMiniHistogram()
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .padding(14)
        .background {
            Canvas { ctx, size in
                for i in 1...6 {
                    let r = CGFloat(i * 48)
                    let circle = CGRect(x: size.width / 2 - r, y: size.height / 2 - r, width: 2*r, height: 2*r)
                    ctx.stroke(Path(ellipseIn: circle), with: .color(palette.ink3.opacity(0.12)), lineWidth: 1)
                }
            }
            .background(palette.surf2)
            .clipShape(shape)
        }
    }
}

#if os(iOS)
/// The user's timer card (the PiP card drawing, ink-boxed, their face and
/// look) at a fixed readout, for the introduction.
struct PracticeTimerPreview: UIViewRepresentable {
    let text: String
    let model: TimerAppModel

    func makeUIView(context: Context) -> PracticeTimerCardView {
        let v = PracticeTimerCardView()
        v.look = LiveLook.resolve(model.pipLook, surface: .pip, host: Customization.pipHostLook)
        (v.renderSize, v.offsetScale, v.offsetLayout) = model.pipCard
        v.show(text: model.showMs ? text : String(text.dropLast(3)), offsets: [])
        return v
    }

    func updateUIView(_ v: PracticeTimerCardView, context: Context) {
        v.show(text: model.showMs ? text : String(text.dropLast(3)), offsets: [])
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PracticeTimerCardView, context: Context) -> CGSize? {
        let rs = uiView.renderSize
        let ratio = rs.width / max(rs.height, 1)
        let h = min(proposal.height ?? 60, (proposal.width ?? .infinity) / max(ratio, 0.001))
        return CGSize(width: h * ratio, height: h)
    }
}

#endif

private struct PracticeMiniHistogram: View {
    @Environment(\.setupPalette) private var palette
    private let bars: [CGFloat] = [0.1, 0.2, 0.45, 0.8, 1, 0.7, 0.4, 0.25, 0.1]

    var body: some View {
        Canvas { ctx, size in
            let w = size.width / CGFloat(bars.count)
            ctx.fill(Path(roundedRect: CGRect(x: w * 2.5, y: 0, width: w * 4, height: size.height), cornerRadius: 8), with: .color(palette.accent.opacity(0.2)))
            for (i, v) in bars.enumerated() {
                let h = size.height * 0.9 * v
                ctx.fill(Path(roundedRect: CGRect(x: CGFloat(i) * w + 3, y: size.height - h, width: w - 6, height: h), cornerRadius: 4), with: .color(palette.accent))
            }
            var line = Path()
            line.move(to: CGPoint(x: w * 4.6, y: 0))
            line.addLine(to: CGPoint(x: w * 4.6, y: size.height))
            ctx.stroke(line, with: .color(palette.warn), lineWidth: 2)
        }
        .frame(height: 110)
        .padding(.horizontal, 18)
    }
}

// MARK: Report

struct PracticeReportScreen: View {
    let actions: PracticeReportActions
    let data: PracticeReportData?
    @EnvironmentObject private var localization: LocalizationManager
    @ObservedObject private var changes: PracticeReportChanges

    init(actions: PracticeReportActions, data: PracticeReportData?) {
        self.actions = actions
        self.data = data
        changes = data?.changes ?? PracticeReportChanges()
    }

    var body: some View {
        let t = localization.t
        VStack(spacing: 0) {
            PracticeTopBar(title: t("practice_report_title")) {
                PracticeButton(label: t("practice_history")) { actions.show(.history) }
                PracticeButton(label: t("practice_done")) { actions.show(.home) }
            }
            if let data {
                let replay = PracticeStartButton(label: t("practice_play_again"), action: actions.startRound, replay: true)
                PracticeTwoPanels(button: replay) {
                    PracticePanel(probe: PracticeReportTags.summary) { PracticeReportSummary(d: data) }
                } right: {
                    PracticePanel(probe: PracticeReportTags.advice, button: replay) { advice(data) }
                }
            } else {
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func advice(_ d: PracticeReportData) -> some View {
        let t = localization.t
        CardTitle(text: t("practice_try_title"))
        ForEach(d.recommendations.indices, id: \.self) { i in
            let rec = d.recommendations[i]
            let item = adviceItem(d, rec, t: t)
            let comparison = rec[0] == Practice.Reco.calibration
                ? changes.calibration ?? PracticeReportChanges.Calibration(
                    before: changes.current ?? d.round.calibrationMs, after: rec[1])
                : nil
            PracticeAdvice(
                title: item.title, detail: item.detail, actionLabel: item.label,
                done: changes.applied.contains(rec), action: item.action, calibration: comparison,
                undo: { changes.undo(actions.applyCalibration) }
            )
            .practiceLayoutProbe("advice_\(i)")
        }
    }

    func adviceItem(
        _ d: PracticeReportData, _ rec: [Int64], t: (String) -> String
    ) -> (title: String, detail: String, label: String, action: (() -> Void)?) {
        let item = suggestion(d, rec, t: t)
        return (item.title, item.detail, item.label, item.action.map { action in
            { d.changes.apply(rec, recorded: d.round.calibrationMs, action: action) }
        })
    }

    private func suggestion(
        _ d: PracticeReportData, _ rec: [Int64], t: (String) -> String
    ) -> (title: String, detail: String, label: String, action: (() -> Void)?) {
        let r = d.round.report
        let code = rec[0], x = rec[1], y = rec[2]
        switch code {
        case Practice.Reco.moreTaps:
            return (t("practice_reco_more_title"), fmt(t("practice_reco_more_detail"), Int(y), Int(x)), "", nil)
        case Practice.Reco.calibration:
            let meanMs = Int(abs((Double(r[Practice.RP.meanX100]) / 100).rounded()))
            return (
                fmt(t(y > 0 ? "practice_reco_cal_late" : "practice_reco_cal_early"), meanMs),
                fmt(t(y > 0 ? "practice_reco_cal_earlier" : "practice_reco_cal_later"), signed(x), Int(abs(x - d.round.calibrationMs))),
                t("practice_apply"),
                { [actions] in actions.applyCalibration(x) },
            )
        case Practice.Reco.highwayOn, Practice.Reco.highwayApproach:
            let settings = [t("cue_highway"), t("rhythm_approach") + " " + fmt(t("rhythm_ms"), Int(x))]
            return (
                fmt(t("practice_reco_spread"), Int((Double(r[Practice.RP.sdX100]) / 100).rounded())),
                settings.joined(separator: " · ") + "\n" + t("cue_highway_desc"),
                t("practice_apply"), { [actions] in actions.applyHighway(Int32(x)) }
            )
        case Practice.Reco.windowWider:
            let label = fmt(t("practice_reco_wider_apply"), Int(x))
            return (
                fmt(t("practice_reco_wider"), Int(x)), fmt(t("practice_reco_wider_detail"), Int(y)), label,
                x <= Int64(PracticeStore.maxWindowMs) ? { [actions] in actions.applyWindowWidth(Int(x)) } : nil,
            )
        case Practice.Reco.windowTighter:
            return (t("practice_reco_tighter"), fmt(t("practice_reco_tighter_detail"), Int((Double(x) / 100).rounded()), Int((Double(y) / 10).rounded())), "", nil)
        case Practice.Reco.nextDistraction:
            return (t("practice_reco_next"), fmt(t("practice_reco_next_detail"), effectsName(Int(x))), t("practice_reco_next_apply"), { [actions] in actions.applyEffects(Int(x)) })
        case Practice.Reco.rowResting:
            return (fmt(t("practice_reco_resting"), Int(x)), t("practice_reco_resting_detail"), "", nil)
        case Practice.Reco.missedCalls:
            return (t("practice_rec_missed_calls_title"), t("practice_rec_missed_calls_detail"), "", nil)
        case Practice.Reco.calibrationLimit:
            return (t("practice_rec_cal_limit_title"), t("practice_rec_cal_limit_detail"), "", nil)
        default:
            return (t("practice_reco_none"), t("practice_reco_none_detail"), "", nil)
        }
    }
}

/// Layout identifiers on the report.
enum PracticeReportTags {
    static let summary = "practice_report_summary"
    static let advice = "practice_report_advice"
    static let meta = "practice_report_meta"
    static let mainButton = "practice_main_button"
    static let counts = "practice_report_counts"
    static let chart = "practice_report_chart"
}

private struct PracticeReportSummary: View {
    @Environment(\.setupPalette) private var palette
    let d: PracticeReportData
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.practicePanelHeight) private var bound

    /// A short side-by-side panel (a landscape phone) packs the score block tighter.
    private var dense: Bool { (bound ?? .infinity) < 400 }

    var body: some View {
        let t = localization.t
        let r = d.round.report
        let calls = Int(r[Practice.RP.calls])
        let taps = d.round.taps
        let gradeIndex = min(max(Int(r[Practice.RP.grade]), 0), 4)
        let grade = String(Array("SABCD")[gradeIndex])
        let meanX100 = r[Practice.RP.meanX100]
        let mean = Int64((Double(meanX100) / 100).rounded())
        HStack(spacing: 14) {
            Text(grade)
                .uiNumber(dense ? 26 : 32)
                .foregroundStyle(palette.accent)
                .frame(width: dense ? 52 : 64, height: dense ? 52 : 64)
                .background(Circle().fill(palette.pick))
                .accessibilityLabel(grade)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(String(r[Practice.RP.score])).uiNumber(dense ? 28 : 34).foregroundStyle(palette.ink)
                    Text(t("practice_points")).uiText(14, relativeTo: .subheadline).foregroundStyle(palette.ink3)
                }
                Text(fmt(t("practice_report_calls"), Int(r[Practice.RP.hits]), calls)).uiText(13.5, relativeTo: .footnote).foregroundStyle(palette.ink2)
                if d.newBest {
                    Text(t("practice_new_best")).uiText(13, bold: true, relativeTo: .footnote).foregroundStyle(palette.warn)
                }
            }
        }
        PracticeKpiRow {
            let caption: String = taps == 0 ? t("practice_average")
                : (abs(meanX100) < 1000 ? t("practice_on_target") : (mean > 0 ? t("practice_average_late") : t("practice_average_early")))
            PracticeKpi(value: taps > 0 ? "\(signed(mean)) ms" : "-", caption: caption, dense: dense)
            PracticeKpi(value: taps > 1 ? "±\(Int((Double(r[Practice.RP.sdX100]) / 100).rounded())) ms" : "-", caption: t("practice_steadiness"), dense: dense)
            PracticeKpi(value: "\(Int((Double(r[Practice.RP.hitRatePermille]) / 10).rounded()))%", caption: t("practice_in_window"), dense: dense, accent: true)
        }
        PracticeFlow(spacing: 12, lineSpacing: 4) {
            PracticeCount(text: fmt(t("practice_count_perfect"), Int(r[Practice.RP.perfect])), color: palette.warn)
            PracticeCount(text: fmt(t("practice_count_great"), Int(r[Practice.RP.great])), color: palette.accent)
            PracticeCount(text: fmt(t("practice_count_good"), Int(r[Practice.RP.good])), color: palette.ok)
            PracticeCount(text: fmt(t("practice_count_miss"), Int(r[Practice.RP.miss])), color: palette.ink4)
            if r[Practice.RP.rowResting] > 0 {
                PracticeCount(text: fmt(t("practice_count_resting"), Int(r[Practice.RP.rowResting])), color: palette.ink4)
            }
            if r[Practice.RP.strays] > 0 {
                PracticeCount(text: fmt(t("practice_count_strays"), Int(r[Practice.RP.strays])), color: palette.ink3)
            }
            if d.round.farOff > 0 {
                PracticeCount(text: fmt(t("practice_count_far"), Int(d.round.farOff)), color: palette.ink3, hatched: true)
            }
        }
        .practiceLayoutProbe(PracticeReportTags.counts)
        PracticeHistogram(hist: d.histogram, windowMs: d.windowMs, meanMs: taps > 0 ? CGFloat(meanX100) / 100 : nil, chartHeight: dense ? min(64, max(42, (bound ?? 0) - 237)) : 96)
            .practiceLayoutProbe(PracticeReportTags.chart)
        Text([
            fmt(t("practice_meta_window"), pad2(d.round.windowStartCs), pad2(d.round.windowEndCs), d.windowMs),
            fmt(t("practice_meta_effects"), effectsName(d.round.effects)),
            fmt(t("practice_summary_calibration"), signed(d.round.calibrationMs)),
        ].joined(separator: "  ·  "))
            .uiText(12, relativeTo: .caption).foregroundStyle(palette.ink3).fixedSize(horizontal: false, vertical: true)
            .practiceLayoutProbe(PracticeReportTags.meta)
    }
}

/// The tiles side by side, one under the other where larger text leaves no room for a whole number.
private struct PracticeKpiRow<Tiles: View>: View {
    @ViewBuilder let tiles: () -> Tiles
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { tiles() }
                // The tiles share the tallest caption's height.
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 0, idealWidth: 3 * 84 * practiceTextScale(typeSize) + 16, maxWidth: .infinity)
            VStack(spacing: 8) { tiles() }
        }
    }
}

struct PracticeKpi: View {
    @Environment(\.setupPalette) private var palette
    let value: String
    let caption: String
    var dense = false
    var accent = false

    var body: some View {
        VStack(spacing: 2) {
            Text(value).uiText(dense ? 17 : 19, bold: true, relativeTo: .headline).monospacedDigit().foregroundStyle(accent ? palette.accent : palette.ink).lineLimit(1).minimumScaleFactor(0.7)
            Text(caption).uiText(12, relativeTo: .caption).foregroundStyle(palette.ink3).multilineTextAlignment(.center)
        }
        .padding(.vertical, dense ? 7 : 10)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: SetupRadius.tile, style: .continuous).fill(palette.surf2))
    }
}

private struct PracticeCount: View {
    @Environment(\.setupPalette) private var palette
    let text: String
    let color: Color
    var hatched = false

    var body: some View {
        HStack(spacing: 5) {
            if hatched {
                Circle().fill(color.opacity(0.25))
                    .overlay(PracticeHatch().stroke(color, lineWidth: 1.5))
                    .clipShape(Circle())
                    .frame(width: 8, height: 8)
            } else {
                Circle().fill(color).frame(width: 8, height: 8)
            }
            Text(text).uiText(13, relativeTo: .footnote).foregroundStyle(palette.ink2)
        }
    }
}

/// Diagonal stripes: the far-off taps' edge bins and the dot of their count
/// (outside the timed range, core-contracts 14.5).
private struct PracticeHatch: Shape {
    var pitch: CGFloat = 3

    func path(in rect: CGRect) -> Path {
        var p = Path()
        var s = -rect.height
        while s < rect.width {
            p.move(to: CGPoint(x: rect.minX + s, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX + s + rect.height, y: rect.minY))
            s += pitch
        }
        return p
    }
}

/// A wrapping row for the report's counts.
private struct PracticeFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, maxX: CGFloat = 0
        for size in subviews.map({ $0.sizeThatFits(.unspecified) }) {
            if x > 0 && x + size.width > width + 0.5 {
                x = 0
                y += line + lineSpacing
                line = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            line = max(line, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for (s, size) in zip(subviews, subviews.map { $0.sizeThatFits(.unspecified) }) {
            if x > bounds.minX && x + size.width > bounds.maxX + 0.5 {
                x = bounds.minX
                y += line + lineSpacing
                line = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// Offsets in 10 ms bins over -250...250 (core histogram), window shaded, mean in gold.
struct PracticeHistogram: View {
    @Environment(\.setupPalette) private var palette
    static let ticks = [-250, -100, 0, 100, 250]

    static func x(_ ms: CGFloat, width: CGFloat) -> CGFloat {
        (min(max(ms, -250), 250) + 250) / 500 * width
    }

    @ScaledMetric(relativeTo: .caption2) private var gutter: CGFloat = 16
    let hist: [Int32]
    let windowMs: Int
    let meanMs: CGFloat?
    var chartHeight: CGFloat = 96
    @EnvironmentObject private var localization: LocalizationManager

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(localization.t("practice_hist_early")).foregroundStyle(palette.foe)
                Spacer()
                Text(localization.t("practice_hist_late")).foregroundStyle(palette.foe)
            }
            .uiText(11, relativeTo: .caption2)
            Canvas { ctx, size in
                for line in 1...4 {
                    let y = size.height * CGFloat(line) / 4
                    ctx.fill(Path(CGRect(x: 0, y: y - 1, width: size.width, height: 1)), with: .color(palette.line))
                }
                let bins = 50
                let maxCount = CGFloat(max(hist.max() ?? 1, 1))
                func x(_ ms: CGFloat) -> CGFloat { Self.x(ms, width: size.width) }
                let half = CGFloat(windowMs) / 2
                ctx.fill(Path(roundedRect: CGRect(x: x(-half), y: 0, width: x(half) - x(-half), height: size.height), cornerRadius: 6),
                         with: .color(palette.accent.opacity(0.2)))
                let bw = x(-240) - x(-250)
                for i in 0..<bins where i < hist.count && hist[i] > 0 {
                    let h = (size.height - 6) * CGFloat(hist[i]) / maxCount
                    ctx.fill(Path(roundedRect: CGRect(x: x(CGFloat(i * 10 - 250)) + 1, y: size.height - h, width: bw - 2, height: h), cornerRadius: 2),
                             with: .color(palette.accent))
                }
                // Far-off taps (outside +-250 ms, not timed): a hatched bar at each
                // edge, like the dot of their count.
                for (idx, ex) in [(bins, x(-250)), (bins + 1, x(250) - bw * 0.5)] where idx < hist.count && hist[idx] > 0 {
                    let h = (size.height - 6) * CGFloat(hist[idx]) / maxCount
                    let bar = CGRect(x: ex, y: size.height - h, width: bw * 0.5, height: h)
                    ctx.fill(Path(bar), with: .color(palette.ink3.opacity(0.25)))
                    var stripes = ctx
                    stripes.clip(to: Path(bar))
                    stripes.stroke(PracticeHatch().path(in: bar), with: .color(palette.ink3), lineWidth: 1.5)
                }
                var zero = Path()
                zero.move(to: CGPoint(x: x(0), y: 0))
                zero.addLine(to: CGPoint(x: x(0), y: size.height))
                ctx.stroke(zero, with: .color(palette.ink.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                if let meanMs {
                    var m = Path()
                    m.move(to: CGPoint(x: x(meanMs), y: 0))
                    m.addLine(to: CGPoint(x: x(meanMs), y: size.height))
                    ctx.stroke(m, with: .color(palette.foe), lineWidth: 2)
                }
            }
            .frame(height: chartHeight)
            .practiceLayoutProbe("histogram_plot")
            .padding(.horizontal, gutter)
            GeometryReader { geo in
                ForEach(Self.ticks, id: \.self) { v in
                    Text(signed(Int64(v)))
                        .uiText(10, relativeTo: .caption2)
                        .foregroundStyle(palette.ink3)
                        .fixedSize()
                        .practiceLayoutProbe("histogram_\(v)")
                        .position(x: Self.x(CGFloat(v), width: geo.size.width), y: geo.size.height / 2)
                }
            }
            .frame(height: gutter)
            .padding(.horizontal, gutter)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(localization.t("practice_hist_a11y"))
    }
}

private struct PracticeAdvice: View {
    @Environment(\.setupPalette) private var palette
    let title: String
    let detail: String?
    let actionLabel: String
    let done: Bool
    let action: (() -> Void)?
    let calibration: PracticeReportChanges.Calibration?
    let undo: () -> Void
    @Environment(\.practicePanelHeight) private var bound
    @EnvironmentObject private var localization: LocalizationManager

    var body: some View {
        let compact = (bound ?? .infinity) < 310
        VStack(alignment: .leading, spacing: compact ? 4 : 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Phrases.phrased(title, tag: localization.locale.rawValue)).uiText(15, bold: true).foregroundStyle(palette.ink).fixedSize(horizontal: false, vertical: true)
                if let detail, !detail.isEmpty {
                    Text(Phrases.phrased(detail, tag: localization.locale.rawValue)).uiText(13, relativeTo: .footnote).foregroundStyle(palette.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let calibration {
                let unit = " " + localization.t("calibration_unit")
                let before = signed(calibration.before) + unit
                let after = signed(calibration.after) + unit
                HStack(spacing: 8) {
                    Text(before)
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                    Text(after).foregroundStyle(palette.accent)
                }
                .uiText(15, bold: true)
                .foregroundStyle(palette.ink)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(fmt(localization.t("practice_calibration_change"), before, after))
            }
            if done {
                HStack {
                    Label(localization.t("practice_applied"), systemImage: "checkmark.circle.fill")
                        .uiText(14, bold: true)
                        .foregroundStyle(palette.accent)
                    if calibration != nil {
                        Spacer()
                        PracticeButton(label: localization.t("practice_undo"),
                                       leadingSymbol: "arrow.uturn.backward", action: undo)
                            .accessibilityIdentifier("practice_undo")
                    }
                }
                .frame(minHeight: 44)
            } else if let action {
                PracticeButton(label: actionLabel, wide: true, action: action)
            }
        }
        .padding(compact ? 8 : 12)
        .background(RoundedRectangle(cornerRadius: SetupRadius.tile, style: .continuous).fill(palette.surf2))
    }
}

// MARK: History

private struct PracticeHistoryScreen: View {
    @Environment(\.setupPalette) private var palette
    @ObservedObject var controller: PracticeController
    @EnvironmentObject private var localization: LocalizationManager
    @State private var history: [PracticeStore.Round] = []
    @State private var confirm = false

    /// "Dec 5 04:16" in the app's language (not the device region's); date
    /// and time apart, since the joined template adds a long "at" in English.
    private static var whenFormats: [String: (DateFormatter, DateFormatter)] = [:]
    private static func when(_ atMs: Int64, locale: String) -> String {
        let f = whenFormats[locale] ?? {
            func make(_ template: String) -> DateFormatter {
                let f = DateFormatter()
                f.locale = Locale(identifier: locale)
                f.setLocalizedDateFormatFromTemplate(template)
                return f
            }
            let pair = (make("MMMd"), make("HHmm"))
            whenFormats[locale] = pair
            return pair
        }()
        let date = Date(timeIntervalSince1970: Double(atMs) / 1000)
        return f.0.string(from: date) + " " + f.1.string(from: date)
    }

    var body: some View {
        let t = localization.t
        VStack(spacing: 0) {
            PracticeTopBar(title: t("practice_history"), onBack: { controller.historyBack() }) {
                if !history.isEmpty {
                    PracticeButton(label: t("practice_clear")) { confirm = true }
                }
            }
            PracticeTwoPanels {
                PracticePanel {
                    CardTitle(text: t("practice_best_title"))
                    let rows = PracticeStore.lengths.flatMap { len in
                        PracticeStore.best(history, minutes: len).enumerated().map { (len, $0.offset, $0.element) }
                    }
                    if rows.isEmpty {
                        Text(t("practice_history_empty")).uiText(13, relativeTo: .footnote).foregroundStyle(palette.ink3)
                    } else {
                        PracticeTable(
                            header: [t("practice_col_round"), t("practice_col_score"), t("practice_col_in_window"), t("practice_col_steady")],
                            rows: rows.map { len, rank, h in [fmt(t("practice_best_row"), len, rank + 1), "\(h.score)", Self.inWindow(h), Self.steady(h)] },
                        )
                    }
                }
            } right: {
                PracticePanel {
                    CardTitle(text: t("practice_last_title"))
                    if history.isEmpty {
                        Text(t("practice_history_empty")).uiText(13, relativeTo: .footnote).foregroundStyle(palette.ink3)
                    } else {
                        let locale = localization.locale.rawValue
                        PracticeTable(
                            header: [t("practice_col_when"), t("practice_col_average"), t("practice_col_steady"), t("practice_col_in_window"), t("practice_col_effects")],
                            rows: history.suffix(12).reversed().map { h in
                                let mean = h.taps > 0 ? signed(Int64((Double(h.report[Practice.RP.meanX100]) / 100).rounded())) : "-"
                                return [Self.when(h.atMs, locale: locale), mean, Self.steady(h), Self.inWindow(h), effectsName(h.effects)]
                            },
                        )
                    }
                }
            }
        }
        .onAppear { history = controller.store.history() }
        .onChange(of: controller.settingsGeneration) { _ in history = controller.store.history() }
        .alert(t("practice_clear_confirm"), isPresented: $confirm) {
            Button(t("practice_clear"), role: .destructive) {
                controller.store.clearHistory()
                history = []
            }
            Button(t("practice_cancel"), role: .cancel) {}
        }
    }

    static func inWindow(_ h: PracticeStore.Round) -> String { "\(Int((Double(h.report[Practice.RP.hitRatePermille]) / 10).rounded()))%" }
    static func steady(_ h: PracticeStore.Round) -> String { h.taps > 1 ? "±\(Int((Double(h.report[Practice.RP.sdX100]) / 100).rounded()))" : "-" }
}

/// A small table: the first column takes the spare width (leading), the
/// number columns size to their content (trailing). No word and no number ever
/// breaks inside: where the lines do not fit, words go on two (a date over its
/// time), then the text gets a little smaller, then the last column goes.
struct PracticeTable: View {
    @Environment(\.setupPalette) private var palette
    let header: [String]
    let rows: [[String]]

    @Environment(\.uiLocale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let n = header.count
        ViewThatFits(in: .horizontal) {
            grid(n)
            grid(n, split: true)
            grid(n, split: true, scale: 0.88)
            grid(n - 1, split: true)
            grid(max(2, n - 2), split: true)
            grid(2, split: true, scale: 0.8)
        }
    }

    private func grid(_ columns: Int, split: Bool = false, scale: CGFloat = 1) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 8 * max(1, practiceTextScale(typeSize)), verticalSpacing: 5) {
            GridRow { cells(header, columns, header: true, split: split, scale: scale) }
            Rectangle().fill(palette.line).frame(height: 1).gridCellUnsizedAxes(.horizontal)
            ForEach(rows.indices, id: \.self) { r in
                if r > 0 {
                    Rectangle().fill(palette.line).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                }
                GridRow { cells(rows[r], columns, header: false, split: split, scale: scale) }
            }
        }
    }

    /// "Dec 5 04:16" -> "Dec 5\n04:16" (the last space breaks); without a space between phrases.
    static func twoLines(_ text: String, tag: String) -> String {
        if let space = text.lastIndex(of: " ") { return text.replacingCharacters(in: space...space, with: "\n") }
        let parts = Phrases.split(text, tag: tag)
        guard parts.count > 1 else { return text }
        return parts.dropLast().joined() + "\n" + parts[parts.count - 1]
    }

    private func cells(_ row: [String], _ columns: Int, header: Bool, split: Bool, scale: CGFloat) -> some View {
        ForEach(0..<min(columns, row.count), id: \.self) { i in
            let first = i == 0
            Text(split && (header || first) ? Self.twoLines(row[i], tag: locale.rawValue) : row[i])
                .uiText((header ? 11.5 : 13) * scale, bold: header || i == 1, relativeTo: .footnote)
                .foregroundStyle(header ? palette.ink3 : i != 1 ? palette.ink : row.count == 4 ? palette.warn : palette.accent)
                .monospacedDigit()
                .multilineTextAlignment(first ? .leading : .trailing)
                .fixedSize()
                .frame(maxWidth: first ? .infinity : nil, alignment: .leading)
                .practiceLayoutProbe("practice_table_\(header ? "h" : "r")\(i)_\(row[i])")
        }
    }
}
