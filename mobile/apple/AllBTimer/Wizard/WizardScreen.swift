import QuartzCore
import SwiftUI

/*
 * The setup wizard on iOS and macOS (the desktop ui/src/app/wizard/Wizard.tsx and its
 * guide page ui/src/guide/Guide.tsx; Android: wizard/Wizard.kt + Guide.kt). It takes the
 * setup screen's place in ContentView while open, so the cards' live leaves and her
 * corner are gone meanwhile, and nothing of it is left once it closes. The pages are
 * ContentView's own cards (ContentView.wizardPage); every control writes through
 * TimerAppModel's setters. Closing it any way (Skip, Escape, Done, Start) stores
 * `WizardModel.version`.
 *
 * The guide: top bar (step label, neutral dots when wide, Skip), the page (title, her
 * WHOLE figure with the bubble beside her head, the body), the nav bar (Back, Next /
 * Done). "Side" (room for a 460 pt column beside her: iPad, Mac, phone landscape) puts
 * the body under the bubble to her right; "stack" (phone portrait) puts it below her
 * feet. The page scrolls as one, her figure with it. Without her (no assets, hidden from
 * the header) it is the same page with the bubble alone.
 *
 * Her line types at 25 ms a character (shown whole with Reduce Motion or without her);
 * a press anywhere shows the rest. Her stage is the guided MascotStageModel, owned
 * above the layout so a rotation that moves her keeps her director and its cue; it is released when the wizard closes.
 */

/// A still picture replaces the live canvas in snapshots.
private struct MascotStillKey: EnvironmentKey {
    static let defaultValue: AnyView? = nil
}

extension EnvironmentValues {
    var mascotStill: AnyView? {
        get { self[MascotStillKey.self] }
        set { self[MascotStillKey.self] = newValue }
    }
}

/// A nav button. `quiet`: Next drawn secondary (the page holds its own main action).
struct GuideAction {
    let label: String
    var quiet = false
    let action: () -> Void
}

/// The page's line typing out (MascotTalk, 25 ms a character): its start on her clock
/// (`MascotStageModel.now()`, ms), nil once a press showed it whole.
@MainActor
final class GuideTyping: ObservableObject {
    @Published private(set) var at: Double?
    /// The original speech, independent of display width and inserted breaks.
    @Published private(set) var text = ""
    /// The line waits for her first picture, so they appear together (nothing of it shows yet).
    @Published private(set) var waiting = true
    /// The first line waits this long for her at most.
    static var waitMs = 2_500
    private var finishOnArrival = false
    private var patience: Task<Void, Never>?
    private var opened = false
    /// Her mouth follows the typing (the figure's director, while she is up).
    var onTalk: ((_ len: Int, _ at: Double?) -> Void)?

    var length: Int { MascotTalk.length(Phrases.plain(text)) }

    /// Her clock (the director's: `MascotStageModel.now()`), ms.
    nonisolated static func now() -> Double { CACurrentMediaTime() * 1000 }

    func start(_ line: String) {
        text = line
        at = GuideTyping.now()
        endWait()
        talk()
    }

    /// The guide opens before she can be drawn: its line starts with her first picture
    /// (`arrived`), or without her once `waitMs` have passed, one wait for the whole opening.
    func startWithHer(_ line: String) {
        guard !opened else { return follow(line) }
        opened = true
        text = line
        at = nil
        waiting = true
        patience = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.waitMs) * 1_000_000)
            guard !Task.isCancelled else { return }
            self?.arrived()
        }
    }

    /// Another step or language: its line takes the waiting one's place, or starts.
    func follow(_ line: String) {
        if waiting {
            finishOnArrival = false
            text = line
        } else {
            start(line)
        }
    }

    /// Her first picture is up.
    func arrived() {
        guard waiting else { return }
        if finishOnArrival {
            endWait()
            talk()
        } else {
            start(text)
        }
    }

    private func endWait() {
        patience?.cancel()
        patience = nil
        if waiting { waiting = false }
    }

    /// A press: the rest shows now.
    func skip() {
        // A tap may finish the pending line, but cannot bring its bubble
        // up before the first picture.
        if waiting {
            finishOnArrival = true
            return
        }
        guard typing(GuideTyping.now()) else { return }
        at = nil
        talk()
    }

    func typing(_ now: Double) -> Bool {
        guard let at else { return false }
        return now - at < Double(MascotTalk.endMs(length))
    }

    /// Characters of `line` on show (none before the typing follows it, or while it waits for her).
    func shown(_ line: String, now: Double) -> Int {
        guard text == line, !waiting else { return 0 }
        let len = length
        return at.map { MascotTalk.revealCount(MascotTalk.wholeMs(now - $0), len) } ?? len
    }

    func talk() { onTalk?(length, at) }
}

