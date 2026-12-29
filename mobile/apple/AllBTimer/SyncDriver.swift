import Darwin
import Foundation
import NanahoCoreC
import Network
import os

/// Monotonic clock that keeps counting through device sleep
/// (`mach_continuous_time`): the base of the sync engine and of every render
/// read.
enum ContinuousMonotonicClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func nowNs() -> Int64 {
        let ticks = mach_continuous_time()
        return Int64(bitPattern: ticks &* UInt64(timebase.numer) / UInt64(timebase.denom))
    }
}

/// Monotonic clock that stops while the device sleeps (`mach_absolute_time`):
/// only ``SleepWatch`` reads it, against ``ContinuousMonotonicClock``.
enum AwakeMonotonicClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func nowNs() -> Int64 {
        let ticks = mach_absolute_time()
        return Int64(bitPattern: ticks &* UInt64(timebase.numer) / UInt64(timebase.denom))
    }
}

/// Suspend detection (core-contracts 10.1): the continuous clock counts device
/// sleep and the absolute one does not, so their drift apart between two
/// checks is the time slept. The engine's monotonic base is the continuous
/// clock, so the sleep is already counted (`mono_counted`).
final class SleepWatch: @unchecked Sendable {
    /// Shorter gaps are scheduling noise, not a suspend (the core's
    /// `RESUME_MIN_NS`, which ignores them too).
    static let resumeMinNs: Int64 = 1_000_000_000

    private let continuousNs: () -> Int64
    private let awakeNs: () -> Int64
    private let lock = NSLock()
    private var last: (Int64, Int64)? // guarded by lock

    init(
        continuousNs: @escaping () -> Int64 = ContinuousMonotonicClock.nowNs,
        awakeNs: @escaping () -> Int64 = AwakeMonotonicClock.nowNs,
    ) {
        self.continuousNs = continuousNs
        self.awakeNs = awakeNs
    }

    /// A detected suspend: the time slept and the engine clock at the check.
    struct Resume: Equatable {
        let sleptNs: Int64
        let atMono: Int64
    }

    /// One check's reads further apart than this straddled a stall.
    private static let readSpanNs: Int64 = 50_000_000
    private static let readTries = 3

    /// The suspend since the previous check, nil when below the minimum. The
    /// continuous clock is read between two awake-clock reads, retried when a
    /// stall separates them, so a preemption between the reads is never
    /// reported as a sleep.
    func check() -> Resume? {
        lock.lock()
        defer { lock.unlock() }
        var now: (Int64, Int64)?
        for _ in 0..<Self.readTries {
            let a0 = awakeNs()
            let c = continuousNs()
            if awakeNs() &- a0 <= Self.readSpanNs {
                now = (c, a0)
                break
            }
        }
        guard let now else { return nil }
        let prev = last
        last = now
        guard let prev else { return nil }
        let slept = (now.0 &- prev.0) &- (now.1 &- prev.1)
        return slept >= Self.resumeMinNs ? Resume(sleptNs: slept, atMono: now.0) : nil
    }
}

/// Wall clock (UTC ns), the NTP t1 / t4 stamps.
enum WallClock {
    static func nowNs() -> Int64 { Int64(bitPattern: clock_gettime_nsec_np(CLOCK_REALTIME)) }
}

/// The I/O half of the shared sync engine (docs/core-contracts.md section 10),
/// the Apple port of the desktop driver `desktop/src-tauri/src/sync_driver.rs` and Android
/// `SyncDriver.kt`:
///
/// - one driver thread alone calls the engine's `poll` / `onReply` /
///   `onNoReply`, waiting until the engine's deadline (at most 60 s) or a wake
///   (reply, re-sync, region / zone change, resume);
/// - each engine Send runs on a probe thread: one datagram per Send (10.2),
///   cached addresses, the last answering address first, a local send failure
///   falls through to the next address, a silent Send moves the next one to
///   the other address family, a Send that cannot leave within
///   ``UdpProbe/lateSendNs`` of its poll (checked at the send) is reported as
///   no reply;
/// - after each finished round it hands the report to ``onRound``.
///
/// Every engine call happens under ``lock``, which ``SharedRemoteClock``
/// shares for its own short calls; no lock is ever held across I/O.
final class SyncDriver: @unchecked Sendable {
    // cond serializes the run state, poll batch and final datagram submission.
    // Lock order is cond, engine, address cache. DNS, flow readiness, send
    // completion and receive waits never hold any of those locks.
    private var inUse = true
    private var generation: UInt64 = 0
    private var outstanding = Set<UInt32>()
    private var replies: [(UInt32, ProbeReply?)] = []
    private var retired = Set<UInt32>()
    private var wakePending = false

