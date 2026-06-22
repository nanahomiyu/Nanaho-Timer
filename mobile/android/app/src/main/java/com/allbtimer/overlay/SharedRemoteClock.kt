package com.allbtimer.overlay

import android.os.Build
import android.os.SystemClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

object SharedRemoteClock {
    private const val PRIMARY_PROVIDER = "cloudflare-ntp"
    private const val FALLBACK_PROVIDER = "auto"
    // Cross-platform contract — see Python `core/sync.py::MIN_CONSENSUS_SERVERS`.
    // Cold-start path widens to `auto` when fewer servers agreed within the
    // falseticker threshold; below this floor the median has nothing to
    // disagree with and a single low-RTT operator could lock GREEN alone.
    private const val MIN_CONSENSUS_SERVERS = 3
    // Persist the offset cache at most this often. Avoids wearing flash
    // on Android while still covering any graceful app close.
    private const val OFFSET_CACHE_PERSIST_INTERVAL_MS: Long = 30_000L
    // Real devices render the disciplined clock directly, with no bias
    // applied here. That matches Windows (`webui/sync_service.py`) and Apple
    // (`SharedRemoteClock.swift`) — all three render the snapped
    // centisecond tick produced by the DisciplinedClock, nothing else.
    // A standalone `+16 ms` real-device lead would make Android visibly
    // ahead of the other platforms by one to two centisecond ticks.
    //
    // Emulators still get a presentation compensation because their
    // composition pipeline is visibly late (the disciplined clock is
    // correct, but what the user sees lags by ~100 ms). That bias is
    // documented in docs/sync-architecture.md §8.
    private const val EMULATOR_DISPLAY_COMPENSATION_MS = 120L

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val startLock = Any()
    private var started = false
    private val displayLeadMs = if (isProbablyEmulator()) EMULATOR_DISPLAY_COMPENSATION_MS else 0L

    private val clock = DisciplinedClock(
        frameRateHz = 120.0,
        schedulerBoundMs = 0.6,
    )

    private val _status = MutableStateFlow(clock.status())
    val status: StateFlow<ClockStatus> = _status.asStateFlow()

    private val _nowUtcMs = MutableStateFlow(System.currentTimeMillis())
    val nowUtcMs: StateFlow<Long> = _nowUtcMs.asStateFlow()

    @Volatile private var coldStartPool: String = FALLBACK_PROVIDER
    /**
     * Non-null when the user forced a sync region from the setup screen.
     * Mirrors the Windows ``AppSettings.sync_region`` escape hatch and
     * the Apple ``SharedRemoteClock.forcedPool``: the override governs
     * the NTP pool ONLY — timer math always uses the real OS timezone.
     * When set it replaces the cold-start pool, the steady-state
     * primary, AND the widen target (a forced regional pool keeps
     * mainland users off GFW-blackholed hosts even in steady state).
     */
    @Volatile private var forcedPool: String? = null
    @Volatile private var persistCache: ((OffsetCache) -> Unit)? = null
    @Volatile private var lastPersistMs: Long = 0L
    /**
     * Serializes user-initiated re-sync rounds: while one is in flight
     * further requests are ignored. Mirrors the Apple ``isResyncing``
     * guard — unbounded concurrent rounds interleave observations
     * out of monotonic order (see the stale-sample guard in
     * [DisciplinedClock.applyObservation]) and burn through NICT's
     * ≤ 20 requests/hour/client public-pool policy.
     */
    private val resyncInFlight = java.util.concurrent.atomic.AtomicBoolean(false)

    /**
     * One-shot configuration for warm start + regional pool. Must be
     * called before [ensureStarted] to take effect. Subsequent calls
     * are no-ops so re-entry from secondary activities is safe.
     */
    fun configureWarmStart(
        seedCache: OffsetCache?,
        tzId: String?,
        syncRegion: String = SyncRegion.DETECT,
        persist: ((OffsetCache) -> Unit)?,
    ) {
        synchronized(startLock) {
            if (started) return
            coldStartPool = NtpSyncClient.selectPoolByTz(tzId)
            forcedPool = SyncRegion.forcedPoolFamily(syncRegion)
            persistCache = persist
            if (seedCache != null && clock.seedFromCache(seedCache)) {
                _status.value = clock.status()
            }
        }
    }