/// Her guided stage while the wizard is open (created on demand, released on close).
@MainActor
final class WizardGuide: ObservableObject {
    @Published private(set) var stage: MascotStageModel?

    func ensure(_ setup: TimerAppModel, typing: GuideTyping) {
        guard stage == nil, let manifest = MascotAssets.manifest,
              let folder = MascotAssets.folder else { return }
        stage = MascotStageModel(manifest: manifest, folder: folder, setup: setup, guided: true)
        stage?.onGuidePictureResolved = { [weak typing] in typing?.arrived() }
    }

    func dispose() {
        stage?.dispose()
        stage = nil
    }
}

/// The wizard: her stage, the typing and the guide around ContentView's pages.
struct WizardScreen<Page: View>: View {
    @ObservedObject var model: TimerAppModel
    let session: WizardSession
    let host: WizardHost
    /// A running timer removes Start from the done page. It leaves her guide stage live.
    let overlayActive: Bool
    /// Her figure moves only while the screen is the focused, visible one.
    let paused: Bool
    /// A hosted window needs an explicit request to load live assets.
    #if DEBUG
    var mascotAvailable = MascotAssets.bundled || WizardProbe.onBody != nil
    #else
    var mascotAvailable = MascotAssets.bundled
    #endif
    @ViewBuilder let page: (_ step: WizardStep, _ wide: Bool) -> Page
    @StateObject private var guide = WizardGuide()
    @StateObject private var typing = GuideTyping()
    @ObservedObject private var settings = MascotSettings.shared
    @EnvironmentObject private var localization: LocalizationManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.mascotStill) private var still
    @Environment(\.setupFrozen) private var frozen

    @State private var visibility = GuideVisibility()

    /// Her figure guides: a still picture in snapshots, else her live figure (never in a frozen render).
    private var figureOn: Bool {
        still != nil || (frozen == nil && mascotAvailable && settings.shown)
    }

    var body: some View {
        #if DEBUG
        let _ = WizardProbe.onBody?(.wizard)
        let _ = WizardProbe.onTyping?(typing)
        #endif
        let flow = session.state.flow
        let steps = WizardModel.steps(flow)
        let index = min(max(session.state.index, 0), steps.count - 1)
        let step = steps[index]
        let last = index == steps.count - 1
        let lineKey = WizardModel.lineKey(step, host: host, flow: flow)
        let tag = localization.locale.rawValue
        let whole = localization.t(step == .welcome && !figureOn ? "wizard_welcome_line_plain" : lineKey)
        let line = overlayActive && step == .done && flow == .new ? WizardModel.lineWithoutStart(whole) : whole
        let typed = figureOn && !reduceMotion && !voiceOver && still == nil
        Guide(
            page: step.rawValue,
            stepIndex: index,
            stepCount: steps.count,
            stepLabel: String(format: localization.t("wizard_step_of"), index + 1, steps.count),
            title: Phrases.phrased(localization.t(Self.titleKey(step)), tag: tag),
            line: line,
            speaker: localization.t("wizard_guide_name"),
            hasFigure: figureOn,
            figure: { h in figure(h, step: step, lineKey: lineKey) },
            typing: typed ? typing : nil,
            back: index > 0 ? GuideAction(label: localization.t("wizard_back")) { model.moveWizard(.back) } : nil,
            next: GuideAction(
                label: localization.t(last ? "wizard_finish" : "wizard_next"),
                // The done page's own Start is the main action; Done only closes.
                quiet: step == .done && !overlayActive
            ) { model.moveWizard(.next) },
            skip: last ? nil : GuideAction(label: localization.t("wizard_skip")) { model.closeWizard() },
            onFigureVisible: { [visibility] in visibility.update($0) },
            onScroll: { [weak guide] in guide?.stage?.director?.scrolled() },
            content: { wide in page(step, wide) }
        )
        .onAppear {
            if figureOn, still == nil { guide.ensure(model, typing: typing) }
            typing.onTalk = { [weak g = guide] len, at in g?.stage?.director?.guideTalk(len: len, at: at) }
            if typed, guide.stage != nil { typing.startWithHer(line) } else { typing.start(line) }
        }
        .modifier(MascotOnChange(value: "\(session.run):\(step.rawValue):\(line)") { _ in
            typing.follow(line)
        })
        .modifier(MascotOnChange(value: figureOn) { on in
            if on, still == nil { guide.ensure(model, typing: typing) } else { guide.dispose() }
        })
        .modifier(MascotOnChange(value: typed) { active in
            if !active { typing.arrived() }
        })
        #if os(macOS)
        .modifier(MascotOnChange(value: step) { _ in SetupColorPanel.close() })
        .onDisappear { SetupColorPanel.close() }
        #endif
        .onDisappear { guide.dispose() }
    }

    @ViewBuilder
    private func figure(_ height: CGFloat, step: WizardStep, lineKey: String) -> some View {
        if let still {
            let box = CGRect(x: 0, y: 0, width: height * GuideLayout.figureAR, height: height)
            let canvas = MascotLayout.canvas(box)
            still
                .frame(width: canvas.width, height: canvas.height)
                .offset(x: canvas.minX, y: canvas.minY)
        } else if let stage = guide.stage {
            GuideFigureView(
                stage: stage, height: height, run: session.run, step: step.rawValue, lineKey: lineKey,
                visibility: visibility, suspended: paused,
                reducedMotion: reduceMotion, voice: settings.voice, locale: localization.locale.rawValue,
                onReady: { typing.talk() }
            )
        } else {
            Color.clear
        }
    }

    static func titleKey(_ step: WizardStep) -> String {
        switch step {
        case .welcome: return "wizard_welcome_title"
        case .whatsnew: return "wizard_new_title"
        case .battle: return "wizard_battle_title"
        case .sync: return "wizard_sync_title"
        case .surface: return "wizard_surface_title"
        case .look: return "wizard_look_title"
        case .offsets: return "wizard_offsets_title"
        case .rhythm: return "rhythm_title"
        case .done: return "wizard_done_title"
        }
    }
}