    #if DEBUG
    var didPoll: (@Sendable (Int64) -> Void)?
    var didWait: (@Sendable (Int64?, Int) -> Void)?
    #endif

    /// Upper bound on one driver wait; the engine's deadline is usually sooner.
    static let maxWaitNs: Int64 = 60_000_000_000

    let lock: NSLock
    private let engine: SyncEngine
    private let mono: @Sendable () -> Int64
    private let probe: UdpProbe
    /// Called on the driver thread after each finished round, lock released.
    var onRound: (@Sendable (NanahoSyncReport) -> Void)?
    /// Called on the driver thread before every poll and before queued replies
    /// reach the engine, lock released (suspend detection: a resume reaches
    /// the engine before it plans the next Send, and a reply to a request sent
    /// before the sleep meets the resume boundary first, contracts 10.1).
    var beforeStep: (@Sendable () -> Void)?

    private let cond = NSCondition()
    private var pathMonitor: NWPathMonitor? // guarded by cond
    private var receivedInitialPath = false // guarded by cond
    /// Probe threads: blocking UDP with a receive timeout. Bounded; a Send
    /// that waits for a free thread past the late-send limit is reported as no
    /// reply, so saturation degrades to "no answer", never to a late datagram.
    private let probes: OperationQueue = {
        let q = OperationQueue()
        q.name = "nanaho-ntp"
        q.maxConcurrentOperationCount = 16
        // The t1 / t4 stamps are taken on these threads.
        q.qualityOfService = .userInitiated
        return q
    }()

    init(
        engine: SyncEngine,
        lock: NSLock,
        mono: @escaping @Sendable () -> Int64 = { ContinuousMonotonicClock.nowNs() },
        probe: UdpProbe = UdpProbe(),
    ) {
        self.engine = engine
        self.lock = lock
        self.mono = mono
        self.probe = probe
    }

