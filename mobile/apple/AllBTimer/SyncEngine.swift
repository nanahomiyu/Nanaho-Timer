import Foundation
import NanahoCoreC

/// Time sync through the shared core (spec `docs/core-contracts.md` section
/// 10, C ABI `nanaho_core.h`): every decision (pools, round kinds, bursts,
/// courtesy limits, Kiss-o'-Death backoff, cadence, filtering, the disciplined
/// clock, the warm-cache throttle) is the core's. The host half is
/// `SyncDriver.swift` (DNS, UDP with timestamps, the driver thread) and
/// `SharedRemoteClock` (status, render model, persistence, lifecycle).
extension NanahoCore {
    /// Name of `code`: kind 0 host, 1 family, 2 round kind, 3 state, 4 reject.
    static func syncName(kind: UInt8, code: UInt8) -> String {
        var buf = [UInt8](repeating: 0, count: 32)
        let n = buf.withUnsafeMutableBufferPointer { nanaho_sync_name(kind, code, $0.baseAddress, $0.count) }
        return String(decoding: buf.prefix(n), as: UTF8.self)
    }

    /// Host names by core host id.
    static let syncHosts: [String] = (0..<nanaho_sync_host_count()).map { syncName(kind: 0, code: $0) }

    static func familyName(_ code: UInt8) -> String { syncName(kind: 1, code: code) }
    static func stateName(_ code: UInt8) -> String { syncName(kind: 3, code: code) }
    static func roundKindName(_ code: UInt8) -> String { syncName(kind: 2, code: code) }
    static func rejectName(_ code: UInt8) -> String { syncName(kind: 4, code: code) }

    /// Cold-start family code of an IANA zone (`auto` for nil / unknown).
    static func selectPoolByTz(_ tzId: String?) -> UInt8 {
        var s = tzId ?? ""
        return s.withUTF8 { nanaho_select_pool_by_tz($0.baseAddress, $0.count) }
    }

    /// Family code a Sync Region value forces, -1 for `detect` / unknown.
    static func forcedFamily(_ region: String?) -> Int32 {
        guard var s = region else { return -1 }
        return s.withUTF8 { nanaho_forced_family($0.baseAddress, $0.count) }
    }

    /// `size_of` of the six sync structs on the Rust side, header order.
    static func syncStructSizes() -> [Int] {
        var out = [Int](repeating: 0, count: 6)
        let n = out.withUnsafeMutableBufferPointer { nanaho_sync_struct_sizes($0.baseAddress, $0.count) }
        return Array(out.prefix(n))
    }

    /// The 48-byte request for `t1WallNs` into `out` (48 bytes).
    @discardableResult
    static func requestPacket(t1WallNs: Int64, into out: UnsafeMutableRawBufferPointer) -> Int {
        nanaho_sync_request_packet(t1WallNs, out.baseAddress?.assumingMemoryBound(to: UInt8.self), out.count)
    }

    /// NTP timestamp of `utcNs` into `out[at..<at + 8]`.
    static func encodeTimestamp(_ utcNs: Int64, into out: inout [UInt8], at: Int) {
        out.withUnsafeMutableBufferPointer { buf in
            guard at >= 0, at + 8 <= buf.count else { return }
            _ = nanaho_sync_encode_timestamp(utcNs, buf.baseAddress! + at, 8)
        }
    }

    static func parseReply(_ bytes: [UInt8], t1WallNs: Int64) -> NanahoNtpReply {
        var out = NanahoNtpReply()
        bytes.withUnsafeBufferPointer { _ = nanaho_sync_parse_reply($0.baseAddress, $0.count, t1WallNs, &out) }
        return out
    }

    /// UTC ns at monotonic `mono` from a copied model: the per-frame read
    /// (pure, no lock, no allocation).
    static func clockUtcNs(_ model: NanahoClockModel, mono: Int64) -> Int64 {
        var m = model
        return nanaho_clock_utc_ns(&m, mono)
    }
}

/// Warm-start values (contracts 10.8); the core validates them on `seed`.
extension OffsetCache {
    var warm: NanahoWarmCache {
        NanahoWarmCache(
            offset_ms: offsetMs, uncertainty_ms: uncertaintyMs, drift_ppm: driftPpm,
            saved_wall_ms: wallclockAtSaveUtcMs,
        )
    }

    init(_ w: NanahoWarmCache) {
        self.init(
            offsetMs: w.offset_ms, uncertaintyMs: w.uncertainty_ms, driftPpm: w.drift_ppm,
            wallclockAtSaveUtcMs: w.saved_wall_ms,
        )
    }
}

/// The core sync engine (sans-IO). Not thread-safe: every call must hold the
/// lock its owner shares with the ``SyncDriver``.
final class SyncEngine: @unchecked Sendable {
    static let send: UInt8 = 0
    static let done: UInt8 = 1
    static let wait: UInt8 = 2

