import Foundation

/// One held cue plan read on the host (docs/core-contracts.md 13.2 / 13.3, the
/// frame-host side): the core plans once (``replan``), and every frame reads
/// the flat plan here instead of asking the core again (`nanaho_cue_sample` /
/// `nanaho_cue_next_motion` re-plan on every call). The reading is the core's
/// own `Segment::value_at` / `eval` over the flat record, at fractional display
/// ms so motion is smooth between whole milliseconds; it stays within half a
/// unit of ``NanahoCore/cueSample`` and agrees with ``NanahoCore/cueNextMotion``
/// over the `custom.json` configs (as the Android `CueTrack`
/// port).
///
/// ``scan(_:)`` tells the frame loop what it needs: whether a moving property
/// (translate / scale) or an opacity ramp is changing now, and the next instant
/// anything else changes (a step key, a copy starting or ending), so a plan
/// that only steps (Window Accent alone) wakes a few times a second and never
/// runs a frame loop. One thread at a time; nothing allocates after `init`.
final class CueTrack {
    private static let headerLen = Customization.cuePlanHeaderLen
    private static let segLen = Customization.cueSegmentLen
    private static let capacity = 72
    private static let maxKeys = 5
    // Segment field offsets (core `SEG_*`): [element, prop, flags, copies,
    // count, period_ms, origin - t, key_count, (at, value, ease) x 5].
    private static let fElement = 0, fProp = 1, fFlags = 2, fCopies = 3, fCount = 4
    private static let fPeriod = 5, fOrigin = 6, fKeyCount = 7, fKeys = 8
    // Header (core `PLAN_*`): [count, wait, flags, never].
    private static let hCount = 0, hWait = 1, hFlags = 2, hNever = 3

    private let flat: UnsafeMutableBufferPointer<Int32>
    private let config: UnsafeMutableBufferPointer<Int32>

    /// A plan is held.
    private(set) var planned = false
    /// Display ms the held plan was made at.
    private(set) var planT: Int64 = 0

    /// Set by ``scan(_:)``: a translate / scale segment is changing at the scanned instant.
    private(set) var motionNow = false
    /// Set by ``scan(_:)``: an opacity ramp is changing at the scanned instant.
    private(set) var fadeNow = false

    init() {
        flat = .allocate(capacity: Customization.cuePlanFlatLen)
        flat.initialize(repeating: 0)
        config = .allocate(capacity: Customization.rhythmConfigLen)
        config.initialize(repeating: 0)
    }

    deinit {
        flat.deallocate()
        config.deallocate()
    }

    /// Plan at display ms `tMs` for `cfg` (a sanitized packed config of
    /// `rhythmConfigLen` slots; copied, so the caller's array is not kept).
    func replan(tMs: Int64, battleStartMs: Int64, cfg: [Int32], env: Int32) {
        let n = min(cfg.count, config.count)
        var i = 0
        while i < n {
            config[i] = cfg[i]
            i += 1
        }
        replan(tMs: tMs, battleStartMs: battleStartMs, env: env, configLen: n)
    }

    /// Re-plan with the config already held (the per-frame path: no array).
    func replanHeld(tMs: Int64, battleStartMs: Int64, env: Int32) {
        replan(tMs: tMs, battleStartMs: battleStartMs, env: env, configLen: config.count)
    }

    private func replan(tMs: Int64, battleStartMs: Int64, env: Int32, configLen: Int) {
        _ = NanahoCore.cuePlan(
            tMs: tMs, battleStartMs: battleStartMs,
            config: UnsafeBufferPointer(start: config.baseAddress, count: configLen), env: env, out: flat,
        )
        planT = tMs
        planned = true
    }

    func clear() { planned = false }

    /// Segments in the held plan (0 when none is held).
    var count: Int { planned ? min(max(Int(flat[Self.hCount]), 0), Self.capacity) : 0 }

    /// Plan flags (core `PLAN_REDUCED`, `PLAN_SYNC_VOID`).
    var flags: Int32 { planned ? flat[Self.hFlags] : 0 }

    /// Display ms the held plan must be replaced at; `Int64.max` = no deadline.
    func validUntilMs() -> Int64 {
        guard planned, flat[Self.hNever] == 0 else { return .max }
        let wait = Int64(flat[Self.hWait])
        return planT > Int64.max - wait ? .max : planT + wait
    }

    /// True when no held plan covers display instant `tMs`.
    func stale(_ tMs: Double) -> Bool {
        guard planned else { return true }
        if tMs < Double(planT) { return true }
        return tMs >= Double(validUntilMs())
    }

    @inline(__always) private func base(_ i: Int) -> Int { Self.headerLen + i * Self.segLen }

    func element(_ i: Int) -> Int32 { flat[base(i) + Self.fElement] }
    func prop(_ i: Int) -> Int32 { flat[base(i) + Self.fProp] }
    func emphasised(_ i: Int) -> Bool { flat[base(i) + Self.fFlags] & Customization.CuePlanFlag.segEmph != 0 }
    func copies(_ i: Int) -> Int { min(max(Int(flat[base(i) + Self.fCopies]), 0), Customization.cueMaxCopies) }
    /// Origin of segment `i` (ms after the plan's `t`).
    func originRel(_ i: Int) -> Int32 { flat[base(i) + Self.fOrigin] }

