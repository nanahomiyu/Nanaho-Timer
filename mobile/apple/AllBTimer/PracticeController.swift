import Combine
import QuartzCore
import SwiftUI
#if os(iOS)
import AVKit
import UIKit
#else
import AppKit
#endif

/// One instance per earned report. History can unmount the view but leaves
/// this transaction and the original recommendations intact.
@MainActor
final class PracticeReportChanges: ObservableObject {
    struct Calibration: Equatable {
        let before, after: Int64
    }

    @Published private(set) var applied = Set<[Int64]>()
    @Published private(set) var calibration: Calibration?
    @Published private(set) var current: Int64?
    private var subscription: AnyCancellable?
    private var retired = false

    init(model: TimerAppModel? = nil) {
        // A setup edit in a different Mac window supersedes Undo, even if
        // that edit happens while the player is looking at History.
        subscription = model?.$calibrationMs.removeDuplicates().sink { [weak self] value in
            guard let self else { return }
            current = value
            if let calibration, calibration.after != value { clearCalibration() }
        }
    }

    func apply(_ rec: [Int64], recorded: Int64, action: () -> Void) {
        guard !retired, !applied.contains(rec) else { return }
        let before = current ?? recorded
        applied.insert(rec)
        action()
        if rec[0] == Practice.Reco.calibration {
            calibration = Calibration(before: before, after: current ?? rec[1])
        }
    }

    func undo(_ restore: (Int64) -> Void) {
        guard !retired, let calibration, current == nil || current == calibration.after else { return }
        clearCalibration()
        restore(calibration.before)
    }

    private func clearCalibration() {
        calibration = nil
        applied = applied.filter { $0.first != Practice.Reco.calibration }
    }

    func retire() {
        retired = true
        subscription = nil
        calibration = nil
        applied.removeAll()
    }
}

/// What the report screen shows for one finished round.
@MainActor
struct PracticeReportData {
    var round: PracticeStore.Round
    var histogram: [Int32]
    var recommendations: [[Int64]]
    var newBest: Bool
    var windowStartCs: Int
    var windowMs: Int
    var changes = PracticeReportChanges()
}

/// Report actions supplied by the controller.
@MainActor
protocol PracticeReportActions: AnyObject {
    func show(_ next: PracticeController.Screen)
    func startRound()
    func applyCalibration(_ ms: Int64)
    func applyWindowWidth(_ widthMs: Int)
    func applyEffects(_ level: Int)
    func applyHighway(_ approachMs: Int32)
}

/// Battle practice on Apple: a battle-like landscape screen where a
/// second is called and the player taps a card inside their window, then a
/// report with a score and one-tap setting suggestions. Every rule is the
/// Rust core's (docs/core-contracts.md section 14, through ``PracticeRound``).
/// Port of Android's `PracticeActivity`.
///
/// - **Clocks.** Polls and taps use the round's own monotonic clock, pinned at
///   its start (``PracticeRoundTime``), so a sync landing mid-round never steps
///   it and practice works offline; a tap carries its input event's own
///   timestamp mapped onto it. The timer card shows the calibrated display
///   clock on the frame grid, like every live surface.
/// - **Wake loop.** One main-queue one-shot timer sleeps to the core's next
///   wake (capped at 1 s) and is re-armed after every pump and tap.
/// - **Frames.** A `CADisplayLink` runs only while something moves: up to
///   60 fps for motion, 30 for a rest sweep alone. A one-shot
///   wake at the next change (a second, an effect, the next move).
/// - **Timer.** The same card as the live surface (iOS PiP, Mac overlay).
///   On iOS the real Picture in Picture window can float it instead.
/// - **Foreground only**: leaving stops PiP and discards an unfinished round.
///   The report is already saved when the Time banner appears.
@MainActor
final class PracticeController: NSObject, ObservableObject, PracticeRoundListener, PracticeReportActions {
    enum Screen { case intro, home, playing, report, history }

    @Published private(set) var screen: Screen
    /// HOME asked whether to leave: its box is up, and the round stands still behind it.
    @Published private(set) var homeBox = false {
        didSet {
            stage.asking = homeBox
            stage.boxHost.active = homeBox && !portrait
        }
    }
    @Published private(set) var report: PracticeReportData?
    private var historyFrom: Screen = .home
    @Published private(set) var settingsGeneration = 0
    /// Practice is landscape only (the game is never
    /// portrait). A stage taller than wide (iPad Split View / Stage Manager, a
    /// tall Mac window) shows one message over every screen: no round starts,
    /// and a running round stands still (as under the HOME box)
    /// until the stage is landscape again.
    @Published private(set) var portrait = false {
        didSet {
            stage.covered = portrait
            stage.boxHost.active = homeBox && !portrait
        }
    }
    #if os(iOS)
    @Published private(set) var constrained = false

    func updateWindow(window: CGRect, screen: CGRect, pad: Bool) {
        let next = pad && (window.width < screen.width - 1 || window.height < screen.height - 1)
        if next != constrained { constrained = next }
    }
    #else
    let constrained = true
    #endif

    /// Off while the iOS presentation turns into landscape (its first layouts
    /// can still be portrait-sized: the message must not flash on the way in);
    /// `PracticeViewController` arms it once the view has appeared.
    var landscapeGateArmed = true

    /// The web's `isPortrait` (landscape.ts): a square is landscape.
    nonisolated static func isPortrait(_ size: CGSize) -> Bool { size.height > size.width }

    #if os(iOS)
    /// iPhone: whether the window scene itself is landscape (`PracticeViewController`
    /// sets it). A stage can be laid out landscape while the scene still turns, or the
    /// scene can stay upright under a stale layout: a round needs both. nil: the stage's
    /// size alone (iPad windows are resizable).
    var sceneAdmits: (() -> Bool)?
    #endif

    let store: PracticeStore
    let model: TimerAppModel
    let scene = PracticeScene()
    let stage: PracticeStage
    #if os(iOS)
    /// Only the current round's card. AVKit can still be stopping the last one.
    @Published private(set) var pipActive = false
    let pip: PiPTimerController
    let pipSupported: Bool
    /// An already-floating battle PiP card seamlessly borrowed for the current round.
    private weak var adoptedPiP: PiPTimerController?
    private var takeoverID: UUID?
    private var adoptedPiPWatch: AnyCancellable?
    private var stageInWindow: Bool { stage.window != nil }
    /// Counts rounds: a queued start belongs to the round that queued it.
    private var roundGeneration = 0
    /// The round whose card waits for this controller's previous card to give the session
    /// back (still starting or stopping): it floats on the release, never in a later round.
    private(set) var queuedPiP: Int?
    /// The scene remains the timer until AVKit confirms the float.
    private(set) var pipStartPending = false
    #endif
    private(set) lazy var callVoice = MascotPracticeVoice(stage: stage) { [weak self] in
        self?.elapsedNow() ?? .max
    }
    /// Dismisses the practice screen (the view controller sets it).
    var onFinish: (() -> Void)?
    private var finishedPractice = false
    #if os(iOS)
    var clockUse = SharedRemoteClock.shared.use
    var idleHold = IdleTimerHold.shared
    private var clockToken: ClockUse.Token?
    private var wakeToken: IdleTimerHold.Token?
    private(set) var presented = false
    private var backgrounded = false
    private var announcementsSuspended = false

    private func updateClockUse() {
        if !backgrounded && (presented || round != nil) {
            if clockToken == nil { clockToken = clockUse.acquire() }
        } else if let clockToken {
            clockUse.release(clockToken)
            self.clockToken = nil
        }
    }

    func stageDidDisappear() {
        presented = false
        onBackground()
    }
    #endif
    var announceCall: (String) -> Void
    /// Monotonic now, and the synced clock's reading at a monotonic instant.
    private let monoNs: () -> Int64
    private let utcNs: (Int64) -> Int64
    /// Atomic clock snapshot source shared by the frame-grid scheduler, cues,
    /// and PiP producer when running against a snapshot-capable clock (production
    /// ``SharedRemoteClock/shared`` or an injected clock).
    private let snapshotSource: (@Sendable () -> ClockSnapshot)?
    /// Matches ``ClockSnapshot/sourceID`` for rounds created on this controller;
    /// `nil` for callers that supply `monoNs`/`utcNs` closures
    /// from a different monotonic origin.
    private let roundSnapshotSourceID: UInt64?