// MARK: - The guide page

struct Guide<Figure: View, Body: View>: View {
    let page: String
    let stepIndex: Int
    let stepCount: Int
    let stepLabel: String
    let title: String
    let line: String
    let speaker: String
    let hasFigure: Bool
    @ViewBuilder let figure: (_ height: CGFloat) -> Figure
    let typing: GuideTyping?
    let back: GuideAction?
    let next: GuideAction
    let skip: GuideAction?
    var onFigureVisible: ((Bool) -> Void)? = nil
    var onScroll: (() -> Void)? = nil
    @ViewBuilder let content: (_ wide: Bool) -> Body
    @Environment(\.setupPalette) private var palette
    @AccessibilityFocusState private var titleFocused: Bool
    @StateObject private var editing = SetupEditing()
    @State private var containerSize: CGSize = .zero

    private static var column: CGFloat { 600 }

    /// Compact vertical spacing for Step 8 on shorter side-by-side desktop
    /// windows (e.g. 900 x 592 pt) so Start Overlay stays comfortably visible
    /// above the fixed Done footer without changing taller layouts.
    static func usesCompactDoneLayout(page: String, side: Bool, height: Double) -> Bool {
        page == WizardStep.done.rawValue && side && height < 680
    }

    /// Hide the bottom Back / Next bar only on iOS while the software keyboard
    /// is up; on macOS keep navigation visible while editing text fields.
    static func showsNavBar(editing: Bool) -> Bool {
        #if os(iOS)
        return !editing
        #else
        return true
        #endif
    }

