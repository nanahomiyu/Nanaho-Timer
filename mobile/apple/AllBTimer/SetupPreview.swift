import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Fixed state lets the setup screen render without a live clock. Every live
/// leaf shares one instant, and the chip and status line share one sync state.
/// Nil in the app.
struct SetupFrozenState: Equatable {
    var nowUtcMs: Int64
    var status: SyncStatus
    var isResyncing = false
}

private struct SetupFrozenKey: EnvironmentKey {
    static let defaultValue: SetupFrozenState? = nil
}

extension EnvironmentValues {
    var setupFrozen: SetupFrozenState? {
        get { self[SetupFrozenKey.self] }
        set { self[SetupFrozenKey.self] = newValue }
    }
}

/// Which live surface the preview (and the look editor) shows.
enum PreviewSurface: String, CaseIterable, Identifiable {
    /// iOS floating PiP card.
    case pip
    /// iOS fullscreen timer.
    case fullscreen
    /// macOS floating overlay.
    case overlay

    var id: String { rawValue }

    var lookSurface: Customization.Surface {
        switch self {
        case .pip: return .pip
        case .fullscreen: return .fullscreen
        case .overlay: return .overlay
        }
    }

    var hostLook: Customization.HostLook {
        switch self {
        case .pip: return Customization.pipHostLook
        case .fullscreen: return Customization.fullscreenHostLook
        case .overlay: return Customization.macOverlayHostLook
        }
    }
}

/// Everything the preview draws besides the clock.
struct PreviewInputs: Equatable {
    var surface: PreviewSurface
    var look: LiveLook
    var offsetsMs: [Int64]
    var showMs: Bool
    var layout: PiPOffsetLayout
    var tags: Int
    var pipSize: CGSize
    var pipOffsetScale: CGFloat
    var overlayScalePercent: Int
    /// The rhythm aids (nil: none on): the preview draws them.
    var rhythm: [Int32]? = nil
    /// Live PiP window size reported by the system (iOS only, for matching corner radius).
    var pipWindow: CGSize? = nil
}

/// A repeating PREP lead-in and battle, anchored on appearance or an aid edit.
enum PreviewDemo {
    // This demo never exceeds two minute digits. Fit once against the longest
    // readout, even while drawing just MM:SS, so a toggle cannot magnify it.
    static let referenceText = "00:00:00"
    static let prepLeadMs: Int64 = 150_000
    static let fullLoopMs: Int64 = prepLeadMs + 900_000

    static func start(anchorMs: Int64, nowMs: Int64) -> Int64 {
        let elapsed = max(0, nowMs - anchorMs)
        return anchorMs + (elapsed - elapsed % fullLoopMs) + prepLeadMs
    }

    /// Time left on the demo's readout at `nowMs` (PREP, then BATTLE).
    static func remaining(nowMs: Int64, startMs: Int64) -> Int64 {
        nowMs < startMs ? startMs - nowMs : max(0, startMs + 900_000 - nowMs)
    }

    /// The instant a resting preview shows its aids at: the middle of the user's window in the
    /// second the digits show. Every aid is seen there; the Window Accent is lit for only about a
    /// tenth of a second.
    static func still(nowMs: Int64, startMs: Int64, rhythm: [Int32]) -> Int64 {
        let left = remaining(nowMs: nowMs, startMs: startMs), shown = (left + 5) / 1000
        let centre = Int64(Customization.windowGeometry(
            startCs: rhythm[Customization.RhythmSlot.windowStartCs], endCs: rhythm[Customization.RhythmSlot.windowEndCs]
        ).centreMs)
        // In (0, 1000]: a window over the second's edge keeps the contact inside the battle.
        return nowMs + left - shown * 1000 - ((centre + 999) % 1000 + 1000) % 1000 - 1
    }
}

/// A CSS-stand-in "bright game scene" (the desktop stage), so colour and
/// transparency can be judged against something busy.
struct PreviewSceneBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(gradient: SetupScene.base, startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [SetupScene.fadeBottom.opacity(0), SetupScene.fadeBottom], startPoint: .center, endPoint: .bottom)
        }
        .accessibilityHidden(true)
    }
}

