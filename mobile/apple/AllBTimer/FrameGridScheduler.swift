import Dispatch
import Foundation
import NanahoCoreC
import os

/// One frame selected on the scheduler's worker queue: the core frame-grid
/// decision together with the atomic ``ClockSnapshot`` that produced it (nil
/// for tick-only schedulers).
struct GridFrame: Sendable {
    let tick: NanahoFrameTick
    let snapshot: ClockSnapshot?

    @inline(__always) var renderMs: Int64 { tick.render_ms }
}

/// The frame-grid wake loop behind every Apple live surface (PiP card, macOS
/// overlay, ``LiveClock``), docs/core-contracts.md section 9.
///
/// Scheduling runs on its own serial queue, off the main thread: each wake
/// reads the clock through the thread-safe snapshot (``tick``), picks the grid
/// frame and re-arms a one-shot timer for the absolute deadline measured from
/// that read. A main-thread stall (layout, a modal, a long SwiftUI update)
/// therefore never delays the clock read, never changes which frame a wake
/// picks and never pushes the next wake late; render time on the main thread
/// does not shift the grid either.
///
/// Presentation hops to the main thread through one coalescing slot: the
/// worker stores the latest frame and schedules at most one main-thread
/// delivery, so after a stall the surface shows the newest frame once instead
/// of replaying a backlog. A generation number drops a frame chosen before
/// ``start(fps:)`` / ``stop()``.
final class FrameGridScheduler: @unchecked Sendable {
    typealias Tick = @Sendable (Int64) -> NanahoFrameTick
    typealias SnapshotSource = @Sendable () -> ClockSnapshot
    typealias RevisionSource = @Sendable () -> UInt64

    /// How the next wake is armed: a real `DispatchSourceTimer`, or a
    /// recorded deadline the caller fires with ``fireForTesting()``.
    enum Timer: Sendable {
        case dispatch
        case manual
    }

    /// Wake slack. Small on purpose: the frame renders its own instant, so a
    /// late wake only delays when the new text appears, and every ms of it is
    /// a ms the digit flips after the other devices'.
    static let leewayNs = 500_000

    /// Called on the main thread with each frame's `render_ms` (the grid
    /// frame's own snapped instant). Set by the host before ``start(fps:)``.
    @MainActor var onFrame: ((Int64) -> Void)?
    /// Called on the main thread with the full ``GridFrame`` (tick + atomic
    /// ``ClockSnapshot``) when a host needs the frame instant and its clock
    /// snapshot together. Set by the host before ``start(fps:)``.
    @MainActor var onGridFrame: ((GridFrame) -> Void)?

    private let queue: DispatchQueue
    private let frameSource: @Sendable (Int64) -> GridFrame
    private let currentRevision: RevisionSource?
    private let monotonicNs: @Sendable () -> UInt64
    private let mainHop: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let timerKind: Timer
    private let strictTimer: Bool

    // Worker state: touched only on `queue`.
    private var fps: Int64?
    private var activeGeneration: UInt64 = 0
    private var timer: DispatchSourceTimer?
    private var manualDeadlineNs: UInt64?

    private struct Slot {
        var generation: UInt64 = 0
        var latest: (generation: UInt64, frame: GridFrame)?
        var deliveryPending = false
    }

    private let slot = OSAllocatedUnfairLock(initialState: Slot())

    init(
        label: String,
        tick: @escaping Tick,
        monotonicNs: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        timer: Timer = .dispatch,
        strict: Bool = false,
        mainHop: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { work in
            DispatchQueue.main.async(execute: work)
        },
    ) {
        self.queue = DispatchQueue(label: "com.nanahotimer.grid.\(label)", qos: .userInteractive)
        self.frameSource = { fps in GridFrame(tick: tick(fps), snapshot: nil) }
        self.currentRevision = nil
        self.monotonicNs = monotonicNs
        self.timerKind = timer
        self.strictTimer = strict
        self.mainHop = mainHop
    }

    init(
        label: String,
        snapshot: @escaping SnapshotSource,
        currentRevision: RevisionSource? = nil,
        monotonicNs: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        timer: Timer = .dispatch,
        strict: Bool = false,
        mainHop: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { work in
            DispatchQueue.main.async(execute: work)
        },
    ) {
        self.queue = DispatchQueue(label: "com.nanahotimer.grid.\(label)", qos: .userInteractive)
        self.frameSource = { fps in
            let snap = snapshot()
            return GridFrame(tick: snap.frameTick(fps: fps), snapshot: snap)
        }
        self.currentRevision = currentRevision
        self.monotonicNs = monotonicNs
        self.timerKind = timer
        self.strictTimer = strict
        self.mainHop = mainHop
    }