    var body: some View {
        GeometryReader { geo in
            #if DEBUG
            let _ = WizardProbe.onBody?(.guide)
            #endif
            let w = Double(geo.size.width)
            let h = Double(containerSize.width == geo.size.width ? containerSize.height : geo.size.height)
            let layout = GuideLayout.of(width: w, height: h)
            #if DEBUG
            let _ = WizardProbe.onLayout?(layout, editing.active)
            #endif
            let wide = w >= 600
            let pad = CGFloat(GuideLayout.pad(w))
            let figH = CGFloat(layout.figH)
            let figW = CGFloat(layout.figW)
            let gap = CGFloat(GuideLayout.sideGap)
            let side = hasFigure && layout.side
            let compactDone = Self.usesCompactDoneLayout(page: page, side: side, height: h)
            let pageMax = side ? figW + gap + Self.column : Self.column
            VStack(spacing: 0) {
                topBar(wide: wide)
                    .frame(maxWidth: pageMax)
                    .padding(.horizontal, pad)
                    .padding(.top, compactDone ? 6 : 14)
                    .padding(.bottom, compactDone ? 2 : 10)
                ScrollViewReader { proxy in
                    PreviewScrollView(page: page, onFigureVisible: onFigureVisible, onScroll: onScroll) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(title)
                                .uiText(22, bold: true, relativeTo: .title2)
                                .foregroundStyle(palette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, compactDone ? 0 : 4)
                                .padding(.bottom, compactDone ? 6 : 14)
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityFocused($titleFocused)
                            pageBody(side: side, wide: wide, compactDone: compactDone, figW: figW, figH: figH,
                                     gap: gap, pageWidth: min(pageMax, geo.size.width - 2 * pad))
                        }
                        .frame(maxWidth: pageMax, alignment: .leading)
                        .padding(.horizontal, pad)
                        .padding(.top, compactDone ? 0 : 4)
                        .padding(.bottom, compactDone ? 16 : 28)
                        .frame(maxWidth: .infinity)
                        .id("guide-top")
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .modifier(MascotOnChange(value: page) { _ in
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { proxy.scrollTo("guide-top", anchor: .top) }
                        titleFocused = true
                    })
                }
                if Self.showsNavBar(editing: editing.active) {
                    navBar(wide: wide, compactDone: compactDone, pad: pad, pageMax: pageMax)
                }
            }
        }
        .background {
            // Only the measuring layer ignores the keyboard. The page scrolls
            // in the actual viewport without resizing the figure or rewrapping.
            Color.clear
                .onGeometryChange(for: CGSize.self) { $0.size } action: { containerSize = $0 }
                .ignoresSafeArea(.keyboard)
                .allowsHitTesting(false)
        }
        .environment(\.setupEditing, editing)
        // A press anywhere shows the rest of her line (never consumed).
        .simultaneousGesture(TapGesture().onEnded { typing?.skip() })
        .accessibilityIdentifier("wizard")
    }

    @ViewBuilder
    private func pageBody(side: Bool, wide: Bool, compactDone: Bool, figW: CGFloat, figH: CGFloat, gap: CGFloat, pageWidth: CGFloat) -> some View {
        let figureWidth = hasFigure ? figW + (wide ? gap : 12) : 0
        let bubble = GuideBubble(
            width: pageWidth - figureWidth, line: line, speaker: hasFigure ? speaker : nil, typing: typing,
            compact: !wide && hasFigure
        )
        let stack = VStack(alignment: .leading, spacing: compactDone ? 8 : 12) { content(wide) }
            .frame(maxWidth: .infinity, alignment: .leading)
        let pageContent = Group {
            if page == WizardStep.done.rawValue {
                AdaptiveGlassGroup(spacing: 6, isDark: palette.isDark) { stack }
            } else {
                stack
            }
        }
        if hasFigure {
            // One tree for both arrangements: her figure keeps its identity (and her
            // Metal view its host) when a rotation moves the page around her.
            ZStack(alignment: .topLeading) {
                figure(figH)
                    .frame(width: figW, height: figH, alignment: .topLeading)
                    .wizardFigureBounds()
                    .zIndex(1)
                VStack(alignment: .leading, spacing: 0) {
                    bubble
                        .padding(.top, figH * 0.02)
                        .frame(minHeight: side ? 0 : figH, alignment: .top)
                        .padding(.leading, side ? 0 : figureWidth)
                        .zIndex(2)
                    pageContent.padding(.top, side ? (compactDone ? 10 : 18) : 16)
                }
                .frame(maxWidth: side ? Self.column : .infinity, alignment: .leading)
                .padding(.leading, side ? figureWidth : 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                bubble.zIndex(1)
                pageContent.padding(.top, 18)
            }
        }
    }

    /// The count and Skip are always whole: at the text size where they fit, else as large as a
    /// bar's text goes, else on two rows.
    private func topBar(wide: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            topRow(wide: wide)
            topRow(wide: wide).dynamicTypeSize(...DynamicTypeSize.accessibility1)
            VStack(spacing: 6) {
                stepCounter.frame(maxWidth: .infinity, alignment: .leading)
                skipPill.frame(maxWidth: .infinity, alignment: .trailing)
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .modifier(ClearsWindowControls())
    }

    private var stepCounter: some View {
        Text(stepLabel)
            .uiText(SetupType.label, bold: true, relativeTo: .subheadline)
            .foregroundStyle(palette.ink3)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private func topRow(wide: Bool) -> some View {
        HStack(spacing: 12) {
            stepCounter
            if wide { StepDots(index: stepIndex, count: stepCount).accessibilityHidden(true) }
            Spacer(minLength: 8)
            skipPill
        }
    }

    private var skipPill: some View {
        Group {
            // The Skip pill's height even on the last page (no Skip), so nothing jumps.
            ZStack {
                Color.clear.frame(width: 1, height: 44)
                if let skip {
                    Button(action: skip.action) {
                        Text(skip.label)
                            .uiText(SetupType.control, bold: true, relativeTo: .footnote)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .padding(.horizontal, 16)
                            .frame(minHeight: SetupSize.control)
                            .contentShape(Capsule())
                            .modifier(GuideSkipSurface())
                    }
                    .setupButton(.glass, in: Capsule(style: .circular))
                    .modifier(GuideCancelShortcut(editing: editing.active))
                    .accessibilityIdentifier("wizard_skip")
                }
            }
        }
    }

    private func navBar(wide: Bool, compactDone: Bool, pad: CGFloat, pageMax: CGFloat) -> some View {
        // Phones: the two share the width; wider: Back left, Next right.
        AdaptiveGlassGroup(spacing: 6, isDark: palette.isDark) {
            HStack(spacing: 12) {
                if let back {
                    SecondaryPillButton(labels: [back.label], action: back.action)
                        .frame(width: wide ? 160 : nil)
                        .accessibilityIdentifier("wizard_back")
                } else if !wide {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
                if wide { Spacer(minLength: 0) }
                Group {
                    if next.quiet {
                        SecondaryPillButton(labels: [next.label], action: next.action)
                    } else {
                        PrimaryPillButton(title: next.label, action: next.action)
                    }
                }
                .frame(width: wide ? 160 : nil)
                .accessibilityIdentifier("wizard_next")
            }
        }
        .navigationButtons(hasBack: back != nil)
        .frame(maxWidth: pageMax)
        .padding(.horizontal, pad)
        .padding(.vertical, compactDone ? 8 : 12)
        .frame(maxWidth: .infinity)
        .background(palette.surf.opacity(0.72).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(palette.line).frame(height: 1).accessibilityHidden(true) }
    }
}

/// Neutral step dots: done ones a shade darker, the current one a wider pill (no Signal Blue).
private struct StepDots: View {
    let index: Int
    let count: Int
    @Environment(\.setupPalette) private var palette

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == index ? palette.ink2 : i < index ? palette.ink4 : palette.line2)
                    .frame(width: i == index ? 18 : 6, height: 6)
            }
        }
    }
}