/// The setup screen's live preview: the REAL surface (the iOS PiP card laid
/// out by ``PiPCardLayout``, the fullscreen ``FullscreenTimerFace``, or the
/// macOS ``MacOverlayCard``) with the user's look, offsets and size, running a
/// demo PREP countdown (02:30 down to 00:00, then again) on the live clock at
/// the setup rate. The outer shell stays static (never observes ``LiveClock``);
/// only the inner ``SetupPreviewLiveSurface`` ticks on clock frames, so the
/// gradient backdrop, borders, captions and ``PreviewSlot`` do zero work per tick.
/// Sizes come from ``PreviewSizePlan``: the face is laid out once at a fixed
/// scale and the size slider moves one transform and one rectangle.
struct SetupPreviewStage: View {
    let inputs: PreviewInputs
    let caption: String
    let meter: String
    let accessibilityLabel: String
    /// The aids move (the setup screen's live text runs at its full rate); else they rest, drawn
    /// again with the digits.
    var aidsLive = true
    /// The size slider is held.
    var resizing = false
    /// Inside an editor sheet: a fixed height without `PreviewSlot`'s scroll curtain.
    var inSheet = false
    @State private var motion = PreviewSizeMotion()
    @Environment(\.previewPosition) private var position
    @Environment(\.setupPalette) private var palette
    @Environment(\.setupFrozen) private var frozen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let size = faceSize
        let fixed = position.stripHeight
        let page: (CGFloat) -> CGFloat = { pageHeight(width: $0, face: size.reference) }
        let stage = StageHeight(height: { fixed ?? page($0) }) {
            GeometryReader { geo in
                if inputs.surface == .fullscreen {
                    fullscreen(compact: fixed != nil)
                } else {
                    #if os(macOS)
                    closeUp(PreviewSizePlan(
                        stage: geo.size, face: size.reference, screen: PreviewScreen.size(frozen: frozen != nil)
                    ), shown: size.shown)
                    #else
                    closeUp(PreviewSizePlan(stage: geo.size, face: size.reference), shown: nil)
                    #endif
                }
            }
        }
        .background(PreviewSceneBackground())
        .clipShape(RoundedRectangle(cornerRadius: SetupRadius.tile, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: SetupRadius.tile, style: .continuous).strokeBorder(palette.line, lineWidth: 1))
        // A picture of the timer: in its place it never takes a touch from the scroll or
        // the controls. Pinned, the strip covers live rows, so it keeps them from a tap.
        .allowsHitTesting(fixed != nil)
        return Group {
            if inSheet {
                stage
            } else {
                stage.modifier(PreviewSlot(height: page))
            }
        }
    }

    /// The card's size at 100 %: the longest readout, which sets the close-up,
    /// and what the map shows of it.
    private var faceSize: (reference: CGSize, shown: CGSize?) {
        #if os(macOS)
        let k = MacCardSize.reference
        func measure(_ text: String) -> CGSize {
            let size = MacCardSize.of(MacOverlayCardPreview.card(text, inputs: inputs, cue: demoCue))
            return CGSize(width: size.width / k, height: size.height / k)
        }
        let reference = measure(PreviewDemo.referenceText)
        return (reference, inputs.showMs ? reference : measure("00:00"))
        #else
        return (inputs.surface == .pip ? inputs.pipFit(reduceMotion: reduceMotion).size : ScaledFullscreen.design, nil)
        #endif
    }

    #if os(macOS)
    /// The aids' room alone: no clock, never drawn.
    private var demoCue: CueSurfaceInput? {
        inputs.rhythm.map {
            CueSurfaceInput(config: $0, timeline: SetupPreviewLiveSurface.demoTimeline, live: false, placement: .adjacent, seeThrough: false, groundRgb: 0)
        }
    }
    #endif

    /// The PiP card and the phone have no size of their own to show here, so
    /// their page keeps the tallest stage whatever the card's shape.
    private func pageHeight(width: CGFloat, face: CGSize) -> CGFloat {
        inputs.surface == .overlay ? PreviewSizePlan.pageHeight(width: width, face: face) : PreviewSizePlan.maxHeight
    }

    private var live: some View {
        // The size is this view's transform: the ticking face never hears of it.
        var still = inputs
        still.overlayScalePercent = 100
        #if os(macOS)
        let accentDigits = (still.rhythm?[Customization.RhythmSlot.accentStyle] ?? 0) == 2
        return Group {
            if frozen == nil && !accentDigits {
                MacSetupPreviewLiveSurface(inputs: still, accessibilityLabel: accessibilityLabel, aidsLive: aidsLive)
            } else {
                SetupPreviewLiveSurface(inputs: still, accessibilityLabel: accessibilityLabel, aidsLive: aidsLive)
            }
        }
        #else
        return SetupPreviewLiveSurface(inputs: still, accessibilityLabel: accessibilityLabel, aidsLive: aidsLive)
        #endif
    }

    private func closeUp(_ plan: PreviewSizePlan, shown: CGSize?) -> some View {
        let overlay = inputs.surface == .overlay
        let percent = overlay ? inputs.overlayScalePercent : 100
        let jump = motion.follow(percent: percent, resizing: resizing, still: reduceMotion || frozen != nil)
        #if os(macOS)
        let reference = MacCardSize.reference
        #else
        let reference: CGFloat = 1
        #endif
        return ZStack {
            LinearGradient(
                stops: [.init(color: Color(rgba: 0x0A18_2600), location: 0.35), .init(color: Color(rgba: 0x0A18_26D9), location: 1)],
                startPoint: .top, endPoint: .bottom
            )
            // The face changes at once, so its place and size do too: sliding there it lay over the map.
            Group {
                PreviewCloseUp(
                    percent: percent, jump: jump, plan: plan, reference: reference, shown: shown, sized: overlay, face: live
                )
                PreviewCaption(plan: plan, caption: caption, meter: meter, hasMap: shown != nil)
            }
            .unanimated()
        }
    }

    /// The phone on the scene with its caption under it. Pinned, the same
    /// picture, smaller.
    private func fullscreen(compact: Bool) -> some View {
        VStack(spacing: 0) {
            live
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
                .padding(.top, compact ? 8 : 14)
            HStack {
                Text(caption)
                Spacer(minLength: 8)
                Text(meter).monospacedDigit()
            }
            .uiText(11, bold: true)
            .previewCaption()
            .padding(.horizontal, 12)
            .frame(height: compact ? 24 : 30)
        }
    }
}