    private var round: PracticeRound?
    private(set) var roundTime: PracticeRoundTime?
    private var practiceClock: PracticeClock? {
        guard let round, let roundTime else { return nil }
        return PracticeClock(time: roundTime, r0: round.r0)
    }
    private var roundMinutes = PracticeStore.defaultMinutes
    private var roundEffects = PracticeStore.distractionDefault

    private var renderer: TimerFrameRenderer
    private let timerScheduler: FrameGridScheduler
    private var realignObserver: NSObjectProtocol?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()

    private let wakeTimer = DispatchSource.makeTimerSource(queue: .main)
    private let frameWake = DispatchSource.makeTimerSource(queue: .main)
    // CADisplayLink arrived on Mac in 14. The same one-shot wake covers 13.
    private var displayLink: AnyObject?
    private(set) var linkRate: Float = 0
    private var fxWasLive = false
    private var bannerWas = false
    private var reportPending: DispatchWorkItem?
    private var hintPending: DispatchWorkItem?
    /// The round stands still (the HOME box, the landscape message): ``roundTime`` holds, and no
    /// frame, timer or sound is pending.
    private(set) var still = false
    /// The scene's own card is the round's timer (not a floating one).
    private var sceneTimer = false
    let pacing = PracticePacing()

    static let countdownMs: Int64 = 3_000
    static let maxSleepMs: Int64 = 1_000
    static let nsPerMs: Int64 = 1_000_000