/// Skip floats over the page like the header's controls: glass, or the card
/// surface in a snapshot.
private struct GuideSkipSurface: ViewModifier {
    @Environment(\.setupPalette) private var palette
    @Environment(\.setupFrozen) private var frozen

    func body(content: Content) -> some View {
        if frozen != nil {
            content.background(SetupCardBackground(cornerRadius: SetupSize.control / 2))
        } else {
            content.adaptiveGlassCapsule(isDark: palette.isDark)
        }
    }
}

/// While a field is edited Escape belongs to the field; the next one may skip.
private struct GuideCancelShortcut: ViewModifier {
    let editing: Bool
    func body(content: Content) -> some View {
        if editing { content } else { content.keyboardShortcut(.cancelAction) }
    }
}

/// Both use the same transition on the first committed Metal picture.
private struct GuideArrival: ViewModifier {
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.opacity(visible ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: visible)
    }
}

private struct BubbleArrival: ViewModifier {
    @ObservedObject var typing: GuideTyping
    func body(content: Content) -> some View {
        content.modifier(GuideArrival(visible: !typing.waiting))
    }
}

/// Her bubble: the ink bubble, bigger and in the flow, a plain box without a tail. Beside her
/// figure: a head row with her name, the words below.
struct GuideBubble: View {
    let width: CGFloat
    let line: String
    let speaker: String?
    let typing: GuideTyping?
    let compact: Bool
    @Environment(\.setupPalette) private var palette
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.uiLocale) private var locale

    var body: some View {
        if let typing {
            box.modifier(BubbleArrival(typing: typing))
        } else {
            box
        }
    }

    private var box: some View {
        let padding: CGFloat = compact ? 12 : 18
        let plans = GuideLines.plans(line, locale: locale, width: width - 2 * padding, type: type)
        return VStack(alignment: .leading, spacing: 2) {
            if let speaker {
                Text(speaker)
                    .uiText(11, bold: true, relativeTo: .caption)
                    .tracking(0.9)
                    .foregroundStyle(palette.surf.opacity(0.72))
                    .frame(minHeight: 28)
                    .padding(.bottom, 2)
            }
            // The guide always fills its column. Only the floating corner slip hugs its words.
            if let typing {
                GuideTypedLine(text: line, plans: plans, typing: typing)
            } else {
                GuideLineText(text: line, plans: plans, count: nil)
            }
        }
        .frame(width: max(0, width - 2 * padding), alignment: .leading)
        .padding(.horizontal, padding)
        .padding(.top, 13)
        .padding(.bottom, 14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(palette.ink)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("wizard_bubble")
    }
}

