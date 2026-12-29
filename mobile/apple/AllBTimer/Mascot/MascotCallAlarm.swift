import Foundation

/**
 * The start call's alarm (ui/src/mascot/callTimer.ts, Android CallAlarm.kt): one timer to
 * the battle's start on the synced clock, re-aimed whenever that clock moves (`realign`:
 * SharedRemoteClock.didRealign, posted after every sync round and calibration edit), so a
 * clock step between arming and the start never makes her miss it. A wake before the start
 * (the clock stepped back) waits again; a clock that stepped past the start fires at once if
 * it is still within `lateMs`. Nothing when the start has already passed at arming.
 */
@MainActor
final class MascotCallAlarm {
    /// A wake this early before the start is the clock moving back: it waits again.
    static let earlyMs: Int64 = 250
    /// Runs `fire` after `ms`; returns its cancel.
    typealias Schedule = (_ ms: Int64, _ fire: @escaping @MainActor () -> Void) -> () -> Void

    private let now: () -> Int64
    private let schedule: Schedule
    private var at: Int64 = 0
    private var lateMs: Int64 = 0
    private var fire: (() -> Void)?
    private var cancelTimer: (() -> Void)?

    /// `schedule` nil = the main queue's timer (a default argument would read the
    /// main-actor static from a nonisolated context).
    init(now: @escaping () -> Int64, schedule: Schedule? = nil) {
        self.now = now
        self.schedule = schedule ?? Self.mainQueue
    }

    /// Calls `fire` once at the synced instant `at` (UTC ms), at most `lateMs` late.
    func arm(at: Int64, lateMs: Int64, fire: @escaping () -> Void) {
        cancel()
        guard at - now() >= 0 else { return }
        self.at = at
        self.lateMs = lateMs
        self.fire = fire
        aim()
    }

    func cancel() {
        cancelTimer?()
        cancelTimer = nil
        fire = nil
    }

    /// The synced clock moved: re-aim (or fire, if the start is here now).
    func realign() {
        guard fire != nil else { return }
        if now() - at < -Self.earlyMs { aim() } else { check() }
    }

    private func check() {
        guard let f = fire else { return }
        let late = now() - at
        if late < -Self.earlyMs { return aim() }
        cancel()
        if late <= lateMs { f() }
    }

    private func aim() {
        cancelTimer?()
        cancelTimer = schedule(min(at - now(), Int64(Int32.max))) { [weak self] in self?.check() }
    }

    /// The main queue's timer.
    static let mainQueue: Schedule = { ms, fire in
        let item = DispatchWorkItem { MainActor.assumeIsolated { fire() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(max(0, ms))), execute: item)
        return { item.cancel() }
    }
}
