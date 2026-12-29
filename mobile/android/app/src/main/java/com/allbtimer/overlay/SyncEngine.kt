package com.allbtimer.overlay

import androidx.compose.runtime.Immutable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Kotlin side of the shared core's sync engine (docs/core-contracts.md
 * section 10, JNI `core/bindings/jni/src/sync.rs`). Every sync rule lives in
 * the core: NTP codec, sample filter, disciplined clock, pools, round kinds,
 * courtesy limits, Kiss-o'-Death backoff, cadence and the warm-cache rules.
 * The host ([SyncDriver]) only does DNS, UDP with timestamps, clock readings,
 * persistence and lifecycle.
 *
 * Not thread-safe: one owner serialises every call (the driver, under
 * [SharedRemoteClock]'s engine lock). The out arrays are allocated once and
 * the results are enum constants, so the per-packet calls ([poll],
 * [onReply], [onNoReply]) allocate nothing.
 */
class SyncEngine(mono: Long, wall: Long, detected: Int, forced: Int) : AutoCloseable {
    private var handle: Long = NanahoCore.syncEngineNew(mono, wall, detected, forced)
    private val pollOut = LongArray(NanahoCore.SYNC_POLL_WORDS)
    private val words = LongArray(NanahoCore.SYNC_REPORT_WORDS)

    init {
        check(handle != 0L) { "nanaho_core sync engine allocation failed" }
    }

    /** Host id of the last [poll] that returned [PollAction.SEND]. */
    val sendHost: Int get() = pollOut[0].toInt()
    /** Token of the last [PollAction.SEND]; reported back with [onReply] / [onNoReply]. */
    val sendToken: Int get() = pollOut[1].toInt()
    val sendTimeoutMs: Int get() = pollOut[2].toInt()
    /** Monotonic deadline of the last [PollAction.WAIT]. */
    val waitUntil: Long get() = pollOut[0]

    /** What the engine wants at monotonic [now]; a send or a wait leaves its values in the fields above. */
    fun poll(now: Long): PollAction = PollAction.entries[NanahoCore.syncEnginePoll(handle, now, pollOut)]

    fun onReply(
        token: Int,
        bytes: ByteArray,
        len: Int,
        t1Wall: Long,
        t1Mono: Long,
        t4Wall: Long,
        t4Mono: Long,
    ): ReplyOutcome =
        ReplyOutcome.entries[NanahoCore.syncEngineOnReply(handle, token, bytes, len, t1Wall, t1Mono, t4Wall, t4Mono)]

    fun onNoReply(token: Int) = NanahoCore.syncEngineOnNoReply(handle, token)

    /**
     * A detected suspend (spec 10.1), noticed at monotonic [atMono]: true when
     * it counted (HOLDOVER + one recovery round at once). The round in flight
     * is dropped and any reply to a request sent before [atMono] is refused.
     */
    fun onResume(sleptNs: Long, monoCounted: Boolean, atMono: Long): Boolean =
        NanahoCore.syncEngineOnResume(handle, sleptNs, monoCounted, atMono)

    /** Warm start (section 10.8); false when the core finds the cache unusable. */
    fun seed(cache: OffsetCache, mono: Long, wall: Long): Boolean = NanahoCore.syncEngineSeed(
        handle, cache.offsetMs, cache.uncertaintyMs, cache.driftPpm, cache.wallclockAtSaveUtcMs, mono, wall,
    )

    fun setDetected(family: Int) = NanahoCore.syncEngineSetDetected(handle, family)

    fun setRegion(detected: Int, forced: Int) = NanahoCore.syncEngineSetRegion(handle, detected, forced)

    fun requestResync() = NanahoCore.syncEngineRequestResync(handle)

    fun manualBusy(): Boolean = NanahoCore.syncEngineManualBusy(handle)

    /** The render model (copy it out after a seed and after each [DONE]). */
    fun clockModel(): ClockModel {
        check(NanahoCore.syncEngineClock(handle, words)) { "sync engine closed" }
        return ClockModel(words[0], words[1], Double.fromBits(words[2]), words[3], words[4], words[5])
    }

    fun status(mono: Long, acceptedServerCount: Int = 0): ClockStatus {
        check(NanahoCore.syncEngineStatus(handle, mono, words)) { "sync engine closed" }
        return statusOf(words, 0, acceptedServerCount)
    }

    /** The report of the last finished round, or null before the first. */
    fun lastReport(): RoundReport? {
        if (!NanahoCore.syncEngineLastReport(handle, words)) return null
        return RoundReport(
            kind = words[0].toInt(),
            family = words[1].toInt(),
            accepted = words[2].toInt(),
            keptMask = words[3].toInt(),
            samples = words[4].toInt(),
            persist = words[5] != 0L,
            endedMono = words[6],
            status = statusOf(words, 7, words[2].toInt()),
            manualWaits = manualBusy(),
        )
    }

    /** Warm-start values to persist, or null while unsynced. */
    fun snapshot(mono: Long, wall: Long): OffsetCache? {
        if (!NanahoCore.syncEngineSnapshot(handle, mono, wall, words)) return null
        return OffsetCache(Double.fromBits(words[0]), Double.fromBits(words[1]), Double.fromBits(words[2]), words[3])
    }

    override fun close() {
        val h = handle
        handle = 0L
        if (h != 0L) NanahoCore.syncEngineFree(h)
    }

    companion object {
        internal fun statusOf(w: LongArray, at: Int, acceptedServerCount: Int): ClockStatus = ClockStatus(
            state = SyncState.entries.getOrElse(w[at].toInt()) { SyncState.UNSYNCED },
            uncertaintyMs = Double.fromBits(w[at + 1]),
            networkBoundMs = Double.fromBits(w[at + 2]),
            driftBoundMs = Double.fromBits(w[at + 3]),
            driftPpm = Double.fromBits(w[at + 4]),
            lastGoodSyncAgeMs = Double.fromBits(w[at + 5]),
            lastOffsetMs = Double.fromBits(w[at + 6]),
            acceptedServerCount = acceptedServerCount,
        )
    }
}

/** The user's Re-sync: none lately, under way, or its outcome. */
enum class Resync { NONE, ASKED, DONE, FAILED }

/**
 * The user's Re-sync, from the request to the end of its outcome: that of the
 * round it asked for, never of another round or of a status published in
 * between. It belongs to the clock, so a screen drawn anew finds it as it
 * was. Calls hold the engine lock.
 */
internal class ResyncAnswer(private val engine: SyncEngine) {
    private val _state = MutableStateFlow(Resync.NONE)
    val state: StateFlow<Resync> = _state.asStateFlow()
    /** The request's instant, which also names it ([end]). */
    var askedMono = 0L
        private set

    /** Asks for a manual round; false while one is queued or running, or a request waits for its answer. */
    fun ask(mono: Long): Boolean {
        if (_state.value == Resync.ASKED || engine.manualBusy()) return false
        engine.requestResync()
        askedMono = mono
        _state.value = Resync.ASKED
        return true
    }

    /**
     * A finished round; true when it is the answer. A round in flight at the
     * request ends first and leaves the manual one queued ([RoundReport.manualWaits]:
     * both may end before the first is told); a request made
     * before the first round is served by the cold round, which leaves none.
     * The next round ends an outcome: a failure only when it reached a server.
     */
    fun finished(report: RoundReport): Boolean {
        val reached = report.accepted > 0
        when (_state.value) {
            Resync.ASKED -> {
                if (report.endedMono <= askedMono || (report.kind != MANUAL && report.manualWaits)) return false
                _state.value = if (reached) Resync.DONE else Resync.FAILED
                return true
            }
            Resync.DONE -> _state.value = Resync.NONE
            Resync.FAILED -> if (reached) _state.value = Resync.NONE
            Resync.NONE -> Unit
        }
        return false
    }

    /** The outcome is old, or HOLDOVER made it so. A request still waiting stays. */
    fun end(asked: Long = askedMono) {
        if (asked == askedMono && _state.value != Resync.ASKED) _state.value = Resync.NONE
    }

    private companion object {
        val MANUAL = (0..5).first { SyncNames.roundKind(it) == "manual" }
    }
}

/**
 * The disciplined clock's render model (core `ClockModel`): immutable, so the
 * tick thread reads a published reference without a lock and never sees a
 * torn utcRef / monoRef pair. [utcNs] is one primitive JNI call.
 */
class ClockModel(
    val utcRef: Long,
    val monoRef: Long,
    val driftPpm: Double,
    val slewStart: Long,
    val slewEnd: Long,
    val slewTotal: Long,
) {
    fun utcNs(mono: Long): Long =
        NanahoCore.clockUtcNs(utcRef, monoRef, driftPpm, slewStart, slewEnd, slewTotal, mono)
}

/** The engine's next step (core `Action`, in its code order). */
enum class PollAction { SEND, DONE, WAIT }

/** What a reply did (core `ReplyOutcome`, in its code order). */
enum class ReplyOutcome { SAMPLE, KOD, REJECTED, TOO_SLOW, IGNORED }

/**
 * Sync state (core `SyncState`, docs/core-contracts.md 10.4, in its code
 * order; [SyncNames] checks the order against the core's names at load).
 */
enum class SyncState {
    UNSYNCED,
    HOLDOVER,
    GREEN,
    YELLOW,
    RED,
    ;

    /** No lock to show: never synced, or holding over (stale or after a suspend). */
    val void: Boolean get() = this == UNSYNCED || this == HOLDOVER
}

/** Result of one sync round (core `RoundReport`). */
data class RoundReport(
    val kind: Int,
    val family: Int,
    val accepted: Int,
    val keptMask: Int,
    val samples: Int,
    val persist: Boolean,
    val endedMono: Long,
    val status: ClockStatus,
    /** A manual round was queued as this one ended, so it is not the answer to a request. */
    val manualWaits: Boolean,
)

/** Sync status shown on the setup screen (core `Status`). */
@Immutable
data class ClockStatus(
    val state: SyncState,
    val uncertaintyMs: Double,
    val networkBoundMs: Double,
    val driftBoundMs: Double,
    val driftPpm: Double,
    val lastGoodSyncAgeMs: Double,
    val lastOffsetMs: Double,
    /** Servers the last round kept (0 outside a round report). */
    val acceptedServerCount: Int = 0,
)

/**
 * Warm-start cache record (core `WarmCache`, section 10.8): the disciplined
 * clock minus the wall clock at save time, its uncertainty and drift, and the
 * wall-clock save instant. Validation, freshness and the seed bound are core
 * rules ([SyncEngine.seed]); [ConfigStore] only stores the four numbers.
 */
data class OffsetCache(
    val offsetMs: Double,
    val uncertaintyMs: Double,
    val driftPpm: Double,
    val wallclockAtSaveUtcMs: Long,
)

/** Names of core codes (hosts, families, states), read from the core once. */
object SyncNames {
    private fun name(kind: Int, code: Int): String {
        val buf = ByteArray(32)
        val n = NanahoCore.syncName(kind, code, buf)
        return if (n > 0) String(buf, 0, n, Charsets.US_ASCII) else ""
    }

    /** DNS name per host id. */
    val hosts: Array<String> = Array(NanahoCore.syncHostCount()) { name(NanahoCore.NAME_HOST, it) }
    private val families: Array<String> = Array(10) { name(NanahoCore.NAME_FAMILY, it) }

    init {
        val core = List(SyncState.entries.size) { name(NanahoCore.NAME_STATE, it) }
        check(core == SyncState.entries.map { it.name }) { "nanaho_core sync state order: $core" }
    }

    /** Family name (`auto`, `cloudflare-ntp`, `cn`, ...) of a family code. */
    fun family(code: Int): String = families.getOrElse(code) { "auto" }

    fun reject(code: Int): String = name(NanahoCore.NAME_REJECT, code)

    fun roundKind(code: Int): String = name(NanahoCore.NAME_ROUND_KIND, code)
}