private extension View {
    /// The stage is a picture of the timer: its words may grow a little with
    /// the text size (1.12x at most), never over the digits.
    func previewCaption() -> some View {
        dynamicTypeSize(...DynamicTypeSize.xLarge)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(Color.white)
            .shadow(color: Color.black.opacity(0.45), radius: 2, y: 1)
            .accessibilityHidden(true)
    }
}

/// The size and rate: over the preview's name on the page, under the map in
/// the strip.
private struct PreviewCaption: View {
    let plan: PreviewSizePlan
    let caption: String
    let meter: String
    let hasMap: Bool

    var body: some View {
        if !plan.strip {
            let width = max(1, (hasMap ? plan.map.minX - 8 : plan.stage.width - 12) - 12)
            line(meter, 14, width: width, alignment: .leading).position(x: 12 + width / 2, y: plan.stage.height - 33)
            line(caption, 11, width: width, alignment: .leading).position(x: 12 + width / 2, y: plan.stage.height - 17)
        } else if hasMap {
            line(meter, 11, width: plan.map.width, alignment: .center).position(x: plan.map.midX, y: plan.map.maxY + 11)
        }
    }

    private func line(_ text: String, _ size: CGFloat, width: CGFloat, alignment: Alignment) -> some View {
        Text(text).monospacedDigit().uiText(size, bold: true).previewCaption().frame(width: width, height: 14, alignment: alignment)
    }
}

#if os(macOS)
/// Direct AppKit live-clock surface for the macOS setup preview: lays out
/// ``MacOverlayCard`` once (never observing ``LiveClock`` in SwiftUI) and
/// updates the digits and offset readouts in AppKit at 10 Hz via Combine,
/// keeping the setup window's SwiftUI view graph completely quiet during scroll.
private struct MacSetupPreviewLiveSurface: View {
    let inputs: PreviewInputs
    let accessibilityLabel: String
    let aidsLive: Bool
    @Environment(\.previewPosition) private var position
    @State private var anchorMs: Int64 = SharedRemoteClock.shared.live.nowUtcMs

