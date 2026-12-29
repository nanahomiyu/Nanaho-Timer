import Combine
import QuartzCore
import SwiftUI
#if canImport(UIKit)
import UIKit
import UIKit.UIGestureRecognizerSubclass
#else
import AppKit
#endif

/*
 * Nanaho on the setup screen (iOS and macOS) follows the desktop layout. Her
 * whole figure in the window's bottom-right corner, live through Metal, the
 * bubble beside her head with its tail at her, her voice on a tap, a text intro
 * the first time each setup feature is used, the header show / hide button.
 *
 * Presence (Mascot.presence): absent while her assets are missing, she is hidden,
 * or the window is narrower than 340 pt: nothing of hers exists then (the Metal
 * objects, the texture, the voice and the loop are released). Paused while the
 * setup screen is not on screen (iOS: the app in the background or inactive, or a
 * full-screen cover over it: the fullscreen timer, practice; macOS: the window
 * minimised, hidden or covered): the last picture stays, no loop runs, and the
 * return carries on with no fade. A floating timer (the PiP card, the macOS
 * overlay) or another focused window keeps her live and free to
 * speak: only a hidden app keeps her silent. Reduce Motion:
 * faces only, no motions, no gaze.
 *
 * `MascotScene` wraps the scrolling setup page, below the dock: her corner as an
 * overlay, and the room at the end of the scroll (padding inside the scroll view) so
 * that at the bottom of the scroll no control sits under her silhouette. While
 * the setup wizard is open neither exists (the wizard's page has her figure).
 */

/// Her size and place (setup.css "Nanaho's column", with the Apple column: at most 640 pt, 20 pt side padding).
enum MascotLayout {
    /// Her height as a share of the window (the desktop's --mascot-share), capped at share x maxBase.
    static let share = 0.40
    static let maxBase = 945.0
    /// Below this window width she is absent.
    static let minWidth = 340.0
    static let columnMax = 640.0
    static let columnPad = 20.0
    /// Her hands reach this share of her height left of her box's right edge.
    static let hands = 0.368
    /// The canvas reaches past her box (fractions of the box): each side, above.
    static let reachX = 0.12
    static let reachTop = 0.03
    /// The column's bottom padding, and the clear space kept above her silhouette at the end of the scroll.
    static let columnBottom = 28.0
    static let roomMargin = 8.0
    /// Her slip's left limit in one column (window points).
    static let slipLeft: CGFloat = 8
    /// Her slip's foot, as a share of her height below her top.
    static let slipFoot = 0.24
    /// Reserve space above the slip's foot for the longest line at the narrowest
    /// side-column width and keep the figure at least this tall.
    static let slipRoom = 124.0
    static let sideMinHeight = 200.0
    static let sideGap = 16.0

    /// The wide setup screen's right column (``SetupColumns``), in window points.
    struct Side: Equatable {
        /// The controls column's right edge (its cards' edge).
        var columnRight: Double
        /// The side column's left edge: her slip stays right of it.
        var minX: Double
        /// The preview's bottom: she and her slip stay below it.
        var top: Double

        init(_ columns: SetupColumns, leading: Double, top: Double) {
            columnRight = leading + Double(columns.leading + SetupColumns.column) - MascotLayout.columnPad
            minX = leading + Double(columns.side)
            self.top = top + Double(SetupColumns.top + SetupColumns.stageMax)
        }
    }

    /// The controls' right edge: the centred column's, or the wide screen's left one.
    private static func columnRight(_ w: Double, side: Side?) -> Double {
        side?.columnRight ?? (w + min(w, columnMax)) / 2 - columnPad
    }

    /// Her height in points for a window (nil: no room for her). Beside the
    /// wide column she stands below the preview, clear of the controls; when
    /// the window is too short for both, she gives way.
    static func height(window: CGSize, safeTrailing: Double, side: Side? = nil) -> Double? {
        let w = Double(window.width)
        let h = Double(window.height)
        guard w >= minWidth, h > 0 else { return nil }
        let base = share * min(h, maxBase, (w < 600 ? 2.2 : 1.4) * w)
        let beside = (w - columnRight(w, side: side) - safeTrailing - 2) / hands
        let floor = w > h && h <= 500 ? 0.55 * h : 0
        let size = max(base, floor, min(beside, 0.75 * h, share * maxBase))
        guard let side else { return size }
        let fit = min(size, beside, (h - side.top - sideGap - slipRoom) / (1 - slipFoot))
        return fit >= sideMinHeight ? fit : nil
    }

    /// Her box in the window (points, y down): feet on the window's bottom edge, clear of a trailing safe area.
    static func box(window: CGSize, safeTrailing: Double, side: Side? = nil, manifest: MascotManifest) -> CGRect? {
        guard let h = height(window: window, safeTrailing: safeTrailing, side: side), manifest.viewH > 0 else { return nil }
        let w = h * manifest.viewW / manifest.viewH
        return CGRect(x: Double(window.width) - safeTrailing - 2 - w, y: Double(window.height) - h, width: w, height: h)
    }

    /// Her voice and close buttons, with 4 pt around them (beside a small figure their
    /// pictures would leave the window).
    static func controls(_ box: CGRect) -> CGRect {
        CGRect(x: min(box.minX + box.width * 0.7, box.maxX - 26) - 4, y: box.minY + box.height * 0.03 - 4, width: 44, height: 84)
    }

    /// Her canvas: the box with the reach.
    static func canvas(_ box: CGRect) -> CGRect {
        CGRect(
            x: box.minX - box.width * reachX, y: box.minY - box.height * reachTop,
            width: box.width * (1 + 2 * reachX), height: box.height * (1 + reachTop)
        )
    }

    /// A sheet's corners are round: this much at its open ends hides nothing.
    static let sheetCorner = 48.0

    /// Whether `sheet` hides all of `canvas` that is inside `window` (points, y down).
    static func hides(_ sheet: CGRect, _ canvas: CGRect, window: CGRect) -> Bool {
        let seen = canvas.intersection(window)
        guard !seen.isEmpty else { return false }
        let top = sheet.minY <= window.minY ? sheet.minY : sheet.minY + sheetCorner
        let bottom = sheet.maxY >= window.maxY ? sheet.maxY : sheet.maxY - sheetCorner
        return sheet.minX <= seen.minX && sheet.maxX >= seen.maxX && top <= seen.minY && bottom >= seen.maxY
    }

    /// The world rectangle her canvas shows (skeleton units, y up).
    static func world(_ m: MascotManifest) -> MascotWorldRect {
        MascotWorldRect(x: m.viewX - m.viewW * reachX, y: m.viewY, w: m.viewW * (1 + 2 * reachX), h: m.viewH * (1 + reachTop))
    }

    /**
     * Room at the end of the scroll: the rows of her silhouette that reach left of the
     * column's right edge make a band from that row down to the window's bottom; the
     * page ends that far (plus a margin) below its last control. 0 where she stands
     * beside the column. `safeBottom`: the inset the scroll view already keeps.
     */
    static func room(window: CGSize, box: CGRect, safeBottom: Double, side: Side? = nil, manifest: MascotManifest) -> Double {
        let rows = manifest.rowLeft
        guard manifest.hitW > 0, !rows.isEmpty, box.height > 0 else { return 0 }
        let colRight = columnRight(Double(window.width), side: side)
        var band = 0.0
        for (r, left) in rows.enumerated() where left.isFinite {
            if Double(box.minX) + left / Double(manifest.hitW) * Double(box.width) < colRight {
                band = window.height - box.minY - box.height * Double(r) / Double(rows.count)
                break
            }
        }
        guard band > 0 else { return 0 }
        return max(0, (band + roomMargin - columnBottom - safeBottom).rounded(.up))
    }
}

