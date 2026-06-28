package com.allbtimer.overlay

import android.os.SystemClock
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import kotlin.math.abs
import kotlin.math.max

private const val NTP_PORT = 123
private const val NTP_PACKET_SIZE = 48
private const val NTP_EPOCH_OFFSET_SECONDS = 2_208_988_800L
private const val NS_PER_SECOND = 1_000_000_000L
private const val NS_PER_MS = 1_000_000L

private data class NtpSample(
    val server: String,
    val sampleWallNs: Long,
    val sampleMonoNs: Long,
    val delayMs: Double,
    val offsetMs: Double,
)

private data class LocalStamp(
    val wallNs: Long,
    val monoNs: Long,
)

object NtpSyncClient {
    // Keep this list aligned with Python (`sync.py`) and Swift (`NTPClient.swift`).
    // The Android build reads every provider family so users on Asia-Pacific
    // links still converge to true UTC within 10 ms; if we only used the
    // global anycast endpoints, a Tokyo or Sydney user would be dominated by
    // a 30-80 ms RTT to a US pop.
    private val providers = mapOf(
        "auto" to listOf(
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
            "time.nist.gov",
            "time1.google.com",
            "time2.google.com",
            "ntp.nict.jp",
            "ntp.aliyun.com",
        ),
        "cloudflare-ntp" to listOf("time.cloudflare.com"),
        "google-ntp" to listOf(
            "time.google.com",
            "time1.google.com",
            "time2.google.com",
            "time3.google.com",
            "time4.google.com",
        ),
        "apple-ntp" to listOf("time.apple.com", "time1.apple.com", "time2.apple.com"),
        "asia-ntp" to listOf("ntp.nict.jp", "ntp.aliyun.com", "time.cloudflare.com"),
        "nist-ntp" to listOf("time.nist.gov", "time-a-g.nist.gov", "time-b-g.nist.gov"),
        // Regional subsets used on cold start. Cross-platform contract --
        // keep synchronized with Python sync.REGIONAL_POOLS and Swift
        // NTPClient.swift. Mainland CN drops Google + NIST because the
        // CN-international gateway throttles UDP/123 to trans-Pacific hosts
        // (USENIX Security '24 GFWeb study found no NTP-level GFW blocking --
        // the failure mode is gateway UDP rate-limiting, not DNS/IP
        // blackholing). Japan / Taiwan / Hong Kong / Australia add their
        // national stratum-1 anchors so regional RTT stays under ~20 ms.
        "cn" to listOf(
            "ntp.aliyun.com",
            "ntp.tencent.com",
            "cn.pool.ntp.org",
            "time.apple.com",
            "time.cloudflare.com",
        ),
        "hk" to listOf(
            "stdtime.gov.hk",
            "time.cloudflare.com",
            "time.apple.com",
            "time.google.com",
            "ntp.nict.jp",
        ),
        "jp" to listOf(
            "ntp.nict.jp",
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
        ),
        "tw" to listOf(
            "time.stdtime.gov.tw",
            "tock.stdtime.gov.tw",
            "time.cloudflare.com",
            "time.google.com",
            "ntp.nict.jp",
        ),
        "au" to listOf(
            "0.au.pool.ntp.org",
            "1.au.pool.ntp.org",
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
        ),
        // Macau: SMG national anchor + nearby HK stratum-1, then global
        // anycast. mo.pool.ntp.org is empty so it is not used.
        "mo" to listOf(
            "time.smg.gov.mo",
            "stdtime.gov.hk",
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
        ),
        // Malaysia: SIRIM national stratum-1 + local pool, then global.
        "my" to listOf(
            "mst.sirim.my",
            "0.my.pool.ntp.org",
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
        ),
        // United States: NIST anycast + global operators + the US pool.
        "us" to listOf(
            "time.nist.gov",
            "time.cloudflare.com",
            "time.google.com",
            "time.apple.com",
            "0.us.pool.ntp.org",
        ),
    )

    // IANA zones that map to the United States `us` pool. The `America/*`
    // prefix is shared with Canada / Mexico / Latin America, so US zones
    // must be matched explicitly. Cross-platform contract -- mirrors the
    // Python `_US_IANA_ZONES` frozenset and Swift `usIanaZones`.
    private val usIanaZones: Set<String> = setOf(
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
    )