    func start() {
        cond.lock()
        defer { cond.unlock() }
        guard pathMonitor == nil else { return }
        clearAddressCache()
        receivedInitialPath = false
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self, weak monitor] _ in
            guard let self, let monitor else { return }
            self.cond.lock()
            defer { self.cond.unlock() }
            guard self.pathMonitor === monitor else { return }
            self.pathUpdated()
        }
        monitor.start(queue: DispatchQueue(label: "nanaho-path", qos: .utility))
        let thread = Thread { [weak self] in
            while self?.runStep(for: monitor) == true {}
        }
        thread.name = "nanaho-sync"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func stop() {
        cond.lock()
        let monitor = pathMonitor
        pathMonitor = nil
        retireProbes()
        cond.broadcast()
        cond.unlock()
        monitor?.cancel()
    }

    deinit { pathMonitor?.cancel() }

    func clearAddressCache() { probe.clearAddressCache() }

    // Called under cond. The initial path is the cold round's own path.
    // Only later callbacks should invalidate in-progress DNS.
    func pathUpdated() {
        if receivedInitialPath { clearAddressCache() }
        receivedInitialPath = true
    }

    // The caller holds the engine lock through the accompanying status read.
    func setRegion(detected: UInt8, forced: Int32) {
        clearAddressCache()
        engine.setRegion(detected: detected, forced: forced)
    }

    func onResume(sleptNs: Int64, atMono: Int64) -> Bool {
        clearAddressCache()
        return engine.onResume(sleptNs: sleptNs, monoCounted: true, atMono: atMono)
    }

    /// Re-poll the engine now (after a host event changed it, or on resume).
    func wake() {
        cond.withLock {
            guard inUse else { return }
            wakePending = true
            cond.signal()
        }
    }

    func park() {
        cond.withLock {
            guard inUse else { return }
            inUse = false
            retireProbes()
            cond.signal()
        }
    }

    private func retireProbes() {
        generation &+= 1
        retired.formUnion(outstanding)
        outstanding.removeAll(keepingCapacity: true)
        replies.removeAll(keepingCapacity: true)
    }

    /// Reconcile even when the worker was already running in the background.
    /// No poll can race the path invalidation or the decision to recover.
    func resume<T>(_ check: () -> T) -> T {
        cond.withLock {
            clearAddressCache()
            beforeStep?()
            let result = check()
            inUse = true
            wakePending = true
            cond.signal()
            return result
        }
    }

    private func runStep(for monitor: NWPathMonitor) -> Bool {
        cond.lock()
        defer { cond.unlock() }
        while !inUse && pathMonitor === monitor {
            #if DEBUG
            didWait?(nil, 0)
            #endif
            cond.wait()
        }
        guard pathMonitor === monitor else { return false }
        wakePending = false
        if !replies.isEmpty || !retired.isEmpty {
            beforeStep?()
            lock.withLock {
                // A sleep abandons the engine's old probes first. Otherwise
                // close each retired Send once, without accepting stale data.
                for token in retired { engine.onNoReply(token: token) }
                retired.removeAll(keepingCapacity: true)
                for (token, reply) in replies where outstanding.remove(token) != nil {
                    if let r = reply {
                        engine.onReply(token: token, bytes: r.data, t1Wall: r.t1Wall, t1Mono: r.t1Mono,
                                       t4Wall: r.t4Wall, t4Mono: r.t4Mono)
                    } else {
                        engine.onNoReply(token: token)
                    }
                }
                replies.removeAll(keepingCapacity: true)
            }
        }
        while true {
            beforeStep?()
            #if DEBUG
            didPoll?(mono())
            #endif
            let now = mono()
            let action = lock.withLock { engine.poll(now: now) }
            if action.kind == SyncEngine.send {
                dispatch(
                    host: NanahoCore.syncHosts[Int(action.host)], token: action.token,
                    timeoutMs: Int(action.timeout_ms), pollMono: now,
                )
            } else if action.kind == SyncEngine.done {
                if let report = lock.withLock({ engine.lastReport() }) {
                    cond.unlock()
                    onRound?(report)
                    cond.lock()
                    guard pathMonitor === monitor && inUse else { return pathMonitor === monitor }
                }
            } else {
                let waitNs = min(max(action.until &- mono(), 0), Self.maxWaitNs)
                if replies.isEmpty && !wakePending {
                    #if DEBUG
                    didWait?(action.until, outstanding.count)
                    #endif
                    _ = cond.wait(until: Date(timeIntervalSinceNow: Double(waitNs) / 1e9))
                }
                return true
            }
        }
    }

    private func dispatch(host: String, token: UInt32, timeoutMs: Int, pollMono: Int64) {
        outstanding.insert(token)
        probes.addOperation { [weak self, generation] in
            guard let self, self.cond.withLock({ self.inUse && generation == self.generation }) else { return }
            let reply = self.probe.send(host: host, timeoutMs: timeoutMs, pollMono: pollMono) { enqueue in
                try self.cond.withLock {
                    guard self.inUse, generation == self.generation else { throw NtpSocketError.late }
                    return try enqueue()
                }
            }
            self.cond.withLock {
                guard self.inUse, generation == self.generation else { return }
                self.replies.append((token, reply))
                self.cond.signal()
            }
        }
    }
}

/// A reply datagram with its two stamps.
struct ProbeReply {
    let data: [UInt8]
    let t1Wall: Int64
    let t1Mono: Int64
    let t4Wall: Int64
    let t4Mono: Int64
}

/// One resolved socket address (`sockaddr_in` / `sockaddr_in6` bytes).
struct NtpAddress: Hashable, Sendable {
    let family: Int32
    let bytes: [UInt8]

    var isV6: Bool { family == AF_INET6 }