extension MascotManifest {
    /// Per hit-mask row, the leftmost cell her silhouette covers (infinity: an empty row).
    static func rowLeft(hitW: Int, hitH: Int, hitRects: [Int]) -> [Double] {
        guard hitW > 0, hitH > 0 else { return [] }
        var left = [Double](repeating: .infinity, count: hitH)
        var i = 0
        while i + 3 < hitRects.count {
            let x = Double(hitRects[i])
            var r = max(0, hitRects[i + 1])
            while r < min(hitH, hitRects[i + 1] + hitRects[i + 3]) {
                if x < left[r] { left[r] = x }
                r += 1
            }
            i += 4
        }
        return left
    }
}

/// `onChange` in its iOS 17 / macOS 14 form where available (the older one is deprecated there).
struct MascotOnChange<V: Equatable>: ViewModifier {
    let value: V
    let action: (V) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 17, macOS 14, *) {
            content.onChange(of: value) { _, v in action(v) }
        } else {
            content.onChange(of: value) { v in action(v) }
        }
    }
}

// MARK: - The scene wrapper

#if DEBUG
/// A window can opt into the live stage independently of other windows.
enum MascotSetupProbe: EnvironmentKey {
    enum Part { case scene, corner, stage }
    static let defaultValue: ((Part) -> Void)? = nil
}

extension EnvironmentValues {
    var mascotSetupProbe: ((MascotSetupProbe.Part) -> Void)? {
        get { self[MascotSetupProbe.self] }
        set { self[MascotSetupProbe.self] = newValue }
    }
}
#endif

/// The figure belongs between the page and the dock. Keeping all three in this
/// stack also removes her stage and tap recognizer when the guide replaces it.
struct MascotScene<Dock: View>: ViewModifier {
    let model: TimerAppModel
    let dock: (CGSize) -> Dock
    @ObservedObject private var settings = MascotSettings.shared
    @Environment(\.mascotStill) private var still
    #if DEBUG
    @Environment(\.mascotSetupProbe) private var probe
    #endif
    @State private var dockFrame = CGRect.zero
    @State private var header = SetupSize.control
    #if os(macOS)
    @State private var covered = false
    #endif

    func body(content: Content) -> some View {
        GeometryReader { geo in
            let inset = geo.safeAreaInsets
            let window = CGSize(
                width: geo.size.width + inset.leading + inset.trailing, height: geo.size.height + inset.top + inset.bottom
            )
            let side = SetupColumns(width: geo.size.width).map {
                MascotLayout.Side($0, leading: Double(inset.leading), top: Double(inset.top))
            }
            #if DEBUG
            let _ = probe?(.scene)
            let available = MascotAssets.bundled || still != nil || probe != nil
            #else
            let available = MascotAssets.bundled
            #endif
            let manifest = available ? MascotAssets.manifest : nil
            let box = manifest.flatMap { m in
                MascotLayout.box(window: window, safeTrailing: inset.trailing, side: side, manifest: m).map {
                    SetupDockPlacement.stand($0, over: dockFrame, safeTop: inset.top, header: header, manifest: m)
                }
            }
            let reserve = SetupDockPlacement.reserve(height: dockFrame.height)
            content
                .modifier(MascotTapThrough(
                    room: max(reserve, room(manifest, box: box, window: window, inset: inset, side: side)),
                    enabled: manifest != nil
                ))
                .overlay {
                    if let manifest {
                        GeometryReader { full in
                            if let still, let box {
                                let canvas = MascotLayout.canvas(box)
                                still.frame(width: canvas.width, height: canvas.height)
                                    .offset(x: canvas.minX, y: canvas.minY)
                            } else {
                                MascotCorner(window: full.size, box: box, side: side, safeTop: inset.top,
                                             manifest: manifest, model: model)
                                    #if os(macOS)
                                    // She lives on in view behind a sheet or a menu
                                    // (`MascotDirector.setCovered`), out of its clicks.
                                    .allowsHitTesting(!covered)
                                    .accessibilityHidden(covered)
                                    #endif
                            }
                        }
                        .ignoresSafeArea()
                    }
                }
                .overlay {
                    GeometryReader { dockGeo in
                        dock(dockGeo.size)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }
                    #if os(iOS)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    #endif
                }
                .environment(\.setupDockFrame, $dockFrame)
                .environment(\.setupHeaderHeight, $header)
        }
        #if os(macOS)
        .onReceive(MascotCover.shared.$covered.removeDuplicates()) { covered = $0 }
        #endif
    }

    private func room(
        _ manifest: MascotManifest?, box: CGRect?, window: CGSize, inset: EdgeInsets, side: MascotLayout.Side?
    ) -> CGFloat {
        guard settings.shown || still != nil, let manifest, let box else { return 0 }
        return MascotLayout.room(window: window, box: box, safeBottom: inset.bottom, side: side, manifest: manifest)
    }
}

// MARK: - The corner (presence)

struct MascotCorner: View {
    let window: CGSize
    let box: CGRect?
    /// The wide setup screen's side column (nil: one column).
    var side: MascotLayout.Side?
    var safeTop: CGFloat = 0
    let manifest: MascotManifest
    let model: TimerAppModel
    @StateObject private var introductions = MascotIntroQueue()
    @ObservedObject private var settings = MascotSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @ObservedObject private var cover = MascotCover.shared
    #else
    /// The setup window is on screen (not minimised, hidden or covered).
    @State private var windowVisible = true
    #endif
    /// Hidden from the header button: her exit plays, then she is gone.
    @State private var leaving = false
    /// Which exit the pending fade-out ends (a hide, show, hide within the fade keeps the second).
    @State private var exitSeq = 0

    /// Her exit after the header button hides her.
    static let exitMs = 320

    #if DEBUG
    @Environment(\.mascotSetupProbe) private var probe
    #endif

    var body: some View {
        #if DEBUG
        let _ = probe?(.corner)
        #endif
        let presence = Mascot.presence(
            available: MascotAssets.folder != nil, shown: settings.shown || leaving, fits: box != nil, visible: visible
        )
        ZStack(alignment: .topLeading) {
            if presence != .absent, let box, let folder = MascotAssets.folder {
                MascotLiveStage(
                    manifest: manifest, folder: folder, model: model, introductions: introductions, window: window, box: box,
                    slipLeft: side.map { CGFloat($0.minX) } ?? MascotLayout.slipLeft,
                    slipTop: side.map { CGFloat($0.top) } ?? safeTop, paused: presence == .paused,
                    leaving: leaving, reducedMotion: reduceMotion
                )
            }
        }
        .frame(width: window.width, height: window.height, alignment: .topLeading)
        .onAppear { introductions.observe(model, settings: settings) }
        #if os(macOS)
        .background(WindowVisibilityReader(visible: $windowVisible))
        #endif
        #if os(iOS)
        .onAppear { cover.watch(watchCover) }
        .onDisappear { cover.watch(false) }
        .modifier(MascotOnChange(value: watchCover) { cover.watch($0) })
        #endif
        .modifier(MascotOnChange(value: settings.shown) { shown in
            guard !shown else {
                leaving = false
                return
            }
            leaving = !reduceMotion
            guard leaving else { return }
            exitSeq += 1
            let seq = exitSeq
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.exitMs)) {
                if !settings.shown && exitSeq == seq { leaving = false }
            }
        })
    }

    // She pauses only while the setup screen is not on screen; the floating
    // timer (or another focused app beside it) keeps her live and free to speak
    // (the start call has its own gate). On iOS an inactive scene (Control
    // Center, the app switcher, a PiP start) counts as not on screen.
    #if os(iOS)
    static func visible(phase: ScenePhase, hidesSetup: Bool) -> Bool { phase == .active && !hidesSetup }
    private var visible: Bool { Self.visible(phase: scenePhase, hidesSetup: cover.hidesSetup) }
    /// Only while she is drawn (the look for the system's own panels).
    private var watchCover: Bool { settings.shown && box != nil && visible }
    #else
    private var visible: Bool { scenePhase != .background && windowVisible }
    #endif
}

