import AVFoundation
import AVKit
import Combine
import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
import Foundation
import NanahoCoreC
import os
import SwiftUI
import UIKit

/// Renders the live timer into a `CVPixelBuffer`-backed sample buffer so
/// iOS's AVPictureInPictureController can display it as a floating card
/// outside the app.
///
/// The caller provides a closure that renders the timer
/// text for a given display instant; the controller drives its own loop on
/// the frame grid of the single-source-of-truth `SharedRemoteClock`
/// (contracts section 9). A ``FrameGridScheduler`` wakes on its own queue.
/// The main thread fills a short queue of timed samples from the same
/// clock snapshot, merging cue frames and digit changes.
///
/// Picture-in-Picture requires:
///   - `UIBackgroundModes` including `audio` in the target's Info.plist.
///   - `AVAudioSession.sharedInstance().setCategory(.playback)` before
///     `startPictureInPicture()`: a Start request takes and activates it,
///     the card's stop or a failed start gives it back (``holdingPlayback``).
///   - A real device. The simulator does not run PiP reliably.
@MainActor
final class PiPTimerController: NSObject, ObservableObject {
    @Published private(set) var isActive: Bool = false
    /// The last Start floated nothing (iOS cannot start PiP now, e.g. another
    /// app's card holds it): the dock says so.
    @Published private(set) var startRefused = false
    /// The floating window's "back into the app" button (AVKit calls it for some stops of our own too).
    var onRestore: (() -> Void)?
    enum StartFailure: Equatable {
        case busy, failed
        var localizationKey: String { self == .busy ? "pip_busy" : "pip_start_failed" }
    }
    @Published private(set) var startFailure: StartFailure?
    var setupStartFailureKey: String? { startFailure?.localizationKey }

    private let clockUse: ClockUse
    private var clockToken: ClockUse.Token?
    private nonisolated let request = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private var foregroundObserver: NSObjectProtocol?
    private static var audioObservers: [NSObjectProtocol] = []
    private static var interrupted = false
    private(set) var interruptedWhileFloating = false
    private var interruptedSinceMs: Int64?
    /// Confirmed active rendering window after an audio interruption before
    /// clearing a stale interruption flag if iOS never sends `.ended`.
    var interruptionClearDelayMs: Int64 = 1_500

    /// Diagnostic description of the last start refusal/error.
    private(set) var lastStartError: String?
    /// Controllers holding the playback session (weak: one released early drops out, see `deinit`).
    private static let holders = NSHashTable<PiPTimerController>.weakObjects()
    /// From a Start request until the card stops or the start fails.
    private var holding = false
    /// Set once AVKit confirms it is actually starting (`willStart` / `didStart`), so
    /// silent `status = 0` drops can be retried cleanly without double-starting.
    private var avkitStarting = false
    /// A Stop came while the Start was pending: the late didStart stops the card at once.
    private var stopWhenStarted = false
    /// A cancelled Start that AVKit never answered was given up (the session went back): its
    /// card is still unwanted if it floats after all, until the next Start request.
    private var cancelledStartGivenUp = false
    /// Keep an unanswered practice stop alive even after its screen is dismissed.
    private static var closing = Set<PiPTimerController>()
    private weak var returnModel: TimerAppModel?
    private var backgroundStop = UIBackgroundTaskIdentifier.invalid
    private var activityWatch: NSKeyValueObservation?
    /// The round whose clock this card shows stands still: the last picture stays, nothing wakes.
    var held = false {
        didSet {
            guard held != oldValue else { return }
            if held {
                if renderLoopRunning { stopRenderTimer() }
            } else if isActive, !stopping || returned {
                startRenderTimer()
            }
        }
    }
    /// A Start waiting for PiP to become possible (``startGraceMs``).
    private var possibleWatch: NSKeyValueObservation?
    private var startGrace: DispatchWorkItem?
    /// Scheduled retry after AVKit silently drops an early `status = 0` start.
    private var startRetry: DispatchWorkItem?
    /// Safety timeout after asking AVKit to start PiP in case neither didStart nor failedToStart fires.
    private var startConfirm: DispatchWorkItem?
    /// Safety timeout after asking AVKit to stop PiP in case `didStop` never fires.
    private var stopGeneration: UInt64 = 0
    private var stopConfirm: DispatchWorkItem?
    /// How long to wait for AVKit's `didStop` after requesting Stop before recovering.
    var stopTimeoutInterval: TimeInterval = 3.0
    /// Reports whether AVKit currently considers the PiP window active (overridable for injection).
    var isSystemPictureInPictureActive: (() -> Bool)?
    /// How long a Start waits for `isPictureInPicturePossible` before it counts as refused.
    static let startGraceMs = 2_500
    /// How long to wait for AVKit to confirm a requested start before releasing playback.
    static let startConfirmMs = 3_000
    /// Retry offsets (ms) when AVKit silently drops `startPictureInPicture()` during cold
    /// `AVPictureInPicturePlatformAdapter` status=0 warmup (no `willStart`/`failedToStart`).
    private static let startRetryDelaysMs = [120, 350, 750, 1_400]
    /// Shared battle PiP controller so a floating card
    /// outlives any screen and Battle Practice can seamlessly borrow and restore it.
    static let battle = PiPTimerController()

    /// Setup keeps its original layer ready for the next Start. An unclosed practice
    /// window keeps its own AVKit controller, layer and clock through the handoff.
    @MainActor final class BattleWindow: ObservableObject {
        static let shared = BattleWindow()
        @Published fileprivate(set) var returned: PiPTimerController?
        var current: PiPTimerController { returned ?? .battle }
    }

    private var returned: Bool { BattleWindow.shared.returned === self }

    /// Any floating PiP controller currently active (and not stopping) in this process.
    static var activeFloating: PiPTimerController? {
        holders.allObjects.first { $0.isActive && !$0.stopping }
    }
    /// True while Battle Practice has temporarily retargeted this floating battle card.
    @Published private(set) var practiceTakeoverActive = false
    private(set) var stopping = false
    private(set) var takeoverID: UUID?
    private var savedBattleInputs: PiPCardInputs?
    private struct SavedPiPState {
        let frameProvider: (Int64) -> (text: String, offsets: [String])
        let snapshotFrameProvider: ((Int64, ClockSnapshot?) -> (text: String, offsets: [String]))?
        let offsetScale: CGFloat
        let offsetLayout: PiPOffsetLayout
        let look: LiveLook
        let frameRate: PiPFrameRate
        let renderSize: CGSize
        let rhythm: [Int32]?
        let timeline: SessionTimeline?
        let tags: [String]?
    }
    private var savedRawState: SavedPiPState?
    private var configuredRhythm: [Int32]?
    private var configuredTimeline: SessionTimeline?
    /// The offsets' tags, nil when they are off.
    private(set) var offsetTags: [String]?
    /// A PiP card is starting or floating in this process: the session is `.playback`.
    static var holdingPlayback: Bool { holders.allObjects.contains { $0.holding } }
    /// Fullscreen takes over: one live timer at a time.
    static func stopFloating() { for card in holders.allObjects where card.holding { card.stopPictureInPicture() } }
    /// The session is `.playback` now, which ignores the silent switch: Nanaho's voice
    /// treats the device as silenced only then.
    private(set) static var sessionIsPlayback = false
    /// Her players must stop before the category becomes `.playback`, even on a pending Start.
    static let willHoldPlayback = PassthroughSubject<Void, Never>()
    /// Fired after any floating PiP card finishes stopping (lets idle Practice prepare its own).
    static let didStopFloating = PassthroughSubject<Void, Never>()
    /// Fired whenever a controller gives the playback session back: a stop, a refused or
    /// timed-out start, a Stop during a pending start (practice's queued start waits for it).
    static let didReleasePlayback = PassthroughSubject<Void, Never>()
    /// This controller holds the playback session: a Start pending, the card floating or stopping.
    var holdsPlayback: Bool { holding }
    /// Owners keeping `.playback` active before any Start (practice's home and report while
    /// its card is on), so AVKit finds PiP possible at the Start tap itself and starts inside
    /// the user's gesture. Not holders: no card starts or floats for them, ``holdingPlayback``
    /// stays false, and releasing them never ends a card (the session follows both).
    private static let prewarmers = NSHashTable<AnyObject>.weakObjects()
    static var playbackPrewarmed: Bool { !prewarmers.allObjects.isEmpty }
    /// The floating window's render size as the system reports it
    /// (``pictureInPictureController(_:didTransitionToRenderSize:)``), nil while
    /// PiP is not floating. Shown read-only in the size panel: the system
    /// fits the buffer's aspect into its own window limits, which are
    /// undocumented and differ per device.
    @Published private(set) var windowSize: CGSize?
    /// Expose PiP support as a constant so the dock can update its hint
    /// and disable Start without importing AVKit.
    let isSupported: Bool = AVPictureInPictureController.isPictureInPictureSupported()
    /// Whether AVKit currently reports the attached layer ready for PiP.
    var isPictureInPicturePossible: Bool { pictureInPictureController?.isPictureInPicturePossible ?? false }

    /// Exposed so a SwiftUI `UIViewRepresentable` can host the layer in
    /// the live view hierarchy. PiP cannot start until its backing layer
    /// is attached to a visible window — storing the layer as an orphan
    /// property made
    /// `startPictureInPicture()` a silent no-op.
    let sampleBufferDisplayLayer: AVSampleBufferDisplayLayer
    private var pictureInPictureController: AVPictureInPictureController?
    /// One frame per call: the readout and the offset labels from a single
    /// core render of the given display instant (UTC ms, already calibrated
    /// and snapped; ``follow`` passes a `TimerFrameRenderer`). `offsets` has
    /// up to six entries (``PiPCardLayout``). With one or two, index 0
    /// is the bottom-leading "SS" readout and index 1 the bottom-trailing one,
    /// as in 1.2.x; empty means advanced mode is off.
    private(set) var frameProvider: (Int64) -> (text: String, offsets: [String]) = { _ in ("15:00:00", []) }
    /// Snapshot-aware frame provider (used by Battle Practice so `renderMs`
    /// and `displayStartMs` always come from the same atomic clock snapshot).
    private var snapshotFrameProvider: ((Int64, ClockSnapshot?) -> (text: String, offsets: [String]))?

    private func provideFrame(_ renderMs: Int64, snapshot: ClockSnapshot?) -> (text: String, offsets: [String]) {
        snapshotFrameProvider?(renderMs, snapshot) ?? frameProvider(renderMs)
    }
    /// The battle card's inputs as last applied (``follow(_:battleTime:)``);
    /// nil for a card that follows no model (practice).
    @Published private(set) var inputs: PiPCardInputs?
    private var following: AnyCancellable?
    /// User-set offset-readout size, as a fraction driving the reserved band
    /// thickness (bottom row height / side column width). Set by ``configure``;
    /// see ``drawCard`` for how the band is sized and filled.
    private var offsetScale: CGFloat = PiPTimerController.defaultOffsetScale
    /// Where the advanced-mode offset readouts sit (auto / bottom / sides).
    private var offsetLayout: PiPOffsetLayout = .defaultValue
    private var frameRate: PiPFrameRate = .defaultValue
    /// The PiP look (core `resolve_look` for the PiP surface, always
    /// opaque, never outlined). The built-in look draws exactly the
    /// 1.2.x card.
    private var look: LiveLook = .builtIn(.pip)
    // The PiP floating-window size is derived by the system from the render
    // buffer's ASPECT RATIO, with a device-dependent minimum on the SHORT
    // edge and a scale that keeps the rasterised card crisp - so both the
    // ratio (window shape) and the absolute buffer size (text crispness)
    // matter, and the minimum is per-device, NOT per-show-ms. The buffer
    // size is therefore a single
    // user-configurable value, defaulting per device idiom and overridable
    // via the setup screen's size control; the show-ms toggle only changes whether
    // ``drawCard`` draws ``:CC`` (it recentres the shorter line in the same
    // buffer).
    //
    // Phone and tablet presets keep the digits crisp in a compact window.
    // The size controls let users adjust for the device's minimum window size.
    static let defaultPhonePipSize = CGSize(width: 260, height: 135)
    static let defaultPadPipSize = CGSize(width: 235, height: 145)