    init(
        model: TimerAppModel, store: PracticeStore = PracticeStore(),
        monoNs: (() -> Int64)? = nil,
        utcNs: ((Int64) -> Int64)? = nil,
        clockSnapshot: (@Sendable () -> ClockSnapshot)? = nil,
        clockRevision: (@Sendable () -> UInt64)? = nil,
        timerScheduler: FrameGridScheduler? = nil,
        pipScheduler: FrameGridScheduler? = nil,
    ) {
        self.model = model
        self.store = store
        let shared = SharedRemoteClock.shared
        let snapSource: @Sendable () -> ClockSnapshot
        let revSource: (@Sendable () -> UInt64)?
        if let clockSnapshot {
            let initial = clockSnapshot()
            self.monoNs = monoNs ?? { clockSnapshot().monoNs }
            self.utcNs = utcNs ?? { mono in
                let s = clockSnapshot()
                return s.rawUtcNs + (mono - s.monoNs)
            }
            self.snapshotSource = clockSnapshot
            self.roundSnapshotSourceID = initial.sourceID
            snapSource = clockSnapshot
            revSource = clockRevision
        } else if monoNs == nil && utcNs == nil {
            self.monoNs = { ContinuousMonotonicClock.nowNs() }
            self.utcNs = { shared.utcNs(mono: $0) }
            self.snapshotSource = shared.snapshotSource
            self.roundSnapshotSourceID = shared.sourceID
            snapSource = shared.snapshotSource
            revSource = clockRevision ?? shared.revisionSource
        } else {
            self.monoNs = monoNs ?? { ContinuousMonotonicClock.nowNs() }
            self.utcNs = utcNs ?? { shared.utcNs(mono: $0) }
            self.snapshotSource = nil
            self.roundSnapshotSourceID = nil
            snapSource = shared.snapshotSource
            revSource = clockRevision ?? shared.revisionSource
        }
        self.timerScheduler = timerScheduler ?? FrameGridScheduler(
            label: "practice",
            snapshot: snapSource,
            currentRevision: revSource,
        )
        stage = PracticeStage(scene: scene)
        #if os(iOS)
        announceCall = { UIAccessibility.post(notification: .announcement, argument: $0) }
        pip = PiPTimerController(
            scheduler: pipScheduler ?? FrameGridScheduler(
                label: "practice-pip",
                snapshot: snapSource,
                currentRevision: revSource,
                strict: true,
            )
        )
        pipSupported = pip.isSupported
        #else
        _ = pipScheduler
        announceCall = { [weak stage] in stage?.announce($0) }
        #endif
        let timeline = SessionTimeline(battleTime: "20:00", timeZoneId: "UTC")
        renderer = timeline.makeRenderer(offsetsMs: [], showCentiseconds: true)
        screen = store.introSeen ? .home : .intro
        super.init()
        wakeTimer.setEventHandler { [weak self] in self?.pumpRound() }
        wakeTimer.schedule(deadline: .distantFuture)
        wakeTimer.activate()
        frameWake.setEventHandler { [weak self] in
            self?.onFrame(CACurrentMediaTime())
        }
        frameWake.schedule(deadline: .distantFuture)
        frameWake.activate()
        self.timerScheduler.onGridFrame = { [weak self] frame in self?.renderTimer(frame) }
        stage.onCardDown = { [weak self] slot, ts in self?.onCardDown(slot: slot, timestamp: ts) }
        stage.onHome = { [weak self] in self?.homeTapped() }
        // One answer: the first closes the box, a second finds none.
        let box = stage.boxHost.state
        box.keep = { [weak self] in self?.resumeRound() }
        box.end = { [weak self] in if self?.homeBox == true { self?.endWithReport() } }
        box.quit = { [weak self] in if self?.homeBox == true { self?.quitRound() } }
        stage.onResize = { [weak self] size in self?.stageResized(size) }
        #if os(iOS)
        stage.pipButton.addTarget(self, action: #selector(pipTapped), for: .touchUpInside)
        stage.timerBox.onMoved = { [weak self] place, scale in
            guard let self else { return }
            store.timerPlace = place
            store.timerScalePercent = scale
            hideHint()
        }
        stage.pipAvailable = pipSupported
        stage.defaultPipSize = model.pipCard.size
        stage.pipHost.hostedLayer = pip.sampleBufferDisplayLayer
        pip.$isActive.removeDuplicates().sink { [weak self] active in
            guard let self else { return }
            stage.pipButton.isEnabled = true
            // Ignore own pip events while an already-floating battle PiP is adopted.
            guard adoptedPiP == nil else { return }
            // Teardown already detached the previous round. Its didStop
            // only releases playback, even if Play Again got here first.
            guard round != nil, active != pipActive else { return }
            pipStartPending = false
            pipActive = active
            stage.setPipFloating(active)
            applyText()
            if active { hideHint() }
            // The remembered choice is the player's alone (``pipTapped``, ``pipReturned``): a
            // card AVKit or the round stops is not the player's Stop.
            setSceneTimer(live: !active)
        }.store(in: &cancellables)
        // Runs after `isActive` and `holding` have both cleared (unlike `$isActive`'s willSet):
        // prepares Practice PiP while idle, or launches a queued Start after a fast Quit -> Start.
        PiPTimerController.didStopFloating.sink { [weak self] in
            guard let self, self.stageInWindow else { return }
            if self.round == nil {
                self.queuedPiP = nil
                self.preparePiP()
            } else {
                self.launchQueuedPiP()
            }
        }.store(in: &cancellables)
        // A start that ended without a float (refused, timed out, stopped while pending)
        // gives the session back without a didStop: a queued start goes then.
        PiPTimerController.didReleasePlayback.sink { [weak self] in
            guard let self else { return }
            if !self.pip.holdsPlayback { self.pipStartPending = false }
            self.launchQueuedPiP()
        }.store(in: &cancellables)
        // A cancelled start may materialize after replay. Borrow that window too.
        PiPTimerController.BattleWindow.shared.$returned.sink { [weak self] card in
            guard let self, let card, self.round?.finished == false, self.adoptedPiP == nil,
                  let clock = self.practiceClock else { return }
            self.queuedPiP = nil
            self.adoptFloatingPiP(card, clock: clock)
        }.store(in: &cancellables)
        pip.onRestore = { [weak self] in self?.pipReturned() }
        pip.$startRefused.removeDuplicates().sink { [weak self] refused in
            guard let self, refused else { return }
            stage.pipButton.isEnabled = true
            guard round != nil, !pipActive else { return }
            if pipStartPending {
                // The field card was live throughout the wait.
                pipStartPending = false
                stage.setPipFloating(false)
                showHintIfCountdown()
            }
            setSceneTimer(live: true)
        }.store(in: &cancellables)
        #else
        stage.timerBox.onMoved = { [weak self] place in
            store.overlayPlace = place
            self?.hideHint()
        }
        NotificationCenter.default.publisher(for: MacOverlayPlace.didChange).sink { [weak self] _ in
            self?.stage.timerBox.move(to: store.overlayPlace)
        }.store(in: &cancellables)
        MacOverlayLock.shared.$on.sink { [weak self] on in
            self?.stage.timerBox.locked = on
            if on { self?.hideHint() }
        }.store(in: &cancellables)
        #endif
        LocalizationManager.shared.$locale.sink { [weak self] _ in
            DispatchQueue.main.async { self?.applyText() }
        }.store(in: &cancellables)
        #if os(iOS)
        let motionChanges = NotificationCenter.default.publisher(for: UIAccessibility.reduceMotionStatusDidChangeNotification)
        #else
        let motionChanges = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
        #endif
        motionChanges.sink { [weak self] _ in
            guard let self, self.round != nil else { return }
            self.scene.reducedMotion = self.reducedMotion
            self.requestFrames()
        }.store(in: &cancellables)
        #if os(iOS)
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onBackground() }
        })
        lifecycleObservers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.announcementsSuspended = true }
        })
        // Back in front on the home or report: warm the session again for the next Start.
        lifecycleObservers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.finishedPractice else { return }
                if self.announcementsSuspended {
                    self.pumpRound()
                    self.announcementsSuspended = false
                    if self.scene.callOpen && self.canAnnounce {
                        self.announceCall(String(format: self.t("practice_call_a11y"), self.scene.callLabel))
                    }
                }
                guard self.presented else { return }
                self.pip.reconcileFloating()
                self.backgrounded = false
                self.updateClockUse()
                if self.round == nil, self.screen == .home || self.screen == .report { self.preparePiP() }
            }
        })
        #endif
        applyText()
        warmStage()
        #if DEBUG
        // `-practiceScreen home|intro|history` sets the initial screen.
        // `-practiceDemo` plays rounds from home.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-practiceScreen"), i + 1 < args.count {
            screen = args[i + 1] == "intro" ? .intro : (args[i + 1] == "history" ? .history : .home)
        }
        if PracticeDemoBot.enabled {
            screen = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.startRound() }
        }
        // `-practiceCloseAfter <s>` closes practice after the given delay.
        if let i = args.firstIndex(of: "-practiceCloseAfter"), i + 1 < args.count, let s = Double(args[i + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in self?.finishPractice() }
        }
        #endif
    }

    nonisolated deinit {
        wakeTimer.cancel()
        frameWake.cancel()
        if #available(macOS 14, *) { (displayLink as? CADisplayLink)?.invalidate() }
        timerScheduler.stop()
        if let realignObserver { NotificationCenter.default.removeObserver(realignObserver) }
        for o in lifecycleObservers { NotificationCenter.default.removeObserver(o) }
        #if os(iOS)
        // A warm session this controller kept goes back once it is gone (the table is weak).
        Task { @MainActor [clockUse, idleHold, clockToken, wakeToken, weak adoptedPiP, takeoverID] in
            if let takeoverID { adoptedPiP?.endPracticeTakeover(id: takeoverID) }
            if let clockToken { clockUse.release(clockToken) }
            if let wakeToken { idleHold.release(wakeToken) }
            PiPTimerController.settleSession()
        }
        #endif
    }

    private func t(_ key: String) -> String { LocalizationManager.shared.t(key) }

    private func applyText() {
        #if os(iOS)
        let pipLabel = t(pipActive ? "pip_stop_floating" : "pip_start_floating")
        #else
        let pipLabel = ""
        #endif
        PracticeText.locale = LocalizationManager.shared.locale
        stage.setText(
            PracticeHudText(
                home: t("practice_hud_home"), menu: t("practice_hud_menu"), call: t("practice_hud_call"), inWindow: t("practice_hud_in_window"),
                leader: t("practice_hud_leader"), go: t("practice_go"), time: t("practice_time_up"),
            ),
            cards: t("practice_cards_a11y"),
            timer: t("practice_timer_a11y"), lockedTimer: t("wizard_surface_title"),
            hint: Phrases.phrased(t("practice_drag_hint"), tag: LocalizationManager.shared.locale.rawValue),
            early: t("practice_hist_early"), late: t("practice_hist_late"),
            pipLabel: pipLabel,
        )
    }

    /// Draws the stage once, invisibly, with a full hand and rings, so the
    /// first round's fade does not stall on first-use rendering.
    private func warmStage() {
        var hand = [Int](repeating: 0, count: PracticeScene.handSize)
        var ringed = [Bool](repeating: false, count: PracticeScene.handSize)
        for i in 0..<PracticeScene.handSize {
            hand[i] = i * 4
            ringed[i] = i % 2 == 1
        }
        scene.reset(kinds: hand, rings: ringed, sessionMs: 180_000)
    }

    // MARK: Screens

    /// History steps back to the report it was opened from (web `Practice.tsx` back()), else home.
    func historyBack() { show(historyPage) }

    private var historyPage: Screen { historyFrom == .report && report != nil ? .report : .home }

    /// Back as the page's own button: Escape, a swipe from the edge, two fingers or Cmd+[ on
    /// the Mac. Never out of a round: there HOME asks. Under the landscape message it is that
    /// message's own button, on every page and in a round: practice closes.
    @discardableResult
    func stepBack(animated: Bool = true) -> Bool {
        guard mayStepBack else { return false }
        guard !portrait else {
            finishPractice()
            return true
        }
        switch screen {
        case .playing: return false
        case .home: finishPractice()
        case .intro:
            store.introSeen = true
            show(.home, animated: animated)
        case .report: show(.home, animated: animated)
        case .history: show(historyPage, animated: animated)
        }
        return true
    }

    var mayStepBack: Bool { !finishedPractice && (portrait || screen != .playing) }

    func show(_ next: Screen) { show(next, animated: true) }

    private func show(_ next: Screen, animated: Bool) {
        if next == .history, screen != .history { historyFrom = screen }
        #if os(iOS)
        // Any screen change ends a report still waiting for PiP's window.
        pipReturn?.cap.cancel()
        pipReturn = nil
        #endif
        if next == .home { settingsGeneration += 1 }
        var turn = Transaction(animation: animated ? .easeInOut(duration: 0.22) : nil)
        turn.disablesAnimations = !animated
        withTransaction(turn) { screen = next }
        #if os(iOS)
        if next == .home || next == .report { preparePiP() }
        #endif
    }

    func finishIntro() {
        store.introSeen = true
        show(.home)
    }

    func touchSettings() { settingsGeneration += 1 }

    func finishPractice() {
        guard !finishedPractice else { return }
        finishedPractice = true
        report?.changes.retire()
        endRound(to: nil)
        #if os(iOS)
        PiPTimerController.prewarmPlayback(false, owner: self)
        presented = false
        updateClockUse()
        #endif
        onFinish?()
    }

    /// The system or the in-app switch asks for reduced motion.
    var reducedMotion: Bool {
        #if os(iOS)
        store.reducedMotion ?? UIAccessibility.isReduceMotionEnabled
        #else
        store.reducedMotion ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }

    /// HOME, Escape: asks before leaving. A second press while the box folds away is the same one.
    func homeTapped() {
        guard mayAsk else { return }
        // Due by now: also the last call, and then there is nothing to ask.
        muted = true
        pumpRound()
        muted = false
        guard round?.finished == false else { return }
        // The box first: a drag of the timer goes on beside it.
        homeBox = true
        stage.inputEnabled = false
        settleStill()
    }

    /// The one place that stops the round's time and lets it go on.
    private func settleStill() {
        let next = screen == .playing && round?.finished == false && (homeBox || portrait)
        guard next != still, let roundTime else { return }
        if next {
            roundTime.hold()
            pumpRound()
            guard round?.finished == false else { return roundTime.goOn() }
            still = true
            callVoice.stop()
            wakeTimer.schedule(deadline: .distantFuture)
            stopFrames()
            hintPending?.cancel()
        } else {
            roundTime.goOn()
            still = false
        }
        stage.still = still
        runSceneTimer()
        #if os(iOS)
        pip.held = still
        adoptedPiP?.held = still
        #endif
        guard !still else { return }
        if hintShowing { showHint(untilGoMs: max(0, -elapsedNow())) }
        pumpRound()
        requestFrames()
    }

    private var mayAsk: Bool { stage.inputEnabled && !stage.boxHost.closing }

    /// Escape: the box it opens starts on "Keep playing". Any other use of the key leaves the ring as it is.
    func homeKeyed() {
        guard mayAsk else { return }
        KeyNavigation.shared.moved()
        homeTapped()
    }

    #if os(iOS)
    /// A key of an iPad's keyboard at `timestamp`. True when it was ours.
    func keyDown(_ code: UIKeyboardHIDUsage, at timestamp: TimeInterval) -> Bool {
        if code == .keyboardEscape {
            if !stepBack() { homeBox ? resumeRound() : homeKeyed() }
            return true
        }
        let digits: [UIKeyboardHIDUsage] = [.keyboard1, .keyboard2, .keyboard3, .keyboard4, .keyboard5]
        let pad: [UIKeyboardHIDUsage] = [.keypad1, .keypad2, .keypad3, .keypad4, .keypad5]
        guard screen == .playing, !homeBox, stage.inputEnabled, let slot = digits.firstIndex(of: code) ?? pad.firstIndex(of: code) else { return false }
        stage.onCardDown?(slot, timestamp)
        return true
    }
    #endif

    func resumeRound() {
        guard homeBox else { return }
        muted = true
        if !portrait { stage.inputEnabled = true }
        homeBox = false
        settleStill()
        muted = false
        guard !portrait else { return }
        if scene.callOpen && canAnnounce { announceCall(String(format: t("practice_call_a11y"), scene.callLabel)) }
    }

    /// The stage's size (every layout): hold or release the round on a turn.
    func stageResized(_ size: CGSize) {
        guard landscapeGateArmed else { return }
        #if os(iOS)
        let next = Self.isPortrait(size) || sceneAdmits?() == false
        #else
        let next = Self.isPortrait(size)
        #endif
        guard next != portrait else { return }
        portrait = next
        #if os(iOS)
        if !next, stageInWindow, round == nil { preparePiP() }
        #endif
        guard screen == .playing, !homeBox, let round, !round.finished else { return }
        if next { stage.inputEnabled = false }
        settleStill()
        guard !next, self.round?.finished == false else { return }
        stage.inputEnabled = true
        if scene.callOpen && canAnnounce { announceCall(String(format: t("practice_call_a11y"), scene.callLabel)) }
    }

    #if os(iOS)
    /// Called by ``PracticeViewController/viewDidAppear(_:)`` once ``stage`` is
    /// attached to a live `UIWindow` so `AVPictureInPictureController` sees a
    /// visible, properly sized `AVSampleBufferDisplayLayer` before the user taps Start.
    func stageDidAppearInWindow() {
        guard !finishedPractice else { return }
        presented = true
        backgrounded = UIApplication.shared.applicationState == .background
        updateClockUse()
        stage.defaultPipSize = model.pipCard.size
        stage.layoutIfNeeded()
        ensurePipHostBounds()
        preparePiP()
    }

    /// Ensures `stage.pipHost` never stays at 0x0 or 2x2 before a round lays out
    /// `timerBox` (AVKit refuses to mark a tiny/unattached layer as PiP-possible).
    private func ensurePipHostBounds() {
        let size = model.pipCard.size
        stage.defaultPipSize = size
        if stage.pipHost.bounds.width < 16 || stage.pipHost.bounds.height < 16 {
            stage.pipHost.frame = CGRect(origin: stage.timerBox.area.origin, size: size)
        }
        stage.pipHost.layoutIfNeeded()
    }

    /// The floating window's own "back into the app" button is the player's Stop. (AVKit also
    /// calls it for a stop of ours: the round or the button has let go of the card by then.)
    func pipReturned() {
        guard round != nil, pipActive, adoptedPiP == nil, !backgrounded, !pip.stopping else { return }
        store.usePictureInPicture = false
        PiPTimerController.prewarmPlayback(false, owner: self)
    }

    @objc private func pipTapped() {
        guard stage.inputEnabled, stage.pipButton.isEnabled else { return }
        if let adopted = adoptedPiP {
            // Hand the borrowed battle card back to the battle timer and stop floating it.
            adoptedPiPWatch = nil
            adoptedPiP = nil
            adopted.endPracticeTakeover(id: takeoverID)
            takeoverID = nil
            pipActive = false
            stage.setPipFloating(false)
            stage.pipButton.isEnabled = false
            applyText()
            store.usePictureInPicture = false
            setSceneTimer(live: true)
            adopted.stopPictureInPicture()
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self] in
                self?.stage.pipButton.isEnabled = true
            }
            return
        }
        let wasQueued = queuedPiP != nil
        queuedPiP = nil
        // The player's own choice, the only write of the remembered one.
        if pipActive || pipStartPending {
            store.usePictureInPicture = false
            PiPTimerController.prewarmPlayback(false, owner: self)
            if pipStartPending {
                pipStartPending = false
                stage.setPipFloating(false)
                setSceneTimer(live: true)
            }
            pip.stopPictureInPicture()
        } else if wasQueued {
            // A second tap takes the queued float back; the field card is still the timer.
            store.usePictureInPicture = false
            PiPTimerController.prewarmPlayback(false, owner: self)
        } else if let existing = PiPTimerController.activeFloating, existing !== pip, let clock = practiceClock {
            store.usePictureInPicture = true
            adoptFloatingPiP(existing, clock: clock)
        } else if pip.holdsPlayback {
            // The cancelled start has not settled, and a Start now would be dropped: keep the
            // field card and float on the release, as a round start does.
            store.usePictureInPicture = true
            queuedPiP = roundGeneration
        } else {
            store.usePictureInPicture = true
            stage.layoutIfNeeded()
            ensurePipHostBounds()
            configurePiP()
            floatRoundCard()
        }
    }

    /// What a round start does with Picture in Picture (``roundPiP(supported:inWindow:wanted:otherFloating:ownHolding:anyHolding:)``).
    enum RoundPiP: Equatable {
        /// Nothing: the field card is the timer.
        case none
        /// Borrow the card another surface already floats (never two timers).
        case adopt
        /// Float this round's card now.
        case start
        /// This controller's last card still starts or stops: float on its release.
        case queue
    }

    /// The round start's PiP decision. Another surface's floating card is borrowed; this
    /// controller's own card still starting or stopping queues the start; another card
    /// merely starting is never taken over.
    nonisolated static func roundPiP(
        supported: Bool, inWindow: Bool, wanted: Bool, otherFloating: Bool, ownHolding: Bool, anyHolding: Bool
    ) -> RoundPiP {
        if otherFloating { return .adopt }
        guard supported, inWindow, wanted else { return .none }
        if ownHolding { return .queue }
        return anyHolding ? .none : .start
    }

    /// AVKit may still refuse or delay this request. Only didStart hides the scene.
    private func floatRoundCard() {
        pipStartPending = true
        pip.startPictureInPicture()
    }

    /// The queued start of this round, once this controller's last card gave the session back.
    private func launchQueuedPiP() {
        guard let queued = queuedPiP, queued == roundGeneration, round != nil, stageInWindow else { return }
        guard !pipActive, adoptedPiP == nil, !pip.isActive, !pip.holdsPlayback else { return }
        queuedPiP = nil
        if let existing = PiPTimerController.activeFloating, existing !== pip, let clock = practiceClock {
            adoptFloatingPiP(existing, clock: clock)
            return
        }
        guard pipSupported, store.usePictureInPicture, !PiPTimerController.holdingPlayback else { return }
        stage.layoutIfNeeded()
        ensurePipHostBounds()
        configurePiP()
        floatRoundCard()
    }
    #endif

    // MARK: Round

    func startRound() { startRound(seed: UInt32.random(in: 0...UInt32.max)) }

    func startRound(seed: UInt32) {
        guard !portrait else { return }
        #if os(iOS)
        // A report still waiting for the last round's PiP window never lands on this one.
        pipReturn?.cap.cancel()
        pipReturn = nil
        #endif
        endRound(to: nil)
        #if os(iOS)
        pip.reconcileFloating()
        roundGeneration &+= 1
        #endif
        roundMinutes = store.minutes
        roundEffects = store.effects
        let window = PracticeStore.window(rhythm: model.rhythm)
        guard let r = PracticeRound(
            seed: seed, minutes: Int64(roundMinutes), cooldown: store.cooldown,
            windowStartCs: Int64(window.startCs), windowEndCs: Int64(window.endCs), listener: self,
        ) else { return }
        round = r
        finishedPractice = false
        #if os(iOS)
        backgrounded = false
        updateClockUse()
        wakeToken = idleHold.acquire()
        #endif
        scene.reducedMotion = reducedMotion
        let hand = r.hand()
        scene.reset(kinds: hand.kinds, rings: hand.rings, sessionMs: r.sessionMs)
        stage.fx.plan = Practice.distractionPlan(seed: seed, level: Int32(roundEffects), sessionMs: r.sessionMs)
        stage.fx.level = roundEffects
        stage.hud.r0 = r.r0
        stage.hud.level = roundEffects == 0 ? "" : Self.effectsName(roundEffects)
        stage.hud.lively = roundEffects > 0
        stage.hitBar.windowMs = r.windowMs
        stage.hitBar.clear()
        roundTime = PracticeRoundTime(
            startMonoNs: monoNs() + Self.countdownMs * Self.nsPerMs,
            monoNs: monoNs,
            utcNs: utcNs,
            snapshotSourceID: roundSnapshotSourceID,
        )
        #if os(iOS)
        stage.defaultPipSize = model.pipCard.size
        stage.layoutIfNeeded()
        ensurePipHostBounds()
        #endif
        configureTimer()
        report?.changes.retire()
        report = nil
        homeBox = false
        stage.boxHost.settle()
        pacing.reset()
        withAnimation(.easeInOut(duration: 0.22)) { screen = .playing }
        #if os(iOS)
        stage.setPipFloating(false)
        #endif
        stage.showPlay(true)
        stage.inputEnabled = !portrait
        stage.apply(elapsedNow(), moving: true, fxLive: false, banner: true)
        // The drag hint shows during the countdown only, while the timer has no place yet.
        #if os(iOS)
        let placed = store.timerPlace != nil
        #else
        // Nor under the lock: the timer takes no drag.
        let placed = store.overlayPlace != nil || stage.timerBox.locked
        #endif
        if !placed { showHint(untilGoMs: max(0, -elapsedNow())) }
        setSceneTimer(live: true)
        realignObserver = NotificationCenter.default.addObserver(
            forName: SharedRemoteClock.didRealign, object: nil, queue: .main
        ) { [timerScheduler, weak callVoice] _ in
            timerScheduler.realign()
            MainActor.assumeIsolated { callVoice?.realign() }
        }
        pumpRound()
        requestFrames()
        #if os(iOS)
        let existing = PiPTimerController.activeFloating
        queuedPiP = nil
        switch Self.roundPiP(
            supported: pipSupported, inWindow: stageInWindow, wanted: store.usePictureInPicture,
            otherFloating: existing != nil && practiceClock != nil, ownHolding: pip.holdsPlayback,
            anyHolding: PiPTimerController.holdingPlayback
        ) {
        case .adopt:
            // Seamlessly switch the already-floating Battle PiP card to Practice
            // instead of showing two timers at once.
            if let existing, let clock = practiceClock { adoptFloatingPiP(existing, clock: clock) }
        case .start:
            stage.layoutIfNeeded()
            ensurePipHostBounds()
            floatRoundCard()
        case .queue:
            // The last card is still starting or finishing AVKit's didStop: float once it lets go.
            queuedPiP = roundGeneration
        case .none:
            break
        }
        // The card holds the session now, or none is wanted: the warm-up is over.
        PiPTimerController.prewarmPlayback(false, owner: self)
        #endif
        callVoice.armStart(seed: Int64(seed), locale: LocalizationManager.shared.locale.rawValue) { [weak self] in
            self?.startCallAllowed() ?? false
        }
        #if DEBUG
        PracticeDemoBot.shared.attach(self)
        // `-practiceMenuAfter <s>`: open the HOME box that many seconds in (screenshots).
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-practiceMenuAfter"), i + 1 < args.count, let s = Double(args[i + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in self?.homeTapped() }
        }
        #endif
    }

    /// Re-read the gates when the start call actually falls due. On Mac a
    /// separate real overlay may be up at the same time as the practice card.
    private func startCallAllowed() -> Bool {
        #if os(iOS)
        MascotVoiceRules.callAllowed(
            foreground: screen == .playing && !homeBox && !portrait && UIApplication.shared.applicationState == .active,
            voice: MascotSettings.shared.voice, silenced: MascotAudioVoice.silenced,
            realSurface: false, realPhase: .WAITING
        )
        #else
        let overlay = MacOverlayController.shared
        return MascotVoiceRules.callAllowed(
            foreground: screen == .playing && !homeBox && !portrait && stage.window?.isKeyWindow == true && NSApp.isActive,
            voice: MascotSettings.shared.voice, silenced: MascotAudioVoice.silenced,
            realSurface: overlay.isShowing, realPhase: overlay.currentPhase
        )
        #endif
    }

    /// Read the live surface settings afresh at each round start.
    private func configureTimer() {
        let offsets = model.effectiveOffsets
        let timeline = SessionTimeline(battleTime: "20:00", timeZoneId: "UTC")
        renderer = timeline.makeRenderer(offsetsMs: offsets, showCentiseconds: model.showMs)
        renderTimer(timerScheduler.gridFrameNow(fps: Int64(model.pipFrameRate.rawValue)))
        #if os(iOS)
        guard let clock = practiceClock else { return }
        let card = stage.timerBox.card
        card.look = LiveLook.resolve(model.pipLook, surface: .pip, host: Customization.pipHostLook)
        (card.renderSize, card.offsetScale, card.offsetLayout) = model.pipCard
        card.tags = LiveLook.tagTexts(offsets, setting: model.offsetTags, surface: .pip)
        card.configureCues(model.rhythm, clock: clock, snapshotClock: snapshotSource) { [weak stage] in stage?.setNeedsLayout() }
        stage.timerBox.restore(place: store.timerPlace, scalePercent: store.timerScalePercent)
        stage.setNeedsLayout()
        if pipSupported, !pip.holdsPlayback, PiPTimerController.activeFloating == nil {
            configurePiP()
        }
        #else
        stage.timerBox.configure(
            model: model,
            timeline: timeline,
            place: store.overlayPlace,
            snapshotClock: snapshotSource,
        )
        stage.needsLayout = true
        #endif
    }

    /// Ms since the round started (negative during the countdown), on its pinned monotonic clock.
    func elapsedNow() -> Int64 { roundTime?.elapsedMs() ?? 0 }

    /// The practice timer for one grid frame (calibrated clock + its atomic
    /// snapshot, so `renderMs` and `displayStartMs` never straddle a sync step).
    private func renderTimer(_ frame: GridFrame) {
        guard let clock = practiceClock else { return }
        renderer.render(
            nowUtcMs: frame.renderMs,
            battleStartUtcMs: clock.battleStart(at: frame.renderMs, snapshot: frame.snapshot),
        )
        #if os(iOS)
        stage.timerBox.card.show(text: renderer.text, offsets: renderer.offsetTexts)
        #else
        stage.timerBox.readout.show(renderer, clock: clock)
        #endif
    }

    #if os(iOS)
    /// Seamlessly retargets an already-floating battle PiP card to render the
    /// current practice round, hiding the in-app practice card immediately so
    /// two timers are never shown at once.
    private func adoptFloatingPiP(_ target: PiPTimerController, clock: PracticeClock) {
        let card = stage.timerBox.card
        let provide: (Int64, ClockSnapshot?) -> (text: String, offsets: [String]) = { [renderer] renderMs, snapshot in
            renderer.render(nowUtcMs: renderMs, battleStartUtcMs: clock.battleStart(at: renderMs, snapshot: snapshot))
            return (renderer.text, renderer.offsetTexts)
        }
        target.beginPracticeTakeover(
            frameProvider: { provide($0, nil) },
            snapshotFrameProvider: provide,
            offsetScale: card.offsetScale,
            offsetLayout: card.offsetLayout,
            look: card.look,
            frameRate: model.pipFrameRate,
            renderSize: card.renderSize,
            rhythm: model.rhythm,
            practice: clock,
            tags: card.tags,
        )
        target.held = still
        stage.pipButton.isEnabled = true
        adoptedPiP = target
        takeoverID = target.takeoverID
        pipActive = true
        stage.setPipFloating(true)
        applyText()
        hideHint()
        setSceneTimer(live: false)
        adoptedPiPWatch = target.$isActive.removeDuplicates().sink { [weak self] active in
            guard let self, self.adoptedPiP === target, !active else { return }
            self.adoptedPiPWatch = nil
            self.adoptedPiP = nil
            target.endPracticeTakeover(id: self.takeoverID)
            self.takeoverID = nil
            guard self.round != nil else { return }
            self.pipActive = false
            self.stage.setPipFloating(false)
            self.applyText()
            self.setSceneTimer(live: true)
        }
    }

    /// AVKit decides that PiP is possible only some time after its controller
    /// exists. Make it while the home or report is up, so the Start tap (the
    /// gesture iOS asks for) floats the card at once instead of after the wait,
    /// when a start no longer counts as the user's. The card shows the user's
    /// PiP look and size; round start reconfigures it with the round's clock.
    func preparePiP() {
        guard presented, !backgrounded, !finishedPractice, stageInWindow,
              pipSupported, round == nil, !pip.isActive else { return }
        guard !pip.holdsPlayback, PiPTimerController.activeFloating == nil else { return }
        let card = stage.timerBox.card
        card.look = LiveLook.resolve(model.pipLook, surface: .pip, host: Customization.pipHostLook)
        (card.renderSize, card.offsetScale, card.offsetLayout) = model.pipCard
        stage.defaultPipSize = card.renderSize
        stage.setNeedsLayout()
        stage.layoutIfNeeded()
        ensurePipHostBounds()
        let start = practiceFloorDiv(utcNs(monoNs()), Self.nsPerMs) + Self.countdownMs
        configurePiP(clock: PracticeClock(roundStartMs: start, r0: 900_000))
        // The Start tap floats the card inside its own gesture only when AVKit already
        // finds PiP possible, which needs `.playback` active: warm it while the card is on.
        PiPTimerController.prewarmPlayback(store.usePictureInPicture, owner: self)
    }

    /// Seed AVKit with the same card the player can drag on the field.
    func configurePiP(clock provisional: PracticeClock? = nil) {
        guard let clock = provisional ?? practiceClock else { return }
        let card = stage.timerBox.card
        let provide: (Int64, ClockSnapshot?) -> (text: String, offsets: [String]) = { [renderer] renderMs, snapshot in
            renderer.render(nowUtcMs: renderMs, battleStartUtcMs: clock.battleStart(at: renderMs, snapshot: snapshot))
            return (renderer.text, renderer.offsetTexts)
        }
        pip.configure(
            frameProvider: { provide($0, nil) },
            snapshotFrameProvider: provide,
            offsetScale: card.offsetScale,
            offsetLayout: card.offsetLayout,
            look: card.look,
            frameRate: model.pipFrameRate,
            renderSize: card.renderSize,
            rhythm: model.rhythm,
            practice: clock,
            tags: card.tags,
        )
    }

    #endif

    /// Only one practice surface is visible. Resume the scene's two grids
    /// when the user or the system stops the floating card.
    private func setSceneTimer(live: Bool) {
        sceneTimer = live
        if live, still { renderTimer(timerScheduler.gridFrameNow(fps: Int64(model.pipFrameRate.rawValue))) }
        runSceneTimer()
    }

    private func runSceneTimer() {
        let on = sceneTimer && !still
        #if os(iOS)
        stage.timerBox.card.cue?.setLive(on, still: sceneTimer ? 0 : nil)
        #else
        stage.timerBox.readout.still = still
        #endif
        if on {
            timerScheduler.start(fps: Int64(model.pipFrameRate.rawValue))
        } else {
            timerScheduler.stop()
        }
    }

    /// Polls everything due (at the core's own wake instants) and sleeps to the next wake.
    func pumpRound() {
        hideHintAtGo(elapsedNow())
        guard let r = round, !r.closed, !r.finished else { return }
        let wake = r.pump(nowElapsed: elapsedNow())
        guard round === r, !r.finished, !still else { return }
        let wait = min(max(wake - elapsedNow(), 1), Self.maxSleepMs)
        wakeTimer.schedule(deadline: .now() + .milliseconds(Int(wait)), leeway: .microseconds(500))
    }

    private func onCardDown(slot: Int, timestamp: TimeInterval) {
        guard let r = round, let roundTime, !r.closed, !r.finished, screen == .playing else { return }
        // UITouch.timestamp and NSEvent.timestamp both carry the event's
        // uptime (mach_absolute_time). Shift it onto the continuous base
        // (same tick while awake), the one the round is pinned to.
        let touchNs = Int64(timestamp * 1e9)
        let monoEvent = monoNs() - (AwakeMonotonicClock.nowNs() - touchNs)
        guard !roundTime.stoodStill(at: monoEvent) else { return }
        tapAt(slot: slot, elapsed: roundTime.elapsedMs(mono: monoEvent))
    }

    /// A tap at round instant `elapsed` (also the debug demo's entry).
    func tapAt(slot: Int, elapsed: Int64) {
        guard let r = round else { return }
        let event = r.tap(slot: slot, elapsed: elapsed)
        pumpRound()
        if event != Practice.Event.locked { requestFrames() }
    }

    /// Old wakes drain as the box opens and closes: what they say is over.
    private var muted = false
    private var canAnnounce: Bool {
        guard !muted, screen == .playing, stage.inputEnabled, !homeBox, !portrait,
              let round, !round.finished else { return false }
        #if os(iOS)
        guard !backgrounded, !announcementsSuspended else { return false }
        if let scene = stage.window?.windowScene { return scene.activationState == .foregroundActive }
        #else
        if let window = stage.window { return window.isKeyWindow && NSApp.isActive }
        #endif
        return true
    }

    private func announceResult() {
        guard canAnnounce else { return }
        let result = scene.feedback
        announceCall(result.title + (result.detail.map { ", " + $0 } ?? ""))
    }

    // MARK: PracticeRoundListener (main thread, inside pump / tap)

    nonisolated func onCall(index: Int, label: Int, centreElapsed: Int64, issuedElapsed: Int64) {
        MainActor.assumeIsolated {
            scene.call(label: label, at: max(issuedElapsed, elapsedNow()))
            if canAnnounce { announceCall(String(format: t("practice_call_a11y"), label)) }
            invalidateHud()
            requestFrames()
            #if DEBUG
            PracticeDemoBot.shared.onCall(centreElapsed: centreElapsed)
            #endif
        }
    }

    nonisolated func onExpired(index: Int, label: Int, rowResting: Bool) {
        MainActor.assumeIsolated {
            let at = elapsedNow()
            scene.closeCall(label: label, mark: rowResting ? 4 : 3)
            syncTotals()
            scene.judge(
                slot: 2, element: -1, title: t(rowResting ? "practice_judge_row_resting" : "practice_judge_miss"),
                detail: nil, tone: rowResting ? 5 : 3, at: at,
            )
            announceResult()
            invalidateHud()
            requestFrames()
        }
    }

    nonisolated func onJudged(slot: Int, index: Int, label: Int, offsetMs: Int64, judgement: Int, points: Int, hit: Bool, unlock: Int64, drawn: Int, at tapAtMs: Int64) {
        MainActor.assumeIsolated {
            let at = elapsedNow()
            let element = cardElement(slot)
            use(slot: slot, unlock: unlock, at: tapAtMs)
            scene.closeCall(label: label, mark: judgement)
            syncTotals()
            let key = ["practice_judge_perfect", "practice_judge_great", "practice_judge_good", "practice_judge_miss"][min(max(judgement, 0), 3)]
            scene.judge(slot: slot, element: element, title: t(key), detail: offsetText(offsetMs), tone: min(max(judgement, 0), 3), at: at)
            stage.hitBar.add(offsetMs: offsetMs, color: hit ? PracticeArt.readout : PracticeArt.tone[min(max(judgement, 0), 3)], at: at)
            announceResult()
            invalidateHud()
        }
    }

    nonisolated func onStray(slot: Int, unlock: Int64, drawn: Int, at tapAtMs: Int64) {
        MainActor.assumeIsolated {
            let at = elapsedNow()
            let element = cardElement(slot)
            use(slot: slot, unlock: unlock, at: tapAtMs)
            scene.judge(slot: slot, element: element, title: t("practice_judge_no_call"), detail: nil, tone: 4, at: at)
            announceResult()
            invalidateHud()
        }
    }

    nonisolated func onFinished() {
        MainActor.assumeIsolated {
            guard let round else { return }
            saveReport(round)
            scene.finishedAt = elapsedNow()
            stage.inputEnabled = false
            homeBox = false
            // Ended by a tap from before it stood still: Time moves.
            settleStill()
            invalidateHud()
            requestFrames()
            #if os(iOS)
            // The window returns to the app during the Time banner, never over the report.
            releasePiP()
            #endif
            let work = DispatchWorkItem { [weak self] in self?.endRound(to: .report) }
            reportPending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(PracticeScene.bannerMs)), execute: work)
        }
    }

    /// The element of the card in `slot` before it is used (the burst colour).
    private func cardElement(_ slot: Int) -> Int {
        guard let card = scene.cardAt(slot) else { return -1 }
        return PracticeArt.elements[min(max(card.kind, 0), PracticeArt.elements.count - 1)]
    }

    private func use(slot: Int, unlock: Int64, at tapAtMs: Int64) {
        guard let r = round else { return }
        scene.use(slot: slot, at: tapAtMs, nextHand: r.hand(), unlock: unlock)
    }

    /// An event shows with the frame being drawn, not the next one.
    private func invalidateHud() {
        guard round != nil else { return }
        let e = elapsedNow()
        stage.apply(e, moving: true, fxLive: stage.fx.active(e) || fxWasLive, banner: true)
    }

    private func syncTotals() {
        guard let r = round else { return }
        scene.setTotals(score: r.score, par: r.par, at: elapsedNow())
        scene.setStreak(r.streak)
        scene.hits = r.hits
        scene.closed = r.callsClosed
    }

    private func offsetText(_ ms: Int64) -> String {
        if ms == 0 { return t("practice_offset_centre") }
        return String(format: t(ms > 0 ? "practice_offset_late" : "practice_offset_early"), Int(abs(ms)))
    }

    /// The HOME box: end now with a report of what was judged so far.
    func endWithReport() {
        guard let round else { return }
        round.pump(nowElapsed: elapsedNow())
        if !round.closed { saveReport(round) }
        endRound(to: .report)
    }

    /// The HOME box: quit without saving.
    func quitRound() {
        // Time is up: the round is saved and its report is on its way.
        guard round?.finished != true else { return }
        endRound(to: .home)
    }

    private func endRound(to next: Screen?) {
        reportPending?.cancel()
        reportPending = nil
        guard let r = round else {
            if let next { show(next) }
            return
        }
        round = nil
        homeBox = false
        still = false
        stage.still = false
        #if DEBUG
        PracticeDemoBot.shared.detach()
        pacing.log(minutes: roundMinutes)
        #endif
        wakeTimer.schedule(deadline: .distantFuture)
        callVoice.stop()
        stopFrames()
        timerScheduler.stop()
        if let realignObserver {
            NotificationCenter.default.removeObserver(realignObserver)
            self.realignObserver = nil
        }
        stage.inputEnabled = false
        hideHint()
        #if os(iOS)
        if let wakeToken { idleHold.release(wakeToken) }
        wakeToken = nil
        updateClockUse()
        #endif
        r.close()
        stage.showPlay(false)
        #if os(iOS)
        queuedPiP = nil
        pipStartPending = false
        stage.timerBox.card.stopCues()
        releasePiP()
        pip.held = false
        // PiP's restore animation lands on the screen in front: the report waits for it.
        if next == .report, pip.isActive, pip.stopping {
            showWhenPiPReturns(.report)
            return
        }
        #endif
        if let next { show(next) }
    }

    #if os(iOS)
    /// The longest the report waits for AVKit's didStop.
    static let pipReturnCapMs = 1_500
    private var pipReturn: (watch: AnyCancellable, cap: DispatchWorkItem)?

    /// Stops the round's card, or restores an adopted floating Battle PiP back
    /// to its Battle timer without closing it.
    private func releasePiP() {
        if let adopted = adoptedPiP {
            adoptedPiPWatch = nil
            adoptedPiP = nil
            adopted.endPracticeTakeover(id: takeoverID)
            takeoverID = nil
            if pipActive {
                pipActive = false
                applyText()
            }
            return
        }
        pipStartPending = false
        if pipActive {
            pipActive = false
            stage.pipButton.isEnabled = false
            applyText()
        }
        pip.retire(to: model, background: backgrounded)
    }

    /// Shows `next` once the card has stopped (its window back in the app), at most
    /// ``pipReturnCapMs`` from now.
    private func showWhenPiPReturns(_ next: Screen) {
        pipReturn?.cap.cancel()
        let go = { [weak self] in
            guard let self, self.pipReturn != nil else { return }
            self.show(next)
        }
        let cap = DispatchWorkItem(block: go)
        let watch = pip.$isActive.filter { !$0 }.first()
            .receive(on: DispatchQueue.main).sink { _ in go() }
        pipReturn = (watch, cap)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.pipReturnCapMs), execute: cap)
    }
    #endif

    // Save and release the core handle synchronously. The banner only
    // needs the round's immutable clock and the scene's final totals.
    private func saveReport(_ r: PracticeRound) {
        let (slots, hist) = r.report()
        r.close()
        let entry = PracticeStore.Round(
            atMs: Int64(Date().timeIntervalSince1970 * 1000),
            minutes: roundMinutes,
            effects: roundEffects,
            cooldown: r.cooldown,
            windowStartCs: Int(r.windowStartCs),
            windowEndCs: Int(r.windowEndCs),
            calibrationMs: model.calibrationMs,
            report: slots,
        )
        let newBest = store.add(entry)
        let highway = model.rhythm[Customization.RhythmSlot.aids] & Customization.RhythmAid.highway != 0
        let approach = Int64(model.rhythm[Customization.RhythmSlot.highwayApproachMs])
        report = PracticeReportData(
            round: entry,
            histogram: hist,
            recommendations: Practice.recommend(
                report: slots, calibrationMs: entry.calibrationMs, highwayOn: highway,
                highwayApproachMs: approach, distraction: Int32(roundEffects),
            ),
            newBest: newBest,
            windowStartCs: Int(r.windowStartCs),
            windowMs: Int(r.windowMs),
            changes: PracticeReportChanges(model: model),
        )
    }

    func onBackground() {
        #if os(iOS)
        backgrounded = true
        defer { updateClockUse() }
        PiPTimerController.prewarmPlayback(false, owner: self)
        // Also covers a stop already requested by Time or End with report.
        pip.finishStopInBackground()
        #endif
        guard let round else { return }
        endRound(to: round.finished ? .report : .home)
    }

    // MARK: One-tap suggestions

    func applyHighway(_ approachMs: Int32) {
        typealias Slot = Customization.RhythmSlot
        let config = model.rhythm
        let next = Customization.rhythm(config, with: [
            Slot.aids: config[Slot.aids] | Customization.RhythmAid.highway,
            Slot.highwayApproachMs: approachMs,
        ])
        MascotTopic.elsewhere { model.setRhythm(next) }
        settingsGeneration += 1
    }

    func applyCalibration(_ ms: Int64) {
        MascotTopic.elsewhere { model.setCalibration(ms) }
        settingsGeneration += 1
    }

    func applyWindowWidth(_ widthMs: Int) {
        let w = PracticeStore.window(rhythm: model.rhythm)
        setWindow(startCs: w.startCs, widthMs: widthMs)
    }

    func setWindow(startCs: Int, widthMs: Int) {
        MascotTopic.elsewhere {
            model.setRhythm(PracticeStore.rhythm(model.rhythm, withWindowStart: startCs, widthMs: widthMs))
        }
        settingsGeneration += 1
    }

    @MainActor static func effectsName(_ level: Int) -> String {
        let t = LocalizationManager.shared
        switch level {
        case 0: return t.t("practice_effects_off")
        case 1: return t.t("practice_effects_low")
        case 3: return t.t("practice_effects_real")
        default: return t.t("practice_effects_medium")
        }
    }

    func applyEffects(_ level: Int) {
        store.effects = level
        settingsGeneration += 1
    }

    // MARK: Hint

    /// The drag hint is up (the countdown of a round whose timer has no place yet).
    private(set) var hintShowing = false

    /// Shows the drag hint until Go (`untilGoMs` from now), when it fades out
    /// for the round. Frames and core wakes check the synced clock
    /// (``hideHintAtGo(_:)``); the wall-clock item is the fallback.
    private func showHint(untilGoMs: Int64) {
        hintShowing = true
        stage.showHint()
        let work = DispatchWorkItem { [weak self] in self?.hideHint() }
        hintPending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(untilGoMs)), execute: work)
    }

    /// Go has come (round instant `e` >= 0): the hint fades and stays away this round.
    private func hideHintAtGo(_ e: Int64) {
        if hintShowing && e >= 0 { hideHint() }
    }

    private func hideHint() {
        hintPending?.cancel()
        hintPending = nil
        guard hintShowing else { return }
        hintShowing = false
        stage.hideHint()
    }

    #if os(iOS)
    /// A refused float during the countdown: the field card shows, and so does its drag hint
    /// when it has no place yet.
    private func showHintIfCountdown() {
        let e = elapsedNow()
        guard round != nil, e < 0, !hintShowing, store.timerPlace == nil else { return }
        showHint(untilGoMs: -e)
    }
    #endif

    // MARK: Frames

    /// Starts frame pacing (idempotent); it stops itself when nothing moves.
    private func requestFrames() {
        frameWake.schedule(deadline: .distantFuture)
        guard round != nil, !still else { return }
        setLinkRate(60)
    }

    private func setLinkRate(_ fps: Float) {
        guard #available(macOS 14, *) else {
            linkRate = fps
            frameWake.schedule(deadline: .now() + .nanoseconds(Int(1e9 / fps)), leeway: .microseconds(500))
            return
        }
        if displayLink == nil {
            #if os(iOS)
            let link = CADisplayLink(target: PracticeLinkProxy(self), selector: #selector(PracticeLinkProxy.tick(_:)))
            #else
            let link = stage.displayLink(target: PracticeLinkProxy(self), selector: #selector(PracticeLinkProxy.tick(_:)))
            #endif
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        guard let link = displayLink as? CADisplayLink else { return }
        if fps != linkRate {
            linkRate = fps
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, fps), maximum: fps, preferred: fps)
        }
        link.isPaused = false
    }

    private func stopFrames() {
        frameWake.schedule(deadline: .distantFuture)
        if #available(macOS 14, *) { (displayLink as? CADisplayLink)?.isPaused = true }
        linkRate = 0
        pacing.gap()
    }

    /// One display frame while something moves. When nothing moves no frame
    /// is requested: a one-shot wake restarts the pacing at the next change.
    func onFrame(_ timestamp: CFTimeInterval, expected: CFTimeInterval = 1.0 / 60) {
        guard let r = round else {
            stopFrames()
            return
        }
        let e = elapsedNow()
        hideHintAtGo(e)
        let fxLive = stage.fx.active(e)
        let banner = scene.banner(e) != 0
        let shaking = stage.fx.shake(e) != .zero
        let rate = scene.frameRate(e, effects: fxLive || shaking)
        stage.apply(e, moving: rate > 0, fxLive: fxLive || fxWasLive, banner: banner || bannerWas)
        fxWasLive = fxLive
        bannerWas = banner
        if rate > 0 {
            pacing.frame(timestamp, expected: expected)
            setLinkRate(rate)
            guard rate == 30 else { return }
        } else {
            stopFrames()
        }
        // A sweep must not delay a discrete edge (including its final
        // unlock) by a 30 Hz frame. Mac 13 shares the one-shot for motion.
        let unlock = rate == 30 ? scene.hand.tap?.unlock ?? .max : Int64.max
        let next = min(nextHudChange(r, e), stage.fx.nextStart(e), scene.nextMotion(e), unlock)
        let delay = min(max(next - e, 1), Self.maxSleepMs)
        if rate == 0 || delay <= 33 {
            frameWake.schedule(deadline: .now() + .milliseconds(Int(delay)), leeway: .microseconds(500))
        }
    }

    private func nextHudChange(_ r: PracticeRound, _ e: Int64) -> Int64 {
        let rem = r.remainingMs(e)
        let toClock = rem % 1000 + 1
        let left = r.sessionMs - max(0, e)
        let toLeft = left <= 0 ? Int64.max : (left - 1) % 1000 + 1
        return e + min(toClock, toLeft)
    }

    // MARK: Snapshot state

    /// Puts the scene in a scripted state for a snapshot (no round, no clock).
    func stageForSnapshot(sessionMs: Int64, configure: (PracticeScene) -> Void) {
        scene.reducedMotion = false
        configure(scene)
        stage.hud.r0 = 600_000
        stage.hud.level = store.effects == 0 ? "" : Self.effectsName(store.effects)
        stage.hud.lively = store.effects > 0
        stage.showPlay(true, animated: false)
    }
}