    var body: some View {
        let start = PreviewDemo.start(anchorMs: anchorMs, nowMs: SharedRemoteClock.shared.live.nowUtcMs)
        let refText = inputs.showMs ? PreviewDemo.referenceText : "00:00"
        var refOffsets = OffsetReadoutTexts()
        for _ in inputs.offsetsMs.prefix(OffsetReadoutTexts.capacity) {
            refOffsets.append("00")
        }
        let seen = position != .hidden
        let running = aidsLive && seen
        let cue: CueSurfaceInput? = inputs.rhythm.map { rhythm in
            CueSurfaceInput(
                config: rhythm, timeline: SetupPreviewLiveSurface.demoTimeline, live: running,
                stillMs: (seen && !running) ? Double(PreviewDemo.still(nowMs: SharedRemoteClock.shared.live.nowUtcMs, startMs: start, rhythm: rhythm)) : nil,
                placement: .adjacent, seeThrough: false, groundRgb: 0, testClock: nil,
                battleStartMs: start, followsSync: false
            )
        }
        let demo = MacLivePreviewClock(anchorMs: anchorMs, showMs: inputs.showMs, offsetsMs: inputs.offsetsMs)
        return MacOverlayCard(
            timerText: refText,
            offsetTexts: refOffsets,
            scale: MacCardSize.reference,
            look: inputs.look,
            sides: inputs.layout == .sides,
            tagTexts: LiveLook.tagTexts(inputs.offsetsMs, setting: inputs.tags, surface: .overlay),
            rhythm: cue?.config,
            cueTimeline: cue?.timeline,
            cueLive: cue?.live ?? false,
            cueStillMs: cue?.stillMs,
            cueTestClock: nil,
            cueBattleStartMs: cue?.battleStartMs,
            cueFollowsSync: false,
            liveDemo: demo
        )
        .unanimated()
        .modifier(MascotOnChange(value: inputs.rhythm) { _ in anchorMs = SharedRemoteClock.shared.live.nowUtcMs })
        .accessibilityHidden(true)
        .overlay {
            MacPreviewAccessibilityBridge(label: accessibilityLabel, demo: demo)
        }
    }
}

/// Exposes a single accessible AppKit element for the live macOS setup preview
/// whose countdown value is computed on demand when VoiceOver asks, never on
/// every 10 Hz clock tick.
struct MacPreviewAccessibilityBridge: NSViewRepresentable {
    let label: String
    let demo: MacLivePreviewClock

    final class A11yView: NSView {
        var labelText: String = ""
        var demo = MacLivePreviewClock(anchorMs: 0, showMs: true, offsetsMs: [])

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
        override func accessibilityLabel() -> String? { labelText }
        override func accessibilityValue() -> Any? {
            demo.timerString(at: SharedRemoteClock.shared.live.nowUtcMs)
        }
    }

    func makeNSView(context: Context) -> A11yView {
        let v = A11yView()
        v.labelText = label
        v.demo = demo
        return v
    }

    func updateNSView(_ v: A11yView, context: Context) {
        v.labelText = label
        v.demo = demo
    }
}
#endif

/// The live-clock leaf inside ``SetupPreviewStage``: alone observes
/// ``SharedRemoteClock/live`` so clock ticks never rebuild the backdrop or slot.
private struct SetupPreviewLiveSurface: View {
    let inputs: PreviewInputs
    let accessibilityLabel: String
    let aidsLive: Bool
    @ObservedObject private var live = SharedRemoteClock.shared.live
    @Environment(\.previewPosition) private var position
    @Environment(\.setupFrozen) private var frozen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The demo's anchor: its appearance, and again on every aid change.
    @State private var anchorMs: Int64?

    var body: some View {
        let now = frozen?.nowUtcMs ?? live.nowUtcMs
        let start = PreviewDemo.start(anchorMs: frozen != nil ? now : (anchorMs ?? now), nowMs: now)
        let remaining = PreviewDemo.remaining(nowMs: now, startMs: start)
        let text = NanahoCore.formatTimer(remainingMs: remaining, showCentiseconds: inputs.showMs)
        var offsets = OffsetReadoutTexts()
        for ms in inputs.offsetsMs.prefix(OffsetReadoutTexts.capacity) {
            offsets.append(SessionTimeline.twoDigitLabel(NanahoCore.offsetSeconds(remainingMs: remaining, offsetMs: ms)))
        }
        return surface(text: text, offsets: offsets, cue: cueInput(now: now, start: start))
            // A control animates itself; the timer goes from one whole picture to the next.
            .unanimated()
            .onAppear { if anchorMs == nil { anchorMs = live.nowUtcMs } }
            // An aid change starts the demo again (its lead-in shows the aid).
            .modifier(MascotOnChange(value: inputs.rhythm) { _ in anchorMs = live.nowUtcMs })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(text)
    }