    private let handle: OpaquePointer?

    init(mono: Int64, wall: Int64, detected: UInt8, forced: Int32) {
        handle = nanaho_sync_engine_new(mono, wall, Int32(detected), forced)
    }

    deinit { nanaho_sync_engine_free(handle) }

    /// Next action at `now`; a wait one second out when the engine is gone.
    func poll(now: Int64) -> NanahoSyncAction {
        var a = NanahoSyncAction()
        if !nanaho_sync_engine_poll(handle, now, &a) {
            a = NanahoSyncAction(kind: Self.wait, host: 0, token: 0, timeout_ms: 0, until: now &+ 1_000_000_000)
        }
        return a
    }

    @discardableResult
    func onReply(token: UInt32, bytes: [UInt8], t1Wall: Int64, t1Mono: Int64, t4Wall: Int64, t4Mono: Int64) -> UInt8 {
        bytes.withUnsafeBufferPointer {
            nanaho_sync_engine_on_reply(handle, token, $0.baseAddress, $0.count, t1Wall, t1Mono, t4Wall, t4Mono)
        }
    }

    func onNoReply(token: UInt32) { nanaho_sync_engine_on_no_reply(handle, token) }

    func seed(_ cache: OffsetCache, mono: Int64, wall: Int64) -> Bool {
        var w = cache.warm
        return nanaho_sync_engine_seed(handle, &w, mono, wall)
    }

    func setDetected(_ family: UInt8) { nanaho_sync_engine_set_detected(handle, Int32(family)) }
    func setRegion(detected: UInt8, forced: Int32) { nanaho_sync_engine_set_region(handle, Int32(detected), forced) }
    func requestResync() { nanaho_sync_engine_request_resync(handle) }
    func manualBusy() -> Bool { nanaho_sync_engine_manual_busy(handle) }
    /// A suspend of `sleptNs` was detected at monotonic `atMono`
    /// (core-contracts 10.1): HOLDOVER with the sleep in the bound, the round
    /// in flight dropped, replies to requests sent before `atMono` refused and
    /// one recovery round queued. False below the core's resume minimum.
    @discardableResult
    func onResume(sleptNs: Int64, monoCounted: Bool, atMono: Int64) -> Bool {
        nanaho_sync_engine_on_resume(handle, sleptNs, monoCounted, atMono)
    }

    func clock() -> NanahoClockModel {
        var m = NanahoClockModel()
        _ = nanaho_sync_engine_clock(handle, &m)
        return m
    }

    func status(mono: Int64) -> NanahoSyncStatus {
        var s = NanahoSyncStatus()
        _ = nanaho_sync_engine_status(handle, mono, &s)
        return s
    }

    func lastReport() -> NanahoSyncReport? {
        var r = NanahoSyncReport()
        return nanaho_sync_engine_last_report(handle, &r) ? r : nil
    }

    func snapshot(mono: Int64, wall: Int64) -> OffsetCache? {
        var w = NanahoWarmCache()
        return nanaho_sync_engine_snapshot(handle, mono, wall, &w) ? OffsetCache(w) : nil
    }
}

/// The sample-by-sample disciplined clock (golden-vector replay only).
final class RoundClock {
    private let handle: OpaquePointer?

    init(mono: Int64, wall: Int64) { handle = nanaho_round_clock_new(mono, wall) }
    deinit { nanaho_round_clock_free(handle) }

    // swiftlint:disable:next function_parameter_count
    func addExchange(host: UInt8, t1Wall: Int64, t1Mono: Int64, t2: Int64, t3: Int64, t4Wall: Int64, t4Mono: Int64) -> Bool {
        nanaho_round_clock_add_exchange(handle, host, t1Wall, t1Mono, t2, t3, t4Wall, t4Mono)
    }

    /// `(applied, accepted)`.
    func endRound() -> (Bool, Int) {
        let r = nanaho_round_clock_end_round(handle)
        return (r >= 256, Int(r & 0xFF))
    }

    func seed(_ cache: NanahoWarmCache, mono: Int64, wall: Int64) -> Bool {
        var w = cache
        return nanaho_round_clock_seed(handle, &w, mono, wall)
    }

    func status(mono: Int64) -> NanahoSyncStatus {
        var s = NanahoSyncStatus()
        _ = nanaho_round_clock_status(handle, mono, &s)
        return s
    }

    func utcNs(mono: Int64) -> Int64 { nanaho_round_clock_utc_ns(handle, mono) }

    @discardableResult
    func onResume(sleptNs: Int64, monoCounted: Bool, atMono: Int64) -> Bool {
        nanaho_round_clock_on_resume(handle, sleptNs, monoCounted, atMono)
    }
}