    deinit {
        timer?.cancel()
    }

    /// Run at `fps` (a ``PiPFrameRate`` value or a ``LiveClock`` demand):
    /// renders the frame "now" falls in at once, then wakes on the grid.
    /// Also the rate change: a running loop re-ticks at the new rate instead
    /// of finishing a wait armed for the old one.
    func start(fps: Int64) {
        let generation = bumpGeneration()
        queue.async { [self] in
            self.fps = fps
            activeGeneration = generation
            wake()
        }
    }

    /// The display clock may have moved under the pending wake (a sync
    /// round, a calibration edit): discard any queued pre-realign frame,
    /// render now and re-arm from a fresh read.
    func realign() {
        let generation = bumpGeneration()
        queue.async { [self] in
            guard fps != nil else { return }
            activeGeneration = generation
            wake()
        }
    }

    /// The frame "now" falls in at `fps` together with its atomic clock
    /// snapshot, read on the caller's thread.
    func gridFrameNow(fps: Int64) -> GridFrame {
        frameSource(fps)
    }

    /// The frame "now" falls in at `fps`, read on the caller's thread (a
    /// host's one synchronous frame before its loop runs).
    func frameNow(fps: Int64) -> NanahoFrameTick {
        frameSource(fps).tick
    }

    func stop() {
        _ = bumpGeneration()
        queue.async { [self] in
            fps = nil
            timer?.cancel()
            timer = nil
            manualDeadlineNs = nil
        }
    }

    // MARK: - Manual wake control

    /// Block until every queued worker step ran.
    func drainForTesting() {
        queue.sync {}
    }

    /// The pending manual deadline (monotonic ns), nil when none.
    func manualDeadlineForTesting() -> UInt64? {
        queue.sync { manualDeadlineNs }
    }

    /// Fire the pending manual wake once the clock reaches its deadline.
    func fireForTesting() {
        queue.sync {
            guard manualDeadlineNs != nil else { return }
            manualDeadlineNs = nil
            wake()
        }
    }

    // MARK: - Worker

    private func bumpGeneration() -> UInt64 {
        slot.withLock {
            $0.generation &+= 1
            $0.latest = nil
            return $0.generation
        }
    }

    private func wake() {
        guard let fps else { return }
        // The deadline is fixed at the read: nothing done after it (the hop
        // to the main thread included) moves the next wake.
        let readAt = monotonicNs()
        let frame = frameSource(fps)
        present(frame)
        arm(deadlineNs: readAt &+ UInt64(max(frame.tick.wait_ns, 1)))
    }

    private func arm(deadlineNs: UInt64) {
        switch timerKind {
        case .manual:
            manualDeadlineNs = deadlineNs
        case .dispatch:
            let source: DispatchSourceTimer
            if let timer {
                source = timer
            } else {
                source = DispatchSource.makeTimerSource(flags: strictTimer ? .strict : [], queue: queue)
                source.setEventHandler { [weak self] in self?.wake() }
                timer = source
                source.schedule(
                    deadline: DispatchTime(uptimeNanoseconds: deadlineNs),
                    repeating: .never,
                    leeway: .nanoseconds(Self.leewayNs),
                )
                source.resume()
                return
            }
            source.schedule(
                deadline: DispatchTime(uptimeNanoseconds: deadlineNs),
                repeating: .never,
                leeway: .nanoseconds(Self.leewayNs),
            )
        }
    }

    private func present(_ frame: GridFrame) {
        let generation = activeGeneration
        let needsHop = slot.withLock { state -> Bool in
            guard generation == state.generation else { return false }
            state.latest = (generation, frame)
            let hop = !state.deliveryPending
            state.deliveryPending = true
            return hop
        }
        guard needsHop else { return }
        mainHop { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated { self.deliver() }
        }
    }

    @MainActor
    private func deliver() {
        let frame = slot.withLock { state -> GridFrame? in
            state.deliveryPending = false
            defer { state.latest = nil }
            // A frame chosen before the last start / realign / stop belongs to
            // a superseded loop or clock state.
            guard let latest = state.latest, latest.generation == state.generation else { return nil }
            return latest.frame
        }
        guard let frame else { return }
        // Discard a queued frame chosen before a clock model swap or
        // calibration edit; `didRealign` schedules a fresh frame immediately.
        if let snapshot = frame.snapshot, let currentRevision, snapshot.revision != currentRevision() {
            return
        }
        onGridFrame?(frame)
        onFrame?(frame.renderMs)
    }
}
