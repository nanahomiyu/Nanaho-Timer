import Foundation

/// Floor division and modulo for the practice clock: the countdown makes
/// elapsed instants negative, where Swift's `/` and `%` truncate toward zero.
@inline(__always) func practiceFloorDiv(_ a: Int64, _ b: Int64) -> Int64 {
    let q = a / b
    return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
}

@inline(__always) func practiceFloorMod(_ a: Int64, _ b: Int64) -> Int64 {
    let r = a % b
    return (r != 0 && (r < 0) != (b < 0)) ? r + b : r
}

/// Both display grids ask the core for the battle containing their own
/// instant. A cue can already be in the next battle while the digits still
/// show the last frame of this one.
struct PracticeClock: Equatable {
    let r0: Int64
    private let fixedStartMs: Int64
    private let time: PracticeRoundTime?

    init(roundStartMs: Int64, r0: Int64) {
        self.r0 = r0
        fixedStartMs = roundStartMs
        time = nil
    }

    /// A live round's clock: its start follows the display clock.
    init(time: PracticeRoundTime, r0: Int64) {
        self.r0 = r0
        fixedStartMs = 0
        self.time = time
    }

    /// The round's start on the display clock.
    var roundStartMs: Int64 { time?.displayStartMs ?? fixedStartMs }

    func battleStart(at displayMs: Int64, snapshot: ClockSnapshot? = nil) -> Int64 {
        let start: Int64
        if let snapshot, let time {
            start = time.displayStartMs(for: snapshot)
        } else {
            start = roundStartMs
        }
        return start + Practice.battleStartElapsed(r0: r0, elapsedMs: displayMs - start)
    }

    static func == (a: Self, b: Self) -> Bool {
        a.r0 == b.r0 && a.fixedStartMs == b.fixedStartMs && a.time === b.time
    }
}

/// One round's time, pinned to the monotonic clock at its start: calls and taps
/// are judged on elapsed monotonic time, so a sync round landing mid-round (the
/// first one, when practice started offline) neither expires calls nor holds
/// the schedule still. The digits, aids and floating card keep the shared frame
/// grid; ``displayStartMs`` moves with that clock's steps and slews, so
/// they show the same elapsed time. It is also the one place that knows the round stands
/// still (``hold()``, ``goOn()``): that time is no part of the round for anyone. Main thread only.
final class PracticeRoundTime {
    /// Monotonic instant of Go.
    let startMonoNs: Int64
    /// Clock source identifier matching ``ClockSnapshot/sourceID`` when
    /// ``startMonoNs`` shares that source's monotonic origin; `nil` for
    /// standalone closures with a different monotonic base.
    let snapshotSourceID: UInt64?
    private let monoNs: () -> Int64
    private let utcNs: (Int64) -> Int64
    /// The stretches it stood still, in order, and since when it does now.
    private var pauses: [Range<Int64>] = []
    private var heldFrom: Int64?

    init(
        startMonoNs: Int64,
        monoNs: @escaping () -> Int64,
        utcNs: @escaping (Int64) -> Int64,
        snapshotSourceID: UInt64? = nil,
    ) {
        self.startMonoNs = startMonoNs
        self.monoNs = monoNs
        self.utcNs = utcNs
        self.snapshotSourceID = snapshotSourceID
    }

    /// Ms since Go at monotonic `mono` (now by default), negative during the countdown.
    func elapsedMs(mono: Int64? = nil) -> Int64 {
        practiceFloorDiv(elapsedNs(mono ?? monoNs()), 1_000_000)
    }

    func hold() { if heldFrom == nil { heldFrom = monoNs() } }

    func goOn() {
        guard let from = heldFrom else { return }
        heldFrom = nil
        let to = monoNs()
        if to > from { pauses.append(from..<to) }
    }

    /// Whether the round stood still at `mono`: an input of then is none of its own.
    func stoodStill(at mono: Int64) -> Bool {
        heldFrom.map { mono >= $0 } ?? false || pauses.contains { $0.contains(mono) }
    }

    private func elapsedNs(_ mono: Int64) -> Int64 {
        let mono = min(mono, heldFrom ?? mono)
        var ns = mono - startMonoNs
        for p in pauses where mono > p.lowerBound { ns -= min(mono, p.upperBound) - p.lowerBound }
        return ns
    }

    /// Go on the synced clock as it reads now.
    var displayStartMs: Int64 {
        let now = monoNs()
        return practiceFloorDiv(utcNs(now) - elapsedNs(now), 1_000_000)
    }

    /// Go on the synced clock derived from the same atomic clock snapshot as
    /// the frame instant (when `snapshot` comes from the same clock source as
    /// ``startMonoNs``), preventing a frame selected before a sync step from
    /// being paired with a post-step origin.
    @inline(__always) func displayStartMs(for snapshot: ClockSnapshot) -> Int64 {
        guard let snapshotSourceID, snapshot.sourceID == snapshotSourceID else {
            return displayStartMs
        }
        return practiceFloorDiv(snapshot.rawUtcNs - elapsedNs(snapshot.monoNs), 1_000_000)
    }
}