/// `CADisplayLink` retains its target: a weak hop back to the controller.
private final class PracticeLinkProxy: NSObject {
    weak var owner: PracticeController?
    init(_ owner: PracticeController) { self.owner = owner }
    @available(macOS 14, *)
    @MainActor @objc func tick(_ link: CADisplayLink) {
        guard let owner else {
            link.invalidate()
            return
        }
        owner.onFrame(link.timestamp, expected: link.targetTimestamp - link.timestamp)
    }
}

/// Frame pacing of the fast phases: intervals between consecutive
/// display-link callbacks, logged once per round in debug builds.
final class PracticePacing {
    private(set) var frames = 0
    private(set) var late = 0
    private(set) var worstMs: Double = 0
    private var sum: Double = 0
    private var last: CFTimeInterval = 0

    func reset() {
        frames = 0
        late = 0
        worstMs = 0
        sum = 0
        last = 0
    }

    /// A break in the fast run (the next interval does not count).
    func gap() { last = 0 }

    func frame(_ t: CFTimeInterval, expected: Double) {
        defer { last = t }
        guard last > 0 else { return }
        let dt = t - last
        frames += 1
        sum += dt
        worstMs = max(worstMs, dt * 1000)
        if dt > expected * 1.5 { late += 1 }
    }

    var meanMs: Double { frames > 0 ? sum / Double(frames) * 1000 : 0 }