    /**
     * Apply a user-selected sync-region override mid-session and fire an
     * immediate re-sync against the newly-forced pool. ``detect`` clears
     * the override and returns to timezone-based selection.
     */
    fun setSyncRegion(syncRegion: String) {
        forcedPool = SyncRegion.forcedPoolFamily(syncRegion)
        requestImmediateResync()
    }

    fun ensureStarted() {
        synchronized(startLock) {
            if (started) return
            started = true
        }
        scope.launch { tickLoop() }
        scope.launch(Dispatchers.IO) { syncLoop() }
    }

    fun currentNowUtcMs(): Long = _nowUtcMs.value
    fun currentDisplayUtcMs(): Long = snapToCentisecond((clock.authoritativeUtcNs() / 1_000_000L) + displayLeadMs)

    fun currentStatus(): ClockStatus = _status.value

    private suspend fun tickLoop() {
        var lastPublished = Long.MIN_VALUE
        while (true) {
            val rawNowUtcMs = clock.authoritativeUtcNs() / 1_000_000L
            val snappedNowUtcMs = currentDisplayUtcMs()
            if (snappedNowUtcMs != lastPublished) {
                _nowUtcMs.value = snappedNowUtcMs
                lastPublished = snappedNowUtcMs
            }
            delay(delayToNextCentisecond(rawNowUtcMs))
        }
    }

    private suspend fun syncLoop() {
        var first = true
        while (true) {
            val uncertaintyMs = _status.value.uncertaintyMs
            val status = if (first) {
                // iburst on cold start: 4 packets per host spaced 2 s
                // apart against the regional subset. Falls back to the
                // universal `auto` pool whenever the regional subset
                // fails to produce a Byzantine consensus — that is,
                // fewer than MIN_CONSENSUS_SERVERS agreed within the
                // falseticker threshold, OR the round landed in
                // UNSYNCED / RED. With < 3 agreeing servers the median
                // has no peers to disagree with, so the state machine
                // could lock GREEN onto a single low-RTT operator (e.g.
                // a stale or VPN-affected source). Self-corrects VPN
                // users whose TZ hint lies.
                // A user-forced region replaces the tz-detected pool AND
                // suppresses the widen-to-auto fallback: the override
                // exists precisely for users whose auto-detection is
                // wrong (e.g. mainland users who must stay off
                // GFW-blackholed Google/NIST hosts in the auto union).
                val startPool = forcedPool ?: coldStartPool
                val regional = runCatching {
                    NtpSyncClient.sync(
                        clock = clock,
                        providerFamily = startPool,
                        rounds = 1,
                        burstSize = NtpSyncClient.IBURST_PACKETS_PER_HOST,
                        timeoutMs = 1200,
                        intraProbeSpacingMs = NtpSyncClient.IBURST_INTRA_PROBE_SPACING_MS,
                    )
                }.getOrElse { clock.status() }
                val weakConsensus = regional.acceptedServerCount < MIN_CONSENSUS_SERVERS
                val needsWiden = regional.state in setOf("UNSYNCED", "RED") || weakConsensus
                if (needsWiden && forcedPool == null && startPool != FALLBACK_PROVIDER) {
                    runCatching {
                        NtpSyncClient.sync(
                            clock = clock,
                            providerFamily = FALLBACK_PROVIDER,
                            rounds = 1,
                            burstSize = NtpSyncClient.IBURST_PACKETS_PER_HOST,
                            timeoutMs = 1200,
                            intraProbeSpacingMs = NtpSyncClient.IBURST_INTRA_PROBE_SPACING_MS,
                        )
                    }.getOrElse { clock.status() }
                } else {
                    regional
                }
            } else {
                runCatching {
                    NtpSyncClient.sync(
                        clock = clock,
                        // Steady state honours the forced region too —
                        // Windows semantics: "a forced regional pool
                        // keeps mainland users off GFW hosts even in
                        // steady state".
                        providerFamily = forcedPool
                            ?: if (uncertaintyMs > 18.0) FALLBACK_PROVIDER else PRIMARY_PROVIDER,
                        rounds = 1,
                        burstSize = if (uncertaintyMs > 18.0) 5 else if (uncertaintyMs > 8.0) 4 else 3,
                        timeoutMs = 800,
                        intraProbeSpacingMs = 90L,
                        // Exclude NICT from the widened path to respect
                        // its ≤ 20 req/hr/client public-pool policy.
                        // Cross-platform contract — matches Python
                        // sync_service.py and Apple SharedRemoteClock.swift.
                        skipHosts = if (uncertaintyMs > 18.0) NtpSyncClient.STEADY_STATE_SKIP_HOSTS else emptySet(),
                    )
                }.getOrElse { clock.status() }.let { primary ->
                    if (primary.state != "UNSYNCED") primary
                    else runCatching {
                        NtpSyncClient.sync(
                            clock = clock,
                            providerFamily = forcedPool ?: FALLBACK_PROVIDER,
                            rounds = 1,
                            burstSize = 5,
                            timeoutMs = 800,
                            intraProbeSpacingMs = 90L,
                            skipHosts = NtpSyncClient.STEADY_STATE_SKIP_HOSTS,
                        )
                    }.getOrElse { clock.status() }
                }
            }
            _status.value = status
            maybePersistOffsetCache(status)
            first = false
            // Cross-platform sleep ladder — identical values on Python
            // sync_service.py and Apple SharedRemoteClock.swift. At 50 ppm
            // drift floor, 60 s adds only 3 ms of drift — well under the
            // 12 ms GREEN ceiling. The 15/30/60 s ladder lets the cellular
            // radio enter idle between polls (TailEnder: 60% of radio
            // energy is tail at <30 s intervals).
            val sleepMs = when {
                status.state == "UNSYNCED" || status.uncertaintyMs > 20.0 -> 15_000L
                status.uncertaintyMs > 10.0 -> 30_000L
                else -> 60_000L
            }
            delay(sleepMs)
        }
    }