/// Event sink of a ``PracticeRound``: primitives only, called on the round's
/// (main) thread from inside `pump` / `tap`. Every method has an empty default.
protocol PracticeRoundListener: AnyObject {
    func onCall(index: Int, label: Int, centreElapsed: Int64, issuedElapsed: Int64)
    /// A call closed without a tap in range; `rowResting` when a card used after it rested the row.
    func onExpired(index: Int, label: Int, rowResting: Bool)
    /// A judged tap: `judgement` 0 perfect, 1 great, 2 good, 3 miss; `unlock` -1 with cooldown off.
    func onJudged(slot: Int, index: Int, label: Int, offsetMs: Int64, judgement: Int, points: Int, hit: Bool, unlock: Int64, drawn: Int, at tapAtMs: Int64)
    /// A tap with no call in range: the card is still used.
    func onStray(slot: Int, unlock: Int64, drawn: Int, at tapAtMs: Int64)
    /// A tap while the row rests: nothing happens.
    func onLocked(slot: Int)
    func onFinished()
}

extension PracticeRoundListener {
    func onCall(index: Int, label: Int, centreElapsed: Int64, issuedElapsed: Int64) {}
    func onExpired(index: Int, label: Int, rowResting: Bool) {}
    func onJudged(slot: Int, index: Int, label: Int, offsetMs: Int64, judgement: Int, points: Int, hit: Bool, unlock: Int64, drawn: Int, at tapAtMs: Int64) {}
    func onStray(slot: Int, unlock: Int64, drawn: Int, at tapAtMs: Int64) {}
    func onLocked(slot: Int) {}
    func onFinished() {}
}

/// One battle-practice round on the host side (docs/core-contracts.md 14.4):
/// the protocol between a clock and the core session, with no UIKit types,
/// so any wake pattern can drive it. Port of Android's
/// `PracticeRound.kt`.
///
/// - **Poll at the core's wake instant.** ``pump(nowElapsed:)`` polls with the
///   last `EV.wake` itself once the clock has reached it (never with "now"),
///   looping until Idle or Finished, so input delivery latency never moves a
///   tap and a late host wake never changes a call.
/// - **Taps** carry their input event's own instant on the round's monotonic clock
///   (`UITouch.timestamp` mapped to it, ``PracticeRoundTime``). A `Behind` answer means a poll event
///   was due at that instant: drain `poll(tap instant)` and tap again.
/// - **Ended** after the round: a tap past the end changes nothing.
///
/// Every rule is the core's; this class only routes events to the listener
/// and keeps the running totals the HUD shows (the report comes from the
/// core). One caller (the main thread), like the session it owns. ``close()``
/// frees the core handle (128 slots per process): every exit path calls it
/// (`deinit` does too).
final class PracticeRound {
    let seed: UInt32
    let cooldown: Bool
    let minutes: Int64
    let windowStartCs: Int64
    let windowEndCs: Int64
    let windowMs: Int64
    let sessionMs: Int64
    let r0: Int64

    weak var listener: PracticeRoundListener?

    /// Elapsed instant of the next poll (the core's `EV.wake`); `Int64.max` once finished.
    private(set) var nextWake: Int64 = 0
    private(set) var finished = false
    private(set) var closed = false

    /// Calls closed so far (judged or expired), in-window hits and points.
    private(set) var callsClosed = 0
    private(set) var hits = 0
    private(set) var score = 0
    /// The core's in-window streak after the last closed call (spec 14.9).
    private(set) var streak = 0
    /// Points if every closed call had been GREAT (the HUD's par).
    var par: Int { callsClosed * Self.parPoints }

    /// Polls past the guard indicate a core contract violation.
    private(set) var guardTrips = 0

    private var session: Practice.Session?

    static let parPoints = 200
    static let reasonRowResting: Int64 = 2
    private static let guardLimit = 10_000

    /// nil when the core refuses a session (no free handle).
    init?(seed: UInt32, minutes: Int64, cooldown: Bool, windowStartCs: Int64, windowEndCs: Int64,
          listener: PracticeRoundListener? = nil) {
        guard let session = Practice.Session(
            seed: seed, minutes: minutes, cooldown: cooldown,
            windowStartCs: windowStartCs, windowEndCs: windowEndCs,
        ) else { return nil }
        let clean = Practice.sanitize(minutes: minutes, startCs: windowStartCs, endCs: windowEndCs)
        self.session = session
        self.seed = seed
        self.cooldown = cooldown
        self.minutes = clean[0]
        self.windowStartCs = clean[1]
        self.windowEndCs = clean[2]
        self.windowMs = clean[3]
        self.sessionMs = clean[0] * 60_000
        self.r0 = session.state()[Practice.ST.r0]
        self.listener = listener
    }

    deinit { close() }

    /// Runs every poll that is due by `nowElapsed` (monotonic, elapsed
    /// since the round started), each at the core's own wake instant. Returns
    /// the next wake to sleep to (`Int64.max` once finished).
    @discardableResult
    func pump(nowElapsed: Int64) -> Int64 {
        var guardCount = 0
        while !finished, !closed, nowElapsed >= nextWake {
            drain(nextWake)
            guardCount += 1
            if guardCount > Self.guardLimit {
                guardTrips += 1
                break
            }
        }
        return finished ? .max : nextWake
    }