    /**
     * Pick a regional pool family from an Android timezone ID. Mirrors
     * Python `sync.select_pool_by_tz`. Returns "auto" as a safe default
     * so VPN users with unusual TZs still sync.
     */
    fun selectPoolByTz(tzId: String?): String {
        if (tzId.isNullOrBlank()) return "auto"
        val tz = tzId.trim()
        return when {
            tz == "Asia/Shanghai" || tz == "Asia/Urumqi" || tz == "Asia/Chongqing"
                || tz == "Asia/Harbin" || tz == "PRC" -> "cn"
            tz == "Asia/Hong_Kong" -> "hk"
            tz == "Asia/Macau" -> "mo"
            tz == "Asia/Tokyo" || tz == "Japan" -> "jp"
            tz == "Asia/Taipei" -> "tw"
            tz == "Asia/Kuala_Lumpur" || tz == "Asia/Kuching" -> "my"
            tz.startsWith("Australia/") || tz == "Antarctica/Macquarie" -> "au"
            tz in usIanaZones || tz.startsWith("US/") -> "us"
            else -> "auto"
        }
    }

    /** iburst cold-acquisition cap. Mirrors Python `IBURST_PACKETS_PER_HOST`. */
    const val IBURST_PACKETS_PER_HOST: Int = 4
    const val IBURST_INTRA_PROBE_SPACING_MS: Long = 2000L

    // Servers excluded from steady-state widened / UNSYNCED-retry paths to
    // respect per-provider rate limits. NICT Japan's public-pool policy is
    // <= 20 req/hr/client; cold-start iburst sends 4 packets once (under the
    // cap), but steady-state widened polls every ~15 s which would exceed
    // the limit. Cross-platform contract -- mirrored in Python sync.py and
    // Swift NTPClient.swift.
    val STEADY_STATE_SKIP_HOSTS: Set<String> = setOf("ntp.nict.jp")

    // Kiss-o'-Death (RFC 8633 $5.4) backoff durations. Cross-platform
    // contract -- mirrored in Python sync.py and Swift NTPClient.swift.
    const val KOD_BACKOFF_RATE_S: Double = 3600.0
    const val KOD_BACKOFF_DENY_S: Double = 86400.0

    // Per-server KoD backoff expiry (monotonic seconds). A server in
    // this map is skipped by ``probe()`` until the expiry passes.
    private val backoffUntil = mutableMapOf<String, Double>()

    // Resolved-address cache. ``InetAddress.getAllByName`` is a *blocking*
    // system-resolver call; issuing it on every single probe would
    // hammer the resolver and allocate a fresh ``InetAddress`` array each
    // time -- a high-uncertainty steady-state round (5 bursts x ~7 hosts =
    // ~35 lookups every 15 s). On a low-core device, especially
    // an emulator routing DNS through the host NAT, those blocking lookups
    // plus the allocation churn are a prime trigger for GC/scheduler
    // stalls that can freeze the overlay. NTP anycast/stratum-1 hostnames
    // are stable over minutes, so a short TTL removes the churn with no
    // effect on sample accuracy (offset/delay come from the packet
    // timestamps, not from which cached address answered).
    // ``ConcurrentHashMap`` because probes run concurrently across the
    // IO pool.
    private const val DNS_CACHE_TTL_MS: Long = 300_000L
    private data class DnsEntry(val addresses: List<InetAddress>, val expiresAtMonoMs: Long)
    private val dnsCache = java.util.concurrent.ConcurrentHashMap<String, DnsEntry>()

    private fun resolveAddresses(server: String): List<InetAddress> {
        val nowMonoMs = SystemClock.elapsedRealtime()
        dnsCache[server]?.let { cached ->
            if (nowMonoMs < cached.expiresAtMonoMs) return cached.addresses
        }
        val resolved = runCatching { InetAddress.getAllByName(server).toList() }.getOrElse { e ->
            android.util.Log.d("NtpSyncClient", "DNS lookup failed for $server: ${e.message}")
            // A transient resolver hiccup should not drop a host we resolved
            // minutes ago -- fall back to the (now-stale) cached addresses.
            dnsCache[server]?.addresses ?: emptyList()
        }
        if (resolved.isNotEmpty()) {
            dnsCache[server] = DnsEntry(resolved, nowMonoMs + DNS_CACHE_TTL_MS)
        }
        return resolved
    }

    // Tight falseticker cutoff: a server must agree with the consensus
    // within 8 ms to be trusted. Matches sync.py.
    private const val FALSETICKER_FLOOR_MS: Double = 8.0
    private const val HARD_MAX_DELAY_MS: Double = 200.0