    /// The aids on the demo battle (nil: none on): live at the setup rate, else a still picture
    /// (``PreviewDemo/still(nowMs:startMs:rhythm:)``; behind a sheet, window not in front); a fixed clock under
    /// ``SetupFrozenState`` (snapshots).
    private func cueInput(now: Int64, start: Int64) -> CueSurfaceInput? {
        guard let rhythm = inputs.rhythm else { return nil }
        let seen = position != .hidden
        return CueSurfaceInput(
            config: rhythm, timeline: Self.demoTimeline, live: frozen != nil || (aidsLive && seen),
            stillMs: seen ? Double(PreviewDemo.still(nowMs: now, startMs: start, rhythm: rhythm)) : nil, placement: .adjacent,
            seeThrough: false, groundRgb: 0, testClock: frozen.map { f in { Double(f.nowUtcMs) } },
            battleStartMs: start, followsSync: false,
        )
    }

    /// Any timeline: the demo's own battle start stands in for it.
    static let demoTimeline = SessionTimeline.cached(battleTime: "12:00 PM", timeZoneId: "UTC")

    @ViewBuilder
    private func surface(text: String, offsets: OffsetReadoutTexts, cue: CueSurfaceInput?) -> some View {
        let tags = LiveLook.tagTexts(inputs.offsetsMs, setting: inputs.tags, surface: inputs.surface.lookSurface)
        switch inputs.surface {
        case .pip:
            #if os(iOS)
            let fit = inputs.pipFit(reduceMotion: reduceMotion)
            let radius = PiPCardLayout.previewCornerRadius(for: fit.size, window: inputs.pipWindow)
            let cardGround = inputs.look.isBuiltIn ? Color.black : LiveLook.color(inputs.look.groundRgba | 0xFF)
            PiPCardFace(
                timerText: text, offsetTexts: offsets, cardSize: fit.size,
                offsetScale: inputs.pipOffsetScale, offsetLayout: inputs.layout, look: inputs.look,
                cueReserve: fit.reserve, cue: cue, referenceText: PreviewDemo.referenceText, tagTexts: tags,
                window: inputs.pipWindow
            )
            .frame(width: fit.size.width, height: fit.size.height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(cardGround)
                    .shadow(color: Color.black.opacity(0.35), radius: 10, y: 6)
            }
            #else
            EmptyView()
            #endif
        case .fullscreen:
            ScaledFullscreen(
                timerText: text, offsetTexts: offsets, look: inputs.look, sides: inputs.layout == .sides, tags: tags, cue: cue
            )
        case .overlay:
            MacOverlayCardPreview(timerText: text, offsetTexts: offsets, inputs: inputs, cue: cue)
        }
    }
}

/// The macOS overlay card at the preview's fixed scale: the macOS target draws
/// the real ``MacOverlayCard``; iOS never shows it.
struct MacOverlayCardPreview: View {
    let timerText: String
    let offsetTexts: OffsetReadoutTexts
    let inputs: PreviewInputs
    var cue: CueSurfaceInput?

    var body: some View {
        #if os(macOS)
        Self.card(timerText, offsets: offsetTexts, inputs: inputs, cue: cue)
        #else
        EmptyView()
        #endif
    }

    #if os(macOS)
    static func card(_ timerText: String, offsets: OffsetReadoutTexts? = nil, inputs: PreviewInputs, cue: CueSurfaceInput?) -> MacOverlayCard {
        let labels = offsets ?? OffsetReadoutTexts(Array(repeating: "00", count: min(inputs.offsetsMs.count, OffsetReadoutTexts.capacity)))
        return MacOverlayCard(
            timerText: timerText, offsetTexts: labels, scale: MacCardSize.reference, look: inputs.look, sides: inputs.layout == .sides,
            tagTexts: LiveLook.tagTexts(inputs.offsetsMs, setting: inputs.tags, surface: .overlay),
            rhythm: cue?.config, cueTimeline: cue?.timeline, cueLive: cue?.live ?? false, cueStillMs: cue?.stillMs, cueTestClock: cue?.testClock,
            cueBattleStartMs: cue?.battleStartMs, cueFollowsSync: false
        )
    }
    #endif
}