// MARK: - The live stage (her model)

/// Owns everything of hers while she is present: the assets, the Metal view, the
/// director, the painter, the voice, the wake and the pointer watch. `dispose`
/// releases all of it (she is gone).
@MainActor
final class MascotStageModel: ObservableObject {
    @Published private(set) var director: MascotDirector?
    /// Her first picture is on screen (her arrival fade starts).
    @Published private(set) var ready = false
    var onGuidePictureResolved: (() -> Void)?
    private(set) var metal: MascotMetalView?
    private(set) var painter: MascotLivePainter?
    let manifest: MascotManifest
    let folder: URL
    private let setup: TimerAppModel
    private let pump = MascotFramePump()
    private let voice = MascotAudioVoice()
    /// The cue that voices a staged line's opening (its own player).
    private let cueVoice = MascotAudioVoice()
    /// Her idle line's timer (a plain one-shot, never the display link).
    private let idlePump = MascotFramePump()
    /// The start call plays only this late after the battle's start (a loop that wakes later stays silent).
    static let callLateMs: Int64 = 2_000
    private let alarm: MascotCallAlarm
    private var battleEdits: AnyCancellable?
    private var realigns: AnyCancellable?
    private let watch = MascotPointerWatch()
    private var loading: Task<Void, Never>?
    private let settings: MascotSettings
    private var covered: AnyCancellable?
    private var topics: AnyCancellable?
    private let introductions: MascotIntroQueue
    private var playback: AnyCancellable?
    private var practicing = false
    #if os(macOS)
    /// The app has focus. On a desktop the setup window can stay visible beside the game, so
    /// her own lines wait for focus there; phones need only the app on screen.
    private var appActive = NSApplication.shared.isActive
    private var activity: [NSObjectProtocol] = []
    #endif
    /// A Mac practice round runs (its own voice has the app), or the Mac app is not focused:
    /// no line of her own.
    private var quiet: Bool {
        #if os(macOS)
        return practicing || !appActive
        #else
        return practicing
        #endif
    }
    /// Her box in the window (points, y down).
    private var box: CGRect = .zero
    private let created = CACurrentMediaTime()
    /// Time from mounting to the first picture, in ms.
    private(set) var firstDrawMs: Double?
    private var watching = false

    static func now() -> Double { CACurrentMediaTime() * 1000 }

    /// The setup wizard's figure: no lines of her own, no greeting, call, intros or gaze watch.
    let guided: Bool

    init(manifest: MascotManifest, folder: URL, setup: TimerAppModel, guided: Bool = false,
         alarm: MascotCallAlarm? = nil, settings: MascotSettings? = nil, introductions: MascotIntroQueue? = nil,
         shared: MascotShared? = nil, cover: AnyPublisher<Bool, Never>? = nil) {
        self.shared = shared ?? .current
        self.cover = cover
        self.introductions = introductions ?? MascotIntroQueue()
        self.settings = settings ?? .shared
        self.manifest = manifest
        self.folder = folder
        self.setup = setup
        self.guided = guided
        self.alarm = alarm ?? MascotCallAlarm(now: { SharedRemoteClock.shared.displayNowUtcMs() })
    }

    /// Loads her (off the main thread) and starts her; a second call does nothing.
    func start(
        box: CGRect, paused: Bool, reducedMotion: Bool, voice voiceOn: Bool, locale: String
    ) {
        self.box = box
        want = (paused, reducedMotion, voiceOn, locale)
        mounted = true
        load()
    }

    /// Her parts; a failed load is given back and tried again when the page is next shown.
    private func load() {
        guard mounted, loading == nil else { return }
        let parts = shared.hold(folder)
        loading = Task { [weak self] in
            let loaded = try? await parts.value
            guard let self, !Task.isCancelled else { return }
            if let loaded { return self.build(loaded) }
            self.loading = nil
            self.shared.release()
            // No figure now: the battle call is hers all the same.
            if self.guided { self.onGuidePictureResolved?() } else { self.startDirector() }
        }
    }

    private var mounted = false
    private let shared: MascotShared
    /// Optional cover override. Defaults to ``MascotCover``.
    private let cover: AnyPublisher<Bool, Never>?
    /// The header button hides her: her exit fade runs.
    private var leaving = false

    /// The state asked for while she loads (a change then has no director to reach yet).
    private var want = (paused: true, reducedMotion: false, voice: true, locale: "en")

    private func build(_ loaded: MascotAssets.Loaded) {
        let view = MascotMetalView(
            data: loaded.figure.data, image: loaded.image, world: MascotLayout.world(manifest), gpu: loaded.gpu
        )
        #if canImport(UIKit)
        // Her canvas is her box times the screen scale, capped at 2 (a 3x phone upscales 1.5x).
        view.contentScaleFactor = min(MascotPointerWatch.keyWindow()?.screen.scale ?? 2, 2)
        #else
        pump.view = view
        #endif
        let director = startDirector()
        let painter = MascotLivePainter(
            actor: MascotFigureActor(loaded.figure), sink: view,
            view: MascotWorldRect(x: manifest.viewX, y: manifest.viewY, w: manifest.viewW, h: manifest.viewH),
            box: (Double(box.width), Double(box.height)), now: Self.now()
        )
        painter.displayTime = { [weak pump] in pump?.displayTime }
        view.onFirstPicture = { [weak self] in
            guard let self else { return }
            self.firstDrawMs = (CACurrentMediaTime() - self.created) * 1000
            self.syncWatch()
            self.ready = true
            self.director?.onStage = !self.leaving
            self.onGuidePictureResolved?()
            MascotMeasure.firstPicture(self)
        }
        metal = view
        self.painter = painter
        director.attach(painter, staging: loaded.staging)
        if guided {
            if view.renderer == nil { onGuidePictureResolved?() }
            MascotMeasure.started(self)
            return
        }
        // Every interaction keeps her idle line away (the listeners only store a time).
        watch.moved = { [weak self] p in
            self?.pointer(p)
            self?.director?.interacted()
        }
        // One source for finger drags and momentum. Pointer events only update gaze.
        MascotScrollActivity.onScroll = { [weak director] in director?.scrolled() }
        watch.pressed = { [weak self] in
            self?.director?.press()
            self?.director?.interacted()
        }
        watch.interacted = { [weak self] in self?.director?.interacted() }
        syncWatch()
        MascotMeasure.started(self)
    }

