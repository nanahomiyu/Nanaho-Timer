import SwiftUI
import UIKit

/// Follows presentation lifetime even while the display grid has no consumers.
@MainActor
final class FullscreenLease: ObservableObject {
    private let use: ClockUse
    private let idle: IdleTimerHold
    private var syncToken: ClockUse.Token?
    private var wakeToken: IdleTimerHold.Token?

    init(use: ClockUse? = nil, idle: IdleTimerHold? = nil) {
        self.use = use ?? SharedRemoteClock.shared.use
        self.idle = idle ?? .shared
    }

    func appear() {
        guard syncToken == nil else { return }
        syncToken = use.acquire()
        wakeToken = idle.acquire()
        // Only now, so the clock is held all the way.
        PiPTimerController.stopFloating()
    }

    func disappear() {
        if let syncToken { use.release(syncToken) }
        if let wakeToken { idle.release(wakeToken) }
        syncToken = nil
        wakeToken = nil
    }

    nonisolated deinit {
        Task { @MainActor [use, idle, syncToken, wakeToken] in
            if let syncToken { use.release(syncToken) }
            if let wakeToken { idle.release(wakeToken) }
        }
    }
}

/// Full-screen landscape timer, intended for use on a second iPad placed
/// beside the device that runs the game.
///
/// Surface contract: nothing but the timer text. No phase label, no
/// progress bar, no sync state badge. Tap or swipe to dismiss.
///
/// Advanced-mode offsets: when ``offsetsMs`` is non-empty, render small
/// "SS" readouts in the bottom-left (and bottom-right when 2 are set).
/// They sit inside the same screen rectangle as the main timer — no
/// separate window — to satisfy the cross-platform contract that the
/// timer surface stays a single frame.
struct FullscreenTimerView: View {
    let battleTime: String
    let offsetsMs: [Int64]
    let showMs: Bool
    /// The user's live-surface rate cap (default 10 fps): the fullscreen text
    /// redraws on the frame grid at this rate, like the PiP card.
    let frameRate: PiPFrameRate
    let onDismiss: () -> Void
    /// Appearance, offset layout and tags, resolved once per presentation.
    private let look: LiveLook
    private let sides: Bool
    private let tagTexts: [String]?
    /// Rhythm aids config (nil or no aid bit = none).
    private let rhythm: [Int32]?

    /// Live timezone — bootstrapped from the caller's snapshot but
    /// updated in-place when the OS broadcasts a tz change. Without
    /// this observer the fullscreen view stayed anchored to the zone
    /// captured at presentation time, so a user who travelled across
    /// a tz boundary or hit a DST transition while the view was on
    /// screen saw the timer render against the wrong zone until they
    /// dismissed and re-presented. The same on every platform.
    @State private var liveTimeZoneId: String
    @State private var timeline: SessionTimeline
    /// Transient discoverability aid: the dismiss gesture (double-tap /
    /// drag) had no on-screen affordance at all. The hint fades out after
    /// a few seconds so the steady-state surface stays timer-only.
    @State private var showDismissHint = true
    @StateObject private var lease = FullscreenLease()

    @ObservedObject private var live = SharedRemoteClock.shared.live
    @Environment(\.scenePhase) private var scenePhase
    // Self-supplied singleton, NOT ``@EnvironmentObject``: the
    // ``.fullScreenCover`` presents a NEW hierarchy that does not inherit
    // the ``.environmentObject(localization)`` ContentView injects inside
    // its own modifier chain, so an ``@EnvironmentObject`` here has no
    // store and fatal-errors the instant the cover's body is evaluated.
    // Every presented root must supply its own.
    @StateObject private var localization = LocalizationManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A phone in landscape can report a `.regular` horizontal size class.
    /// Use ``UIDevice.userInterfaceIdiom`` to keep the 180 pt layout on iPad.
    private var isPhone: Bool {
        UIDevice.current.userInterfaceIdiom == .phone
    }