    // Independent WIDTH + HEIGHT control - the user adjusts both directly via
    // two sliders. The range is intentionally wide so there is lots of room
    // to tune the card's shape; the font auto-fits the width, so even the
    // narrowest buffer never clips, and the sliders end at the last size that
    // shows every readout (``PiPCardLayout/leastWidth``).
    // Note on PiP behaviour: the system fits the buffer's ASPECT RATIO into
    // its own floating-window size, so changing W or H reshapes the card (the
    // absolute pixel size mostly drives crispness + text-fit). Direct W/H is
    // surfaced because it is the most intuitive control.
    static let minPipWidth: CGFloat = 10
    static let maxPipWidth: CGFloat = 1000
    static let minPipHeight: CGFloat = 10
    static let maxPipHeight: CGFloat = 1000
    static let pipSizeStep: CGFloat = 5

    // Advanced-mode offset readouts size as a FRACTION of the empty band the
    // centred timer leaves (see ``drawCard``). The slider lets the user dial
    // the readouts from small up to "fill the band" (``maxOffsetScale``), so
    // on a short wide card they can grow as large as the timer without
    // overlapping it. Bounded by the band, so it is implicitly bounded by the
    // live card size - there is no separate clamp to the pip height.
    static let minOffsetScale: CGFloat = 0.1
    static let maxOffsetScale: CGFloat = 1.0
    // 0.25 reproduces the small bottom-corner readouts of the original build
    // (which sized the offsets at a fixed ~0.32 of the timer); "Reset to
    // recommended" restores this.
    static let defaultOffsetScale: CGFloat = 0.25
    static let offsetScaleStep: CGFloat = 0.05