    /// Her voice, bubble and battle call; her figure joins when it has loaded (`attach`).
    @discardableResult
    private func startDirector() -> MascotDirector {
        if let director { return director }
        let director = MascotDirector(
            manifest: manifest, staging: nil, base: folder, clock: Self.now, wake: pump, voice: voice,
            cueVoice: cueVoice, idleWake: guided ? nil : idlePump, guided: guided
        )
        director.silenced = { MascotAudioVoice.silenced }
        director.translate = { LocalizationManager.shared.t($0) }
        director.locale = want.locale
        director.setVoice(want.voice)
        director.setReducedMotion(want.reducedMotion)
        director.setPaused(want.paused)
        director.onStage = false
        director.leaving = leaving
        connect(director)
        guard !guided else { return director }
        battleEdits = setup.$battle.combineLatest(setup.$timeZoneId)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.armCall() }
        // A sync round or a calibration edit moves the synced clock: the alarm re-aims.
        realigns = NotificationCenter.default.publisher(for: SharedRemoteClock.didRealign)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.alarm.realign() }
        return director
    }

    /// Both handoffs run synchronously on the main actor, even if the setup
    /// window has no focus or its next frame is still pending.
    func connect(_ director: MascotDirector) {
        self.director = director
        guard !guided else { return }
        #if os(macOS)
        playback = MacPracticeWindow.roundActive.sink { [weak self] active in
            guard let self, practicing != active else { return }
            practicing = active
            if active { self.director?.silenceCurrentLine() }
            updateOwnLines()
            armCall()
        }
        let center = NotificationCenter.default
        activity = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification].map { name in
            let active = name == NSApplication.didBecomeActiveNotification
            return center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.appActive = active
                    self.updateOwnLines()
                }
            }
        }
        #endif
        updateOwnLines()
        director.dragging = { [weak setup] in setup?.isDragging ?? false }
        MascotCover.shared.checkNow()
        director.concealed = { [weak self] in
            guard let self else { return false }
            return MascotCover.shared.conceals(MascotLayout.canvas(box))
        }
        covered = (cover ?? MascotCover.shared.$covered.eraseToAnyPublisher()).removeDuplicates().sink { [weak self] on in
            self?.director?.setCovered(on)
        }
        introductions.observe(setup, settings: settings)
        topics = introductions.next.sink { [weak self] topic in
            guard let self else { return }
            guard let topic else {
                self.director?.deferredIntro = nil
                return
            }
            self.director?.deferredIntro = { [weak self] in self?.introduce(topic) }
        }
    }

    private func introduce(_ topic: MascotTopic) {
        guard let director, settings.shown, setup.wizard == nil, introductions.inTime(topic) else { return }
        if !settings.seen.contains(topic) {
            let text = LocalizationManager.shared.t("mascot_intro_\(topic.rawValue)")
            guard director.intro(topic, text: text) else { return }
            settings.markSeen(topic)
        }
        introductions.remove(topic)
    }

    private func pointer(_ p: CGPoint) {
        guard box.width > 0, box.height > 0 else { return }
        director?.pointerMoved(x: Double((p.x - box.minX) / box.width), y: Double((p.y - box.minY) / box.height))
    }

    func update(box: CGRect) {
        self.box = box
        painter?.box = (Double(box.width), Double(box.height))
    }

    /// Her exit fade starts, or she is shown again within it.
    func setLeaving(_ on: Bool) {
        leaving = on
        director?.leaving = on
        if on { director?.endSpeech() }
        director?.onStage = ready && !on
    }

    func setPaused(_ on: Bool) {
        want.paused = on
        if !on {
            load()
            // What opened or closed over her while the screen was away, before she moves again.
            MascotCover.shared.checkNow()
        }
        director?.setPaused(on)
        syncWatch()
        armCall()
    }

    /**
     * The start call at the real battle's start while she is live on the setup screen
     * (voiceRules: the moment is the battle start on the synced clock; callAllowed is
     * checked when it is due). Re-armed on every battle-time / zone edit and return,
     * re-aimed whenever the synced clock moves (MascotCallAlarm).
     */
    private func armCall() {
        alarm.cancel()
        guard !guided, !practicing, let d = director, !d.paused, let battleTime = setup.composedBattleTime else { return }
        let clock = SharedRemoteClock.shared
        let timeline = SessionTimeline.cached(battleTime: battleTime, timeZoneId: setup.timeZoneId)
        let at = timeline.battleStartUtcMs(nowUtcMs: clock.displayNowUtcMs())
        alarm.arm(at: at, lateMs: Self.callLateMs) { [weak self] in
            guard let self, let d = self.director else { return }
            Self.sayCall(d, quiet: self.quiet, silenced: MascotAudioVoice.silenced, realSurface: Self.realSurfaceUp,
                         day: MascotVoiceRules.localDayNumber(MascotMeasure.now()))
        }
    }

    /// The call's instant: callAllowed with the real surface read now, then her call. `quiet`:
    /// a Mac practice round runs or the Mac app is not focused (read at the call: the setup
    /// window can stay visible beside the game).
    static func sayCall(_ d: MascotDirector, quiet: Bool, silenced: Bool, realSurface: () -> Bool, day: Int64) {
        guard MascotVoiceRules.callAllowed(
            foreground: !d.paused && !quiet, voice: d.voiceOn, silenced: silenced,
            realSurface: realSurface(), realPhase: .BATTLE
        ) else { return }
        d.call(day: day)
    }

    /// A timer surface is up right now, read at the call's instant (the presence that hides
    /// her follows the iOS cover check only twice a second).
    private static func realSurfaceUp() -> Bool {
        #if os(iOS)
        return MascotCover.shared.checkNow()
        #else
        return MacOverlayController.shared.isShowing
        #endif
    }

    private func updateOwnLines() {
        director?.ownLines = !quiet
    }

    func setReducedMotion(_ on: Bool) {
        want.reducedMotion = on
        director?.setReducedMotion(on)
        syncWatch()
    }

    func setVoice(_ on: Bool) {
        want.voice = on
        director?.setVoice(on)
    }

    func setLocale(_ id: String) {
        want.locale = id
        director?.locale = id
    }

    private func syncWatch() {
        let want = !guided && metal != nil && !(director?.paused ?? true)
        guard want != watching else { return }
        if want {
            // Another window can be key by the time her assets arrive (or multi-window on iPad).
            // The first picture retries once the Metal view has a window.
            watching = watch.install(in: metal?.window)
        } else {
            watch.remove()
            watching = false
        }
    }

    /// She is gone: every object of hers is released now.
    func dispose() {
        if let loading {
            loading.cancel()
            shared.release()
        }
        loading = nil
        mounted = false
        covered = nil
        topics = nil
        playback = nil
        #if os(macOS)
        activity.forEach(NotificationCenter.default.removeObserver)
        activity = []
        #endif
        battleEdits = nil
        realigns = nil
        alarm.cancel()
        cueVoice.stop()
        watch.remove()
        watching = false
        if !guided { MascotScrollActivity.onScroll = nil }
        director?.detach()
        pump.invalidate()
        idlePump.invalidate()
        voice.stop()
        onGuidePictureResolved = nil
        metal?.onFirstPicture = nil
        metal?.release()
        metal = nil
        painter = nil
        director = nil
        ready = false
        MascotMeasure.stopped()
    }
}

/// The stateful stage while she is present.
struct MascotLiveStage: View {
    let manifest: MascotManifest
    let folder: URL
    let model: TimerAppModel
    let window: CGSize
    let box: CGRect
    let slipLeft: CGFloat
    let slipTop: CGFloat
    let paused: Bool
    let leaving: Bool
    let reducedMotion: Bool
    @StateObject private var stage: MascotStageModel
    @ObservedObject private var settings = MascotSettings.shared
    @ObservedObject private var localization = LocalizationManager.shared

    init(
        manifest: MascotManifest, folder: URL, model: TimerAppModel, introductions: MascotIntroQueue,
        window: CGSize, box: CGRect, slipLeft: CGFloat, slipTop: CGFloat,
        paused: Bool, leaving: Bool, reducedMotion: Bool
    ) {
        self.manifest = manifest
        self.folder = folder
        self.model = model
        self.window = window
        self.box = box
        self.slipLeft = slipLeft
        self.slipTop = slipTop
        self.paused = paused
        self.leaving = leaving
        self.reducedMotion = reducedMotion
        _stage = StateObject(wrappedValue: MascotStageModel(manifest: manifest, folder: folder, setup: model, introductions: introductions))
    }

    #if DEBUG
    @Environment(\.mascotSetupProbe) private var probe
    #endif