    init(
        battleTime: String,
        timeZoneId: String,
        offsetsMs: [Int64] = [],
        showMs: Bool = true,
        frameRate: PiPFrameRate = .defaultValue,
        look: Customization.SurfaceLook = Customization.SurfaceLook(),
        offsetLayout: PiPOffsetLayout = .defaultValue,
        offsetTags: Int = 0,
        rhythm: [Int32]? = nil,
        onDismiss: @escaping () -> Void,
    ) {
        self.rhythm = CueSurfaceInput.on(rhythm) ? rhythm : nil
        self.battleTime = battleTime
        let offsets = SessionTimeline.sanitizeOffsets(offsetsMs.map { Optional($0) })
        self.offsetsMs = offsets
        self.look = LiveLook.resolve(look, surface: .fullscreen, host: Customization.fullscreenHostLook)
        // "auto" is the rail under the digits here (the desktop rule); only
        // the PiP card picks sides from its aspect.
        self.sides = offsetLayout == .sides
        self.tagTexts = LiveLook.tagTexts(offsets, setting: offsetTags, surface: .fullscreen)
        self.showMs = showMs
        self.frameRate = frameRate
        self.onDismiss = onDismiss
        _liveTimeZoneId = State(initialValue: timeZoneId)
        _timeline = State(
            initialValue: SessionTimeline(battleTime: battleTime, timeZoneId: timeZoneId),
        )
    }

    var body: some View {
        ZStack {
            FullscreenTimerFace(
                timerText: timerText,
                offsetTexts: offsetTexts,
                isPhone: isPhone,
                accessibilityLabel: localization.t("fullscreen_timer_a11y"),
                accessibilityHint: localization.t("fullscreen_dismiss_hint"),
                onAccessibilityExit: onDismiss,
                look: look,
                sides: sides,
                tagTexts: tagTexts,
                cue: rhythm.map { config in
                    // The window is opaque: the ground is composited over black.
                    let ground = look.isBuiltIn ? 0 : Int32(truncatingIfNeeded: LiveLook.overBlack(look.groundRgba) >> 8)
                    return CueSurfaceInput(
                        config: config, timeline: timeline, live: scenePhase == .active, placement: .adjacent,
                        seeThrough: false, groundRgb: ground, followsSync: false,
                    )
                },
            )

            if showDismissHint {
                Self.dismissHint(localization.t("fullscreen_dismiss_hint"), isPhone: isPhone)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if reduceMotion {
                showDismissHint = false
            } else {
                withAnimation(.easeOut(duration: 0.6)) { showDismissHint = false }
            }
        }
        .onTapGesture(count: 2, perform: onDismiss)
        // VoiceOver never sends the double tap or the swipe: its double-tap on the
        // timer (the hint's words) and its two-finger scrub close the timer too.
        .accessibilityAction(.escape, onDismiss)
        .gesture(
            DragGesture(minimumDistance: 40)
                .onEnded { value in
                    if abs(value.translation.height) > 80 {
                        onDismiss()
                    }
                }
        )
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .uiLanguage(localization.locale)
        .onAppear { lease.appear() }
        .onDisappear { lease.disappear() }
        // Only the display grid follows scene phase.
        .liveClockDemand(.fullscreen, fps: scenePhase == .background ? nil : Int64(frameRate.rawValue))
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            let newId = TimeZone.current.identifier
            if newId != liveTimeZoneId {
                liveTimeZoneId = newId
                timeline = SessionTimeline(battleTime: battleTime, timeZoneId: newId)
            }
        }
    }

    private var timerText: String {
        return timeline.formatRemaining(nowUtcMs: live.nowUtcMs, showCentiseconds: showMs)
    }

    // Hoisted: this view observes the live clock, so `body` (and this
    // property while the hint shows) re-evaluates per frame - rebuilding
    // the Font each time is avoidable churn.
    private static let dismissHintFont = FontLoader.uiFont(size: 13, weight: .semibold)