    private fun maybePersistOffsetCache(status: ClockStatus) {
        if (status.state == "UNSYNCED" || status.state == "HOLDOVER") return
        val now = SystemClock.elapsedRealtime()
        if (now - lastPersistMs < OFFSET_CACHE_PERSIST_INTERVAL_MS) return
        val persist = persistCache ?: return
        val snapshot = clock.snapshotCache() ?: return
        runCatching { persist(snapshot) }.onSuccess { lastPersistMs = now }
    }

    /**
     * Triggered by the setup screen's "Re-sync now" button (and by a
     * sync-region change). Serialized via [resyncInFlight]; the burst
     * is one modest round — a disciplined clock with drift history only
     * needs one fresh sample, and the ``auto`` pool includes NICT
     * (≤ 20 requests/hour/client policy). Cross-platform contract:
     * rounds=2, burst=5 matches Python sync_service.py and Apple
     * SharedRemoteClock.swift. Manual re-sync does NOT skip NICT
     * because it is user-initiated (rare) and needs the full pool
     * for best accuracy.
     */
    fun requestImmediateResync() {
        if (!resyncInFlight.compareAndSet(false, true)) return
        scope.launch(Dispatchers.IO) {
            try {
                runCatching {
                    NtpSyncClient.sync(
                        clock = clock,
                        providerFamily = forcedPool ?: FALLBACK_PROVIDER,
                        rounds = 2,
                        burstSize = 5,
                        timeoutMs = 800,
                        intraProbeSpacingMs = 80L,
                    )
                }.onSuccess { _status.value = it }
            } finally {
                resyncInFlight.set(false)
            }
        }
    }

    private fun snapToCentisecond(nowUtcMs: Long): Long {
        return ((nowUtcMs + 5L) / 10L) * 10L
    }

    private fun delayToNextCentisecond(rawNowUtcMs: Long): Long {
        val remainder = ((rawNowUtcMs % 10L) + 10L) % 10L
        return if (remainder == 0L) 10L else 10L - remainder
    }

    private fun isProbablyEmulator(): Boolean {
        return Build.FINGERPRINT.contains("generic", ignoreCase = true) ||
            Build.MODEL.contains("Emulator", ignoreCase = true) ||
            Build.MANUFACTURER.contains("Genymotion", ignoreCase = true) ||
            Build.PRODUCT.contains("sdk", ignoreCase = true) ||
            Build.HARDWARE.contains("ranchu", ignoreCase = true)
    }
}