    /// Clamp + snap the offset-size fraction so a hand-edited UserDefaults
    /// value can never push the readouts past the band or to zero.
    static func sanitizeOffsetScale(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return defaultOffsetScale }
        let clamped = min(max(value, minOffsetScale), maxOffsetScale)
        return (clamped / offsetScaleStep).rounded() * offsetScaleStep
    }

    /// Recommended render-buffer size for the current device idiom. The
    /// size panel seeds its "Reset to recommended" action from this and
    /// the model falls back to it whenever the user has not set an override.
    static func defaultPipSize() -> CGSize {
        UIDevice.current.userInterfaceIdiom == .pad ? defaultPadPipSize : defaultPhonePipSize
    }

    /// Clamp + snap a candidate buffer size to the supported range so a
    /// hand-edited UserDefaults value or an extreme slider drag can never
    /// produce a degenerate (or system-rejected) buffer.
    static func sanitizePipSize(_ size: CGSize) -> CGSize {
        func snap(_ value: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            let clamped = min(max(value, lo), hi)
            return (clamped / pipSizeStep).rounded() * pipSizeStep
        }
        return CGSize(
            width: snap(size.width, minPipWidth, maxPipWidth),
            height: snap(size.height, minPipHeight, maxPipHeight),
        )
    }

    // Placeholder until ``configure`` sets the resolved size; matches the
    // phone preset so a pre-configure ``renderFrame`` builds a sane buffer.
    private var renderSize = PiPTimerController.defaultPhonePipSize
    /// The card the buffer is laid out on and allocated at: the user's
    /// ``renderSize``, taller by the note lane's shortfall when the lane
    /// would otherwise shrink the digits (``PiPCardLayout/laneGrowth``), and
    /// the room the drawn aids reserve on it. Rebuilt by ``updateCard`` on a
    /// configure, a drawn-aids change or a new readout shape, never per frame.
    private var cardSize = PiPTimerController.defaultPhonePipSize
    private var cardReserve = PiPCardLayout.CueReserve.none
    /// Offset count * 4 + colon count of the last frame (the card's
    /// reference readout); -1 before the first frame.
    private var cardShapeKey = -1
    /// Self-driven PiP render loop. Required because SwiftUI
    /// `.onChange(of:)` stops firing when the app is backgrounded or the
    /// view hierarchy is not actively rendering (e.g. after PiP floats
    /// the card out of the app). Without this, the floating
    /// PiP card freezes the moment the user switches apps.
    let scheduler: FrameGridScheduler
    private var renderLoopRunning = false
    private var realignObserver: NSObjectProtocol?

    /// One producer for digits and cues. The cursor is the first display-clock
    /// instant we have NOT yet submitted (or skipped as identical).
    private var nextPresentationMs: Int64?
    /// Clock revision that produced ``nextPresentationMs``, so a model swap
    /// observed before `didRealign` discards any cursor from the old model.
    private var nextPresentationRevision: UInt64?
    private var lastSamplePTS = CMTime.invalid
    private var wakeRate = 0
    private var configuring = false
    let cue = CueDriver(pump: nil)
    private var cueOn = false
    private var cueGeometry: CueGeometry?
    private var cueGeometryKey: CueGeometryKey?
    private var lastDrawnCueGeneration: UInt64 = 0

    private struct CueGeometryKey: Equatable {
        var window: CGSize?
        var cardSize: CGSize
        var offsetScale: CGFloat
        var offsetLayout: PiPOffsetLayout
        var look: LiveLook
        var timerShape: UInt64
        var offsetCount: Int
        var config: [Int32]
        var drawn: Int32
    }

    /// Inject the scheduler and layer to control wakes and count delivered frames.
    init(scheduler: FrameGridScheduler? = nil, layer: AVSampleBufferDisplayLayer? = nil, clockUse: ClockUse? = nil) {
        self.clockUse = clockUse ?? SharedRemoteClock.shared.use
        sampleBufferDisplayLayer = layer ?? AVSampleBufferDisplayLayer()
        self.scheduler = scheduler ?? FrameGridScheduler(
            label: "pip",
            snapshot: SharedRemoteClock.shared.snapshotSource,
            currentRevision: SharedRemoteClock.shared.revisionSource,
            strict: true,
        )
        super.init()
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.clearFailure()
                self?.reconcile()
                // Preserve healthy pending video and top up even a slow grid.
                if let self, self.renderLoopRunning { self.scheduler.realign() }
            }
        }
        self.scheduler.onFrame = { [weak self] _ in self?.refill() }
        self.cue.setDisplayRate(60)
        self.cue.onDrawnChanged = { [weak self] in self?.cueLayoutChanged() }
        self.cue.followSharedInputs()
    }

    /// Rendering pipeline keyed on a ``CVPixelBufferPool`` rather than
    /// a single shared buffer. A single ``CVPixelBuffer`` held locked
    /// for the controller's lifetime would race with the PiP system
    /// process, which samples the IOSurface asynchronously — on the
    /// rebuild path ``drawCard`` runs ``context.fill(bounds)`` *before*
    /// ``CTLineDraw`` writes glyphs, so any sample taken during that
    /// window saw a blank background. The race fires most often at
    /// the 30/60/120 fps presets (more rebuilds per second) and
    /// during PiP startup / app foreground transitions when the
    /// system samples more aggressively. A pool of IOSurface-backed
    /// buffers gives the layer a stable previous buffer to read while
    /// we draw the next one in a fresh allocation.
    ///
    /// Building heap objects per frame is also still avoided: pool
    /// allocation is essentially a free-list pop + IOSurface refcount
    /// bump, and the ``CMVideoFormatDescription`` is built once at
    /// pipeline construction and reused for every sample buffer.
    private struct RenderPipeline {
        let pixelBufferPool: CVPixelBufferPool
        let allocationLimit: CFDictionary
        let formatDescription: CMVideoFormatDescription
        let pixelWidth: Int
        let pixelHeight: Int
        // Supersampling factor baked into ``pixelWidth``/``pixelHeight``.
        // ``drawCard`` lays the card out in POINTS (``renderSize``); the
        // context is scaled by this so the same layout rasterises into a
        // higher-resolution buffer. See ``makePipeline``.
        let pixelScale: CGFloat
        let nativeScale: CGFloat
        let backgroundColor: CGColor
        let textColor: CGColor
        let fontSize: CGFloat
        let colorSpace: CGColorSpace
    }
    private var pipeline: RenderPipeline?
    /// The last sample submitted (text, offsets, cue generation). The layer
    /// keeps showing its last sample, so a frame equal to it (a wake that
    /// re-renders the frame already shown: a re-align, or show-ms off at
    /// 60 fps, 59 ticks of every 60) is neither drawn nor enqueued. When the
    /// text changes we draw into a fresh pool buffer; the one on screen stays
    /// alive until the PiP system releases its sample, then returns to the
    /// pool's free list. Cleared whenever the shown frame must go in again (a
    /// reconfigure, a new card, the loop's start, a failed layer's flush).
    /// The offsets compare element-wise (the per-frame path builds no joined
    /// key).
    private(set) var lastDrawnText: String = ""
    private var lastDrawnOffsets: [String] = {
        var a: [String] = []
        a.reserveCapacity(NanahoCore.frameOffsetCapacity)
        return a
    }()

    private func sameAsLastDrawn(_ offsets: [String]) -> Bool {
        guard offsets.count == lastDrawnOffsets.count else { return false }
        var i = 0
        while i < offsets.count {
            if offsets[i] != lastDrawnOffsets[i] { return false }
            i += 1
        }
        return true
    }

    /// Render the current grid frame once (configure or a Start, before the loop runs).
    private func renderNextFrame() {
        let grid = scheduler.gridFrameNow(fps: Int64(frameRate.rawValue))
        let frame = provideFrame(grid.renderMs, snapshot: grid.snapshot)
        recoverLayerIfNeeded()
        guard sampleBufferDisplayLayer.isReadyForMoreMediaData else { return }
        _ = renderFrame(text: frame.text, offsets: frame.offsets, pts: mediaTime(),
                        duration: CMTime(value: 1, timescale: frameRate.sampleTimescale))
    }

    private func mediaTime() -> CMTime {
        if let base = sampleBufferDisplayLayer.controlTimebase { return CMTimebaseGetTime(base) }
        return CMClockGetTime(CMClockGetHostTimeClock())
    }

    /// Keep the displayed image across a discontinuity. Only pending video
    /// belongs to the old settings / clock. All our samples are independent.
    private func discardAhead(forceFlush: Bool = false) {
        if forceFlush || (lastSamplePTS.isValid && lastSamplePTS > mediaTime()) {
            sampleBufferDisplayLayer.flush()
        }
        lastSamplePTS = .invalid
        nextPresentationMs = nil
        nextPresentationRevision = nil
        lastDrawnText = ""
    }

    private func recoverLayerIfNeeded() {
        guard sampleBufferDisplayLayer.status == .failed || sampleBufferDisplayLayer.requiresFlushToResumeDecoding else { return }
        discardAhead(forceFlush: true)
        #if DEBUG
        debugLayerRecoveries += 1
        #endif
    }

    /// A sync edit can move time backwards. Invalidate the queued generation
    /// as well as the video, then let the scheduler choose a fresh grid.
    private func restartVideo() {
        guard renderLoopRunning else { return }
        discardAhead()
        cue.reanchor()
        wakeRate = frameRate.rawValue
        scheduler.start(fps: Int64(wakeRate))
    }

    /// A worker wake is a refill opportunity. Read the clock again beside the
    /// layer timebase: after a main-thread stall skip expired slots, never
    /// replay them. The core supplies both the exact digit and its deadline.
    private func refill() {
        guard renderLoopRunning else { return }
        recoverLayerIfNeeded()
        // Readiness is advisory for live video. The layer can turn busy
        // immediately after one enqueue. Admit one bounded batch per ready
        // wake and let the hard pool limit stop a slow consumer.
        guard sampleBufferDisplayLayer.isReadyForMoreMediaData else {
            #if DEBUG
            debugBackpressure += 1
            #endif
            return
        }
        let fps = Int64(frameRate.rawValue)
        let base = mediaTime()
        let nowGrid = scheduler.gridFrameNow(fps: fps)
        let now = nowGrid.tick
        let snapshot = nowGrid.snapshot
        if let rev = snapshot?.revision, let prev = nextPresentationRevision, prev != rev {
            discardAhead()
            cue.reanchor()
        }
        let ns: Int64 = 1_000_000
        let nowMs = now.next_frame_ms - (now.wait_ns + ns - 1) / ns
        // Three 60 Hz frames. At 120 the 100 Hz digits and 60 Hz cues
        // interleave. Slow idle cards queue just their next grid change.
        let horizon = nowMs + (fps > 60 ? 25 : 50)
        var at = max(nextPresentationMs ?? nowMs, nowMs)
        var future = 0
        var rendered = false
        while future < 3 {
            if at > horizon {
                guard future == 0, wakeRate < 60, at <= now.next_frame_ms,
                      !cue.running || !cue.pipRamping else { break }
            }
            guard at <= Int64.max / ns, at >= Int64.min / ns else { break }
            let tick = at == nowMs ? now : NanahoCore.frameTick(utcNs: at * ns, leadMs: 0, fps: fps)
            if cue.running && (nextPresentationMs == nil || at >= cue.pipNextMs) {
                cue.frame(at: Double(at), snapshot: snapshot)
            }
            let edge = cue.running ? cue.pipNextMs : .max
            let next = max(at + 1, min(tick.next_frame_ms, edge))
            let delta = at == nowMs ? 0 : now.wait_ns + (at - now.next_frame_ms) * ns
            let pts = base + CMTime(value: delta, timescale: 1_000_000_000)
            let frame = provideFrame(tick.render_ms, snapshot: snapshot)
            guard renderFrame(text: frame.text, offsets: frame.offsets, pts: pts,
                              duration: CMTime(value: next - at, timescale: 1000)) else { break }
            rendered = true
            nextPresentationMs = next
            nextPresentationRevision = snapshot?.revision
            if at > nowMs { future += 1 }
            at = next
        }
        if rendered, interruptedWhileFloating, isActive, !stopping, systemPictureInPictureActive {
            if let since = interruptedSinceMs {
                if nowMs < since {
                    interruptedSinceMs = nowMs
                } else if nowMs - since >= interruptionClearDelayMs {
                    clearInterrupted()
                }
            } else {
                clearInterrupted()
            }
        }
        // A 10/15/30 fps card needs more refill opportunities only around
        // cue changes. All three digit grids are subsets of the 60 Hz grid.
        let nearCue = cue.running && (cue.pipRamping || cue.pipNextMs < now.next_frame_ms)
        let rate = nearCue ? max(60, frameRate.rawValue) : frameRate.rawValue
        if rate != wakeRate {
            wakeRate = rate
            scheduler.start(fps: Int64(rate))
        }
    }

    /// The drawn aids changed (reduced motion, sync void, config): re-lay the
    /// card out and redraw.
    private func cueLayoutChanged() {
        guard !configuring else { return }
        cueGeometryKey = nil
        lastDrawnText = ""
        updateCard()
        restartVideo()
    }

    /// Lay the card out again for the current inputs: the room the drawn aids
    /// reserve (none for Window Accent alone) and the lane's growth. A new
    /// card size drops the pipeline (the next frame rebuilds it at that size).
    private func updateCard() {
        let shape = cardShapeKey < 0 ? 2 : cardShapeKey
        let fit = Self.cardFit(
            renderSize: renderSize, colons: shape % 4, offsetCount: shape / 4, offsetScale: offsetScale,
            offsetLayout: offsetLayout, fontId: look.font, config: cueOn ? cue.config : nil, layoutAids: cue.layoutAids,
        )
        cardReserve = fit.reserve
        cueGeometryKey = nil
        if fit.size != cardSize {
            cardSize = fit.size
            pipeline = nil
            lastDrawnText = ""
        }
    }

    private struct CardFitKey: Hashable {
        var width: Int
        var height: Int
        var colons: Int
        var offsetCount: Int
        var offsetScale: Int
        var offsetLayout: String
        var fontId: String
        var config: [Int32]
        var layoutAids: Int32
    }

    private static var cardFitCache: [CardFitKey: (size: CGSize, reserve: PiPCardLayout.CueReserve)] = [:]

    /// The card a user size becomes with these aids (``cardSize`` /
    /// ``cardReserve``). ``colons``
    /// picks the reference readout ("00:00:00", "00:00").
    static func cardFit(
        renderSize: CGSize, colons: Int, offsetCount: Int, offsetScale: CGFloat, offsetLayout: PiPOffsetLayout,
        fontId: String, config: [Int32]?, layoutAids: Int32,
    ) -> (size: CGSize, reserve: PiPCardLayout.CueReserve) {
        guard let config else { return (renderSize, .none) }
        let key = CardFitKey(
            width: Int((renderSize.width * 2).rounded()),
            height: Int((renderSize.height * 2).rounded()),
            colons: colons,
            offsetCount: offsetCount,
            offsetScale: Int((offsetScale * 100).rounded()),
            offsetLayout: offsetLayout.rawValue,
            fontId: fontId,
            config: config,
            layoutAids: layoutAids,
        )
        if let hit = cardFitCache[key] { return hit }
        let base = cueReserve(config: config, aids: layoutAids, fontId: fontId, brief: colons < 2)
        let timerText = colons == 1 ? "00:00" : "00:00:00", offsets = Array(repeating: "00", count: offsetCount)
        let scale = sanitizeOffsetScale(offsetScale)
        func digits(_ size: CGSize, _ reserve: PiPCardLayout.CueReserve) -> CGFloat {
            PiPCardLayout.compute(
                cardSize: size, timerText: timerText, offsetTexts: offsets, offsetScale: scale,
                offsetLayout: offsetLayout, fontId: fontId, cueReserve: reserve, timerOnly: true,
            ).timer.font.pointSize
        }
        /// The card with the room the aids take beside digits of `fs` points, and the digits it then has.
        func card(_ fs: CGFloat) -> (size: CGSize, reserve: PiPCardLayout.CueReserve, digits: CGFloat) {
            // Lines and gaps have least widths, so on small digits the aids take more em than the
            // reserve's reference size says (a little smaller still for hours). The digits' own
            // margin holds the first of it, less what a lone circle has of it already.
            let fs = 0.8 * fs
            let room = CueRoom.at(config: config, drawn: layoutAids, fontId: fontId, fs: fs, brief: colons < 2)
            let circle = max(0, room.reach - room.gwP / 2) / fs
            var reserve = base
            reserve.leftEm = max(base.leftEm, room.left / fs - max(0, TimerInk.padXEm - 0.02 - circle))
            reserve.laneEm = max(base.laneEm, (room.top + room.bottom) / fs - 0.08)
            reserve.reachEm = room.reach / fs
            reserve.growH = PiPCardLayout.laneGrowth(
                cardSize: renderSize, timerText: timerText, offsetCount: offsetCount, offsetScale: scale,
                offsetLayout: offsetLayout, fontId: fontId, cueReserve: reserve,
            )
            let size = CGSize(width: renderSize.width, height: renderSize.height + reserve.growH)
            return (size, reserve, digits(size, reserve))
        }
        var result: (size: CGSize, reserve: PiPCardLayout.CueReserve) = (renderSize, base)
        if base.leftEm > 0 || base.laneEm > 0 {
            var high = digits(renderSize, base)
            var fit = card(high)
            if fit.digits < 0.999 * high {
                // More room makes the digits smaller, and smaller digits need more: the largest that hold.
                var low: CGFloat = 0.5
                high = fit.digits
                fit = card(low)
                for _ in 0..<6 where high - low > 0.05 {
                    let mid = (low + high) / 2, next = card(mid)
                    if next.digits >= mid { (low, fit) = (mid, next) } else { high = mid }
                }
            }
            result = (fit.size, fit.reserve)
        }
        if cardFitCache.count > 512 { cardFitCache.removeAll(keepingCapacity: true) }
        cardFitCache[key] = result
        return result
    }

    /// The room in em, for fits that solve for the digit size (it is close to linear in it).
    static func cueReserve(config: [Int32], aids: Int32, fontId: String, brief: Bool) -> PiPCardLayout.CueReserve {
        guard aids & ~Customization.RhythmAid.accent & 31 != 0 else { return .none }
        let fs: CGFloat = 80
        let r = CueRoom.at(config: config, drawn: aids, fontId: fontId, fs: fs, brief: brief)
        return PiPCardLayout.CueReserve(
            leftEm: r.left / fs, laneEm: (r.top + r.bottom) / fs,
            laneAbove: config[Customization.RhythmSlot.highwayLane] == 1,
            reachEm: r.reach / fs, wayEm: r.way / fs,
        )
    }

    /// Where the aids sit on a laid-out card (top-left points): the digits'
    /// ink row, the seconds pair, the gutter left of the digits and the lane
    /// against them (the reserved room).
    static func cueAnchors(layout: PiPCardLayout, room: CueRoom, config: [Int32], look: LiveLook) -> CueAnchors {
        let t = layout.timer
        let fs = t.font.pointSize
        let row = CGRect(x: t.center.x - t.inkSize.width / 2, y: t.center.y - t.inkSize.height / 2,
                         width: t.inkSize.width, height: t.inkSize.height)
        let secs = CueMetrics.seconds(text: t.text, fontId: look.font, style: t.colonStyle)
        let left = secs.map { t.origin.x + $0.left * fs } ?? row.minX
        let right = secs.map { t.origin.x + $0.right * fs } ?? row.maxX
        let above = config[Customization.RhythmSlot.highwayLane] == 1
        let ground = Int32(truncatingIfNeeded: (cardColors(look).background.components.map { c -> Int in
            c.count >= 3 ? (Int(c[0] * 255 + 0.5) << 16) | (Int(c[1] * 255 + 0.5) << 8) | Int(c[2] * 255 + 0.5) : 0
        } ?? 0))
        return CueAnchors(
            fs: fs, asc: t.ink.top * fs, row: row, secondsLeft: left, secondsRight: right, secondsPenX: left,
            baselineY: t.origin.y, laneEdge: above ? row.minY - room.top : row.maxY + room.bottom,
            gutterLeft: row.minX - room.left, seeThrough: false, groundRgb: ground, fontId: look.font,
        )
    }

    #if DEBUG
    /// `-pipOpen` measurements: the card the buffer is laid out on and its digit size.
    var debugCardSize: CGSize { cardSize }
    private(set) var debugBackpressure = 0
    private(set) var debugLayerRecoveries = 0
    private(set) var debugPoolMisses = 0
    var debugVideoLeadMs: Double {
        lastSamplePTS.isValid ? max(0, (lastSamplePTS - mediaTime()).seconds * 1000) : 0
    }
    var debugTimerPointSize: CGFloat {
        PiPCardLayout.compute(
            cardSize: cardSize, timerText: "02:59:00", offsetTexts: [], offsetScale: offsetScale,
            offsetLayout: offsetLayout, fontId: look.font, cueReserve: cardReserve,
        ).timer.font.pointSize
    }
    #endif

    /// The cue geometry for the card's current configuration, rebuilt only
    /// when an input changes (the per-frame path compares, nothing more).
    private func currentCueGeometry(text: String, offsets: [String]) -> CueGeometry? {
        let shape = text.utf8.withContiguousStorageIfAvailable { PiPCardGlyphs.shape($0) } ?? UInt64(text.utf8.count)
        let key = CueGeometryKey(
            window: windowSize, cardSize: cardSize, offsetScale: offsetScale, offsetLayout: offsetLayout, look: look,
            timerShape: shape, offsetCount: offsets.count, config: cue.config, drawn: cue.drawn,
        )
        if key == cueGeometryKey { return cueGeometry }
        cueGeometryKey = key
        cueGeometry = Self.cueGeometry(
            cardSize: cardSize, text: text, offsets: offsets, offsetScale: offsetScale, offsetLayout: offsetLayout,
            look: look, config: cue.config, drawn: cue.drawn, layoutAids: cue.layoutAids, cueReserve: cardReserve,
            displayScale: pipeline?.nativeScale ?? 2, window: windowSize,
        )
        return cueGeometry
    }

    /// The aids' geometry on a card laid out with their reserved room
    /// (``cueReserve``: the card's own, lane growth included; nil = the room
    /// on an ungrown card).
    static func cueGeometry(
        cardSize: CGSize, text: String, offsets: [String], offsetScale: CGFloat, offsetLayout: PiPOffsetLayout,
        look: LiveLook, config: [Int32], drawn: Int32, layoutAids: Int32, cueReserve reserve: PiPCardLayout.CueReserve? = nil,
        displayScale: CGFloat = 3, window: CGSize? = nil,
    ) -> CueGeometry {
        let layout = PiPCardLayout.compute(
            cardSize: cardSize, timerText: text, offsetTexts: offsets, offsetScale: offsetScale,
            offsetLayout: offsetLayout, fontId: look.font,
            cueReserve: reserve ?? cueReserve(config: config, aids: layoutAids, fontId: look.font, brief: CueRoom.brief(text)),
        )
        let ink = TimerInk.forFace(look.font)
        let fs = layout.timer.font.pointSize
        let room = CueRoom.compute(
            config: config, drawn: layoutAids, fs: fs, asc: ink.top * fs,
            slot: CGFloat(ink.digitAdvance) / CGFloat(ink.unitsPerEm) * fs, brief: CueRoom.brief(text),
        )
        let anchors = cueAnchors(layout: layout, room: room, config: config, look: look)
        // The system scales the supersampled card into the PiP window. One
        // buffer pixel can be a fraction of a pixel on the phone.
        let shown = window.map { PiPCardLayout.previewWindowSize(for: cardSize, reported: $0) } ?? cardSize
        let scale = displayScale * shown.width / max(cardSize.width, 1)
        return CueGeometry(config: config, drawn: drawn, room: room, anchors: anchors, displayScale: scale)
    }

    /// Follow the setup model: the card applies its inputs now and again
    /// whenever one of them changes. A Combine sink on the model, not a
    /// SwiftUI change callback: SwiftUI stops running those once the app is
    /// in the background and the card must still follow every edit
    /// or a zone change while the game is in front. `battleTime` is the
    /// committed one the card started with (the fallback while the pickers
    /// hold no valid time).
    func follow(_ model: TimerAppModel, battleTime: String) {
        apply(PiPCardInputs(model: model, battleTime: battleTime))
        // Will-change: read the model on the next main-queue turn, once the change landed.
        following = model.objectWillChange.merge(with: model.draftChanges)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak model] _ in
                guard let self, let model, let current = self.savedBattleInputs ?? self.inputs else { return }
                let next = PiPCardInputs(model: model, battleTime: current.battleTime)
                guard next != current else { return }
                if self.practiceTakeoverActive {
                    // Remember the latest battle edits so endPracticeTakeover() restores them.
                    self.savedBattleInputs = next
                } else {
                    self.apply(next)
                }
            }
    }

    /// Seamlessly switch this already-floating battle PiP card to render the
    /// Battle Practice timer without closing or flickering the PiP window.
    func beginPracticeTakeover(
        frameProvider: @escaping (Int64) -> (text: String, offsets: [String]),
        snapshotFrameProvider: ((Int64, ClockSnapshot?) -> (text: String, offsets: [String]))? = nil,
        offsetScale: CGFloat,
        offsetLayout: PiPOffsetLayout,
        look: LiveLook,
        frameRate: PiPFrameRate,
        renderSize: CGSize,
        rhythm: [Int32]?,
        practice: PracticeClock,
        tags: [String]? = nil,
    ) {
        takeoverID = UUID()
        if !practiceTakeoverActive {
            savedBattleInputs = inputs
            savedRawState = SavedPiPState(
                frameProvider: self.frameProvider,
                snapshotFrameProvider: self.snapshotFrameProvider,
                offsetScale: self.offsetScale,
                offsetLayout: self.offsetLayout,
                look: self.look,
                frameRate: self.frameRate,
                renderSize: self.renderSize,
                rhythm: configuredRhythm,
                timeline: configuredTimeline,
                tags: offsetTags,
            )
            practiceTakeoverActive = true
        }
        configure(
            frameProvider: frameProvider,
            snapshotFrameProvider: snapshotFrameProvider,
            offsetScale: offsetScale,
            offsetLayout: offsetLayout,
            look: look,
            frameRate: frameRate,
            renderSize: renderSize,
            rhythm: rhythm,
            timeline: nil,
            practice: practice,
            tags: tags,
        )
    }

    /// Restore the floating PiP card back to its real Battle timer when leaving
    /// Battle Practice, without stopping the floating PiP window.
    func endPracticeTakeover(id: UUID? = nil) {
        guard practiceTakeoverActive, id == nil || id == takeoverID else { return }
        takeoverID = nil
        practiceTakeoverActive = false
        let restored = savedBattleInputs
        let raw = savedRawState
        savedBattleInputs = nil
        savedRawState = nil
        if let restored {
            apply(restored)
        } else if let raw {
            configure(
                frameProvider: raw.frameProvider,
                snapshotFrameProvider: raw.snapshotFrameProvider,
                offsetScale: raw.offsetScale,
                offsetLayout: raw.offsetLayout,
                look: raw.look,
                frameRate: raw.frameRate,
                renderSize: raw.renderSize,
                rhythm: raw.rhythm,
                timeline: raw.timeline,
                practice: nil,
                tags: raw.tags,
            )
        }
        held = false
    }

    private func apply(_ inputs: PiPCardInputs) {
        self.inputs = inputs
        let timeline = inputs.timeline
        let renderer = timeline.makeRenderer(offsetsMs: inputs.offsetsMs, showCentiseconds: inputs.showMs)
        configure(
            frameProvider: { renderMs in
                renderer.render(nowUtcMs: renderMs)
                return (renderer.text, renderer.offsetTexts)
            },
            offsetScale: inputs.offsetScale,
            offsetLayout: inputs.offsetLayout,
            look: inputs.look,
            frameRate: inputs.frameRate,
            renderSize: inputs.size,
            rhythm: inputs.rhythm,
            timeline: timeline,
            tags: inputs.tags
        )
    }

    /// Called once when the host view appears. Intentionally lightweight
    /// and defensive — any failure here must not propagate because this
    /// runs on the main thread while a modal is presenting.
    func configure(
        frameProvider: @escaping (Int64) -> (text: String, offsets: [String]),
        snapshotFrameProvider: ((Int64, ClockSnapshot?) -> (text: String, offsets: [String]))? = nil,
        offsetScale: CGFloat = PiPTimerController.defaultOffsetScale,
        offsetLayout: PiPOffsetLayout = .defaultValue,
        look: LiveLook = .builtIn(.pip),
        frameRate: PiPFrameRate,
        renderSize: CGSize,
        rhythm: [Int32]? = nil,
        timeline: SessionTimeline? = nil,
        practice: PracticeClock? = nil,
        tags: [String]? = nil,
    ) {
        configuring = true
        offsetTags = tags
        self.frameProvider = frameProvider
        self.snapshotFrameProvider = snapshotFrameProvider
        configuredRhythm = rhythm
        configuredTimeline = timeline
        cueOn = CueSurfaceInput.on(rhythm) && (timeline != nil || practice != nil)
        if let rhythm { cue.setConfig(rhythm) }
        cue.setTimeline(cueOn ? timeline : nil)
        cue.setBattleStart(nil, practice: cueOn ? practice : nil)
        cueGeometryKey = nil
        self.look = look
        self.offsetScale = Self.sanitizeOffsetScale(offsetScale)
        self.offsetLayout = offsetLayout
        self.frameRate = frameRate
        // A buffer-size change (the setup screen's size control) invalidates the
        // existing pipeline - whose ``CVPixelBufferPool`` + format
        // description are sized to the OLD card - so ``updateCard`` tears it
        // down and the next ``renderFrame`` rebuilds it at the new size.
        // Sanitised here too so the controller never builds a degenerate pool.
        //
        // A buffer-size change rebuilds the pipeline at the new size; the
        // next ``renderFrame`` enqueues a sample buffer with the new aspect
        // ratio, and the system resizes the floating PiP window to match IN
    // REAL TIME, including while the card is
    // already floating. So this
        // applies the change unconditionally; the size panel drives it live as
        // the user drags the size sliders.
        self.renderSize = Self.sanitizePipSize(renderSize)
        // The aids' room and the lane's growth for the new inputs (sized
        // before the seed frame, so PiP starts at its final aspect).
        updateCard()
        // Force a redraw on the first ``renderFrame`` after reconfigure
        // (a pending-video flush keeps the previous image until it arrives)
        // even if the formatted text happens to match the previously-
        // drawn frame. This matters when the caller swaps
        // ``frameProvider`` mid-session (a timezone or battle-time
        // change reaching ``follow``), and after a size change that
        // just invalidated ``pipeline`` above.
        lastDrawnText = ""
        lastDrawnOffsets.removeAll(keepingCapacity: true)
        // A running card re-ticks at once at the (possibly new) rate, instead
        // of sleeping out a wait armed for the old one (10 -> 60 fps would
        // otherwise wait up to 100 ms and skip the new-rate frames).
        configuring = false
        restartVideo()
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            renderSeedFrameIfIdle()
            return
        }
        if sampleBufferDisplayLayer.controlTimebase == nil {
            prepareTimebase()
        }
        sampleBufferDisplayLayer.videoGravity = .resizeAspect

        if pictureInPictureController == nil {
            let source = AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: sampleBufferDisplayLayer,
                playbackDelegate: self,
            )
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            controller.requiresLinearPlayback = true
            controller.canStartPictureInPictureAutomaticallyFromInline = false
            // KVC to hide the system progress bar + play/pause + skip
            // buttons on the floating PiP card. controlsStyle=1 hides
            // progress+playback+skip but keeps the close (X) button
            // reachable so the user can dismiss PiP. controlsStyle=2
            // (iOS 16+) hides ALL controls including the close button —
            // NOT used because tapping the PiP card with no close
            // button brings the user back to the app, which is
            // undesirable during gameplay.
            //
            // This is the same KVC trick shipped by CaiWanFeng/PiP,
            // Agora, and khanhduytran0/FrontBoardAppLauncher. Guarded
            // by responds(to:) to avoid NSUndefinedKeyException on iOS
            // versions where the private setter is absent.
            //
            // No other size lever works on the sample-buffer route.
            if controller.responds(to: NSSelectorFromString("setControlsStyle:")) {
                controller.setValue(1, forKey: "controlsStyle")
            }
            pictureInPictureController = controller
            // A close from SpringBoard can lose its delegate callback. During a requested
            // stop, let didStop (or the bounded confirmation) finish the animation.
            activityWatch = controller.observe(\.isPictureInPictureActive, options: [.new]) { [weak self] controller, _ in
                self?.deliver(controller) { card in
                    if card.systemPictureInPictureActive {
                        if card.stopWhenStarted { card.started() }
                    } else if card.isActive, !card.stopping {
                        card.stopped()
                    }
                }
            }
        }

        // Render exactly ONE frame so the ``AVSampleBufferDisplayLayer``
        // has visible content for the PiP system to grab when the user
        // taps Start floating. The render timer no longer auto-starts
        // here — it's gated to
        // ``pictureInPictureControllerDidStartPictureInPicture`` and
        // cancelled in ``pictureInPictureControllerDidStopPictureInPicture``
        // so the main thread is not driving 30/60/120 fps Core Text
        // passes while the user is still on the picker, or after they
        // close PiP. The opaque setup background (``PiPBackdropHost``)
        // fully hides the layer while inline, so the user never sees this stale
        // pre-rendered frame — it exists purely for the PiP system to
        // grab on start.
        renderSeedFrameIfIdle()
    }

    /// The one synchronous frame of an idle card. While the loop runs, the
    /// re-ticked scheduler is the only presenter: a frame drawn here from its
    /// own read could be newer than the one the worker already queued, which
    /// would then show after it (the card stepping back a frame).
    private func renderSeedFrameIfIdle() {
        guard !renderLoopRunning else { return }
        renderNextFrame()
    }

    nonisolated deinit {
        scheduler.stop()
        stopConfirm?.cancel()
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        if let clockToken {
            Task { @MainActor [clockUse, clockToken] in clockUse.release(clockToken) }
        }
        // Released while starting or floating: no stop callback comes.
        if holding { Task { @MainActor in PiPTimerController.applySession() } }
        if let realignObserver { NotificationCenter.default.removeObserver(realignObserver) }
        // Pool buffers are reference-counted and lock per frame via
        // ``defer`` in ``drawNextFrame``, so deinit has no long-held
        // lock to release. Releasing ``pipeline`` (and with it the
        // pool reference) lets ARC tear down the pool and any
        // remaining buffers.
    }

    /// Independent PiP render loop. Keeps the PiP sample buffer layer
    /// updated even when SwiftUI stops re-evaluating the setup screen
    /// (backgrounding, Home, or switching apps). The `picture-in-picture`
    /// background mode keeps the app running while PiP is active.
    ///
    /// The scheduler wakes on its own queue: a ONE-SHOT timer re-armed every
    /// frame for the absolute deadline from that wake's clock read (never a
    /// repeating timer). The newest wake refills the timed queue even when
    /// the setup screen is no longer visible.
    func startRenderTimer() {
        stopRenderTimer()
        guard !held else {
            // It floats only now: the round as it stands.
            cue.setLive(false, still: 0)
            lastDrawnText = ""
            return renderSeedFrameIfIdle()
        }
        renderLoopRunning = true
        cue.setLive(true)
        restartVideo()
        // A sync round or calibration edit can move the clock under the
        // pending wake: re-tick now and re-arm from the new grid.
        realignObserver = NotificationCenter.default.addObserver(
            forName: SharedRemoteClock.didRealign,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartVideo() }
        }
    }

    func stopRenderTimer() {
        renderLoopRunning = false
        discardAhead()
        scheduler.stop()
        cue.setLive(false)
        if let realignObserver {
            NotificationCenter.default.removeObserver(realignObserver)
            self.realignObserver = nil
        }
    }

    func startPictureInPicture() {
        guard !holding, !stopping else { return }
        if let other = Self.activeFloating, other !== self {
            clearFailure()
            recordFailure("already-floating", category: .busy)
            return
        }
        // The session refused `.playback`: nothing can float, the refusal is reported.
        guard startRequested() else { return }
        guard let controller = pictureInPictureController else { return startFailed(reason: "no-controller") }
        if controller.isPictureInPicturePossible {
            armStartConfirm(ms: Self.startConfirmMs)
            controller.startPictureInPicture()
            // On cold starts (before AVAudioSession/.playback or sample-buffer dimensions have
            // settled in AVPictureInPicturePlatformAdapter), `isPictureInPicturePossible` can
            // already read `true` while internal adapter status is still 0 (`Prohibited`). AVKit
            // then silently drops `startPictureInPicture()` without calling `willStart` or
            // `failedToStart`, and flips status 0 -> 1 a millisecond later. Watch and retry
            // briefly until `willStart` or `didStart` confirms AVKit accepted the request.
            if !avkitStarting && !isActive {
                watchPossibleForRetry(controller)
                scheduleStartRetry(attempt: 0)
            }
            return
        }
        // Not possible yet: it may turn true once the session just taken settles
        // (start then), or stay false while another app's card holds PiP, where a
        // request floats nothing and nothing calls back (refused after the grace).
        armStartGrace(ms: Self.startGraceMs)
        let generation = request.withLock { $0 }
        possibleWatch = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] c, _ in
            guard c.isPictureInPicturePossible else { return }
            DispatchQueue.main.async {
                guard let self, self.request.withLock({ $0 }) == generation, self.pictureInPictureController === c else { return }
                self.becamePossible()
            }
        }
    }

    private func watchPossibleForRetry(_ controller: AVPictureInPictureController) {
        possibleWatch?.invalidate()
        let generation = request.withLock { $0 }
        possibleWatch = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] c, _ in
            guard c.isPictureInPicturePossible else { return }
            DispatchQueue.main.async {
                guard let self, self.request.withLock({ $0 }) == generation, self.pictureInPictureController === c else { return }
                self.retryAVKitStartNow()
            }
        }
    }

    private func scheduleStartRetry(attempt: Int) {
        startRetry?.cancel()
        startRetry = nil
        guard attempt < Self.startRetryDelaysMs.count else { return }
        let prev = attempt > 0 ? Self.startRetryDelaysMs[attempt - 1] : 0
        let delta = max(20, Self.startRetryDelaysMs[attempt] - prev)
        let generation = request.withLock { $0 }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.request.withLock({ $0 }) == generation, self.holding, !self.isActive, !self.avkitStarting, !self.stopWhenStarted else { return }
            self.retryAVKitStartNow()
            if self.holding && !self.isActive && !self.avkitStarting && !self.stopWhenStarted {
                self.scheduleStartRetry(attempt: attempt + 1)
            }
        }
        startRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delta), execute: work)
    }

    private func retryAVKitStartNow() {
        guard holding, !isActive, !avkitStarting, !stopWhenStarted else { return }
        guard let controller = pictureInPictureController, controller.isPictureInPicturePossible else { return }
        if !renderLoopRunning { lastDrawnText = "" }
        renderSeedFrameIfIdle()
        controller.startPictureInPicture()
    }

    /// The round is over. Keep the real battle available even for a cancelled
    /// start that floats late, or a foreground stop overtaken by Home.
    func retire(to model: TimerAppModel, background: Bool = false) {
        guard holding, !returned else { return }
        returnModel = model
        Self.closing.insert(self)
        if background { finishStopInBackground() }
        stopPictureInPicture()
    }

    func finishStopInBackground() {
        guard Self.closing.contains(self), backgroundStop == .invalid else { return }
        backgroundStop = UIApplication.shared.beginBackgroundTask(withName: "Close Practice PiP") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundStop() }
        }
        // The source must stay live for every frame AVKit may still display.
        if !isActive && systemPictureInPictureActive { started() }
        if isActive { returnToBattle() }
        // A request during the Home animation can be ignored. Retry once after
        // the transition, only for the same unanswered stop.
        let generation = request.withLock { $0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self] in
            guard let self, self.request.withLock({ $0 }) == generation,
                  self.backgroundStop != .invalid, self.stopping,
                  self.systemPictureInPictureActive else { return }
            self.pictureInPictureController?.stopPictureInPicture()
        }
    }

    private func endBackgroundStop() {
        guard backgroundStop != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundStop)
        backgroundStop = .invalid
    }

    private func returnToBattle() {
        guard let model = returnModel, !returned else { return }
        follow(model, battleTime: model.savedBattleTime)
        held = false
        if !renderLoopRunning { startRenderTimer() }
        if !isActive { isActive = true }
        BattleWindow.shared.returned = self
    }

    /// A quick return or replay can beat didStop in either direction. A live
    /// survivor is borrowable immediately. A later didStop still ends that loan.
    func reconcile() {
        guard pictureInPictureController != nil || isSystemPictureInPictureActive != nil else { return }
        if systemPictureInPictureActive {
            if !isActive && !stopping { started() }
            if stopping { resolveStop() }
        } else if isActive || stopping {
            stopped()
        }
    }

    func reconcileFloating() {
        reconcile()
        for card in Self.holders.allObjects where card !== self { card.reconcile() }
    }

    private func resolveStop() {
        guard systemPictureInPictureActive else { return stopped() }
        cancelStopConfirm()
        stopping = false
        if Self.closing.remove(self) != nil { returnToBattle() }
        endBackgroundStop()
        if !isActive { started() }
        else if !renderLoopRunning { startRenderTimer() }
    }

    func stopPictureInPicture() {
        guard holding, !stopping else { return }
        clearInterrupted()
        if startGrace != nil {
            // Still waiting: AVKit was never asked, so nothing will call back.
            endStartWait()
            releaseSession()
            return
        }
        possibleWatch?.invalidate()
        possibleWatch = nil
        startRetry?.cancel()
        startRetry = nil
        cancelStartConfirm()
        if isActive {
            stopping = true
            if !returned { stopRenderTimer() }
            armStopConfirm()
        }
        if holding && !isActive {
            stopWhenStarted = true
            armStartConfirm(ms: Self.startConfirmMs)
        }
        pictureInPictureController?.stopPictureInPicture()
    }

    /// The waiting Start fails after `ms` unless PiP floats or the wait ends first.
    func armStartGrace(ms: Int) {
        let generation = request.withLock { $0 }
        let grace = DispatchWorkItem { [weak self] in
            guard let self, self.request.withLock({ $0 }) == generation, self.startGrace != nil else { return }
            self.startFailed(reason: "grace-timeout")
        }
        startGrace = grace
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms), execute: grace)
    }

    /// Safety timeout after asking AVKit to start (or stopping a pending start): if AVKit never
    /// delivers didStart / didStop / failedToStart, release the playback session so it cannot wedge.
    func armStartConfirm(ms: Int) {
        cancelStartConfirm()
        let generation = request.withLock { $0 }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.request.withLock({ $0 }) == generation, self.startConfirm != nil, !self.isActive else { return }
            self.startConfirm = nil
            if self.systemPictureInPictureActive {
                self.started()
            } else if self.stopWhenStarted {
                self.stopWhenStarted = false
                self.cancelledStartGivenUp = true
                self.releaseSession()
            } else {
                self.startFailed(reason: "confirm-timeout")
            }
        }
        startConfirm = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms), execute: work)
    }

    private func cancelStartConfirm() {
        startConfirm?.cancel()
        startConfirm = nil
    }

    private var systemPictureInPictureActive: Bool {
        isSystemPictureInPictureActive?() ?? (pictureInPictureController?.isPictureInPictureActive == true)
    }

    private func currentGridMs() -> Int64 {
        let tick = scheduler.frameNow(fps: Int64(frameRate.rawValue))
        let ns: Int64 = 1_000_000
        return tick.next_frame_ms - (tick.wait_ns + ns - 1) / ns
    }

    private func markInterrupted() {
        interruptedWhileFloating = true
        interruptedSinceMs = currentGridMs()
    }

    private func clearInterrupted() {
        interruptedWhileFloating = false
        interruptedSinceMs = nil
    }

    /// Safety timeout after asking AVKit to stop PiP: if `didStop` never arrives,
    /// finalize teardown when PiP is inactive or clear `stopping` when still active. A
    /// cancelled Start's card that will not close is then a floating card like any other, so
    /// Stop, its late `didStop` and the next Start all work again.
    private func armStopConfirm() {
        cancelStopConfirm()
        let requestGen = request.withLock { $0 }
        let stopGen = stopGeneration
        let delay = max(0, stopTimeoutInterval)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      self.request.withLock({ $0 }) == requestGen,
                      self.stopGeneration == stopGen,
                      self.stopConfirm != nil,
                      self.stopping else { return }
                self.stopConfirm = nil
                self.resolveStop()
            }
        }
        stopConfirm = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelStopConfirm() {
        stopGeneration &+= 1
        stopConfirm?.cancel()
        stopConfirm = nil
    }

    private func becamePossible() {
        guard startGrace != nil else { return }
        endStartWait()
        guard let controller = pictureInPictureController else { return startFailed(reason: "no-controller") }
        armStartConfirm(ms: Self.startConfirmMs)
        if !renderLoopRunning { lastDrawnText = "" }
        renderSeedFrameIfIdle()
        controller.startPictureInPicture()
        if !avkitStarting && !isActive {
            watchPossibleForRetry(controller)
            scheduleStartRetry(attempt: 0)
        }
    }

    private func endStartWait() {
        possibleWatch?.invalidate()
        possibleWatch = nil
        startGrace?.cancel()
        startGrace = nil
        startRetry?.cancel()
        startRetry = nil
        cancelStartConfirm()
    }

    /// A Start request: the card holds the playback session from here until
    /// it stops or the start fails. False when the session refused `.playback`
    /// (then the start has already failed: nothing holds it).
    @discardableResult
    func startRequested() -> Bool {
        guard !isActive, !stopping, !stopWhenStarted else { return false }
        returnModel = nil
        request.withLock { $0 &+= 1 }
        acquireClock()
        endStartWait()
        cancelStopConfirm()
        clearInterrupted()
        avkitStarting = false
        clearFailure()
        stopWhenStarted = false
        cancelledStartGivenUp = false
        DebugPiPAudio.controller = self
        guard holdSession() else {
            startFailed(reason: "audio-session")
            return false
        }
        // AVKit shows the layer's sample during its transition: force a fresh
        // frame right after `.playback` activates, even if `configure` drew
        // the same text milliseconds earlier before the session switched.
        if !renderLoopRunning { lastDrawnText = "" }
        renderSeedFrameIfIdle()
        // An empty layer (a consumer not ready, a failed layer) leaves AVKit nothing to
        // float: the retries draw it again, the log says so.
        DebugPiPAudio.log("seed", ["enqueued": renderLoopRunning || !lastDrawnText.isEmpty])
        return true
    }

    /// AVKit accepted the start request (`pictureInPictureControllerWillStartPictureInPicture`).
    func willStart() {
        guard !isActive, !stopping else { return }
        acquireClock()
        if !holding { holdSession(evenIfRefused: true) }
        resumeCancelledStart()
        avkitStarting = true
        if startConfirm == nil { armStartConfirm(ms: Self.startConfirmMs) }
        possibleWatch?.invalidate()
        possibleWatch = nil
        startGrace?.cancel()
        startGrace = nil
        startRetry?.cancel()
        startRetry = nil
    }

    /// AVKit answers a cancelled Start after it was given up: the cancel still stands.
    private func resumeCancelledStart() {
        guard cancelledStartGivenUp else { return }
        cancelledStartGivenUp = false
        stopWhenStarted = true
    }

    /// PiP floats the card (``pictureInPictureControllerDidStartPictureInPicture``).
    func started() {
        guard !isActive, !stopping else { return }
        acquireClock()
        endStartWait()
        avkitStarting = false
        // AVKit floats the card already: it holds the session whatever the session answers,
        // a card about to be stopped too.
        if !holding { holdSession(evenIfRefused: true) }
        resumeCancelledStart()
        guard !stopWhenStarted, returnModel == nil else {
            stopWhenStarted = false
            stopping = true
            if returnModel != nil {
                Self.closing.insert(self)
                returnToBattle()
            }
            armStopConfirm()
            pictureInPictureController?.stopPictureInPicture()
            return
        }
        stopping = false
        cancelStopConfirm()
        clearInterrupted()
        clearFailure()
        isActive = true
        DebugPiPAudio.log("started")
        // The render loop runs only while the card floats: no 30-120 fps
        // Core Text passes against a covered layer while the setup screen is up.
        startRenderTimer()
    }

    /// The card stopped (``pictureInPictureControllerDidStopPictureInPicture``).
    func stopped() {
        // A duplicate didStop for the previous card may land during a
        // queued replay, before AVKit has accepted its Start.
        guard isActive || stopping || stopWhenStarted || avkitStarting else { return }
        let interruptedStop = interruptedWhileFloating && !stopping
        clearInterrupted()
        stopWhenStarted = false
        endStartWait()
        cancelStopConfirm()
        avkitStarting = false
        stopping = false
        stopRenderTimer()
        if practiceTakeoverActive { endPracticeTakeover() }
        releaseSession()
        windowSize = nil
        isActive = false
        if interruptedStop { recordFailure("interrupted") }
        DebugPiPAudio.log("stopped")
        Self.didStopFloating.send()
    }

    /// The Start floated nothing (refused, or AVKit's failed-to-start callback).
    func startFailed(reason: String? = nil) {
        // A failed retry can arrive after another attempt already floated.
        guard clockToken != nil, !isActive, !stopping else { return }
        if systemPictureInPictureActive { return started() }
        endStartWait()
        avkitStarting = false
        if !stopWhenStarted { recordFailure(reason) }
        stopWhenStarted = false
        releaseSession()
    }

    private func clearFailure() {
        if startFailure != nil { startFailure = nil }
        if startRefused { startRefused = false }
        lastStartError = nil
    }

    private func recordFailure(_ reason: String?, category: StartFailure = .failed) {
        lastStartError = reason
        // Possibility and timeouts are not proof of contention.
        startFailure = category
        startRefused = true
    }

    private func acquireClock() {
        if clockToken == nil { clockToken = clockUse.acquire() }
    }

    private func releaseClock() {
        if let clockToken { clockUse.release(clockToken) }
        clockToken = nil
    }

    /// Take the holder's place. A Start re-takes and re-activates `.playback` (`force`): an
    /// interruption may have deactivated the session while its category stayed. A session
    /// that refuses leaves this controller holding nothing (false), unless the card floats.
    @discardableResult
    private func holdSession(evenIfRefused: Bool = false) -> Bool {
        holding = true
        Self.holders.add(self)
        if Self.applySession(force: true) || evenIfRefused { return true }
        holding = false
        Self.holders.remove(self)
        Self.applySession()
        return false
    }

    private func releaseSession() {
        endBackgroundStop()
        Self.closing.remove(self)
        if returned { BattleWindow.shared.returned = nil }
        following = nil
        request.withLock { $0 &+= 1 }
        releaseClock()
        holding = false
        Self.holders.remove(self)
        Self.applySession()
        Self.didReleasePlayback.send()
    }

    // Category ownership survives interruptions and media-server restarts.
    // There is no audio player to resume here, even with shouldResume.
    private static func observeAudio() {
        guard audioObservers.isEmpty else { return }
        let center = NotificationCenter.default
        audioObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            MainActor.assumeIsolated {
                switch type {
                case .began:
                    interrupted = true
                    for owner in holders.allObjects where owner.isActive && !owner.stopping {
                        owner.markInterrupted()
                    }
                case .ended:
                    guard interrupted else { return }
                    recoverSession(reset: false)
                @unknown default: break
                }
            }
        })
        audioObservers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { recoverSession(reset: true) }
        })
    }

    private static func recoverSession(reset: Bool) {
        interrupted = false
        if reset { sessionIsPlayback = false }
        // Stop owns the remaining transition. Do not reactivate for a
        // closing card, even if AVKit has yet to send its final callback.
        let continuing = holders.allObjects.filter { !$0.stopping && !$0.stopWhenStarted }
        guard !continuing.isEmpty || playbackPrewarmed else { return }
        let ready = applySession(force: true)
        for owner in continuing {
            if !ready { owner.recordFailure("audio-recovery") }
            guard owner.isActive else { continue }
            // A terminal AVKit callback may still be queued after an OS
            // interruption. Keep its lease until that callback arrives.
            let pipKnownInactive = owner.isSystemPictureInPictureActive.map { !$0() }
                ?? (owner.pictureInPictureController?.isPictureInPictureActive == false)
            if !ready || pipKnownInactive {
                owner.markInterrupted()
            } else {
                owner.clearInterrupted()
            }
            owner.recoverLayerIfNeeded()
            if reset { owner.restartVideo() } else { owner.scheduler.realign() }
        }
    }

    /// Keeps `.playback` active for `owner` before any Start (``prewarmers``), or lets it go.
    static func prewarmPlayback(_ on: Bool, owner: AnyObject) {
        guard prewarmers.contains(owner) != on else { return }
        if on { prewarmers.add(owner) } else { prewarmers.remove(owner) }
        applySession()
    }

    /// The session again after a prewarm owner went away without letting go.
    static func settleSession() { applySession() }

    /// `.playback` while any card holds the session (a Start request until the card stops),
    /// even in the foreground. AVKit requires this category to start PiP and can
    /// end a floating card as soon as it changes. Stop her players before switching
    /// to `.playback`. The last holder restores `.ambient`.
    /// False when `.playback` could not be set or activated (the error is logged in debug builds).
    @discardableResult
    fileprivate static func applySession(force: Bool = false) -> Bool {
        let playback = holdingPlayback || playbackPrewarmed
        if playback { observeAudio() } else { interrupted = false }
        guard playback != sessionIsPlayback || (force && playback) else { return true }
        let session = AVAudioSession.sharedInstance()
        if playback {
            willHoldPlayback.send()
            do {
                try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
                try session.setActive(true, options: [])
            } catch {
                // What the session really is now, so the release puts `.ambient` back.
                sessionIsPlayback = session.category == .playback
                #if DEBUG
                NSLog("PiP: the playback session refused: %@", String(describing: error))
                #endif
                DebugPiPAudio.log("session-refused", ["error": String(describing: error)])
                return false
            }
            sessionIsPlayback = true
        } else {
            sessionIsPlayback = false
            try? session.setCategory(.ambient)
        }
        DebugPiPAudio.log("session", ["playback": playback])
        return true
    }

    // MARK: Rendering pipeline

    private func prepareTimebase() {
        var timebase: CMTimebase?
        let status = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase,
        )
        guard status == noErr, let timebase else { return }
        sampleBufferDisplayLayer.controlTimebase = timebase
        CMTimebaseSetTime(timebase, time: CMClockGetTime(CMClockGetHostTimeClock()))
        CMTimebaseSetRate(timebase, rate: 1.0)
    }

    private func renderFrame(text: String, offsets: [String], pts: CMTime, duration: CMTime) -> Bool {
        // The reference readout follows the frame's shape (offset count,
        // colons): an int compare per frame, a re-layout only on a change.
        let shape = offsets.count * 4 + Self.colonCount(text)
        if shape != cardShapeKey {
            cardShapeKey = shape
            updateCard()
        }
        // An identical sample is already queued or on screen.
        if text == lastDrawnText, sameAsLastDrawn(offsets), cue.generation == lastDrawnCueGeneration { return true }
        if pipeline == nil {
            pipeline = makePipeline()
        }
        guard let pipeline else { return false }
        // A changed frame goes into a *fresh* pool buffer: the one on screen
        // stays alive until the PiP system releases its sample, so the layer
        // never reads a buffer we are writing into (the intermittent blank
        // card at high fps presets and during PiP startup / foreground
        // transitions).
        guard let pixelBuffer = drawNextFrame(text: text, offsets: offsets, pipeline: pipeline),
              let sampleBuffer = makeSampleBuffer(pixelBuffer: pixelBuffer, pipeline: pipeline, pts: pts, duration: duration) else { return false }
        sampleBufferDisplayLayer.enqueue(sampleBuffer)
        lastSamplePTS = pts
        DebugPiPAudio.enqueued += 1
        lastDrawnText = text
        lastDrawnCueGeneration = cue.generation
        // Element-wise into our own array: keeping the caller's array
        // would make the renderer's next in-place label update copy it.
        lastDrawnOffsets.removeAll(keepingCapacity: true)
        var i = 0
        while i < offsets.count {
            lastDrawnOffsets.append(offsets[i])
            i += 1
        }
        return true
    }

    /// Colons in a readout, at most 3 (no allocation: a native string's UTF-8 view).
    static func colonCount(_ text: String) -> Int {
        text.utf8.withContiguousStorageIfAvailable { bytes -> Int in
            var n = 0
            var i = 0
            while i < bytes.count {
                if bytes[i] == 0x3A { n += 1 }
                i += 1
            }
            return min(n, 3)
        } ?? 2
    }

    /// Allocate a fresh pool buffer, lock it, build a CGContext over
    /// its base address, draw the card, and return the buffer. The
    /// lock is released via ``defer`` *before* the buffer is handed
    /// off to ``CMSampleBufferCreateReadyWithImageBuffer`` so the PiP
    /// system can lock the IOSurface itself for sampling. Pool buffers
    /// are not zeroed on allocation, but ``drawCard`` paints the full
    /// background before any glyphs land so stale prior contents are
    /// always overwritten.
    private func drawNextFrame(text: String, offsets: [String], pipeline: RenderPipeline) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let allocStatus = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            kCFAllocatorDefault,
            pipeline.pixelBufferPool,
            pipeline.allocationLimit,
            &pixelBuffer,
        )
        guard allocStatus == kCVReturnSuccess, let pixelBuffer else {
            #if DEBUG
            debugPoolMisses += 1
            #endif
            return nil
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let context = CGContext(
            data: baseAddress,
            width: pipeline.pixelWidth,
            height: pipeline.pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: pipeline.colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
        ) else {
            return nil
        }
        // The buffer is allocated at ``pixelScale``× ``renderSize`` so the
        // PiP system has enough source pixels to present crisp digits on
        // Retina displays (a 1× buffer would be upscaled across a
        // physically larger window → blurry). Scale user space back to
        // POINTS so ``drawCard`` keeps laying out against ``renderSize``.
        // This is a uniform POSITIVE scale, NOT the forbidden
        // ``scaleBy(y: -1)`` flip; the IOSurface y-up alignment is intact.
        context.scaleBy(x: pipeline.pixelScale, y: pipeline.pixelScale)
        drawCard(text: text, offsets: offsets, context: context, pipeline: pipeline)
        return pixelBuffer
    }

    private func makePipeline() -> RenderPipeline? {
        // Supersample the buffer so the PiP system has enough source pixels
        // to present crisp text. The floating window's on-screen size is
        // derived by the system from the buffer's ASPECT RATIO (plus a
        // device-dependent short-edge minimum), NOT its absolute pixel count
        // - so scaling both edges by the same factor keeps the window the
        // same size + aspect ratio while raising crispness. A 1×
        // buffer (point resolution) on a @3x iPhone would be
        // stretched ~135 px across a ~400 px window, blurring the digits (the
        // "smaller pixel buffer → blurrier text" finding).
        //
        // The supersample is keyed on the LONG edge. The system scales the
        // whole buffer to its floating window (preserving aspect), so giving
        // the long edge enough pixels to cover the window's physical long edge
        // keeps BOTH edges crisp. A large PiP window long edge is ~480pt and
        // the densest display @3x → ~1440px, so render the long edge to
        // ``crispLongPixels`` (generous, to kill the recurring soft-text
        // reports on big cards) with a ``maxLongPixels`` cap to bound pool
        // memory. A short-edge floor would leave a tall
        // card under-resolved (small buffer stretched across a big window →
        // soft text). The native display scale is a lower bound so a small card
        // is never rendered below native density. ``UITraitCollection.current``
        // (not the iOS-13-deprecated ``UIScreen.main``) reads it on the main
        // actor; fall back to 2 if the trait reports 0 (it can off-screen).
        let traitScale = UITraitCollection.current.displayScale
        let nativeScale = max(1, traitScale > 0 ? traitScale : 2)
        // Scale the long-edge target to display density: ~1000 px on @2x iPad
        // (covers the ~480 pt max PiP window at 2x without 2.25x oversampling),
        // keeping the full 1500 px target on @3x iPhone.
        let crispLongPixels: CGFloat = min(1500, 500 * nativeScale)
        let maxLongPixels: CGFloat = min(1800, 600 * nativeScale)
        let longEdge = max(cardSize.width, cardSize.height)
        var pixelScale = longEdge > 0 ? max(nativeScale, crispLongPixels / longEdge) : nativeScale
        if longEdge > 0 {
            pixelScale = min(pixelScale, maxLongPixels / longEdge)
        }
        let width = Int((cardSize.width * pixelScale).rounded())
        let height = Int((cardSize.height * pixelScale).rounded())
        // ``kCVPixelBufferIOSurfacePropertiesKey`` is REQUIRED for PiP:
        // the system PiP window is rendered by a separate process and
        // can only display IOSurface-backed frames. Without it the
        // in-app ``AVSampleBufferDisplayLayer`` still draws (because it
        // reads memory directly), but the floating PiP card stays empty.
        let bufferAttributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        // Min count of 3 covers: 1 buffer on screen, 1 in flight to the
        // PiP system, and 1 spare for the next ``drawNextFrame``
        // allocation. The minimum is a recycling hint, not a memory limit.
        let poolAttributes: [CFString: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey: 3,
        ]
        var pool: CVPixelBufferPool?
        let poolStatus = CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            poolAttributes as CFDictionary,
            bufferAttributes as CFDictionary,
            &pool,
        )
        guard poolStatus == kCVReturnSuccess, let pool else { return nil }

        // Build the format description once from a probe buffer. All
        // pool buffers share the same dimensions + pixel format, so
        // the description is reused for every ``makeSampleBuffer``
        // call. ``probeBuffer`` returns to the pool's available list
        // when this scope releases the strong reference.
        var probeBuffer: CVPixelBuffer?
        let probeStatus = CVPixelBufferPoolCreatePixelBuffer(
            kCFAllocatorDefault,
            pool,
            &probeBuffer,
        )
        guard probeStatus == kCVReturnSuccess, let probeBuffer else { return nil }
        var formatDescription: CMVideoFormatDescription?
        let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: probeBuffer,
            formatDescriptionOut: &formatDescription,
        )
        guard formatStatus == noErr, let formatDescription else { return nil }
        // No ``translateBy + scaleBy(y: -1)`` flip in ``drawNextFrame``.
        // ``CGContext`` for a ``CVPixelBuffer`` backed by an IOSurface
        // in ``32BGRA`` already aligns its native y-up Core Graphics
        // coordinate system with the way ``AVSampleBufferDisplayLayer``
        // reads the surface — a manual flip produces an upside-down
        // PiP card. ``CTLineDraw`` writes glyphs upright in CG-space,
        // and the ``drawCard`` y math positions the baseline in the
        // same y-up space.
        // AVKit can retain several past samples. Six buffers alone starved
        // the timed queue on iPad. Aim for 64 MiB of pixels per pool, keeping
        // at least six for very large cards and at most ten for narrow ones.
        let bytes = CVPixelBufferGetBytesPerRow(probeBuffer) * height
        let limit = min(10, max(6, 64 * 1024 * 1024 / max(1, bytes)))
        return RenderPipeline(
            pixelBufferPool: pool,
            allocationLimit: [kCVPixelBufferPoolAllocationThresholdKey: limit] as CFDictionary,
            formatDescription: formatDescription,
            pixelWidth: width,
            pixelHeight: height,
            pixelScale: pixelScale, nativeScale: nativeScale,
            // Pure black, not the (0.07, 0.09, 0.13) dark-blue tint
            // the rest of the dark-mode UI uses. iOS appears to apply
            // a subtle luminance floor on the floating PiP card chrome
            // that made the near-black tint read as visibly lighter
            // than expected once the card is detached from the host
            // app — pure black bottoms that out and keeps the
            // floating card reading as actually dark.
            backgroundColor: Self.builtInBackground,
            textColor: Self.builtInText,
            fontSize: 80,
            colorSpace: CGColorSpaceCreateDeviceRGB(),
        )
    }


    /// Glyph cache of the live card (no allocation per frame once warm).
    private let cardGlyphs = PiPCardGlyphs()

    private func drawCard(text: String, offsets: [String], context: CGContext, pipeline: RenderPipeline) {
        cardGlyphs.draw(
            text: text,
            offsets: offsets,
            context: context,
            cardSize: cardSize,
            offsetScale: offsetScale,
            offsetLayout: offsetLayout,
            look: look,
            cueReserve: cardReserve,
            tags: offsetTags,
            window: windowSize,
        )
        guard cueOn, cue.shown, let geometry = currentCueGeometry(text: text, offsets: offsets) else { return }
        Self.drawCues(context, cardHeight: cardSize.height, geometry: geometry, state: cue.state, text: text)
    }

    /// The cue layer over a drawn card. The aids are laid out in top-left
    /// points, so this ONE overlay flips the y-up buffer space (shapes only;
    /// the accent copy of the seconds sets its own text matrix, so glyphs
    /// stay upright). The card itself is never flipped (the IOSurface is
    /// already aligned with CG's y-up space, see ``drawNextFrame``).
    static func drawCues(_ context: CGContext, cardHeight: CGFloat, geometry: CueGeometry, state: CueState, text: String) {
        context.saveGState()
        context.translateBy(x: 0, y: cardHeight)
        context.scaleBy(x: 1, y: -1)
        CueRenderer.draw(context, geometry: geometry, state: state, seconds: CueRenderer.secondsPair(text))
        context.restoreGState()
    }

    /// The card's colours for [look]: the built-in look keeps the 1.2.x
    /// constants (pure black, white, ``PiPCardLayout.offsetReadoutColor``); a
    /// custom look paints its resolved colours. PiP is always opaque: the
    /// sample buffer has no transparency, so the ground's alpha is dropped.
    static func cardColors(_ look: LiveLook) -> (background: CGColor, text: CGColor, offset: CGColor, tag: CGColor, colon: CGColor?) {
        let builtIn = look.isBuiltIn
        return (
            builtIn ? builtInBackground : LiveLook.cgColor(look.groundRgba | 0xFF),
            builtIn ? builtInText : LiveLook.cgColor(look.digitRgba),
            builtIn ? PiPCardLayout.offsetReadoutCGColor : LiveLook.cgColor(look.offsetRgba),
            LiveLook.cgColor(look.tagRgba),
            !builtIn && look.tintsColons ? LiveLook.cgColor(look.colonRgba) : nil
        )
    }

    /// The card drawn through Core Text from scratch (layout, attributed
    /// strings and lines per call): the reference ``PiPCardGlyphs`` must match
    /// pixel for pixel, and its fallback for a readout it cannot cache.
    static func drawCardCoreText(
        text: String,
        offsets: [String],
        context: CGContext,
        cardSize: CGSize,
        offsetScale: CGFloat,
        offsetLayout: PiPOffsetLayout,
        look: LiveLook,
        cueReserve: PiPCardLayout.CueReserve = .none,
        tags: [String]? = nil,
        window: CGSize? = nil,
    ) {
        let cardH = cardSize.height
        let colors = cardColors(look)
        let backgroundColor = colors.background
        let textColor = colors.text
        let offsetColor = colors.offset
        let colonColor = colors.colon
        context.setFillColor(backgroundColor)
        context.fill(CGRect(x: 0, y: 0, width: cardSize.width, height: cardH))

        // The full geometry (reserved offset band, timer placement + size, each
        // offset's font + centre) is computed by ``PiPCardLayout`` so this
        // renderer and the setup screen's SwiftUI preview consume IDENTICAL numbers and
        // can never drift. ``PiPCardLayout`` works in TOP-LEFT points; convert
        // each element's line origin (its ink box placement) to CG y-up here.
        let layout = PiPCardLayout.compute(
            cardSize: cardSize,
            timerText: text,
            offsetTexts: offsets,
            offsetScale: offsetScale,
            offsetLayout: offsetLayout,
            fontId: look.font,
            cueReserve: cueReserve,
            tags: tags,
            window: window,
        )

        func draw(_ element: PiPCardLayout.Element, color: CGColor, colon: CGColor? = nil) {
            let attr = readoutString(element.text, font: element.font, style: element.colonStyle, color: color, colon: colon)
            let line = CTLineCreateWithAttributedString(attr)
            context.textPosition = CGPoint(x: element.origin.x, y: cardH - element.origin.y)
            CTLineDraw(line, context)
        }

        draw(layout.timer, color: textColor, colon: colonColor)
        for offset in layout.offsets {
            draw(offset, color: offsetColor)
        }
        for tag in layout.tags { draw(tag, color: colors.tag) }
    }

    /// A card line as Core Text shapes it, for the fit and for both draws.
    /// Colons take ``colon`` when set; a reshaping ``ColonStyle`` (the
    /// desktop's tucked colon, `surface.css` `.ts-c`) sets each colon in the
    /// face at ``ColonStyle/scale``, raised by its lift
    /// (`kCTBaselineOffsetAttributeName`) and pulled in by its margins: kerning
    /// after the glyph before it and after the colon itself. With neither,
    /// this is the plain font + colour string 1.2.x drew.
    nonisolated static func readoutString(
        _ text: String,
        font: UIFont,
        style: ColonStyle,
        color: CGColor? = nil,
        colon: CGColor? = nil,
    ) -> NSAttributedString {
        var base: [NSAttributedString.Key: Any] = [.font: font]
        if let color { base[.foregroundColor] = UIColor(cgColor: color) }
        let attr = NSMutableAttributedString(string: text, attributes: base)
        guard colon != nil || style.reshapes else { return attr }
        let size = font.pointSize
        let colonFont = UIFont(descriptor: font.fontDescriptor, size: size * style.scale)
        let ns = text as NSString
        var i = 0
        while i < ns.length {
            if ns.character(at: i) == 0x3A {
                let at = NSRange(location: i, length: 1)
                if let colon { attr.addAttribute(.foregroundColor, value: UIColor(cgColor: colon), range: at) }
                if style.reshapes {
                    attr.addAttribute(.font, value: colonFont, range: at)
                    attr.addAttribute(NSAttributedString.Key(kCTBaselineOffsetAttributeName as String), value: style.liftEm * size, range: at)
                    attr.addAttribute(.kern, value: style.marginRightEm * size, range: at)
                    if i > 0 {
                        attr.addAttribute(.kern, value: style.marginLeftEm * size, range: NSRange(location: i - 1, length: 1))
                    }
                }
            }
            i += 1
        }
        return attr
    }

    /// Built-in card colours (the look an unset customisation resolves to).
    static let builtInBackground = CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
    static let builtInText = CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

    /// The card as an image, drawn the way ``drawNextFrame`` draws into a
    /// pool buffer (same pixel format, same positive point-to-pixel scale).
    /// Only snapshots use images. The live path always draws directly.
    static func snapshotImage(
        text: String,
        offsets: [String],
        cardSize: CGSize,
        offsetScale: CGFloat = defaultOffsetScale,
        offsetLayout: PiPOffsetLayout = .defaultValue,
        look: LiveLook = .builtIn(.pip),
        pixelScale: CGFloat = 3,
        glyphs: PiPCardGlyphs? = nil,
        coreText: Bool = false,
        cueReserve: PiPCardLayout.CueReserve = .none,
        tags: [String]? = nil,
        overlay: ((CGContext) -> Void)? = nil,
    ) -> CGImage? {
        let width = Int((cardSize.width * pixelScale).rounded())
        let height = Int((cardSize.height * pixelScale).rounded())
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue,
        ) else { return nil }
        context.scaleBy(x: pixelScale, y: pixelScale)
        if coreText {
            drawCardCoreText(
                text: text,
                offsets: offsets,
                context: context,
                cardSize: cardSize,
                offsetScale: offsetScale,
                offsetLayout: offsetLayout,
                look: look,
                cueReserve: cueReserve,
                tags: tags,
            )
        } else {
            // The live path (glyph cache), so the baselines pin what PiP draws.
            (glyphs ?? PiPCardGlyphs()).draw(
                text: text,
                offsets: offsets,
                context: context,
                cardSize: cardSize,
                offsetScale: offsetScale,
                offsetLayout: offsetLayout,
                look: look,
                cueReserve: cueReserve,
                tags: tags,
            )
        }
        overlay?(context)
        return context.makeImage()
    }

    /// Measure ``text``'s ink box (``TimerInk``: advance minus the digits' side
    /// bearings, by the face's digit ink height) plus ``padXEm`` / ``padYEm``
    /// of the size on each side at the monospaced-digit variant of
    /// ``baseFont`` and return a monospaced variant scaled to fit BOTH
    /// ``availableWidth`` and ``availableHeight``. With ``allowGrow`` false the font only shrinks
    /// (never past ``baseFont``'s size); with ``allowGrow`` true it also scales
    /// UP to saturate a roomy budget - used by the main timer (and the
    /// auto-growing offset readouts) so the digits fill a large card. The
    /// system scales the buffer onto the floating window preserving aspect, so
    /// filling the buffer fills the window.
    ///
    /// Height-fitting matters because the width range is wide AND the height
    /// range goes down to ``minPipHeight``: a 1000×30 card has acres of width
    /// but only 30 pt of height, so without the height clamp an 80 pt readout
    /// is clipped top/bottom. The main timer passes the compact margin, so the
    /// digits fill the card with the same even margin as every live surface.
    ///
    /// Neither ratio has a floor: a least size would cut the digits of a narrow
    /// card. The size sliders end where a card stops being readable
    /// (``PiPCardLayout/showsAll``). Both the measurement and the returned
    /// font carry the ``tnum`` feature so the caller never has a
    /// measure/draw font mismatch.
    static func scaledMonoFontToFit(
        text: String,
        baseFont: UIFont,
        ink: TimerInk.Face = TimerInk.inter,
        availableWidth: CGFloat,
        availableHeight: CGFloat = .greatestFiniteMagnitude,
        allowGrow: Bool = false,
        colonStyle: ColonStyle = .none,
        padXEm: CGFloat = 0,
        padYEm: CGFloat = 0,
        extraWidthEm: CGFloat = 0,
        extraHeightEm: CGFloat = 0,
    ) -> UIFont {
        let baseMono = monospacedDigitVariant(of: baseFont)
        guard availableWidth > 0 else { return baseMono }
        let inkBox = PiPCardLayout.inkSize(text, font: baseMono, ink: ink, colonStyle: colonStyle)
        let baseSize = baseMono.pointSize
        // Rhythm-aid room (``PiPCardLayout/CueReserve``) scales with the digits.
        let measured = CGSize(
            width: inkBox.width + (2 * padXEm + extraWidthEm) * baseSize,
            height: inkBox.height + (2 * padYEm + extraHeightEm) * baseSize,
        )
        let widthScale = measured.width > 0 ? availableWidth / measured.width : 1
        let heightScale = (availableHeight > 0 && measured.height > 0) ? availableHeight / measured.height : 1
        var fitScale = min(widthScale, heightScale)
        // ``allowGrow`` lets the MAIN readout scale UP to fill a big card
        // (the buffer fills the window 1:1, so filling the buffer fills the
        // floating card). Offsets pass ``false`` so they never exceed their
        // ``offsetScale``-derived target - they only shrink to fit a corner.
        if !allowGrow { fitScale = min(fitScale, 1) }
        guard abs(fitScale - 1) > 0.001 else { return baseMono }
        let scaledSize = baseFont.pointSize * fitScale
        // ``UIFont.withSize`` strips descriptor attributes, so re-apply
        // ``tnum`` after sizing.
        return monospacedDigitVariant(of: baseFont.withSize(scaledSize))
    }

    static func monospacedDigitVariant(of font: UIFont) -> UIFont {
        // Request the OpenType ``tnum`` feature via the descriptor so
        // every numeral renders at the same advance width — same
        // behaviour SwiftUI's ``.monospacedDigit()`` modifier produces.
        let featureSettings: [[UIFontDescriptor.FeatureKey: Any]] = [[
            UIFontDescriptor.FeatureKey.featureIdentifier: kNumberSpacingType,
            UIFontDescriptor.FeatureKey.typeIdentifier: kMonospacedNumbersSelector,
        ]]
        let descriptor = font.fontDescriptor.addingAttributes([
            .featureSettings: featureSettings,
        ])
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    private func makeSampleBuffer(pixelBuffer: CVPixelBuffer, pipeline: RenderPipeline, pts: CMTime, duration: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(
            duration: duration,
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid,
        )
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: pipeline.formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer,
        )
        guard sampleStatus == noErr else { return nil }
        return sampleBuffer
    }
}