    /// A numeric address using the NTP port (123).
    init?(numeric: String) {
        var v4 = sockaddr_in()
        var v6 = sockaddr_in6()
        if inet_pton(AF_INET, numeric, &v4.sin_addr) == 1 {
            v4.sin_family = sa_family_t(AF_INET)
            v4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            v4.sin_port = in_port_t(123).bigEndian
            self.init(family: AF_INET, bytes: withUnsafeBytes(of: &v4) { Array($0) })
        } else if inet_pton(AF_INET6, numeric, &v6.sin6_addr) == 1 {
            v6.sin6_family = sa_family_t(AF_INET6)
            v6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            v6.sin6_port = in_port_t(123).bigEndian
            self.init(family: AF_INET6, bytes: withUnsafeBytes(of: &v6) { Array($0) })
        } else {
            return nil
        }
    }

    init(family: Int32, bytes: [UInt8]) {
        self.family = family
        self.bytes = bytes
    }

    /// Every distinct UDP address of `host` on port 123, in resolver order.
    /// The hostname always goes to the resolver (no numeric or family hints),
    /// so a NAT64 network gets its synthesized IPv6 addresses.
    static func resolve(_ host: String) throws -> [NtpAddress] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_protocol = IPPROTO_UDP
        var res: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, "123", &hints, &res)
        guard rc == 0 else { throw POSIXError(.EHOSTUNREACH) }
        defer { freeaddrinfo(res) }
        var out: [NtpAddress] = []
        var p = res
        while let ai = p {
            let fam = ai.pointee.ai_family
            if (fam == AF_INET || fam == AF_INET6), let sa = ai.pointee.ai_addr {
                let a = NtpAddress(
                    family: fam,
                    bytes: Array(UnsafeRawBufferPointer(start: sa, count: Int(ai.pointee.ai_addrlen))),
                )
                if !out.contains(a) { out.append(a) }
            }
            p = ai.pointee.ai_next
        }
        return out
    }
}

/// Each Send attempt opens a fresh UDP flow to one resolved address.
/// It must be ready before the probe timestamps the request.
protocol NtpSocket: AnyObject {
    /// Sends `data`; throws when nothing left the device.
    func send(_ data: [UInt8]) throws
    func enqueue(_ data: [UInt8]) throws -> () throws -> Void
    /// The next datagram within `timeoutMs`, copied into `buf`, with its
    /// arrival stamps (wall, mono) taken where it was delivered; nil on timeout.
    func receive(into buf: inout [UInt8], timeoutMs: Int) -> (count: Int, t4Wall: Int64, t4Mono: Int64)?
    func close()
}

extension NtpSocket {
    func enqueue(_ data: [UInt8]) throws -> () throws -> Void {
        try send(data)
        return {}
    }
}

enum NtpSocketError: Error {
    /// The flow did not become ready before the late-send limit: report the
    /// Send as no reply and keep the addresses.
    case late
    /// No usable path to this address (nothing left the device).
    case unreachable
}

extension NtpAddress {
    /// The Network framework endpoint for this address (IP literal + port).
    var endpoint: NWEndpoint? {
        guard bytes.count >= 4 else { return nil }
        let port = NWEndpoint.Port(rawValue: UInt16(bytes[2]) << 8 | UInt16(bytes[3])) ?? 123
        if isV6 {
            guard bytes.count >= 24, let ip = IPv6Address(Data(bytes[8..<24])) else { return nil }
            return .hostPort(host: .ipv6(ip), port: port)
        }
        guard bytes.count >= 8, let ip = IPv4Address(Data(bytes[4..<8])) else { return nil }
        return .hostPort(host: .ipv4(ip), port: port)
    }
}