/// The line as it types out: only this leaf updates while it types (one wake per character).
private struct GuideTypedLine: View {
    let text: String
    let plans: [String]
    @ObservedObject var typing: GuideTyping
    @State private var now = GuideTyping.now()

    var body: some View {
        let len = MascotTalk.length(Phrases.plain(text))
        GuideLineText(text: text, plans: plans, count: typing.shown(text, now: now))
            .task(id: typing.at) {
                guard let at = typing.at else { return }
                while !Task.isCancelled {
                    now = GuideTyping.now()
                    if MascotTalk.revealCount(MascotTalk.wholeMs(now - at), len) >= len { break }
                    try? await Task.sleep(nanoseconds: UInt64(MascotTalk.revealMs) * 1_000_000)
                }
            }
    }
}

/// Her words: the whole line laid out (and read whole by VoiceOver) from the start, the part not yet shown transparent.
struct GuideLineText: View {
    let text: String
    let plans: [String]
    /// Characters shown (nil: all).
    let count: Int?
    @Environment(\.setupPalette) private var palette

    var body: some View {
        // The first plan whose drawn lines fit. Planned lines never break again: a second break
        // strands a few glyphs before a planned one. With no plan that fits the words wrap by themselves.
        ViewThatFits(in: .horizontal) {
            ForEach(plans.indices, id: \.self) { words(plans[$0]).fixedSize() }
            words(text).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(text)
    }

    private func words(_ s: String) -> some View {
        Text(count.map { Self.typed(s, $0) } ?? AttributedString(s))
            .uiText(GuideLines.size, relativeTo: .body)
            .lineSpacing(6)
            .foregroundStyle(palette.surf)
    }

    static func typed(_ text: String, _ count: Int) -> AttributedString {
        var a = AttributedString(text)
        let cut = Phrases.cut(text, count)
        let u = text.utf16
        if cut < u.count, let i = String.Index(u.index(u.startIndex, offsetBy: cut), within: text),
           let lo = AttributedString.Index(i, within: a) {
            a[lo...].foregroundColor = .clear
        }
        return a
    }
}

// MARK: - Her figure

/// Only the figure observes viewport crossings. Keep the page and its editors out of the scroll loop.
@MainActor
final class GuideVisibility: ObservableObject {
    @Published private(set) var visible = true
    private var requested = true