    var body: some View {
        #if DEBUG
        let _ = probe?(.stage)
        #endif
        // A ZStack with a fixed child: an empty Group never appears (no onAppear, no load).
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            if let director = stage.director {
                MascotStageLayout(
                    manifest: manifest, window: window, box: box, slipLeft: slipLeft, slipTop: slipTop, shown: stage.ready && !leaving,
                    reducedMotion: reducedMotion, director: director,
                    poseHit: stage.metal.map { metal in { pt, size in metal.hitTestPose(pointInCanvas: pt, canvasSize: size) } },
                    figure: { if let metal = stage.metal { MascotFigureHost(view: metal) } },
                    tap: { x, y in director.tap(x: x, y: y) },
                    voice: settings.voice, onVoice: { settings.setVoice($0) }
                )
            }
        }
        .onAppear {
            stage.start(
                box: box, paused: paused, reducedMotion: reducedMotion, voice: settings.voice,
                locale: localization.locale.rawValue
            )
        }
        .onDisappear { stage.dispose() }
        .modifier(MascotOnChange(value: paused) { stage.setPaused($0) })
        .modifier(MascotOnChange(value: reducedMotion) { stage.setReducedMotion($0) })
        .modifier(MascotOnChange(value: settings.voice) { stage.setVoice($0) })
        .modifier(MascotOnChange(value: localization.locale) { stage.setLocale($0.rawValue) })
        .modifier(MascotOnChange(value: box) { stage.update(box: $0) })
        .modifier(MascotOnChange(value: leaving) { stage.setLeaving($0) })
    }
}

// MARK: - What she looks like on the screen

/// Position the figure, tap target and bubble without storing state so a still
/// picture can replace the Metal view in a snapshot.
struct MascotStageLayout<Figure: View>: View {
    let manifest: MascotManifest
    let window: CGSize
    let box: CGRect
    /// Her slip's left limit (beside the wide column: the side column's edge).
    var slipLeft: CGFloat = MascotLayout.slipLeft
    /// Her slip's top limit (the safe area's; beside the wide column: the preview's bottom).
    var slipTop: CGFloat = 0
    /// Drawn (her first picture is up) and not leaving: the arrival / exit fade.
    let shown: Bool
    let reducedMotion: Bool
    @Environment(\.setupDockFrame) private var dock
    private var dockFrame: CGRect { dock.wrappedValue }
    private var slipFoot: CGFloat { SetupDockPlacement.slipFoot(box, over: dockFrame, left: slipLeft) }
    @ObservedObject var director: MascotDirector
    var poseHit: ((CGPoint, CGSize) -> Bool)? = nil
    @ViewBuilder let figure: () -> Figure
    let tap: (Double, Double) -> Void
    let voice: Bool
    let onVoice: (Bool) -> Void
    @ObservedObject private var localization = LocalizationManager.shared
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.colorScheme) private var colorScheme

    private var palette: SetupPalette {
        let dark: Bool
        switch theme.mode {
        case .light: dark = false
        case .dark: dark = true
        case .system: dark = colorScheme == .dark
        }
        return SetupPalette(isDark: dark)
    }

    var body: some View {
        let canvas = MascotLayout.canvas(box)
        ZStack(alignment: .topLeading) {
            figure()
                .frame(width: canvas.width, height: canvas.height)
                .allowsHitTesting(false)
                .offset(x: canvas.minX, y: canvas.minY)
                .opacity(shown ? 1 : 0)
                // Her arrival is a fade only (no slide); her exit fades in 280 ms.
                .animation(reducedMotion ? nil : .easeOut(duration: shown ? 0.22 : 0.28), value: shown)
            if shown {
                #if canImport(UIKit)
                // On iOS, touches on her opaque silhouette are intercepted by
                // `MascotTapThrough`'s scroll-aware `SilhouetteTapRecognizer` so
                // taps never click through to buttons behind her while vertical
                // drags over her body still drive 120 Hz UIScrollView scrolling.
                Rectangle()
                    .fill(Color.clear)
                    .frame(width: box.width, height: box.height)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel(localization.t("mascot_aria"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { tap(0.5, 0.5) }
                    .offset(x: box.minX, y: box.minY)
                #else
                // Exact posed hit target over her full canvas (including overhang):
                // clicks on what she is drawn doing land on her (never clicking through
                // to controls behind her), while empty space passes through and
                // `scrollWheel` forwards to the underlying NSScrollView.
                MascotSilhouetteHitView(
                    manifest: manifest,
                    boxInCanvas: box.offsetBy(dx: -canvas.minX, dy: -canvas.minY),
                    excluded: dockFrame.offsetBy(dx: -canvas.minX, dy: -canvas.minY),
                    poseHit: poseHit,
                    tap: tap
                )
                    .frame(width: canvas.width, height: canvas.height)
                    .accessibilityElement()
                    .accessibilityLabel(localization.t("mascot_aria"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { tap(0.5, 0.5) }
                    .offset(x: canvas.minX, y: canvas.minY)
                #endif
            }
            if let text = director.bubble {
                let right = box.minX + box.width * 0.2
                MascotFittedBubble(
                    // Japanese and Chinese lines break between phrases only.
                    text: Phrases.phrased(text, tag: localization.locale.rawValue), typed: director.typed, available: right - slipLeft,
                    palette: palette, onClose: { director.endSpeech() }
                )
                    .uiLanguage(localization.locale)
                    .transition(reducedMotion ? .identity : .opacity.combined(with: .offset(y: 4)))
                    .frame(
                        width: right, height: max(0, slipFoot - slipTop),
                        alignment: .bottomTrailing
                    )
                    .offset(y: slipTop)
                MascotControls(
                    voice: voice, onVoice: onVoice, onClose: { director.endSpeech() }, palette: palette,
                    voiceLabel: localization.t("mascot_voice_label"), closeLabel: localization.t("mascot_bubble_close")
                )
                .offset(x: MascotLayout.controls(box).minX + 4, y: MascotLayout.controls(box).minY + 4)
                .transition(reducedMotion ? .identity : .opacity)
            }
        }
        .frame(width: window.width, height: window.height, alignment: .topLeading)
        .onAppear { register(shown) }
        .modifier(MascotOnChange(value: shown) { register($0) })
        .modifier(MascotOnChange(value: box) { _ in register(shown) })
        .modifier(MascotOnChange(value: dockFrame) { _ in register(shown) })
        .modifier(MascotOnChange(value: director.bubble != nil) { _ in register(shown) })
        .onDisappear { MascotTaps.shared.target = nil }
    }

    private func register(_ on: Bool) {
        guard on else {
            MascotTaps.shared.target = nil
            return
        }
        // Exclude her own voice/close controls and speech bubble whenever her bubble
        // is visible so tapping them never gets intercepted as a silhouette tap on iOS.
        let excluded: [CGRect] = director.bubble == nil ? [] : [
            MascotLayout.controls(box),
            CGRect(
                x: slipLeft, y: 0,
                width: max(0, box.minX + box.width * 0.2 - slipLeft + 4),
                height: slipFoot + 4
            ),
        ]
        MascotTaps.shared.target = MascotTaps.Target(
            box: box, canvas: MascotLayout.canvas(box), manifest: manifest,
            excluded: excluded, dock: dockFrame, poseHit: poseHit, tap: tap
        )
    }
}

/**
 * Shared silhouette hit-geometry helper for Nanaho's box (window points).
 */
@MainActor
final class MascotTaps {
    static let shared = MascotTaps()

    struct Target {
        let box: CGRect
        let canvas: CGRect
        let manifest: MascotManifest
        let excluded: [CGRect]
        let poseHit: ((CGPoint, CGSize) -> Bool)?
        let tap: (Double, Double) -> Void

        init(box: CGRect, canvas: CGRect? = nil, manifest: MascotManifest, excluded: [CGRect] = [], dock: CGRect = .zero,
             poseHit: ((CGPoint, CGSize) -> Bool)? = nil, tap: @escaping (Double, Double) -> Void) {
            self.box = box
            self.canvas = canvas ?? box
            self.manifest = manifest
            self.excluded = dock.isEmpty ? excluded : excluded + [dock]
            self.poseHit = poseHit
            self.tap = tap
        }
    }

    var target: Target?

    /// A press at `point` (global / window points): her line when it lands on her posed figure
    /// and outside her own bubble controls.
    @discardableResult
    func pressed(at point: CGPoint) -> Bool {
        guard let t = target, let f = Self.hit(point, target: t) else { return false }
        t.tap(f.x, f.y)
        return true
    }

    /// `point` as fractions of her box when it lands on her posed figure (including canvas overhang)
    /// and outside `target.excluded`.
    static func hit(_ point: CGPoint, target: Target) -> (x: Double, y: Double)? {
        if target.excluded.contains(where: { $0.contains(point) }) { return nil }
        if let poseHit = target.poseHit {
            let canvas = target.canvas
            guard canvas.width > 0, canvas.height > 0, canvas.contains(point) else { return nil }
            let local = CGPoint(x: point.x - canvas.minX, y: point.y - canvas.minY)
            guard poseHit(local, canvas.size) else { return nil }
            guard target.box.width > 0, target.box.height > 0 else { return (0.5, 0.5) }
            let fx = min(1, max(0, Double((point.x - target.box.minX) / target.box.width)))
            let fy = min(1, max(0, Double((point.y - target.box.minY) / target.box.height)))
            return (fx, fy)
        }
        return Self.hit(point, box: target.box, manifest: target.manifest, excluded: target.excluded)
    }

    /// `point` as fractions of her box when it is on her silhouette (and not inside `excluded`).
    static func hit(
        _ point: CGPoint, box: CGRect, manifest: MascotManifest, excluded: [CGRect] = []
    ) -> (x: Double, y: Double)? {
        guard box.width > 0, box.height > 0, box.contains(point) else { return nil }
        if excluded.contains(where: { $0.contains(point) }) { return nil }
        let fx = Double((point.x - box.minX) / box.width)
        let fy = Double((point.y - box.minY) / box.height)
        return manifest.hits(fx: fx, fy: fy) ? (fx, fy) : nil
    }
}

private struct MascotRoomKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private extension EnvironmentValues {
    var mascotRoom: CGFloat {
        get { self[MascotRoomKey.self] }
        set { self[MascotRoomKey.self] = newValue }
    }
}

/// A bottom safe-area inset lets the rows scroll behind it on Mac but
/// excludes that entire band from clicks, even when the inset is clear.
struct MascotScrollPadding: ViewModifier {
    @Environment(\.mascotRoom) private var room

    func body(content: Content) -> some View {
        content.padding(.bottom, room)
    }
}

/// Supplies bottom scroll clearance so users can scroll bottom controls above Nanaho.
/// On iOS, also installs a scroll-aware silhouette tap interceptor on the setup content
/// so taps on Nanaho's opaque body never click through to controls behind her while
/// vertical drags still scroll smoothly at 120 Hz.
struct MascotTapThrough: ViewModifier {
    var room: CGFloat = 0
    var enabled = true

    func body(content: Content) -> some View {
        #if canImport(UIKit)
        content
            .environment(\.mascotRoom, room)
            .background {
                if enabled { MascotScrollAwareTapInstaller().frame(width: 0, height: 0).accessibilityHidden(true) }
            }
        #else
        content.environment(\.mascotRoom, room)
        #endif
    }
}

#if canImport(UIKit)
/// Marker for passive window-level gesture recognizers (gaze watcher, keyboard dismissal)
/// that must run simultaneously with ``SilhouetteTapRecognizer`` without being prevented.
protocol MascotPassiveRecognizer {}

/// Installs ``SilhouetteTapRecognizer`` onto the setup screen's root hosting view
/// (`UIHostingController.view`), which is always user-interaction-enabled, spans the
/// full screen (including safe areas and the wide iPad side column), sits above the
/// `UIScrollView` and all setup controls, and never receives touches from presented
/// sheets, covers, popovers, or alerts.
private struct MascotScrollAwareTapInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host() }
    func updateUIView(_ uiView: Host, context: Context) { uiView.attachIfNeeded() }
    static func dismantleUIView(_ uiView: Host, coordinator: ()) { uiView.detach() }

    final class Host: UIView {
        private var recognizer: SilhouetteTapRecognizer?
        private weak var attachedView: UIView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                detach()
            } else {
                attachIfNeeded()
            }
        }

        func attachIfNeeded() {
            guard window != nil, let root = hostingRootView() else { return }
            if recognizer != nil, attachedView === root { return }
            detach()
            let gr = SilhouetteTapRecognizer()
            root.addGestureRecognizer(gr)
            recognizer = gr
            attachedView = root
        }

        private func hostingRootView() -> UIView? {
            var responder: UIResponder? = self
            while let next = responder?.next {
                if let vc = next as? UIViewController { return vc.view }
                responder = next
            }
            return window?.rootViewController?.view ?? window
        }

        func detach() {
            if let gr = recognizer { attachedView?.removeGestureRecognizer(gr) }
            recognizer = nil
            attachedView = nil
        }

        deinit {
            if let gr = recognizer, let v = attachedView {
                Task { @MainActor in v.removeGestureRecognizer(gr) }
            }
        }
    }
}

