package com.allbtimer.overlay

import android.os.Process
import android.os.SystemClock
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.withTimeoutOrNull
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.ScheduledThreadPoolExecutor

/**
 * Display instant of a raw disciplined-clock reading (ns) plus the
 * manual-calibration lead: floor to ms, add the lead, centisecond snap. The
 * rule is the shared core's `display_utc_ms` (floored, so a negative reading
 * snaps like every other host); this file-level wrapper lets the tick loop and
 * `currentDisplayUtcMs` share one definition off a SINGLE `authoritativeUtcNs`
 * read, and is JVM-testable without the Android-backed [SharedRemoteClock]
 * object (whose initializers touch `SystemClock`).
 */
internal fun displayUtcMs(rawUtcNs: Long, displayLeadMs: Long): Long =
    NanahoCore.displayUtcMs(rawUtcNs, displayLeadMs)

/**
 * One atomic snapshot of the shared remote clock at one tick: the grid-snapped
 * display UTC a surface renders, the raw disciplined-clock reading that frame
 * was built from and the monotonic instant that reading was taken. [revision]
 * bumps every time the disciplined [ClockModel] is replaced (seed, round,
 * resume): practice reads both [displayUtcMs] and [rawUtcNs] from ONE Frame so
 * a queued stale emission cannot mix a pre-step display reading with a
 * post-step raw reading when it maps the frame onto the round's own line.
 */
data class ClockFrame(
    val displayUtcMs: Long,
    val rawUtcNs: Long,
    val readAtMonoNs: Long,
    val revision: Long,
)

object SharedRemoteClock {
    // Devices render the disciplined clock directly, with no bias applied
    // here: every host renders the snapped centisecond tick of the core's
    // disciplined clock, nothing else. `displayLeadMs` below is whatever the
    // user dialled in via the manual calibration on the setup screen
    // (default 0 on every device). Documented in
    // docs/sync-architecture.md section 8.

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    // The render tick runs on its OWN dedicated thread, NOT the shared
    // kotlinx Dispatchers.Default/IO pool. This is the Android-specific fix
    // for the "overlay freezes for 100-500 ms during NTP bursts": Windows
    // and iOS drive their render clock on a thread physically separate from
    // their sync workers, but on Android the tick loop shared the coroutine
    // pool with the sync loop's blocking probes — so a high-uncertainty burst
    // could queue the tick continuation behind blocking socket work and stall
    // the published clock for a visible beat. A private single thread can
    // never be queued behind sync (the sync driver and its probes run on
    // their own threads, `SyncDriver`). Daemon so it never blocks JVM
    // shutdown. A scheduled executor: the loop's per-frame wait
    // (`withTimeoutOrNull`) is then timed on this thread itself; on a plain
    // executor kotlinx times it on its shared DefaultExecutor thread, which
    // wakes and hands the frame over, two thread wakes per frame instead of one.
    // The pool class itself (not the newSingleThreadScheduledExecutor wrapper)
    // so kotlinx also drops a wait cancelled by a realign from its queue.
    private val tickDispatcher = ScheduledThreadPoolExecutor(1) { runnable ->
        Thread(runnable, "nanaho-clock-tick").apply { isDaemon = true }
    }.asCoroutineDispatcher()
    private val startLock = Any()
    private var started = false
    private var inUse = false
    // Live manual-calibration lead in ms (clamped/snapped by
    // `SessionTimeline.sanitizeCalibrationMs`). Seeded from the persisted
    // pref by `MainActivity` / `OverlayService` on create and updated in
    // real time from the setup slider via `setCalibrationMs`. `@Volatile`
    // is load-bearing for cross-thread visibility: `tickLoop()` reads it on
    // the dedicated clock-tick thread while writers (`setCalibrationMs`,
    // called from `MainActivity`/`OverlayService`) run on the main thread.
    // Drop the annotation and slider edits can fail to reach the tick loop.
    @Volatile private var displayLeadMs = 0L

    // Overlay render-rate cap (frames/sec), default 10. The tick loop wakes
    // on the frame grid (`FrameGrid`, docs/core-contracts.md section 9):
    // `fps` frames per synced second starting 5 ms past the second (120 =
    // the 100 Hz centisecond grid). The loop sleeps between
    // frames. `@Volatile` for the same cross-thread reason as
    // `displayLeadMs`: `tickLoop()` reads it on the dedicated clock-tick
    // thread while `setOverlayFps` writes from the main thread.
    @Volatile private var overlayFps = SessionTimeline.OVERLAY_FPS_DEFAULT