    @inline(__always) private func keyCount(_ b: Int) -> Int { min(max(Int(flat[b + Self.fKeyCount]), 0), Self.maxKeys) }
    @inline(__always) private func keyAt(_ b: Int, _ j: Int) -> Int32 { flat[b + Self.fKeys + 3 * j] }
    @inline(__always) private func keyValue(_ b: Int, _ j: Int) -> Int32 { flat[b + Self.fKeys + 3 * j + 1] }
    @inline(__always) private func keyEase(_ b: Int, _ j: Int) -> Int32 { flat[b + Self.fKeys + 3 * j + 2] }

    /// Iterations played by copy `k` (core `Segment::iterations`).
    private func iterations(_ b: Int, _ k: Int) -> Int {
        let copies = max(Int(flat[b + Self.fCopies]), 1)
        let left = Int(flat[b + Self.fCount]) - k
        return left <= 0 ? 0 : (left + copies - 1) / copies
    }

    /// Copy `k` of segment `i` at display ms `tMs`: its value, or NaN when
    /// that copy is not drawn then (core `Segment::value_at`, unrounded).
    func value(_ i: Int, _ k: Int, _ tMs: Double) -> Double {
        let b = base(i)
        guard k < copies(i) else { return .nan }
        let period = Int(flat[b + Self.fPeriod])
        guard period > 0 else { return .nan }
        let since = tMs - Double(planT) - (Double(flat[b + Self.fOrigin]) + Double(k) * 1000)
        guard since >= 0 else { return .nan }
        let iter = (since / Double(period)).rounded(.down)
        guard iter < Double(iterations(b, k)) else { return .nan }
        return eval(b, since - iter * Double(period))
    }

    /// The key list at `u` ms into an iteration (core `eval` / `interpolate`).
    private func eval(_ b: Int, _ u: Double) -> Double {
        let n = keyCount(b)
        guard n > 0 else { return 0 }
        var prev = -1
        var j = 0
        while j < n {
            if Double(keyAt(b, j)) > u {
                if prev < 0 { return Double(keyValue(b, j)) }
                return interpolate(b, prev, j, u)
            }
            prev = j
            j += 1
        }
        return Double(keyValue(b, prev))
    }

    private func interpolate(_ b: Int, _ a: Int, _ c: Int, _ u: Double) -> Double {
        let va = Double(keyValue(b, a))
        let span = Double(keyAt(b, c)) - Double(keyAt(b, a))
        let ease = keyEase(b, a)
        if span <= 0 || ease == Customization.CueEase.step { return va }
        let x = min(max((u - Double(keyAt(b, a))) / span, 0), 1)
        let e: Double
        switch ease {
        case Customization.CueEase.quadIn: e = x * x
        case Customization.CueEase.quadOut: e = 1 - (1 - x) * (1 - x)
        default: e = x
        }
        return va + (Double(keyValue(b, c)) - va) * e
    }

    /// Scan the plan at display ms `tMs`: sets ``motionNow`` / ``fadeNow`` and
    /// returns the next display instant after `tMs` at which a step key, a copy
    /// start or a copy end changes what is drawn (`+infinity` when none does).
    /// A ramp that starts later is such an instant too (its first key).
    func scan(_ tMs: Double) -> Double {
        motionNow = false
        fadeNow = false
        var next = Double.infinity
        var noteEdge = Double.infinity
        let rel = tMs - Double(planT)
        let n = count
        var i = 0
        while i < n {
            let b = base(i)
            let period = Int(flat[b + Self.fPeriod])
            if period > 0 {
                let note = flat[b + Self.fElement] == Customization.CueElement.note
                var edge = note ? noteEdge : next
                let copies = self.copies(i)
                var k = 0
                while k < copies {
                    let origin = Double(flat[b + Self.fOrigin]) + Double(k) * 1000
                    let since = rel - origin
                    if since < 0 {
                        if origin < edge { edge = origin }
                    } else {
                        let iter = (since / Double(period)).rounded(.down)
                        if iter < Double(iterations(b, k)) {
                            let iterStart = origin + iter * Double(period)
                            let ev = scanIteration(b, since - iter * Double(period), period)
                            if ev >= 0, iterStart + ev < edge { edge = iterStart + ev }
                        }
                    }
                    k += 1
                }
                if note { noteEdge = edge } else { next = edge }
            }
            i += 1
        }
        // Note copies start and stop outside the clip. While motion already
        // drives frames, these invisible steps must not displace a PiP grid
        // frame. A sleeping pump still needs the next approach to wake it.
        if !motionNow { next = min(next, noteEdge) }
        return next == .infinity ? next : Double(planT) + next
    }

    /// Within one iteration at `u`: flags a running ramp (returns -1), else
    /// the ms of the next change.
    private func scanIteration(_ b: Int, _ u: Double, _ period: Int) -> Double {
        let n = keyCount(b)
        var a = -1
        var c = -1
        var j = 0
        while j < n {
            if Double(keyAt(b, j)) > u {
                c = j
                break
            }
            a = j
            j += 1
        }
        if a >= 0, c >= 0, keyEase(b, a) != Customization.CueEase.step, keyValue(b, a) != keyValue(b, c) {
            if flat[b + Self.fProp] == Customization.CueProp.opacity { fadeNow = true } else { motionNow = true }
            return -1
        }
        return c >= 0 ? Double(keyAt(b, c)) : Double(period)
    }
}