    /// Top centre: the offset readouts live under the digits (rail) or
    /// beside them (sides), so the bottom edge, where the hint sat in 1.2.x,
    /// put it between (or on) the bottom readouts once there were two or more.
    static func dismissHint(_ text: String, isPhone: Bool) -> some View {
        VStack {
            Text(text)
                .font(dismissHintFont)
                .foregroundStyle(Color.white.opacity(0.55))
                .padding(.top, isPhone ? 10 : 18)
            Spacer()
        }
        .allowsHitTesting(false)
    }

    private var offsetTexts: OffsetReadoutTexts {
        Self.offsetTexts(timeline: timeline, nowUtcMs: live.nowUtcMs, offsetsMs: offsetsMs)
    }

    /// The offset labels of one frame, the body's per-frame input: inline
    /// small strings from the static "00".."99" table, no heap (a `map` built
    /// an array on every frame, the default 1.2.x look included).
    static func offsetTexts(timeline: SessionTimeline, nowUtcMs: Int64, offsetsMs: [Int64]) -> OffsetReadoutTexts {
        var labels = OffsetReadoutTexts()
        let n = min(offsetsMs.count, OffsetReadoutTexts.capacity)
        var i = 0
        while i < n {
            labels.append(timeline.formatOffsetSeconds(nowUtcMs: nowUtcMs, offsetMs: offsetsMs[i]))
            i += 1
        }
        return labels
    }
}

/// What the fullscreen timer draws for one frame: the readout and the offset
/// readouts, nothing else. Pure (no clock), so snapshots render the
/// exact surface.
struct FullscreenTimerFace: View {
    let timerText: String
    let offsetTexts: OffsetReadoutTexts
    let isPhone: Bool
    var accessibilityLabel: String = ""
    var accessibilityHint: String = ""
    /// VoiceOver's activation of the timer element (nil: the element has no action).
    var onAccessibilityExit: (() -> Void)?
    /// Fullscreen appearance from the core's `resolve_look`.
    var look: LiveLook = .builtIn(.fullscreen)
    /// Offset layout "sides": columns beside the digits.
    var sides: Bool = false
    /// Offset tags (`+8s`), or nil when the core hides them.
    var tagTexts: [String]?
    /// Rhythm aids (nil = none): the fit reserves their gutter / lane room and
    /// the cue layer draws over the face.
    var cue: CueSurfaceInput?
    /// Visual downscale applied by a scaled preview (keeps CueLayer backing store
    /// matched to physical pixels rather than oversampling an 844x390 design space).
    var cueVisualScale: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var isPreview = false

    /// Side padding around the digits' ink (points).
    static func sidePadding(phone: Bool) -> CGFloat { phone ? 12 : 24 }

    /// Bottom-corner rail inset (points).
    private var railInset: (h: CGFloat, v: CGFloat) { isPhone ? (20, 14) : (32, 24) }

    /// Offset readout size (points).
    private var offsetSize: CGFloat { isPhone ? 26 : 36 }

