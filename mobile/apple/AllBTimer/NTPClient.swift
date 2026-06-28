import Foundation
import Network

private struct NTPObservation {
    let server: String
    let sampleWallNs: Int64
    let sampleMonoNs: UInt64
    let delayMs: Double
    let offsetMs: Double
}

enum NTPClientError: Error {
    case invalidResponse
    case timedOut
    case network(Error)
}

actor NTPClient {
    // Keep this list aligned with Python sync.py and Kotlin NtpSyncClient.kt.
    // A user in Tokyo must see regional servers in the pool so their RTT
    // stays under ~20 ms and the disciplined clock can converge to true
    // UTC inside the 10 ms cross-device budget.
    private let providers: [String: [String]] = [
        "auto": [
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
            "time.nist.gov",
            "time1.google.com",
            "time2.google.com",
            "ntp.nict.jp",
            "ntp.aliyun.com",
        ],
        "cloudflare-ntp": ["time.cloudflare.com"],
        // Regional subsets used on cold start. Cross-platform contract —
        // keep synchronized with Python sync.REGIONAL_POOLS and Kotlin
        // NtpSyncClient.kt. Mainland CN drops Google + NIST because the
        // CN-international gateway throttles UDP/123 to trans-Pacific hosts
        // (USENIX Security '24 GFWeb study found no NTP-level GFW blocking —
        // the failure mode is gateway UDP rate-limiting, not DNS/IP
        // blackholing). Japan / Taiwan / Hong Kong / Australia add their
        // national stratum-1 anchors so regional RTT stays under ~20 ms.
        "cn": [
            "ntp.aliyun.com",
            "ntp.tencent.com",
            "cn.pool.ntp.org",
            "time.apple.com",
            "time.cloudflare.com",
        ],
        "hk": [
            "stdtime.gov.hk",
            "time.cloudflare.com",
            "time.apple.com",
            "time.google.com",
            "ntp.nict.jp",
        ],
        "jp": [
            "ntp.nict.jp",
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
        ],
        "tw": [
            "time.stdtime.gov.tw",
            "tock.stdtime.gov.tw",
            "time.cloudflare.com",
            "time.google.com",
            "ntp.nict.jp",
        ],
        "au": [
            "0.au.pool.ntp.org",
            "1.au.pool.ntp.org",
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
        ],
        // Macau: SMG national anchor + nearby HK stratum-1, then global
        // anycast. mo.pool.ntp.org is empty so it is not used.
        "mo": [
            "time.smg.gov.mo",
            "stdtime.gov.hk",
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
        ],
        // Malaysia: SIRIM national stratum-1 + local pool, then global.
        "my": [
            "mst.sirim.my",
            "0.my.pool.ntp.org",
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
        ],
        // United States: NIST anycast + global operators + the US pool.
        "us": [
            "time.nist.gov",
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
            "0.us.pool.ntp.org",
        ],
    ]

    /// IANA zones that map to the United States `us` pool. The `America/*`
    /// prefix is shared with Canada / Mexico / Latin America, so US zones
    /// must be matched explicitly. Cross-platform contract — mirrors the
    /// Python `_US_IANA_ZONES` frozenset and Kotlin `usIanaZones`.
    private static let usIanaZones: Set<String> = [
        "America/New_York",
        "America/Detroit",
        "America/Kentucky/Louisville",
        "America/Kentucky/Monticello",
        "America/Indiana/Indianapolis",
        "America/Indiana/Vincennes",
        "America/Indiana/Winamac",
        "America/Indiana/Marengo",
        "America/Indiana/Petersburg",
        "America/Indiana/Vevay",
        "America/Chicago",
        "America/Indiana/Tell_City",
        "America/Indiana/Knox",
        "America/Menominee",
        "America/North_Dakota/Center",
        "America/North_Dakota/New_Salem",
        "America/North_Dakota/Beulah",
        "America/Denver",
        "America/Boise",
        "America/Phoenix",
        "America/Los_Angeles",
        "America/Anchorage",
        "America/Juneau",
        "America/Sitka",
        "America/Metlakatla",
        "America/Yakutat",
        "America/Nome",
        "America/Adak",
        "Pacific/Honolulu",
        "EST5EDT",
        "CST6CDT",
        "MST7MDT",
        "PST8PDT",
        "Navajo",
    ]

    /// iburst cold-acquisition cap. Mirrors Python `IBURST_PACKETS_PER_HOST`.
    static let iburstPacketsPerHost: Int = 4
    static let iburstIntraProbeSpacingMs: Int = 2000

    /// Servers excluded from steady-state widened / UNSYNCED-retry paths to
    /// respect per-provider rate limits. NICT Japan's public-pool policy is
    /// ≤ 20 req/hr/client; cold-start iburst sends 4 packets once (under the
    /// cap), but steady-state widened polls every ~15 s which would exceed
    /// the limit. Cross-platform contract — mirrored in Python sync.py and
    /// Kotlin NtpSyncClient.kt.
    static let steadyStateSkipHosts: Set<String> = ["ntp.nict.jp"]

    /// Pick a regional pool family from a TimeZone identifier. Mirrors
    /// Python `sync.select_pool_by_tz`. Returns "auto" as a safe default
    /// so VPN users with unusual TZs still sync.
    static func selectPoolByTz(_ tzId: String?) -> String {
        guard let tzId, !tzId.isEmpty else { return "auto" }
        let tz = tzId.trimmingCharacters(in: .whitespaces)
        switch tz {
        case "Asia/Shanghai", "Asia/Urumqi", "Asia/Chongqing", "Asia/Harbin", "PRC":
            return "cn"
        case "Asia/Hong_Kong":
            return "hk"
        case "Asia/Macau":
            return "mo"
        case "Asia/Tokyo", "Japan":
            return "jp"
        case "Asia/Taipei":
            return "tw"
        case "Asia/Kuala_Lumpur", "Asia/Kuching":
            return "my"
        default:
            if tz.hasPrefix("Australia/") || tz == "Antarctica/Macquarie" {
                return "au"
            }
            if usIanaZones.contains(tz) || tz.hasPrefix("US/") {
                return "us"
            }
            return "auto"
        }
    }

    /// Tight falseticker cutoff: a server must agree with consensus within
    /// 8 ms to be trusted. Matches Python sync.py.
    private let falsetickerFloorMs: Double = 8
    private let hardMaxDelayMs: Double = 200

    /// Kiss-o'-Death (RFC 8633 §5.4) backoff durations. Cross-platform
    /// contract — mirrored in Python sync.py and Kotlin NtpSyncClient.kt.
    static let kodBackoffRateS: Double = 3600
    static let kodBackoffDenyS: Double = 86400

    /// Per-server KoD backoff expiry (monotonic seconds). A server in
    /// this dict is skipped by ``probe()`` until the expiry passes.
    private var backoffUntil: [String: Double] = [:]

    func sync(
        clock: DisciplinedClock,
        providerFamily: String,
        rounds: Int = 1,
        burstSize: Int = 4,
        intraProbeSpacingMs: Int = 90,
        skipHosts: Set<String> = [],
    ) async -> SyncStatus {
        let allEndpoints = providers[providerFamily] ?? providers["cloudflare-ntp"] ?? []
        let endpoints = skipHosts.isEmpty ? allEndpoints : allEndpoints.filter { !skipHosts.contains($0) }
        // Filter out servers currently in KoD backoff (RFC 8633 §5.4).
        let activeEndpoints = endpoints.filter { !isBackedOff($0) }
        var observations: [NTPObservation] = []
        for roundIndex in 0..<rounds {
            for probeIndex in 0..<burstSize {
                // Probe every endpoint in parallel per burst. A first sync
                // against 8 servers then completes in ~timeoutSeconds
                // rather than 8 * timeoutSeconds.
                await withTaskGroup(of: NTPObservation?.self) { group in
                    for endpoint in activeEndpoints {
                        group.addTask { [weak self] in
                            guard let self else { return nil }
                            return try? await self.probe(server: endpoint, timeoutSeconds: 1.2)
                        }
                    }
                    for await observation in group {
                        if let observation {
                            observations.append(observation)
                        }
                    }
                }
                if roundIndex != rounds - 1 || probeIndex != burstSize - 1 {
                    try? await Task.sleep(for: .milliseconds(intraProbeSpacingMs))
                }
            }
        }
        guard !observations.isEmpty else {
            return await clock.status()
        }

        let grouped = Dictionary(grouping: observations.filter { $0.delayMs <= hardMaxDelayMs }, by: \.server)
        var serverOffsets: [(sample: NTPObservation, offsetMs: Double)] = []
        var serverBounds: [String: Double] = [:]

        for (server, values) in grouped {
            let best = values.sorted { $0.delayMs < $1.delayMs }.prefix(3)
            guard !best.isEmpty else { continue }
            let weights = best.map { 1 / max($0.delayMs, 1).squared() }
            let weightedOffset = zip(weights, best).map { $0 * $1.offsetMs }.reduce(0, +) / weights.reduce(0, +)
            let bound = max(best.first!.delayMs / 2, medianAbsoluteDeviation(best.map { $0.offsetMs }))
            serverOffsets.append((best.first!, weightedOffset))
            serverBounds[server] = max(bound, 1)
        }

        guard !serverOffsets.isEmpty else {
            return await clock.status()
        }

        let medianOffset = median(serverOffsets.map { $0.offsetMs })
        let deviation = medianAbsoluteDeviation(serverOffsets.map { $0.offsetMs })
        // Tighter than before (8 ms vs 12 ms): a server must agree with
        // consensus within one centisecond to be trusted. Matches sync.py.
        let threshold = max(3 * deviation, falsetickerFloorMs)
        let kept = serverOffsets.filter { abs($0.offsetMs - medianOffset) <= threshold }
        let selected = kept.isEmpty ? serverOffsets : kept
        let weights = selected.map { 1 / max(serverBounds[$0.sample.server] ?? 1, 1).squared() }
        let offsetRoundMs = zip(weights, selected).map { $0 * $1.offsetMs }.reduce(0, +) / weights.reduce(0, +)
        let latest = selected.max { $0.sample.sampleMonoNs < $1.sample.sampleMonoNs }!
        let networkBound = max(
            median(selected.map { serverBounds[$0.sample.server] ?? 1 }),
            selected.map { abs($0.offsetMs - offsetRoundMs) }.max() ?? 0
        )
        let targetUtcNs = latest.sample.sampleWallNs + Int64(offsetRoundMs * 1_000_000)
        await clock.applyObservation(targetUtcNs: targetUtcNs, targetMonoNs: latest.sample.sampleMonoNs, networkBoundMs: networkBound)
        var status = await clock.status()
        status.acceptedServerCount = selected.count
        return status
    }

    private func probe(server: String, timeoutSeconds: Double) async throws -> NTPObservation {
        try await withCheckedThrowingContinuation { continuation in
            let host = NWEndpoint.Host(server)
            let port = NWEndpoint.Port(integerLiteral: 123)
            let connection = NWConnection(host: host, port: port, using: .udp)
            let queue = DispatchQueue(label: "allbtimer.ntp.\(server)")
            let t1WallNs = Int64(Date().timeIntervalSince1970 * 1_000_000_000)
            let t1MonoNs = ContinuousMonotonicClock.nowNs()
            let packet = Self.makePacket(unixNs: t1WallNs)
            // The transmit timestamp we echoed into the outgoing packet
            // must come back in the response's origin field unchanged.
            // Keeping the raw NTP-format integers avoids the round-trip
            // encode/decode loss that would bite a nanosecond-based check.
            let originateSeconds = Self.readUInt32(data: packet, offset: 40)
            let originateFraction = Self.readUInt32(data: packet, offset: 44)
            var resolved = false

            func resolve(_ result: Result<NTPObservation, Error>) {
                guard !resolved else { return }
                resolved = true
                connection.cancel()
                continuation.resume(with: result)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: packet, completion: .contentProcessed { error in
                        if let error {
                            resolve(.failure(NTPClientError.network(error)))
                            return
                        }
                        connection.receiveMessage { data, _, _, error in
                            if let error {
                                resolve(.failure(NTPClientError.network(error)))
                                return
                            }
                            guard let data, data.count >= 48 else {
                                resolve(.failure(NTPClientError.invalidResponse))
                                return
                            }
                            // Reject spoofed or stale replies: the origin
                            // timestamp (offset 24) must equal the transmit
                            // timestamp we sent. Matches Python sync.py and
                            // Kotlin NtpSyncClient.kt.
                            let echoSeconds = Self.readUInt32(data: data, offset: 24)
                            let echoFraction = Self.readUInt32(data: data, offset: 28)
                            guard echoSeconds == originateSeconds, echoFraction == originateFraction else {
                                resolve(.failure(NTPClientError.invalidResponse))
                                return
                            }
                            // KoD detection (RFC 8633 §5.4): stratum == 0
                            // means the server is sending a Kiss-o'-Death
                            // packet. The 4-byte kiss code at offset 12
                            // tells the client what to do. Matches Python
                            // sync.py and Kotlin NtpSyncClient.kt.
                            //
                            // The receiveMessage completion handler is
                            // synchronous, so we cannot `await` the
                            // actor-isolated applyKodBackoff here. Instead
                            // we fire-and-forget a Task that hops to the
                            // actor to record the backoff. This is safe
                            // because the backoff only needs to be visible
                            // to the *next* sync round (15/30/60 s later),
                            // never to the current in-flight probe.
                            let stratum = data[1]
                            if stratum == 0 {
                                let kissCode = String(data: data.subdata(in: 12..<16), encoding: .ascii) ?? "????"
                                Task { await self.applyKodBackoff(server: server, kissCode: kissCode) }
                                resolve(.failure(NTPClientError.invalidResponse))
                                return
                            }
                            let t4WallNs = Int64(Date().timeIntervalSince1970 * 1_000_000_000)
                            let t4MonoNs = ContinuousMonotonicClock.nowNs()
                            let t2UtcNs = Self.readTimestamp(data: data, offset: 32)
                            let t3UtcNs = Self.readTimestamp(data: data, offset: 40)
                            let offsetMs = Double(((t2UtcNs - t1WallNs) + (t3UtcNs - t4WallNs)) / 2) / 1_000_000
                            let delayMs = max(Double((t4WallNs - t1WallNs) - (t3UtcNs - t2UtcNs)) / 1_000_000, 0)
                            resolve(.success(NTPObservation(
                                server: server,
                                sampleWallNs: t4WallNs,
                                sampleMonoNs: max(t1MonoNs, t4MonoNs),
                                delayMs: delayMs,
                                offsetMs: offsetMs
                            )))
                        }
                    })
                case .failed(let error):
                    resolve(.failure(NTPClientError.network(error)))
                default:
                    break
                }
            }

            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                resolve(.failure(NTPClientError.timedOut))
            }

            connection.start(queue: queue)
        }
    }

    private static func makePacket(unixNs: Int64) -> Data {
        var packet = Data(repeating: 0, count: 48)
        packet[0] = 0x23
        writeTimestamp(data: &packet, offset: 40, unixNs: unixNs)
        return packet
    }

    private static func writeTimestamp(data: inout Data, offset: Int, unixNs: Int64) {
        let seconds = UInt64(unixNs / 1_000_000_000) + 2_208_988_800
        let nanos = UInt64(unixNs % 1_000_000_000)
        let fraction = (nanos << 32) / 1_000_000_000
        writeUInt32(data: &data, offset: offset, value: UInt32(seconds & 0xFFFF_FFFF))
        writeUInt32(data: &data, offset: offset + 4, value: UInt32(fraction & 0xFFFF_FFFF))
    }

    private static func readTimestamp(data: Data, offset: Int) -> Int64 {
        let seconds = UInt64(readUInt32(data: data, offset: offset))
        let fraction = UInt64(readUInt32(data: data, offset: offset + 4))
        let unixSeconds = Int64(seconds) - 2_208_988_800
        let nanos = Int64((fraction * 1_000_000_000) >> 32)
        return unixSeconds * 1_000_000_000 + nanos
    }

    private static func writeUInt32(data: inout Data, offset: Int, value: UInt32) {
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }

    private static func readUInt32(data: Data, offset: Int) -> UInt32 {
        let bytes = [data[offset], data[offset + 1], data[offset + 2], data[offset + 3]]
        return bytes.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    /// Apply KoD backoff for a server. RATE → 1 hour, DENY/RSTR → 24 hours.
    /// Cross-platform contract — matches Python sync.py and Kotlin NtpSyncClient.kt.
    private func applyKodBackoff(server: String, kissCode: String) async {
        let nowMono = Double(ContinuousMonotonicClock.nowNs()) / 1_000_000_000
        let backoff: Double
        switch kissCode {
        case "RATE": backoff = Self.kodBackoffRateS
        case "DENY", "RSTR": backoff = Self.kodBackoffDenyS
        default: backoff = Self.kodBackoffRateS  // conservative default
        }
        backoffUntil[server] = nowMono + backoff
    }

    /// Check if a server is currently in KoD backoff. Called before probing.
    private func isBackedOff(_ server: String) -> Bool {
        guard let expiry = backoffUntil[server] else { return false }
        let nowMono = Double(ContinuousMonotonicClock.nowNs()) / 1_000_000_000
        return nowMono < expiry
    }

    private func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }

    private func medianAbsoluteDeviation(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let center = median(values)
        return median(values.map { abs($0 - center) })
    }
}

private extension Double {
    func squared() -> Double { self * self }
}