    // Wakes the tick loop before its pending deadline: a sync round moved
    // the clock, or the calibration / fps changed, so the frame grid it
    // slept towards is stale. Conflated: one pending wake is enough.
    private val realignSignal = Channel<Unit>(Channel.CONFLATED)

    // Bumped by every realign (a round re-disciplined the clock, the lead or
    // the rate changed): hosts that schedule their own wakes against the
    // display clock (the rhythm cue layer) re-time them.
    private val _anchors = MutableStateFlow(0)
    val anchors: StateFlow<Int> = _anchors.asStateFlow()

    // The shared core's sync engine (docs/core-contracts.md section 10) and
    // its I/O driver. Every engine call holds `engineLock`; the render path
    // never does: it reads `model`, an immutable copy of the disciplined
    // clock republished after the warm-start seed and after every round.
    private val engineLock = Any()
    private fun monoNs(): Long = SystemClock.elapsedRealtimeNanos()
    private fun wallNs(): Long = System.currentTimeMillis() * 1_000_000L
    @Volatile private var tzId: String? = TimeZone.getDefault().id
    private val engine = SyncEngine(monoNs(), wallNs(), NanahoCore.selectPoolByTz(tzId), -1)
    @Volatile private var model: ClockModel = engine.clockModel()
    // Bumped every time [model] is replaced (seed + each round). Practice
    // carries this on its queued frames and discards one whose revision no
    // longer matches: a stale frame picked before a +40 s step and delivered
    // after the step would otherwise feed `renderTimer` a pre-step display
    // reading, which it mapped onto the round line using the POST-step raw
    // reading via `authoritativeUtcNsAt` and showed the timer 40 s off. The
    // Frame already pairs display+raw atomically, so this revision check is
    // belt-and-braces: a frame whose model is gone is also simply out of date.
    @Volatile private var clockRevision: Long = 0L
    fun currentClockRevision(): Long = clockRevision
    private val resyncAnswer = ResyncAnswer(engine)
    private val sleepWatch = SleepWatch(::monoNs) { SystemClock.uptimeMillis() * 1_000_000L }
    private val driver = SyncDriver(engine, engineLock, ::monoNs, ::wallNs, ::onRound, beforeStep = ::checkResume)

    private val _status = MutableStateFlow(engine.status(monoNs()))
    val status: StateFlow<ClockStatus> = _status.asStateFlow()

    /** How long the outcome of a Re-sync is told at most. */
    private const val OUTCOME_MS = 30_000L

    /** The user's Re-sync and, for a while, its outcome. */
    val resync: StateFlow<Resync> get() = resyncAnswer.state

    private val _nowUtcMs = MutableStateFlow(System.currentTimeMillis())
    val nowUtcMs: StateFlow<Long> = _nowUtcMs.asStateFlow()

    // Same cadence as [nowUtcMs] but carrying the atomic snapshot: practice
    // builds its display on the round's line from `rawUtcNs` + `readAtMonoNs`
    // of the SAME frame as `displayUtcMs`, never re-reading [model] between
    // them, so a step between publish and collection cannot split the pair.
    private val _nowFrame = MutableStateFlow(
        ClockFrame(System.currentTimeMillis(), 0L, 0L, 0L),
    )
    val nowFrame: StateFlow<ClockFrame> = _nowFrame.asStateFlow()

    /** How many collect [nowUtcMs] or [nowFrame]. */
    internal val frameCollectorsForTest: Int
        get() = _nowUtcMs.subscriptionCount.value + _nowFrame.subscriptionCount.value

    private fun hasFastCollector(): Boolean =
        _nowUtcMs.subscriptionCount.value > 0 || _nowFrame.subscriptionCount.value > 0

    // The same frames on the 1 Hz grid, for a visible but unfocused setup
    // screen ([setupClockSource]). Same loop, same read per wake.
    private val _setupNowUtcMs = MutableStateFlow(System.currentTimeMillis())
    val setupNowUtcMs: StateFlow<Long> = _setupNowUtcMs.asStateFlow()

    @Volatile private var persistCache: ((OffsetCache) -> Unit)? = null

    /** Disciplined UTC ns now: one primitive JNI call on the published model, no lock. */
    fun authoritativeUtcNs(): Long = model.utcNs(monoNs())