/// Intercepts taps ONLY inside Nanaho's opaque silhouette (`MascotTaps.shared.target`),
/// blocking buttons/switches underneath from receiving `touchesBegan`, while allowing
/// `UIPanGestureRecognizer` (scroll views) and passive watchers to run simultaneously.
final class SilhouetteTapRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private var startPoint: CGPoint?
    private weak var tracked: UITouch?
    private var acceptedHit: (x: Double, y: Double, tap: (Double, Double) -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        delaysTouchesBegan = true
        cancelsTouchesInView = true
        delegate = self
    }

    convenience init() { self.init(target: nil, action: nil) }

    private func isExempt(_ other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer || other is MascotPassiveRecognizer
    }

    /// Window points, the space of ``MascotTaps/Target/box``: the hosting root view can sit
    /// offset or transformed in its window (a sheet's scaled presenter, a stale inset), and
    /// a point in its own space then hit a row above or below the one under the finger.
    private func location(of touch: UITouch) -> CGPoint? {
        guard let space = touch.window ?? view else { return nil }
        return touch.location(in: space)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard tracked == nil, let p = location(of: touch), let t = MascotTaps.shared.target,
              let hit = MascotTaps.hit(p, target: t) else { return false }
        acceptedHit = (hit.x, hit.y, t.tap)
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        isExempt(otherGestureRecognizer)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        !isExempt(otherGestureRecognizer)
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        !isExempt(preventedGestureRecognizer)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, let touch = touches.first, let p = location(of: touch) else {
            acceptedHit = nil
            state = .failed
            return
        }
        if acceptedHit == nil, let t = MascotTaps.shared.target, let hit = MascotTaps.hit(p, target: t) {
            acceptedHit = (hit.x, hit.y, t.tap)
        }
        guard acceptedHit != nil else {
            state = .failed
            return
        }
        tracked = touch
        startPoint = p
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch), let start = startPoint, let p = location(of: touch) else { return }
        if hypot(p.x - start.x, p.y - start.y) > 10 {
            tracked = nil
            startPoint = nil
            acceptedHit = nil
            state = .failed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch), let hit = acceptedHit else {
            tracked = nil
            startPoint = nil
            acceptedHit = nil
            state = .failed
            return
        }
        tracked = nil
        startPoint = nil
        acceptedHit = nil
        if MascotTaps.shared.target != nil {
            hit.tap(hit.x, hit.y)
        }
        state = .recognized
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        tracked = nil
        startPoint = nil
        acceptedHit = nil
        state = .cancelled
    }

    override func reset() {
        super.reset()
        tracked = nil
        startPoint = nil
        acceptedHit = nil
    }
}
#else
/// Transparent NSView that intercepts clicks ONLY inside Nanaho's posed figure
/// (tested at the event against the current mesh + texture alpha, including
/// canvas overhang), preventing clicks from passing through her to buttons behind.
struct MascotSilhouetteHitView: NSViewRepresentable {
    let manifest: MascotManifest
    var boxInCanvas: CGRect = .zero
    var excluded: CGRect = .zero
    var poseHit: ((CGPoint, CGSize) -> Bool)? = nil
    let tap: (Double, Double) -> Void