    func log(minutes: Int) {
        guard frames > 0 else { return }
        NSLog("PRACTICE-PACING %d min round: %d fast frames, mean %.2f ms, worst %.2f ms, %d over 1.5x (%.2f %%)",
              minutes, frames, meanMs, worstMs, late, Double(late) * 100 / Double(frames))
    }
}

#if DEBUG
/// Debug-only demo player (launch argument `-practiceDemo`): taps a card
/// near each call's centre with a human-like spread. Excluded from release builds.
@MainActor
final class PracticeDemoBot {
    static let shared = PracticeDemoBot()
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("-practiceDemo") }
    private weak var owner: PracticeController?
    private var pending: [DispatchWorkItem] = []
    private var rng = SystemRandomNumberGenerator()

    func attach(_ owner: PracticeController) {
        guard Self.enabled else { return }
        self.owner = owner
    }

    func detach() {
        for p in pending { p.cancel() }
        pending.removeAll()
        owner = nil
    }

    func onCall(centreElapsed: Int64) {
        guard let owner else { return }
        let at = centreElapsed + Int64.random(in: -45...70, using: &rng)
        let slot = Int.random(in: 0..<PracticeScene.handSize, using: &rng)
        let delayMs = max(0, at - owner.elapsedNow())
        let work = DispatchWorkItem { [weak owner] in if owner?.still == false { owner?.tapAt(slot: slot, elapsed: at) } }
        pending.append(work)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs)), execute: work)
    }
}
#endif