    /**
     * Disciplined UTC ns at a past or present instant [monoNs] of the clock's
     * own monotonic base (`SystemClock.elapsedRealtimeNanos`): battle practice
     * stamps a tap with its input event's instant, not the handler's.
     */
    fun authoritativeUtcNsAt(monoNs: Long): Long = model.utcNs(monoNs)

    /** The clock's monotonic base now (`SystemClock.elapsedRealtimeNanos`). */
    fun monoNowNs(): Long = monoNs()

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
            persistCache = persist
            this.tzId = tzId
            synchronized(engineLock) {
                // Before the first poll the cold round runs regardless, so
                // the manual request set_region queues is dropped by it.
                driver.setRegion(NanahoCore.selectPoolByTz(tzId), NanahoCore.forcedFamily(syncRegion))
                if (seedCache != null && engine.seed(seedCache, monoNs(), wallNs())) {
                    model = engine.clockModel()
                    clockRevision += 1L
                    _status.value = engine.status(monoNs())
                }
            }
        }
    }

    /**
     * Apply a user-selected sync-region override mid-session. The core
     * starts a manual round against the new pool (``detect`` returns to
     * timezone-based selection).
     */
    fun setSyncRegion(syncRegion: String) {
        synchronized(engineLock) { driver.setRegion(NanahoCore.selectPoolByTz(tzId), NanahoCore.forcedFamily(syncRegion)) }
        driver.wake()
    }

    internal fun clearAddressCache() = driver.clearAddressCache()

    /** The OS time zone changed (travel): refreshes the cold-start pool. */
    fun setTimeZone(tzId: String?) {
        if (this.tzId != tzId) clearAddressCache()
        this.tzId = tzId
        synchronized(engineLock) { engine.setDetected(NanahoCore.selectPoolByTz(tzId)) }
        driver.wake()
    }

    /**
     * The device woke (screen on). The driver's wait does not count deep
     * sleep, so it re-polls now (an overdue round starts at once, and the
     * driver runs the suspend check first: a deep sleep of 1 s or more marks
     * the clock HOLDOVER and starts a round, section 10.1); a clock that has
     * gone HOLDOVER by age (no good round for 60 s) also gets a manual round,
     * without spending one on every glance at a freshly synced phone.
     */
    fun onDeviceAwake() {
        clearAddressCache()
        val stale = synchronized(engineLock) {
            engine.status(monoNs()).takeIf { it.state == SyncState.HOLDOVER }?.also {
                resyncAnswer.end()
                engine.requestResync()
            }
        }
        // Rounds publish the status; none ran while the driver was stopped.
        if (stale != null) _status.value = stale
        driver.wake()
    }

    /**
     * Driver thread, before every poll and before replies reach the engine:
     * a deep sleep since the last check (elapsedRealtime against uptime) goes
     * to the engine with the wake instant, which reads HOLDOVER with a widened
     * bound, refuses replies to requests sent before it and queues a round.
     */
    private fun checkResume() {
        val resume = sleepWatch.check() ?: return
        val status = synchronized(engineLock) {
            if (!driver.onResume(resume.sleptNs, resume.atMono)) return
            resyncAnswer.end()
            engine.status(monoNs())
        }
        Log.i("NanahoSync", "resume after %.1f s of deep sleep; re-syncing".format(Locale.ROOT, resume.sleptNs / 1e9))
        _status.value = status
        realign()
    }

    fun ensureStarted() {
        synchronized(startLock) {
            if (started) return
            started = true
            if (inUse) driver.start()
        }
        scope.launch(tickDispatcher) { tickLoop() }
    }

    /**
     * The sync driver runs only while the clock is in use (a started Activity
     * of this app or the floating timer, [ClockSeed]), as on iOS, where the
     * system suspends the app once nothing of it is on screen. The engine and
     * the published model stay, so the next use resumes from them; a clock
     * that went HOLDOVER meanwhile re-syncs at once ([onDeviceAwake]).
     * Before [ensureStarted] it only records the state.
     */
    fun setInUse(value: Boolean) {
        synchronized(startLock) {
            inUse = value
            if (!started) return
            if (value) {
                // Invalidate before unblocking the driver's first DNS lookup.
                onDeviceAwake()
                driver.start()
            } else driver.stop()
        }
    }

    /**
     * The instant the live surfaces show right now: the published value
     * while the tick loop runs; computed from the clock (same grid rule)
     * while it is parked because nothing collects [nowUtcMs] or [nowFrame].
     */
    fun currentNowUtcMs(): Long =
        if (hasFastCollector()) {
            _nowUtcMs.value
        } else {
            synchronized(oneShotGrid) {
                oneShotGrid.tick(authoritativeUtcNs(), displayLeadMs, overlayFps)
            }
        }
    private val oneShotGrid = FrameGrid()
    fun currentDisplayUtcMs(): Long = displayUtcMs(authoritativeUtcNs(), displayLeadMs)

    /**
     * The same one-shot used by [currentNowUtcMs] built as a full
     * [ClockFrame]: one disciplined-clock read, published alongside its
     * mono stamp and the current [clockRevision]. Practice uses this to
     * seed its first render during `configureTimer` so the initial frame
     * is the same atomic shape as every subsequent one from [nowFrame].
     */
    fun currentNowFrame(): ClockFrame {
        if (hasFastCollector()) {
            val cur = _nowFrame.value
            if (cur.rawUtcNs != 0L && cur.revision == clockRevision) return cur
        }
        // Read `clockRevision` BEFORE `model` so a concurrent model swap
        // (which writes `model` then bumps `clockRevision`) can never stamp
        // a new revision onto a pre-swap reading.
        val rev = clockRevision
        val readAt = monoNs()
        val raw = model.utcNs(readAt)
        val display = synchronized(oneShotGrid) { oneShotGrid.tick(raw, displayLeadMs, overlayFps) }
        return ClockFrame(display, raw, readAt, rev)
    }

    /**
     * Apply the manual-calibration lead in real time. Sanitised here so a
     * raw slider value can never push the lead out of the +/- 1 s contract.
     * The next tick (<=10 ms away) re-publishes with the new lead, so the
     * overlay/fullscreen surfaces shift immediately. Persistence is the
     * caller's job (the setup slider writes `ConfigStore.calibrationMs` on
     * release).
     */
    fun setCalibrationMs(ms: Long) {
        displayLeadMs = SessionTimeline.sanitizeCalibrationMs(ms)
        realign()
    }

    /** Current calibration lead in ms (for the setup screen to read back). */
    fun currentCalibrationMs(): Long = displayLeadMs

    /**
     * Apply the overlay render-rate cap in real time (a preset). The next
     * tick re-reads it, so the setup picker takes effect immediately.
     * Persistence is the caller's job (`ConfigStore.overlayFps`).
     */
    fun setOverlayFps(fps: Int) {
        overlayFps = SessionTimeline.sanitizeOverlayFps(fps)
        realign()
    }

    /**
     * Re-run the tick now instead of at its pending frame deadline: the
     * clock was re-disciplined (each sync round), the lead or rate changed,
     * or a surface resumed. The loop renders the frame "now" falls in and
     * re-arms from the fresh reading.
     */
    fun realign() {
        realignSignal.trySend(Unit)
        _anchors.value = _anchors.value + 1
    }

    /** Current overlay frame-rate cap (for the setup screen to read back). */
    fun currentOverlayFps(): Int = overlayFps

    fun currentStatus(): ClockStatus = _status.value

    /**
     * The engine's status now, not published: the setup chip re-reads it while
     * shown, as a round publishes once and its bound grows until the next one
     * (holdover, the drift bound).
     */
    fun readStatus(): ClockStatus = synchronized(engineLock) { engine.status(monoNs()) }

    private suspend fun tickLoop() {
        // Run the clock thread above default background priority so the
        // ~microsecond publish keeps pace with the main-thread render even
        // while sync saturates the CPU on a low-core device.
        // THREAD_PRIORITY_DISPLAY matches the role: this is the display clock.
        runCatching { Process.setThreadPriority(Process.THREAD_PRIORITY_DISPLAY) }
        // Same monotonic base as the disciplined clock, so the stamp taken
        // with each read is the instant that reading describes.
        // The tick's raw + mono + revision are captured into these slots
        // right before `ticker.step`; the `publish` lambda reads them when
        // the frame actually changes so [_nowFrame] and [_nowUtcMs] come
        // from the SAME disciplined-clock snapshot. Practice reads the
        // Frame and never re-reads [model] between `displayUtcMs` and
        // `rawUtcNs`, so a step between publish and collection cannot
        // split the pair.
        var tickRawUtcNs = 0L
        var tickReadAtMonoNs = 0L
        var tickRevision = 0L
        val ticker = GridTicker(
            monotonicNs = { monoNs() },
            publishSlow = { _setupNowUtcMs.value = it },
        ) { display ->
            _nowUtcMs.value = display
            _nowFrame.value = ClockFrame(display, tickRawUtcNs, tickReadAtMonoNs, tickRevision)
        }
        // A collector arriving on any flow re-ticks at once (the loop may
        // be sleeping towards the other flow's next frame, up to a second).
        scope.launch { collectorArrivals(_nowUtcMs, _nowFrame, _setupNowUtcMs).collect { realign() } }
        while (true) {
            // Park while nothing collects (no overlay, fullscreen, practice or
            // visible setup screen): zero wakeups instead of a 10-100 Hz loop
            // publishing into the void. Collectors resume it at once.
            if (!hasFastCollector() && _setupNowUtcMs.subscriptionCount.value == 0) {
                merge(
                    _nowUtcMs.subscriptionCount,
                    _nowFrame.subscriptionCount,
                    _setupNowUtcMs.subscriptionCount,
                ).first { it > 0 }
            }
            // One disciplined-clock read per tick feeds the frame choice,
            // the published value and the wait (one read keeps them
            // consistent; it takes no lock, the model is immutable).
            // The published value is the grid frame's own snapped instant,
            // not the wake instant: a late wake shows the same text as
            // every other device on this rate. The wait counts from readAt
            // (the reading's own instant), so any delay between that stamp
            // and the step comes off it. Read `clockRevision` BEFORE `model`
            // so a concurrent model swap (writes `model` then bumps revision)
            // can never stamp the new revision onto a pre-swap reading.
            val rev = clockRevision
            val readAt = monoNs()
            val rawUtcNs = model.utcNs(readAt)
            tickRawUtcNs = rawUtcNs
            tickReadAtMonoNs = readAt
            tickRevision = rev
            val delayMs = ticker.step(
                rawUtcNs,
                displayLeadMs,
                overlayFps,
                fast = hasFastCollector(),
                slow = _setupNowUtcMs.subscriptionCount.value > 0,
                readAtNs = readAt,
            )
            withTimeoutOrNull(delayMs) { realignSignal.receive() }
        }
    }

    /** One finished round, on the driver thread (engine lock not held). */
    private fun onRound(report: RoundReport) {
        val snapshot = synchronized(engineLock) {
            model = engine.clockModel()
            clockRevision += 1L
            if (report.persist) engine.snapshot(monoNs(), wallNs()) else null
        }
        _status.value = report.status
        val answered = synchronized(engineLock) { if (resyncAnswer.finished(report)) resyncAnswer.askedMono else null }
        if (answered != null) scope.launch {
            delay(OUTCOME_MS)
            synchronized(engineLock) { resyncAnswer.end(answered) }
        }
        realign()
        // The status carries the slew still to land (section 10.4); publish
        // the settled one when the slew ends instead of at the next round.
        val slewLeftMs = (model.slewEnd - monoNs()) / 1_000_000L
        if (slewLeftMs > 0) {
            scope.launch {
                delay(slewLeftMs + 1)
                val now = synchronized(engineLock) { engine.status(monoNs()) }
                // Only when no later round has published meanwhile.
                if (_status.value === report.status) _status.value = now
            }
        }
        // One line per round (every 15-60 s): enough to diagnose a field
        // report from logcat without any extra traffic or storage.
        Log.i(
            "NanahoSync",
            "round ${SyncNames.roundKind(report.kind)} ${SyncNames.family(report.family)} " +
                "${report.status.state} +/-%.1f ms accepted=${report.accepted} samples=${report.samples} offset=%.1f ms"
                    .format(Locale.ROOT, report.status.uncertaintyMs, report.status.lastOffsetMs),
        )
        if (snapshot != null) {
            // Non-fatal: the next persisting round writes again.
            persistCache?.let { persist -> runCatching { persist(snapshot) } }
        }
    }

    /**
     * Triggered by the setup screen's "Re-sync now" button. The core runs a
     * manual round now or right after the current one; [resync] says, once
     * that round has ended, whether it reached a server. False when a manual
     * round is already queued or running (taps cannot stack rounds).
     */
    fun requestImmediateResync(): Boolean {
        val asked = synchronized(engineLock) { resyncAnswer.ask(monoNs()) }
        driver.wake()
        return asked
    }
}