    // Every look shares one layout. The digits are boxed
    // by their ink (``TimerInk``) and fill the width up to the side padding
    // (capped at half the height), centred; the offsets ride a rail along the
    // bottom (one or two readouts = the 1.2.x corners) or side columns.
    var body: some View {
        let builtIn = look.isBuiltIn
        // The window is opaque: a see-through ground is composited over black.
        let ground = builtIn ? Color.black : LiveLook.color(LiveLook.overBlack(look.groundRgba))
        let digit = builtIn ? Color.white : LiveLook.color(look.digitRgba)
        let halo = look.haloRgba.map(LiveLook.color)
        let inset = railInset
        let useSides = sides && !offsetTexts.isEmpty
        let style = readoutStyle
        let columns = useSides ? OffsetReadoutGrid.sides(texts: offsetTexts, tags: tagTexts, style: style) : nil
        let colonStyle = ColonStyle.forFace(look.font)
        return ZStack {
            ground.ignoresSafeArea(edges: isPreview ? [] : .all)
            HStack(spacing: 0) {
                if let columns {
                    columns.left
                        .padding(.leading, inset.h)
                }
                FittedTimerReadout(
                    text: timerText,
                    colon: look.tintsColons ? LiveLook.color(look.colonRgba) : nil,
                    style: colonStyle,
                    fontId: look.font,
                    referenceText: isPreview ? PreviewDemo.referenceText : nil,
                    reserve: cueReserve,
                    clear: CGSize(
                        width: Self.sidePadding(phone: isPhone),
                        height: useSides || offsetTexts.isEmpty || offsetTexts.count > 3 ? 0 : -(inset.v + offsetSize * TimerInk.inter.height),
                    ),
                )
                    .foregroundStyle(digit)
                    .padding(.horizontal, Self.sidePadding(phone: isPhone))
                    .modifier(LiveHalo(color: halo, radius: isPhone ? 3 : 4))
                    .accessibilityElement()
                    .accessibilityLabel(accessibilityLabel)
                    .modifier(LiveReadoutAccessibility(text: timerText, hint: accessibilityHint, exit: onAccessibilityExit))
                if let columns {
                    columns.right
                        .padding(.trailing, inset.h)
                }
            }
            // A two-row rail keeps the digits clear of it.
            .padding(.bottom, !useSides && offsetTexts.count > 3 ? offsetSize * 2.4 : 0)
            if !useSides, !offsetTexts.isEmpty {
                VStack {
                    Spacer()
                    OffsetReadoutGrid(texts: offsetTexts, tags: tagTexts, style: style)
                        .padding(.horizontal, inset.h)
                        .padding(.bottom, inset.v)
                }
            }
        }
        .overlayPreferenceValue(CueRowKey.self) { row in
            if let cue {
                CueOverlay(row: row, input: cue, text: timerText, fontId: look.font, style: colonStyle,
                           visualScale: cueVisualScale)
            }
        }
    }

    /// The gutter / lane room of the drawn aids, in em (none without a
    /// room-taking aid: the face is the aids-off face exactly).
    private var cueReserve: PiPCardLayout.CueReserve {
        guard let cue else { return .none }
        return PiPTimerController.cueReserve(
            config: cue.config, aids: CueRoom.layoutAids(cue.config, reduced: reduceMotion), fontId: look.font,
            brief: CueRoom.brief(timerText),
        )
    }

    private var readoutStyle: OffsetReadoutGrid.Style {
        let builtIn = look.isBuiltIn
        return OffsetReadoutGrid.Style(
            valueFont: FontLoader.timerFont(id: look.font, size: offsetSize),
            valueInk: TimerInk.forFace(look.font),
            valueSize: offsetSize,
            valueColor: builtIn ? GlassPalette.offsetReadout : LiveLook.color(look.offsetRgba),
            tagFont: .system(size: offsetSize * 0.62, weight: .bold),
            tagColor: LiveLook.color(look.tagRgba),
            tagGap: offsetSize * 0.24,
            rowGap: offsetSize * TimerInk.offsetGapEm,
            columnGap: offsetSize * 0.9,
            halo: look.haloRgba.map(LiveLook.color),
            haloRadius: isPhone ? 2 : 3,
        )
    }
}

/// The live timer's reading for VoiceOver: the readout, the exit hint and the exit itself.
/// Only the fullscreen timer has an exit; the setup preview's face reads as its stage says.
private struct LiveReadoutAccessibility: ViewModifier {
    let text: String
    let hint: String
    let exit: (() -> Void)?

    func body(content: Content) -> some View {
        if let exit {
            content
                .accessibilityValue(text)
                .accessibilityHint(hint)
                .accessibilityAddTraits(.updatesFrequently)
                .accessibilityAction(.default, exit)
        } else {
            content
        }
    }
}