    /// A tap on `slot` at the input event's `elapsed` instant (true clock).
    /// Returns the core's event kind (`Practice.Event`) after the `Behind`
    /// retry; the listener has already seen the result.
    @discardableResult
    func tap(slot: Int, elapsed: Int64) -> Int64 {
        guard !closed, let session else { return Practice.Event.ended }
        var ev = session.tap(slot: slot, at: elapsed)
        var guardCount = 0
        while ev[Practice.EV.kind] == Practice.Event.behind {
            drain(elapsed)
            guardCount += 1
            if guardCount > Self.guardLimit {
                guardTrips += 1
                return Practice.Event.behind
            }
            ev = session.tap(slot: slot, at: elapsed)
        }
        let kind = ev[Practice.EV.kind]
        switch kind {
        case Practice.Event.judged:
            let hit = ev[Practice.EV.hit] == 1
            let points = Int(ev[Practice.EV.points])
            callsClosed += 1
            if hit { hits += 1 }
            score += points
            streak = Int(ev[Practice.EV.streak])
            listener?.onJudged(
                slot: Int(ev[Practice.EV.slot]),
                index: Int(ev[Practice.EV.callIndex]),
                label: Int(ev[Practice.EV.label]),
                offsetMs: ev[Practice.EV.offset],
                judgement: Int(ev[Practice.EV.judgement]),
                points: points,
                hit: hit,
                unlock: ev[Practice.EV.wake],
                drawn: Int(ev[Practice.EV.drawn]), at: elapsed,
            )
        case Practice.Event.stray:
            listener?.onStray(slot: Int(ev[Practice.EV.slot]), unlock: ev[Practice.EV.wake], drawn: Int(ev[Practice.EV.drawn]), at: elapsed)
        case Practice.Event.locked:
            listener?.onLocked(slot: slot)
        case Practice.Event.ended:
            markFinished()
        default:
            break
        }
        // Any started tap (judged or stray) can replace the wake or finish the
        // session immediately. Only the tap instant is safe to poll.
        if kind != Practice.Event.notStarted, !finished {
            drain(elapsed)
        }
        return kind
    }

    /// Polls at exactly `instant` until Idle or Finished.
    private func drain(_ instant: Int64) {
        guard let session else { return }
        var guardCount = 0
        while !finished {
            let ev = session.poll(instant)
            switch ev[Practice.EV.kind] {
            case Practice.Event.idle:
                nextWake = ev[Practice.EV.wake]
                return
            case Practice.Event.call:
                listener?.onCall(
                    index: Int(ev[Practice.EV.callIndex]),
                    label: Int(ev[Practice.EV.label]),
                    centreElapsed: ev[Practice.EV.centreElapsed],
                    issuedElapsed: ev[Practice.EV.issued],
                )
            case Practice.Event.expired:
                callsClosed += 1
                streak = Int(ev[Practice.EV.streak])
                listener?.onExpired(
                    index: Int(ev[Practice.EV.callIndex]),
                    label: Int(ev[Practice.EV.label]),
                    rowResting: ev[Practice.EV.reason] == Self.reasonRowResting,
                )
            case Practice.Event.finished:
                markFinished()
            default:
                return
            }
            guardCount += 1
            if guardCount > Self.guardLimit {
                guardTrips += 1
                return
            }
        }
    }

    private func markFinished() {
        if finished { return }
        finished = true
        nextWake = .max
        listener?.onFinished()
    }

    /// The core's state record.
    func state() -> [Int64] { session?.state() ?? [Int64](repeating: -1, count: Practice.stateLen) }

    /// Hand kinds and ring flags (slots 0-4) from one state read.
    func hand() -> (kinds: [Int], rings: [Bool]) {
        let s = state()
        var kinds = [Int](repeating: 0, count: 5)
        var rings = [Bool](repeating: false, count: 5)
        for i in 0..<5 {
            kinds[i] = Int(s[Practice.ST.hand + i])
            rings[i] = s[Practice.ST.rings + i] == 1
        }
        return (kinds, rings)
    }

    /// Report slots and histogram of what was judged so far (ending early is allowed).
    func report() -> (report: [Int64], histogram: [Int32]) {
        session?.report() ?? ([Int64](repeating: 0, count: Practice.reportLen), [Int32](repeating: 0, count: Practice.histLen))
    }

    /// Practice battle readout at true `elapsed` (always 1...900000).
    func remainingMs(_ elapsed: Int64) -> Int64 { Practice.remainingMs(r0: r0, elapsedMs: elapsed) }

    /// Elapsed instant the practice battle shown at `elapsed` began (renderer battle start).
    func battleStartElapsed(_ elapsed: Int64) -> Int64 { Practice.battleStartElapsed(r0: r0, elapsedMs: elapsed) }

    func close() {
        if closed { return }
        closed = true
        session = nil
    }
}