/// A Network framework UDP flow to one IP literal, Apple's recommended API for
/// UDP flows (TN3151). Connect-by-name is not used because section 10.2 needs
/// to choose which resolved address each Send goes to, so this is still the
/// resolve-then-connect pattern TN3151 says cannot trigger VPN On Demand.
///
/// The flow is ready before the caller stamps t1 (a send on a flow that is
/// still preparing would leave late with a stale transmit stamp), and t4 is
/// stamped inside the receive callback, not after the probe thread wakes.
final class NWNtpSocket: NtpSocket, @unchecked Sendable {
    private let conn: NWConnection
    private let mono: () -> Int64
    private let wall: () -> Int64
    private let lock = NSLock()
    private var inbox: [(data: Data, wall: Int64, mono: Int64)] = [] // guarded by lock
    private var dropped = 0 // guarded by lock
    /// Datagrams dropped because the inbox was full.
    var droppedDatagrams: Int { lock.withLock { dropped } }
    /// A flow lives for one Send and the probe reads one reply: anything past
    /// this many queued datagrams is a flood (spoofed or misbehaving peer) and
    /// is dropped instead of growing memory until the receive times out.
    static let inboxLimit = 4
    private var closed = false // guarded by lock
    private let arrived = DispatchSemaphore(value: 0)

    /// Opens a flow to `address`; throws ``NtpSocketError/late`` when it is not
    /// ready by monotonic `readyBy`, ``NtpSocketError/unreachable`` when the
    /// system has no path to it.
    init(to address: NtpAddress, readyBy: Int64, mono: @escaping () -> Int64, wall: @escaping () -> Int64) throws {
        guard let endpoint = address.endpoint else { throw NtpSocketError.unreachable }
        self.mono = mono
        self.wall = wall
        conn = NWConnection(to: endpoint, using: .udp)
        final class Outcome: @unchecked Sendable {
            let lock = NSLock()
            var ready: Bool?
        }
        let outcome = Outcome()
        let settled = DispatchSemaphore(value: 0)
        conn.stateUpdateHandler = { state in
            let verdict: Bool?
            switch state {
            case .ready: verdict = true
            case .waiting, .failed, .cancelled: verdict = false
            default: verdict = nil
            }
            guard let verdict else { return }
            let first = outcome.lock.withLock {
                guard outcome.ready == nil else { return false }
                outcome.ready = verdict
                return true
            }
            if first { settled.signal() }
        }
        conn.start(queue: DispatchQueue(label: "nanaho-ntp-flow", qos: .userInitiated))
        let waitNs = readyBy &- mono()
        guard waitNs > 0, settled.wait(timeout: .now() + .nanoseconds(Int(clamping: waitNs))) == .success else {
            conn.cancel()
            throw NtpSocketError.late
        }
        guard outcome.lock.withLock({ outcome.ready }) == true else {
            conn.cancel()
            throw NtpSocketError.unreachable
        }
        armReceive()
    }

    deinit { close() }

    private func armReceive() {
        conn.receiveMessage { [weak self] data, _, _, error in
            // Stamp first: this callback is where the datagram is delivered.
            guard let self else { return }
            let t4Wall = self.wall()
            let t4Mono = self.mono()
            let (queued, again) = self.lock.withLock { () -> (Bool, Bool) in
                var queued = false
                if let data, !data.isEmpty {
                    if self.inbox.count < Self.inboxLimit {
                        self.inbox.append((data, t4Wall, t4Mono))
                        queued = true
                    } else {
                        self.dropped += 1
                    }
                }
                return (queued, error == nil && !self.closed)
            }
            if queued { self.arrived.signal() }
            if again { self.armReceive() }
        }
    }

    func send(_ data: [UInt8]) throws {
        try enqueue(data)()
    }

    func enqueue(_ data: [UInt8]) -> () throws -> Void {
        final class Result: @unchecked Sendable {
            let lock = NSLock()
            var error: NWError?
        }
        let result = Result()
        let done = DispatchSemaphore(value: 0)
        conn.send(content: Data(data), completion: .contentProcessed { error in
            result.lock.withLock { result.error = error }
            done.signal()
        })
        // The datagram is queued on a ready flow: if the stack has not
        // confirmed it yet, treat it as sent (never risk a second datagram).
        return {
            guard done.wait(timeout: .now() + .milliseconds(200)) == .success else { return }
            if let error = result.lock.withLock({ result.error }) { throw error }
        }
    }