extension PiPTimerController: AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    private nonisolated func deliver(
        _ controller: AVPictureInPictureController, action: @escaping @MainActor (PiPTimerController) -> Void
    ) {
        let generation = request.withLock { $0 }
        let id = ObjectIdentifier(controller)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pictureInPictureController.map(ObjectIdentifier.init) == id,
                  self.request.withLock({ $0 }) == generation else { return }
            action(self)
        }
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        deliver(pictureInPictureController) { $0.willStart() }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        deliver(pictureInPictureController) { $0.started() }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        deliver(pictureInPictureController) { card in
            if !card.systemPictureInPictureActive { card.stopped() }
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error,
    ) {
        let desc = String(describing: error)
        deliver(pictureInPictureController) { $0.startFailed(reason: "avkit-error: \(desc)") }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void,
    ) {
        deliver(pictureInPictureController) { $0.onRestore?() }
        completionHandler(true)
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {}

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void,
    ) {
        completionHandler()
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions,
    ) {
        let size = CGSize(width: CGFloat(newRenderSize.width), height: CGFloat(newRenderSize.height))
        Task { @MainActor [weak self] in
            guard let self, self.isActive, size.width > 0, size.height > 0 else { return }
            self.windowSize = size
        }
    }
}

/// Everything a floating battle card renders, read from the setup model: the
/// pickers' battle time (the previous one while they hold no valid time), the
/// device's zone, offsets, show-ms, size, offset size and placement, look,
/// rhythm aids and frame rate.
struct PiPCardInputs: Equatable {
    var battleTime: String
    var timeZoneId: String
    var offsetsMs: [Int64]
    var tags: [String]?
    var showMs: Bool
    var size: CGSize
    var offsetScale: CGFloat
    var offsetLayout: PiPOffsetLayout
    var look: LiveLook
    var rhythm: [Int32]
    var frameRate: PiPFrameRate