    suspend fun sync(
        clock: DisciplinedClock,
        providerFamily: String,
        rounds: Int = 1,
        burstSize: Int = 4,
        timeoutMs: Int = 1200,
        intraProbeSpacingMs: Long = 250L,
        skipHosts: Set<String> = emptySet(),
    ): ClockStatus = withContext(Dispatchers.IO) {
        val allEndpoints = providers[providerFamily] ?: providers.getValue("cloudflare-ntp")
        val endpoints = if (skipHosts.isEmpty()) allEndpoints else allEndpoints.filter { it !in skipHosts }
        val samples = mutableListOf<NtpSample>()
        // Probe every endpoint in parallel inside a burst so a first sync
        // against eight servers completes in ~timeoutMs rather than
        // 8 * timeoutMs. `async { probe() }` uses the IO dispatcher pool.
        repeat(rounds) { roundIndex ->
            repeat(burstSize) { probeIndex ->
                val jobs = endpoints.map { endpoint -> async { probe(endpoint, timeoutMs) } }
                jobs.awaitAll().filterNotNull().forEach(samples::add)
                if (roundIndex != rounds - 1 || probeIndex != burstSize - 1) {
                    delay(intraProbeSpacingMs)
                }
            }
        }
        if (samples.isEmpty()) {
            return@withContext clock.status()
        }

        val grouped = samples.filter { it.delayMs <= HARD_MAX_DELAY_MS }.groupBy { it.server }
        val serverOffsets = mutableListOf<Pair<NtpSample, Double>>()
        val serverBounds = mutableMapOf<String, Double>()
        for ((server, values) in grouped) {
            val best = values.sortedBy { it.delayMs }.take(3)
            if (best.isEmpty()) continue
            val weights = best.map { 1.0 / max(it.delayMs, 1.0).let { d -> d * d } }
            val weightedOffset = best.mapIndexed { index, sample -> weights[index] * sample.offsetMs }.sum() / weights.sum()
            val bound = max(best.first().delayMs / 2.0, medianAbsoluteDeviation(best.map { it.offsetMs }))
            serverOffsets.add(best.first() to weightedOffset)
            serverBounds[server] = max(bound, 1.0)
        }
        if (serverOffsets.isEmpty()) {
            return@withContext clock.status()
        }

        val medianOffset = median(serverOffsets.map { it.second })
        val deviation = medianAbsoluteDeviation(serverOffsets.map { it.second })
        // Tighter threshold -- a server must agree with the consensus
        // within a centisecond to be trusted.
        val threshold = max(3.0 * deviation, FALSETICKER_FLOOR_MS)
        val kept = serverOffsets.filter { abs(it.second - medianOffset) <= threshold }.ifEmpty { serverOffsets }
        val weightedOffsets = kept.map { entry ->
            val bound = serverBounds[entry.first.server] ?: 1.0
            val weight = 1.0 / max(bound, 1.0).let { d -> d * d }
            weight to entry
        }
        val offsetRoundMs = weightedOffsets.sumOf { it.first * it.second.second } / weightedOffsets.sumOf { it.first }
        val latest = kept.maxBy { it.first.sampleMonoNs }
        val networkBoundMs = max(
            median(kept.map { serverBounds[it.first.server] ?: 1.0 }),
            kept.maxOf { abs(it.second - offsetRoundMs) },
        )
        val targetUtcNs = latest.first.sampleWallNs + (offsetRoundMs * 1_000_000.0).toLong()
        clock.applyObservation(targetUtcNs, latest.first.sampleMonoNs, networkBoundMs)
        clock.status().copy(acceptedServerCount = kept.size)
    }

    private fun probe(server: String, timeoutMs: Int): NtpSample? {
        // Check KoD backoff first -- a server that sent RATE/DENY must
        // not be re-probed until its backoff window expires (RFC 8633 $5.4).
        val nowMono = SystemClock.elapsedRealtime() / 1000.0
        val backoff = backoffUntil[server]
        if (backoff != null && nowMono < backoff) {
            android.util.Log.d("NtpSyncClient", "probe $server skipped: backed off until $backoff")
            return null
        }
        val addresses = resolveAddresses(server)
        for (address in addresses) {
            // Each address attempt regenerates the packet and the
            // outgoing transmit timestamp. Capturing ``t1`` once before
            // the loop would inflate the IPv4 fallback's delay by the
            // IPv6 attempt's timeout -- typically pushing the sample
            // past the 200 ms ``HARD_MAX_DELAY_MS`` cap and silently
            // marking dual-stack hosts dead. Mirrors the equivalent
            // logic in Python ``sync.NtpClient.probe``.
            val packet = ByteArray(NTP_PACKET_SIZE)
            packet[0] = 0x23
            val t1 = sampleLocalStamp()
            writeTimestamp(packet, 40, t1.wallNs)
            DatagramSocket().use { socket ->
                val sample = runCatching {
                    socket.soTimeout = timeoutMs
                    socket.send(DatagramPacket(packet, packet.size, address, NTP_PORT))
                    val response = ByteArray(NTP_PACKET_SIZE)
                    val reply = DatagramPacket(response, response.size)
                    socket.receive(reply)
                    val t4 = sampleLocalStamp()
                    val originateNs = readTimestamp(response, 24)
                    if (abs(originateNs - t1.wallNs) > 2_000_000L) {
                        throw IllegalStateException("originate timestamp mismatch")
                    }
                    // KoD detection (RFC 8633 $5.4): stratum == 0 means
                    // the server is sending a Kiss-o'-Death packet. The
                    // 4-byte kiss code at offset 12 tells the client what
                    // to do. Matches Python sync.py and Swift NTPClient.swift.
                    val stratum = response[1].toInt() and 0xFF
                    if (stratum == 0) {
                        val kissCode = String(response, 12, 4, Charsets.US_ASCII)
                        applyKodBackoff(server, kissCode)
                        throw IllegalStateException("KoD: $kissCode")
                    }
                    val t2UtcNs = readTimestamp(response, 32)
                    val t3UtcNs = readTimestamp(response, 40)
                    val offsetNs = ((t2UtcNs - t1.wallNs) + (t3UtcNs - t4.wallNs)) / 2L
                    val delayNs = max((t4.wallNs - t1.wallNs) - (t3UtcNs - t2UtcNs), 0L)
                    NtpSample(
                        server = server,
                        sampleWallNs = t4.wallNs,
                        sampleMonoNs = max(t1.monoNs, t4.monoNs),
                        delayMs = delayNs / 1_000_000.0,
                        offsetMs = offsetNs / 1_000_000.0,
                    )
                }.getOrElse { e ->
                    // Capture the failure reason at DEBUG so a
                    // systematic problem (originate-timestamp mismatch
                    // suggesting a middlebox rewriting NTP, every
                    // probe timing out, etc.) is greppable in
                    // ``adb logcat``. Using ``getOrNull()`` without
                    // logging would discard every exception with no
                    // record of which server failed or why.
                    android.util.Log.d(
                        "NtpSyncClient",
                        "probe $server (${address.hostAddress}) failed: ${e.javaClass.simpleName}: ${e.message}",
                    )
                    null
                }
                if (sample != null) return sample
            }
        }
        return null
    }