    func makeNSView(context: Context) -> SilhouetteView {
        SilhouetteView(manifest: manifest, boxInCanvas: boxInCanvas, poseHit: poseHit, onTap: tap)
    }

    func updateNSView(_ nsView: SilhouetteView, context: Context) {
        nsView.manifest = manifest
        nsView.boxInCanvas = boxInCanvas
        nsView.excluded = excluded
        nsView.poseHit = poseHit
        nsView.onTap = tap
    }

    final class SilhouetteView: NSView {
        var manifest: MascotManifest
        var boxInCanvas: CGRect
        var excluded: CGRect = .zero
        var poseHit: ((CGPoint, CGSize) -> Bool)?
        var onTap: (Double, Double) -> Void
        private var downPoint: NSPoint?

        override var isFlipped: Bool { true }

        init(manifest: MascotManifest, boxInCanvas: CGRect = .zero,
             poseHit: ((CGPoint, CGSize) -> Bool)? = nil, onTap: @escaping (Double, Double) -> Void) {
            self.manifest = manifest
            self.boxInCanvas = boxInCanvas
            self.poseHit = poseHit
            self.onTap = onTap
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        private func boxRect() -> CGRect {
            boxInCanvas.width > 0 && boxInCanvas.height > 0 ? boxInCanvas : bounds
        }

        private func hits(_ local: NSPoint) -> Bool {
            guard bounds.width > 0, bounds.height > 0, bounds.contains(local), !excluded.contains(local) else { return false }
            if let poseHit {
                return poseHit(local, bounds.size)
            }
            let box = boxRect()
            guard box.contains(local) else { return false }
            let fx = Double((local.x - box.minX) / box.width)
            let fy = Double((local.y - box.minY) / box.height)
            return manifest.hits(fx: fx, fy: fy)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            return hits(local) ? self : nil
        }

        override func mouseDown(with event: NSEvent) {
            downPoint = convert(event.locationInWindow, from: nil)
        }

        override func mouseUp(with event: NSEvent) {
            defer { downPoint = nil }
            guard let start = downPoint, bounds.width > 0, bounds.height > 0 else { return }
            let end = convert(event.locationInWindow, from: nil)
            guard hypot(end.x - start.x, end.y - start.y) <= 8, hits(end) else { return }
            let box = boxRect()
            let fx = min(1, max(0, Double((end.x - box.minX) / max(1, box.width))))
            let fy = min(1, max(0, Double((end.y - box.minY) / max(1, box.height))))
            onTap(fx, fy)
        }

        override func scrollWheel(with event: NSEvent) {
            guard let scroll = scrollTarget(at: event.locationInWindow, starts: event.phase == .began) else {
                return super.scrollWheel(with: event)
            }
            scroll.scrollWheel(with: event)
        }

        /// The page under her, found when a gesture starts and kept for the events that follow:
        /// a walk of the window's whole view tree on each one cost her and the page frames.
        func scrollTarget(at point: NSPoint, starts: Bool) -> NSScrollView? {
            if !starts, let page, page.window === window, page.bounds.contains(page.convert(point, from: nil)) { return page }
            page = window?.contentView.flatMap { Self.scrollView(in: $0, at: point) }
            walks += 1
            return page
        }

        private weak var page: NSScrollView?
        /// Number of view-tree searches during scrolling.
        private(set) var walks = 0

        private static func scrollView(in root: NSView, at windowPoint: NSPoint) -> NSScrollView? {
            if let sv = root as? NSScrollView {
                let local = sv.convert(windowPoint, from: nil)
                if sv.bounds.contains(local) { return sv }
            }
            for child in root.subviews.reversed() {
                if let found = scrollView(in: child, at: windowPoint) { return found }
            }
            return nil
        }
    }
}
#endif

/// Her slip at the user's text size while it fits the height it is given, else at the
/// largest step below that does: at accessibility sizes a long line grew past the top of the screen.
struct MascotFittedBubble: View {
    let text: String
    let typed: MascotTyped
    let available: CGFloat
    let palette: SetupPalette
    let onClose: () -> Void
    static let steps: [DynamicTypeSize] = [.accessibility5, .accessibility3, .accessibility1, .xxLarge, .large, .xSmall]

    var body: some View {
        ViewThatFits(in: .vertical) {
            ForEach(Self.steps, id: \.self) { step in
                MascotBubble(text: text, typed: typed, available: available, palette: palette, onClose: onClose)
                    .dynamicTypeSize(...step)
            }
            // No room even for the smallest: her voice alone, never a slip over the edge.
            Color.clear.frame(width: 0, height: 0)
        }
    }
}

/**
 * Her slip beside her head (the desktop stage's slip): a raised surface with a hairline,
 * no tail, its right edge at 0.2 of her box and its foot at 0.24 of it; as wide as its
 * longest line once the lines are balanced (at most 264 pt); a tap on it closes the line.
 */
struct MascotBubble: View {
    let text: String
    /// Characters shown (her line types out): the rest is laid out, transparent, so nothing moves.
    let typed: MascotTyped
    let available: CGFloat
    let palette: SetupPalette
    let onClose: () -> Void

    static let maxWidth: CGFloat = 264
    static let padding = EdgeInsets(top: 8, leading: 12, bottom: 9, trailing: 12)
    static let baseSize: CGFloat = 13.5
    /// Line height 1.55 over the face's own.
    static let lineSpacing: CGFloat = 4

    static func textSize(_ type: DynamicTypeSize) -> CGFloat { UIFaces.scaled(baseSize, relativeTo: .footnote, dynamicTypeSize: type) }

    /// CJK lines are set 0.04 em apart.
    static func tracking(_ locale: AppLocale, size: CGFloat) -> CGFloat { locale == .english ? 0 : 0.04 * size }

    /// The whole line, the part not yet shown transparent (VoiceOver reads it whole).
    /// `count` is in the words themselves: the joiners between them (``Phrases``) are not typed.
    static func typedText(_ text: String, _ count: Int) -> AttributedString {
        var a = AttributedString(text)
        let cut = Phrases.cut(text, count)
        let u = text.utf16
        if cut < u.count, let i = String.Index(u.index(u.startIndex, offsetBy: cut), within: text),
           let lo = AttributedString.Index(i, within: a) {
            a[lo...].foregroundColor = .clear
        }
        return a
    }

    var body: some View {
        BalancedSlip(width: min(available, Self.maxWidth) - Self.padding.leading - Self.padding.trailing) {
            MascotSlipText(text: text, typed: typed, ink: palette.ink)
        }
            .padding(Self.padding)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(palette.isDark ? palette.surf2 : palette.surf)
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(palette.line, lineWidth: 1))
                    .shadow(color: palette.popShadow, radius: 10, y: 8)
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: onClose)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(LocalizationManager.shared.t("mascot_bubble_close"))
            .accessibilityIdentifier("mascot_slip")
    }
}