#if os(iOS)
extension PreviewInputs {
    /// The aids reserve their room the floating card's way (the lane grows its height).
    @MainActor
    func pipFit(reduceMotion: Bool) -> (size: CGSize, reserve: PiPCardLayout.CueReserve) {
        let fit = PiPTimerController.cardFit(
            renderSize: pipSize, colons: 2, offsetCount: min(offsetsMs.count, OffsetReadoutTexts.capacity),
            offsetScale: pipOffsetScale, offsetLayout: layout, fontId: look.font,
            config: rhythm, layoutAids: rhythm.map { CueRoom.layoutAids($0, reduced: reduceMotion) } ?? 0
        )
        return (fit.size, fit.reserve)
    }
}
#endif

/// The fullscreen face drawn at a phone's landscape size, scaled down into
/// the stage (a fixed design size keeps the digit / offset proportions of the
/// real surface).
struct ScaledFullscreen: View {
    let timerText: String
    let offsetTexts: OffsetReadoutTexts
    let look: LiveLook
    let sides: Bool
    let tags: [String]?
    var cue: CueSurfaceInput?

    static let design = CGSize(width: 844, height: 390)

    var body: some View {
        #if os(iOS)
        GeometryReader { geo in
            // SwiftUI transforms leave layout at the original size. Report only
            // the fitted rectangle, with its own clipping and corner radius.
            let k = max(0, min(geo.size.width / Self.design.width, geo.size.height / Self.design.height))
            let ground = LiveLook.overBlack(look.groundRgba)
            let fsGround = look.isBuiltIn ? Color.black : LiveLook.color(ground)
            let fullscreenCue = cue.map { input in
                var input = input
                // The lane fades into the same opaque ground as the full-size face.
                input.groundRgb = look.isBuiltIn ? 0 : Int32(ground >> 8)
                return input
            }
            FullscreenTimerFace(
                timerText: timerText, offsetTexts: offsetTexts, isPhone: true, look: look,
                sides: sides, tagTexts: tags, cue: fullscreenCue, cueVisualScale: k, isPreview: true
            )
            .frame(width: Self.design.width, height: Self.design.height)
            .scaleEffect(k, anchor: .topLeading)
            .frame(width: Self.design.width * k, height: Self.design.height * k, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 40 * k, style: .continuous))
            .background {
                RoundedRectangle(cornerRadius: 40 * k, style: .continuous)
                    .fill(fsGround)
                    .shadow(color: Color.black.opacity(0.35), radius: 8, y: 3)
            }
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        #else
        EmptyView()
        #endif
    }
}