    private fun applyKodBackoff(server: String, kissCode: String) {
        val nowMono = SystemClock.elapsedRealtime() / 1000.0
        val backoff = when (kissCode) {
            "RATE" -> KOD_BACKOFF_RATE_S
            "DENY", "RSTR" -> KOD_BACKOFF_DENY_S
            else -> KOD_BACKOFF_RATE_S  // conservative default
        }
        backoffUntil[server] = nowMono + backoff
        android.util.Log.w("NtpSyncClient", "server $server backed off for ${backoff}s (KoD: $kissCode)")
    }

    private fun sampleLocalStamp(): LocalStamp {
        val wallBeforeNs = System.currentTimeMillis() * NS_PER_MS
        val monoNs = SystemClock.elapsedRealtimeNanos()
        val wallAfterNs = System.currentTimeMillis() * NS_PER_MS
        return LocalStamp(
            wallNs = (wallBeforeNs + wallAfterNs) / 2L,
            monoNs = monoNs,
        )
    }

    private fun writeTimestamp(buffer: ByteArray, offset: Int, unixNs: Long) {
        val seconds = unixNs / NS_PER_SECOND + NTP_EPOCH_OFFSET_SECONDS
        val fraction = ((unixNs % NS_PER_SECOND) * 0x1_0000_0000L) / NS_PER_SECOND
        writeInt(buffer, offset, seconds)
        writeInt(buffer, offset + 4, fraction)
    }

    private fun readTimestamp(buffer: ByteArray, offset: Int): Long {
        val seconds = readInt(buffer, offset)
        val fraction = readInt(buffer, offset + 4)
        val unixSeconds = seconds - NTP_EPOCH_OFFSET_SECONDS
        val nanos = (fraction * NS_PER_SECOND) ushr 32
        return unixSeconds * NS_PER_SECOND + nanos
    }

    private fun writeInt(buffer: ByteArray, offset: Int, value: Long) {
        buffer[offset] = ((value ushr 24) and 0xFF).toByte()
        buffer[offset + 1] = ((value ushr 16) and 0xFF).toByte()
        buffer[offset + 2] = ((value ushr 8) and 0xFF).toByte()
        buffer[offset + 3] = (value and 0xFF).toByte()
    }

    private fun readInt(buffer: ByteArray, offset: Int): Long {
        return ((buffer[offset].toLong() and 0xFF) shl 24) or
            ((buffer[offset + 1].toLong() and 0xFF) shl 16) or
            ((buffer[offset + 2].toLong() and 0xFF) shl 8) or
            (buffer[offset + 3].toLong() and 0xFF)
    }

    private fun median(values: List<Double>): Double {
        if (values.isEmpty()) return 0.0
        val sorted = values.sorted()
        val mid = sorted.size / 2
        return if (sorted.size % 2 == 0) {
            (sorted[mid - 1] + sorted[mid]) / 2.0
        } else {
            sorted[mid]
        }
    }

    private fun medianAbsoluteDeviation(values: List<Double>): Double {
        if (values.isEmpty()) return 0.0
        val center = median(values)
        return median(values.map { abs(it - center) })
    }
}