/// Find the narrowest width that preserves the line count. Ask the drawn
/// Text itself: Core Text and SwiftUI break tracked CJK punctuation differently.
struct BalancedSlip: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let text = subviews[0]
        let limit = width
        let ideal = text.sizeThatFits(.unspecified)
        guard limit.isFinite else { return ideal }
        guard limit > 0 else {
            return CGSize(width: 0, height: text.sizeThatFits(ProposedViewSize(width: 0, height: nil)).height)
        }
        if ideal.width <= limit { return ideal }
        let targetHeight = text.sizeThatFits(ProposedViewSize(width: limit, height: nil)).height
        let w = Self.narrowestWidth(limit: limit, targetHeight: targetHeight) { w in
            text.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
        }
        return CGSize(width: w, height: targetHeight)
    }

    /// Binary search for the narrowest width in `0...limit` whose wrapped height stays at or
    /// below `targetHeight`. Advances past `lo` whenever `floor((lo + hi) / 2) == lo` on a
    /// fractional `limit` so the loop always terminates.
    static func narrowestWidth(limit: CGFloat, targetHeight: CGFloat, height: (CGFloat) -> CGFloat) -> CGFloat {
        guard limit.isFinite, limit > 0 else { return 0 }
        var lo: CGFloat = 0, hi = limit
        while hi - lo > 1 {
            let candidate = ((lo + hi) / 2).rounded(.down)
            let mid = candidate > lo ? candidate : lo + 1
            if mid <= lo || mid >= hi { break }
            if height(mid) > targetHeight { lo = mid } else { hi = mid }
        }
        return hi
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The slip's words: the only part that follows the typing (one update per character).
struct MascotSlipText: View {
    let text: String
    @ObservedObject var typed: MascotTyped
    let ink: Color
    @Environment(\.uiLocale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(MascotBubble.typedText(text, typed.count))
            .uiText(MascotBubble.baseSize, bold: true, relativeTo: .footnote)
            .tracking(MascotBubble.tracking(locale, size: MascotBubble.textSize(dynamicTypeSize)))
            .lineSpacing(MascotBubble.lineSpacing)
            .foregroundStyle(ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Phrases.plain(text))
    }
}

/// Her voice and close buttons: quiet 18 pt icons with a soft halo, one above the other
/// beside her head, each a 32 pt target.
struct MascotControls: View {
    let voice: Bool
    let onVoice: (Bool) -> Void
    let onClose: () -> Void
    let palette: SetupPalette
    let voiceLabel: String
    let closeLabel: String

    var body: some View {
        AdaptiveGlassGroup(spacing: 2, isDark: palette.isDark) {
            VStack(spacing: 0) {
                Button { onVoice(!voice) } label: { MascotCtlIcon(kind: voice ? .voiceOn : .voiceOff, palette: palette) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(voiceLabel)
                    .accessibilityAddTraits(voice ? .isSelected : [])
                    .accessibilityIdentifier("mascot_voice")
                Button(action: onClose) { MascotCtlIcon(kind: .close, palette: palette) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(closeLabel)
                    .accessibilityIdentifier("mascot_close")
            }
        }
    }
}

/// One control icon (the web stage's 16-unit glyphs, stroke 1.6), its halo in the surface colour.
struct MascotCtlIcon: View {
    enum Kind { case voiceOn, voiceOff, close }
    let kind: Kind
    let palette: SetupPalette

    /// speaker `M2.5 6h2.6L8.6 3v10L5.1 10H2.5Z`
    private static let speaker: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 2.5, y: 6))
        p.addLine(to: CGPoint(x: 5.1, y: 6))
        p.addLine(to: CGPoint(x: 8.6, y: 3))
        p.addLine(to: CGPoint(x: 8.6, y: 13))
        p.addLine(to: CGPoint(x: 5.1, y: 10))
        p.addLine(to: CGPoint(x: 2.5, y: 10))
        p.closeSubpath()
        return p
    }()

    /// waves `M10.9 5.7c.7.6 1.1 1.4 1.1 2.3s-.4 1.7-1.1 2.3M12.7 3.9c1.2 1.1 1.9 2.5 1.9 4.1s-.7 3-1.9 4.1`
    private static let waves: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 10.9, y: 5.7))
        p.addCurve(to: CGPoint(x: 12.0, y: 8.0), control1: CGPoint(x: 11.6, y: 6.3), control2: CGPoint(x: 12.0, y: 7.1))
        p.addCurve(to: CGPoint(x: 10.9, y: 10.3), control1: CGPoint(x: 12.0, y: 8.9), control2: CGPoint(x: 11.6, y: 9.7))
        p.move(to: CGPoint(x: 12.7, y: 3.9))
        p.addCurve(to: CGPoint(x: 14.6, y: 8.0), control1: CGPoint(x: 13.9, y: 5.0), control2: CGPoint(x: 14.6, y: 6.4))
        p.addCurve(to: CGPoint(x: 12.7, y: 12.1), control1: CGPoint(x: 14.6, y: 9.6), control2: CGPoint(x: 13.9, y: 11.0))
        return p
    }()

    /// muted `m10.6 6 3.8 4M14.4 6l-3.8 4`
    private static let muted: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 10.6, y: 6))
        p.addLine(to: CGPoint(x: 14.4, y: 10))
        p.move(to: CGPoint(x: 14.4, y: 6))
        p.addLine(to: CGPoint(x: 10.6, y: 10))
        return p
    }()

    /// close `m4 4 8 8M12 4l-8 8`
    private static let cross: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 4, y: 4))
        p.addLine(to: CGPoint(x: 12, y: 12))
        p.move(to: CGPoint(x: 12, y: 4))
        p.addLine(to: CGPoint(x: 4, y: 12))
        return p
    }()

    var body: some View {
        let ink = palette.ink.opacity(kind == .voiceOff ? 0.6 : 0.8)
        let halo = palette.surf.opacity(0.88)
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 16, y: size.height / 16)
            let fill: Path? = kind == .close ? nil : Self.speaker
            let stroke: Path = kind == .close ? Self.cross : kind == .voiceOn ? Self.waves : Self.muted
            // The halo: three widening passes under the glyph, fading out.
            for (extra, alpha) in [(6.0, 0.3), (4.0, 0.45), (2.0, 0.7)] {
                let style = StrokeStyle(lineWidth: 1.6 + extra, lineCap: .round, lineJoin: .round)
                if let fill { ctx.stroke(fill, with: .color(halo.opacity(alpha)), style: style) }
                ctx.stroke(stroke, with: .color(halo.opacity(alpha)), style: style)
            }
            if let fill { ctx.fill(fill, with: .color(ink)) }
            ctx.stroke(stroke, with: .color(ink), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 18, height: 18)
        .modifier(MascotControlGlass(palette: palette))
        .frame(width: 32, height: 32)
        .contentShape(Rectangle())
    }
}

private struct MascotControlGlass: ViewModifier {
    let palette: SetupPalette
    func body(content: Content) -> some View {
        if #available(iOS 26, macOS 26, *) {
            content.frame(width: 28, height: 28)
                .contentShape(Circle())
                .adaptiveGlass(in: Circle(), isDark: palette.isDark, tint: palette.surf.opacity(0.88))
        } else {
            content
        }
    }
}

// MARK: - The header button

/// Show / hide her (the header, left of the theme picker): a circle at the
/// language button's size, her square icon filling it edge to edge
/// (the circle clips its corners), with their hairline over the art; greyed
/// while she is hidden. A build without her has none.
struct MascotHeaderButton: View {
    let shown: Bool
    let label: String
    let icon: CGImage?
    let action: () -> Void
    @Environment(\.setupPalette) private var palette

    var body: some View {
        Button(action: action) {
            Group {
                if let icon {
                    Image(decorative: icon, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "person.fill")
                        .frame(width: SetupSize.control, height: SetupSize.control)
                        .background(palette.surf2)
                }
            }
            .frame(width: SetupSize.control, height: SetupSize.control)
            .saturation(shown ? 1 : 0)
            .opacity(shown ? 1 : 0.5)
            .headerCircle()
        }
        .setupButton(.glass, in: Circle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(shown ? .isSelected : [])
        .accessibilityIdentifier("mascot_button")
    }
}