#if os(iOS)
/// The PiP card as SwiftUI text, laid out by the SAME ``PiPCardLayout`` the
/// floating card's Core Text draw uses (scaled from card points to the view),
/// so the reserved band, the digits' size and centring, the layout switch and
/// the corner-anchored offsets match the card. The layout is cached per readout
/// shape (digits share one advance), so a frame that only changes digits costs
/// no Core Text measuring.
struct PiPCardFace: View {
    let timerText: String
    let offsetTexts: OffsetReadoutTexts
    let cardSize: CGSize
    let offsetScale: CGFloat
    let offsetLayout: PiPOffsetLayout
    let look: LiveLook
    /// The aids' room on the card (``PiPTimerController/cardFit``) and their
    /// inputs (the setup preview; nil: none).
    var cueReserve: PiPCardLayout.CueReserve = .none
    var cue: CueSurfaceInput?
    var referenceText: String? = nil
    var tagTexts: [String]? = nil
    var window: CGSize? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let layout = PiPCardLayoutCache.layout(
                cardSize: cardSize, timerText: timerText, offsetCount: offsetTexts.count,
                offsetScale: offsetScale, offsetLayout: offsetLayout, fontId: look.font, cueReserve: cueReserve,
                referenceText: referenceText, tags: tagTexts, window: window
            )
            let scale = geo.size.width / max(cardSize.width, 1)
            ZStack {
                (look.isBuiltIn ? Color.black : LiveLook.color(look.groundRgba | 0xFF))
                element(
                    layout.timer, text: timerText,
                    color: look.isBuiltIn ? .white : LiveLook.color(look.digitRgba),
                    colon: look.tintsColons && !look.isBuiltIn ? LiveLook.color(look.colonRgba) : nil,
                    scale: scale
                )
                ForEach(0..<min(layout.offsets.count, offsetTexts.count), id: \.self) { i in
                    element(
                        layout.offsets[i], text: offsetTexts[i],
                        color: look.isBuiltIn ? GlassPalette.offsetReadout : LiveLook.color(look.offsetRgba),
                        scale: scale
                    )
                }
                ForEach(layout.tags.indices, id: \.self) { i in
                    element(layout.tags[i], text: layout.tags[i].text, color: LiveLook.color(look.tagRgba), scale: scale, tabular: false)
                }
                if let cue {
                    // In card points, as the floating card draws them, scaled to the view.
                    let fs = layout.timer.font.pointSize
                    let ink = TimerInk.forFace(look.font)
                    let room = CueRoom.compute(
                        config: cue.config, drawn: CueRoom.layoutAids(cue.config, reduced: reduceMotion), fs: fs,
                        asc: ink.top * fs, slot: CGFloat(ink.digitAdvance) / CGFloat(ink.unitsPerEm) * fs, brief: CueRoom.brief(timerText)
                    )
                    CueLayer(
                        anchors: PiPTimerController.cueAnchors(layout: layout, room: room, config: cue.config, look: look),
                        room: room, input: cue, text: timerText, visualScale: scale
                    )
                    .frame(width: cardSize.width, height: cardSize.height)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func element(_ element: PiPCardLayout.Element, text: String, color: Color, colon: Color? = nil, scale: CGFloat,
                         tabular: Bool = true) -> some View {
        let scaled = element.font.withSize(element.font.pointSize * scale)
        let style = element.colonStyle
        let colonFont = style.reshapes
            ? Font(UIFont(descriptor: scaled.fontDescriptor, size: scaled.pointSize * style.scale) as CTFont)
            : nil
        return TimerReadoutText(text: text, colon: colon, style: style, size: scaled.pointSize, colonFont: colonFont)
            // The card measures and draws its tags with the face's own digits.
            .font(tabular ? Font(scaled as CTFont).monospacedDigit() : Font(scaled as CTFont))
            .foregroundStyle(color)
            .lineLimit(1)
            .inkBoxed(element.ink, size: scaled.pointSize)
            .position(x: element.center.x * scale, y: element.center.y * scale)
    }
}

/// ``PiPCardLayout`` results per readout shape (main-thread only).
@MainActor
enum PiPCardLayoutCache {
    private struct Key: Hashable {
        let w: Int, h: Int, shape: String, offsets: Int, scale: Int, layout: String, font: String
        let reserve: PiPCardLayout.CueReserve
        let referenceText: String?
        let tags: [String]?
        let winW: Int, winH: Int
    }

    private static var cache: [Key: PiPCardLayout] = [:]

    static func layout(
        cardSize: CGSize, timerText: String, offsetCount: Int,
        offsetScale: CGFloat, offsetLayout: PiPOffsetLayout, fontId: String,
        cueReserve: PiPCardLayout.CueReserve = .none, referenceText: String? = nil, tags: [String]? = nil,
        window: CGSize? = nil
    ) -> PiPCardLayout {
        // Digits share one advance in every timer face, so the layout depends
        // on the readout's shape only.
        let shape = String(timerText.map { $0.isNumber ? "0" : $0 })
        let key = Key(
            w: Int(cardSize.width), h: Int(cardSize.height), shape: shape, offsets: offsetCount,
            scale: Int((offsetScale * 100).rounded()), layout: offsetLayout.rawValue, font: fontId, reserve: cueReserve,
            referenceText: referenceText, tags: tags,
            winW: Int((window?.width ?? 0).rounded()), winH: Int((window?.height ?? 0).rounded())
        )
        if let hit = cache[key] { return hit }
        if cache.count > 64 { cache.removeAll() }
        let computed = PiPCardLayout.compute(
            cardSize: cardSize, timerText: referenceText ?? shape,
            offsetTexts: Array(repeating: "00", count: offsetCount),
            offsetScale: offsetScale, offsetLayout: offsetLayout, fontId: fontId, cueReserve: cueReserve, tags: tags,
            window: window
        )
        let result: PiPCardLayout
        if let referenceText, referenceText != shape {
            // The short ink box still drives cue anchors and centring.
            let source = computed.timer
            let fit = PiPCardLayout.Fit(
                font: source.font, ink: source.ink,
                inkSize: PiPCardLayout.inkSize(shape, font: source.font, ink: source.ink, colonStyle: source.colonStyle)
            )
            result = PiPCardLayout(timer: .init(text: shape, fit: fit, center: source.center, colonStyle: source.colonStyle),
                                   offsets: computed.offsets, tags: computed.tags)
        } else {
            result = computed
        }
        cache[key] = result
        return result
    }
}
#endif