    @MainActor
    init(model: TimerAppModel, battleTime previous: String) {
        battleTime = model.composedBattleTime ?? previous
        timeZoneId = model.timeZoneId
        offsetsMs = model.effectiveOffsets
        tags = LiveLook.tagTexts(offsetsMs, setting: model.offsetTags, surface: .pip)
        showMs = model.showMs
        (size, offsetScale, offsetLayout) = model.pipCard
        look = LiveLook.resolve(model.effectiveLook(for: .pip), surface: .pip, host: Customization.pipHostLook)
        rhythm = model.effectiveRhythm
        frameRate = model.pipFrameRate
    }

    var timeline: SessionTimeline { SessionTimeline.cached(battleTime: battleTime, timeZoneId: timeZoneId) }
}

/// SwiftUI host for the `AVSampleBufferDisplayLayer` owned by
/// `PiPTimerController`. The layer MUST live inside a visible view
/// hierarchy before `AVPictureInPictureController.startPictureInPicture()`
/// will succeed; previously the layer was an orphan so PiP silently
/// refused to start.
struct SampleBufferLayerView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> SampleBufferHostView {
        let view = SampleBufferHostView()
        // Match the CVPixelBuffer background (pure black) so the
        // inline placeholder behind the SwiftUI ``Text`` overlay
        // reads identically to the floating PiP card.
        view.backgroundColor = .black
        view.hostedLayer = layer
        return view
    }

    func updateUIView(_ uiView: SampleBufferHostView, context: Context) {
        uiView.hostedLayer = layer
    }
}

final class SampleBufferHostView: UIView {
    var hostedLayer: AVSampleBufferDisplayLayer? {
        didSet {
            guard hostedLayer !== oldValue || hostedLayer?.superlayer !== layer else { return }
            oldValue?.removeFromSuperlayer()
            if let hostedLayer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                hostedLayer.frame = bounds
                layer.addSublayer(hostedLayer)
                CATransaction.commit()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let hostedLayer, hostedLayer.frame != bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hostedLayer.frame = bounds
        CATransaction.commit()
    }
}