    func receive(into buf: inout [UInt8], timeoutMs: Int) -> (count: Int, t4Wall: Int64, t4Mono: Int64)? {
        let deadline = DispatchTime.now() + .milliseconds(max(timeoutMs, 1))
        guard arrived.wait(timeout: deadline) == .success else { return nil }
        guard let item = lock.withLock({ inbox.isEmpty ? nil : inbox.removeFirst() }) else { return nil }
        let n = min(item.data.count, buf.count)
        _ = buf.withUnsafeMutableBytes { dst in item.data.copyBytes(to: dst.bindMemory(to: UInt8.self), count: n) }
        return (n, item.wall, item.mono)
    }

    func close() {
        let wasOpen = lock.withLock { () -> Bool in
            defer { closed = true }
            return !closed
        }
        if wasOpen { conn.cancel() }
    }
}

/// One engine Send, at most one datagram on the wire (section 10.2), the port
/// of the desktop's `Prober` and `UdpProbe` in
/// `SyncDriver.kt`.
///
/// Addresses are cached per host. A Send starts at the address that last
/// answered (or the one picked after a silent Send) and falls through only
/// when there is no path to an address or the send fails locally. Both a local
/// failure and a silent Send spend the address for this cycle (since the last
/// answer): later attempts skip it, and a silent Send moves the next one to an
/// unspent address, of the other family first. The cache is dropped once every
/// address is spent, or when a Send found none it could send on (the route
/// changed); after a resolve error nothing is cached. A Send that cannot leave
/// within ``lateSendNs`` of its poll (checked on the t1 stamp, after the flow
/// open and the packet) keeps the addresses.
final class UdpProbe: @unchecked Sendable {
    /// A Send whose datagram cannot leave this soon after its poll is not sent.
    static let lateSendNs: Int64 = 500_000_000
    private static let receiveBytes = 512

    private final class HostState {
        let addresses: [NtpAddress]
        var start = 0
        /// Indices spent since the last answer (silent, or failed locally).
        var tried = Set<Int>()
        var inFlight: [Int]
        var answers: UInt64 = 0

        init(_ addresses: [NtpAddress]) {
            self.addresses = addresses
            inFlight = Array(repeating: 0, count: addresses.count)
        }

        // Reserve before opening the flow. Prefer a free IP, then share
        // the least busy one in resolver order.
        func reserve() -> Int? {
            var best: Int?
            for slot in addresses.indices {
                let k = (start + slot) % addresses.count
                if tried.contains(k) { continue }
                if best.map({ inFlight[k] < inFlight[$0] }) ?? true { best = k }
                if inFlight[k] == 0 { break }
            }
            if let best { inFlight[best] += 1 }
            return best
        }
    }

    private let mono: () -> Int64
    private let wall: () -> Int64
    private let resolve: (String) throws -> [NtpAddress]
    /// Opens a flow to an address, ready by the given monotonic deadline.
    private let openSocket: (NtpAddress, Int64) throws -> NtpSocket
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var hosts: [String: HostState] = [:] // guarded by lock

    init(
        mono: @escaping () -> Int64 = ContinuousMonotonicClock.nowNs,
        wall: @escaping () -> Int64 = WallClock.nowNs,
        resolve: @escaping (String) throws -> [NtpAddress] = NtpAddress.resolve,
        openSocket: ((NtpAddress, Int64) throws -> NtpSocket)? = nil,
    ) {
        self.mono = mono
        self.wall = wall
        self.resolve = resolve
        self.openSocket = openSocket ?? { address, readyBy in
            try NWNtpSocket(to: address, readyBy: readyBy, mono: mono, wall: wall)
        }
    }

    /// Index after `current` went silent: the next address not yet `tried`
    /// this cycle of the other family, else the next untried one, so every
    /// address gets a turn before the cache is dropped.
    static func nextIndex(_ addrs: [NtpAddress], after current: Int, tried: Set<Int> = []) -> Int {
        let n = addrs.count
        for step in 1..<max(n, 1) {
            let k = (current + step) % n
            if !tried.contains(k) && addrs[k].isV6 != addrs[current].isV6 { return k }
        }
        for step in 1..<max(n, 1) {
            let k = (current + step) % n
            if !tried.contains(k) { return k }
        }
        return (current + 1) % n
    }