    func update(_ value: Bool) {
        // scrollTo can deliver the native offset inside a SwiftUI update.
        // Coalesce crossings and publish after that transaction has ended.
        requested = value
        DispatchQueue.main.async { [weak self] in
            guard let self, visible != requested else { return }
            visible = requested
        }
    }
}

/// Her whole figure in a box `height` tall (width = height x her aspect), the canvas
/// reaching past it for her hands; a picture beside the guide (no tap targets, one label).
/// Each page's step is staged once per run, when she is first up and not paused (a cue
/// never starts while the screen is not looked at).
struct GuideFigureView: View {
    @ObservedObject var stage: MascotStageModel
    let height: CGFloat
    let run: Int
    let step: String
    let lineKey: String
    @ObservedObject var visibility: GuideVisibility
    let suspended: Bool
    private var paused: Bool { suspended || !visibility.visible }
    let reducedMotion: Bool
    let voice: Bool
    let locale: String
    /// Her first picture is up (the first line starts, and the typing hands her its talk).
    let onReady: () -> Void
    @ObservedObject private var localization = LocalizationManager.shared

    private struct StepKey: Equatable {
        let run: Int
        let step: String
        let lineKey: String
        let ready: Bool
        let paused: Bool
    }

    var body: some View {
        let m = stage.manifest
        let w = m.viewH > 0 ? height * CGFloat(m.viewW / m.viewH) : 0
        let box = CGRect(x: 0, y: 0, width: w, height: height)
        let canvas = MascotLayout.canvas(box)
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: w, height: height)
            if let metal = stage.metal {
                MascotFigureHost(view: metal)
                    .frame(width: canvas.width, height: canvas.height)
                    .offset(x: canvas.minX, y: canvas.minY)
                    .modifier(GuideArrival(visible: stage.ready))
            }
        }
        .frame(width: w, height: height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(localization.t("mascot_aria"))
        .accessibilityIdentifier("wizard_figure")
        .onAppear {
            stage.start(box: box, paused: paused, reducedMotion: reducedMotion, voice: voice, locale: locale)
        }
        .task(id: StepKey(run: run, step: step, lineKey: lineKey, ready: stage.ready, paused: paused)) {
            // Her first motion and its cue start with the picture, never before it.
            guard stage.ready, let d = stage.director else { return }
            onReady()
            guard !paused else { return }
            d.step(step, lineKey: lineKey, run: run)
        }
        .modifier(MascotOnChange(value: paused) { stage.setPaused($0) })
        .modifier(MascotOnChange(value: reducedMotion) { stage.setReducedMotion($0) })
        .modifier(MascotOnChange(value: voice) { stage.setVoice($0) })
        .modifier(MascotOnChange(value: locale) { stage.setLocale($0) })
        .modifier(MascotOnChange(value: box) { stage.update(box: $0) })
    }
}

#if DEBUG
/// A listener enables the live guided stage in the host window.
@MainActor
enum WizardProbe {
    enum ViewBody { case wizard, guide, rhythm }
    static var onBody: ((ViewBody) -> Void)?
    static var onLayout: ((GuideLayout, Bool) -> Void)?
    static var onTyping: ((GuideTyping) -> Void)?
}
#endif