    func clearAddressCache() {
        lock.withLock {
            generation &+= 1
            hosts.removeAll()
        }
    }

    private func state(for host: String) -> HostState? {
        let (cached, before) = lock.withLock { (hosts[host], generation) }
        if let cached { return cached }
        guard let addrs = try? resolve(host), !addrs.isEmpty else { return nil }
        // Share reservations across concurrent lookups and discard DNS
        // from a path that changed while the resolver was running.
        return lock.withLock {
            guard generation == before else { return nil }
            if let cached = hosts[host] { return cached }
            let fresh = HostState(addrs)
            hosts[host] = fresh
            return fresh
        }
    }

    /// The reply, or nil when this Send got no usable answer.
    typealias Submission = (wall: Int64, mono: Int64, completion: () throws -> Void)

    func send(
        host: String, timeoutMs: Int, pollMono: Int64,
        submit: (() throws -> Submission) throws -> Submission = { try $0() }
    ) -> ProbeReply? {
        guard let st = state(for: host) else { return nil }
        let n = st.addresses.count
        var request = [UInt8](repeating: 0, count: 48)
        var buf = [UInt8](repeating: 0, count: Self.receiveBytes)
        for _ in 0..<n {
            let (index, answers) = lock.withLock { (hosts[host] === st ? st.reserve() : nil, st.answers) }
            guard let k = index else { break }
            defer { lock.withLock { st.inFlight[k] -= 1 } }
            let readyBy = pollMono &+ Self.lateSendNs
            if mono() > readyBy { return nil } // too late: keep the addresses
            let sock: NtpSocket
            do {
                sock = try openSocket(st.addresses[k], readyBy)
            } catch NtpSocketError.late {
                return nil // could not leave in time: keep the addresses
            } catch {
                lock.withLock { if st.answers == answers { st.tried.insert(k) } }
                continue // no path to this address: nothing left the device
            }
            defer { sock.close() }
            let t1Wall: Int64
            let t1Mono: Int64
            do {
                let sent = try submit {
                    guard lock.withLock({ hosts[host] === st }) else { throw NtpSocketError.late }
                    let wall = wall()
                    _ = request.withUnsafeMutableBytes { NanahoCore.requestPacket(t1WallNs: wall, into: $0) }
                    let stamp = mono()
                    guard stamp <= readyBy else { throw NtpSocketError.late }
                    return (wall, stamp, try sock.enqueue(request))
                }
                t1Wall = sent.wall
                t1Mono = sent.mono
                try sent.completion()
            } catch NtpSocketError.late {
                return nil
            } catch {
                lock.withLock { if st.answers == answers { st.tried.insert(k) } }
                continue // nothing left the device: next address
            }
            let deadline = t1Mono + Int64(timeoutMs) * 1_000_000
            while true {
                let remainingMs = Int((deadline - mono()) / 1_000_000)
                if remainingMs <= 0 { break }
                guard let got = sock.receive(into: &buf, timeoutMs: remainingMs) else { break }
                // Ignore stray datagrams; the core checks everything else.
                if got.count >= 32 && buf[24..<32].elementsEqual(request[40..<48]) {
                    lock.withLock {
                        st.answers &+= 1
                        st.start = k
                        st.tried.removeAll()
                    }
                    return ProbeReply(
                        data: Array(buf.prefix(got.count)), t1Wall: t1Wall, t1Mono: t1Mono,
                        t4Wall: got.t4Wall, t4Mono: got.t4Mono,
                    )
                }
            }
            // One datagram went out and nothing answered: this Send is spent.
            lock.withLock {
                // A slower timeout must not displace a newer answer.
                guard st.answers == answers else { return }
                st.tried.insert(k)
                if st.tried.count >= n {
                    if hosts[host] === st { hosts[host] = nil }
                } else {
                    st.start = Self.nextIndex(st.addresses, after: k, tried: st.tried)
                }
            }
            return nil
        }
        // Every address of the cycle is spent and this Send sent nothing (no
        // route after a network change): resolve again on the next Send.
        lock.withLock { if hosts[host] === st, st.tried.count == n { hosts[host] = nil } }
        return nil
    }
}
