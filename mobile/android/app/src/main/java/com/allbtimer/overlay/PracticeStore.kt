package com.allbtimer.overlay

import android.content.Context
import android.content.SharedPreferences
import com.allbtimer.overlay.Customization.Rhythm as Rh
import com.allbtimer.overlay.PracticeStore.Round
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

/**
 * Battle-practice settings and the local history (on this device only:
 * nothing is sent anywhere). Its own prefs file, so the history never
 * loads with the overlay's prefs. Every read is defensive: a wrongly typed
 * or hand-edited value reads as the default.
 *
 * The target window is the team window of the rhythm config (shared with
 * every surface, `ConfigStore.rhythm`), not a practice copy.
 */
class PracticeStore(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("nanaho_practice", Context.MODE_PRIVATE)
    private val config = ConfigStore(context.applicationContext)
    private val records = recordsFor(prefs)

    private fun int(key: String, def: Int): Int = (runCatching { prefs.all[key] }.getOrNull() as? Int) ?: def
    private fun bool(key: String, def: Boolean): Boolean = (runCatching { prefs.all[key] }.getOrNull() as? Boolean) ?: def

    /** Round length in minutes: one of [LENGTHS] (the core allows 1-15). */
    var minutes: Int
        get() = int(KEY_MINUTES, DEFAULT_MINUTES).takeIf { it in LENGTHS } ?: DEFAULT_MINUTES
        set(value) = prefs.edit().putInt(KEY_MINUTES, if (value in LENGTHS) value else DEFAULT_MINUTES).apply()

    /** Battle effects level (core: 0 off, 1 light, 2 medium, 3 real). */
    var effects: Int
        get() = int(KEY_EFFECTS, Practice.DISTRACTION_DEFAULT).takeIf { it in 0..3 } ?: Practice.DISTRACTION_DEFAULT
        set(value) = prefs.edit().putInt(KEY_EFFECTS, value.takeIf { it in 0..3 } ?: Practice.DISTRACTION_DEFAULT).apply()

    /** Whole-row rest after each card use (always 4 s; off = never). */
    var cooldown: Boolean
        get() = bool(KEY_COOLDOWN, true)
        set(value) = prefs.edit().putBoolean(KEY_COOLDOWN, value).apply()

    /** In-app reduced motion; null follows the system setting. */
    var reducedMotion: Boolean?
        get() = runCatching { prefs.all[KEY_REDUCED] }.getOrNull() as? Boolean
        set(value) {
            if (value == null) prefs.edit().remove(KEY_REDUCED).apply() else prefs.edit().putBoolean(KEY_REDUCED, value).apply()
        }

    /** The "How it works" introduction has been seen (or skipped) once. */
    var introSeen: Boolean
        get() = bool(KEY_INTRO_SEEN, false)
        set(value) = prefs.edit().putBoolean(KEY_INTRO_SEEN, value).apply()

    /** Team window: `(startCs, endCs, widthMs)` from the shared rhythm config. */
    fun window(): Triple<Int, Int, Int> {
        val rhythm = config.rhythm
        val w = Rh.windowGeometry(
            rhythm[Rh.CFG_WINDOW_START_CS],
            rhythm[Rh.CFG_WINDOW_END_CS],
        )
        return Triple(w.startCs, w.endCs, w.widthMs)
    }

    /** Sets the team window `:startCs` to `:endCs` (the core keeps 30-990 ms wide, else `:90-:80`). */
    fun setWindow(startCs: Int, endCs: Int) {
        val changes = mapOf(Rh.CFG_WINDOW_START_CS to startCs, Rh.CFG_WINDOW_END_CS to endCs)
        OverlayRhythmBus.save(config, Rh.with(config.rhythm, changes))
    }

    fun setHighway(approachMs: Int) {
        val rhythm = config.rhythm
        val changes = mapOf(
            Rh.CFG_AIDS to (rhythm[Rh.CFG_AIDS] or Rh.AID_HIGHWAY),
            Rh.CFG_HIGHWAY_APPROACH_MS to approachMs,
        )
        OverlayRhythmBus.save(config, Rh.with(rhythm, changes))
    }

    // ------------------------------------------------------------ history

    /** One finished round: when, the round's settings and the core's 21 report slots. */
    data class Round(
        val atMs: Long,
        val minutes: Int,
        val effects: Int,
        val cooldown: Boolean,
        val windowStartCs: Int,
        val windowEndCs: Int,
        val calibrationMs: Long,
        val report: LongArray,
    ) {
        val score: Long get() = report[Practice.RP_SCORE]
        val calls: Long get() = report[Practice.RP_CALLS]
        val hits: Long get() = report[Practice.RP_HITS]
        // Timed taps (within +-250 ms, spec 14.5): expired calls and far-off taps are
        // judged but have no timing figures.
        val taps: Long get() = report[Practice.RP_TAPS]
        // Judged taps more than 250 ms off (the core's count; a row stored before 2.0.0
        // reads 0 and keeps its stored mean and spread).
        val farOff: Long get() = Practice.farOff(report)

        fun recommendations(rhythm: IntArray): List<LongArray> = Practice.recommend(
            report, calibrationMs,
            highwayOn = rhythm[Rh.CFG_AIDS] and Rh.AID_HIGHWAY != 0,
            highwayApproachMs = rhythm[Rh.CFG_HIGHWAY_APPROACH_MS].toLong(),
            distraction = effects,
        )
    }

    internal val rounds: StateFlow<List<Round>> get() = records.rounds

    fun history(): List<Round> = rounds.value

    internal fun admit(round: Round): StateFlow<Boolean> = records.add(round)

    fun add(round: Round): Boolean = admit(round).value

    fun clearHistory() = records.clear()

    companion object {
        val LENGTHS = listOf(2, 3, 5)
        const val DEFAULT_MINUTES = 3
        const val HISTORY_MAX = 200

        /** Window presets, `startCs to endCs`: the first four core presets (100, 100, 100, 150 ms). */
        val WINDOW_PRESETS = Rh.WINDOW_PRESETS.take(4)

        private const val KEY_MINUTES = "minutes"
        private const val KEY_EFFECTS = "effects"
        private const val KEY_COOLDOWN = "cooldown"
        private const val KEY_REDUCED = "reducedMotion"
        private const val KEY_INTRO_SEEN = "introSeen"
        private var writer: PracticeHistory? = null

        @Synchronized
        private fun recordsFor(prefs: SharedPreferences): PracticeHistory =
            writer?.takeIf { it.prefs === prefs } ?: PracticeHistory(prefs).also { writer = it }

        /** Personal best: the top three scores of each round length. */
        fun best(history: List<Round>, minutes: Int): List<Round> =
            history.filter { it.minutes == minutes }.sortedByDescending { it.score }.take(3)
    }
}

/**
 * One writer for all Activities. Admission only journals the small fixed-width record.
 * Loading, merging and serializing the 200-row JSON history never hold up a round.
 */
internal class PracticeHistory(val prefs: SharedPreferences, dispatcher: CoroutineDispatcher = Dispatchers.IO) {
    private val scope = CoroutineScope(dispatcher)
    private val cache = MutableStateFlow<List<Round>>(emptyList())
    val rounds: StateFlow<List<Round>> get() = cache
    private class Admission(val round: Round, val best: MutableStateFlow<Boolean>)

    private val loading = ArrayList<Admission>()
    private var cold = true
    private var writing = true
    private var version = 0L
    private var sequence = 0L
    private val pending = mutableSetOf<String>()

    init {
        // Snapshot the journal and its base together, before any new admission.
        val seed = prefs.all
        val ids = seed.keys.filter { it.startsWith(PENDING) }.sortedBy { it.removePrefix(PENDING).toLongOrNull() }
        sequence = ids.lastOrNull()?.removePrefix(PENDING)?.toLongOrNull() ?: 0L
        pending.addAll(ids)
        val cleared = seed[CLEAR] == true
        cold = (!cleared && seed[HISTORY] is String) || ids.isNotEmpty()
        if (cold || cleared) {
            scope.launch {
                val base = if (cleared) emptyList() else decode(seed[HISTORY] as? String)
                val recovered = ids.mapNotNull { unpack(seed[it] as? String) }
                synchronized(this@PracticeHistory) {
                    if (cold) {
                        var prior = (base + recovered).takeLast(PracticeStore.HISTORY_MAX)
                        for (entry in loading) {
                            entry.best.value = beat(prior, entry.round)
                            prior = append(prior, entry.round)
                        }
                        loading.clear()
                        cache.value = prior
                        cold = false
                    }
                    if (version == 0L && ids.isEmpty() && !cleared) {
                        writing = false
                        return@launch
                    }
                }
                drain()
            }
        } else {
            writing = false
        }
    }

    @Synchronized
    fun add(value: Round): StateFlow<Boolean> {
        if (value.calls <= 0) return MutableStateFlow(false)
        val round = value.copy(report = value.report.copyOf())
        val before = cache.value
        val best = MutableStateFlow(!cold && beat(before, round))
        if (cold) loading.add(Admission(round, best))
        val key = PENDING + ++sequence
        pending.add(key)
        prefs.edit().putString(key, pack(round)).apply()
        cache.value = append(before, round)
        schedule()
        return best
    }

    @Synchronized
    fun clear() {
        cold = false
        loading.clear()
        cache.value = emptyList()
        // A process exit before the queued clear must not resurrect the old base.
        val edit = prefs.edit().putBoolean(CLEAR, true)
        for (key in pending) edit.remove(key)
        pending.clear()
        edit.apply()
        schedule()
    }

    private fun schedule() {
        version++
        if (writing) return
        writing = true
        scope.launch { drain() }
    }

    private fun drain() {
        while (true) {
            val rows: List<Round>
            val revision: Long
            synchronized(this) {
                rows = cache.value
                revision = version
            }
            val json = if (rows.isEmpty()) null else encode(rows)
            synchronized(this) {
                if (version == revision) {
                    // Atomically advance the base and acknowledge exactly its journal entries.
                    val edit = prefs.edit().putString(HISTORY, json).remove(CLEAR)
                    for (key in pending) edit.remove(key)
                    edit.apply()
                    pending.clear()
                    writing = false
                    return
                }
            }
        }
    }

    private fun beat(rows: List<Round>, round: Round): Boolean {
        val prior = rows.asSequence().filter { it.minutes == round.minutes }.maxOfOrNull { it.score } ?: return false
        return round.score > prior
    }

    private fun append(rows: List<Round>, round: Round) = rows.takeLast(PracticeStore.HISTORY_MAX - 1) + round

    private fun pack(r: Round): String = with(r) {
        "$atMs,$minutes,$effects,$cooldown,$windowStartCs,$windowEndCs,$calibrationMs," + report.joinToString(",")
    }

    private fun unpack(raw: String?): Round? = runCatching {
        val v = raw?.split(',') ?: return null
        if (v.size != 7 + Practice.REPORT_LEN) return null
        Round(
            v[0].toLong(), v[1].toInt(), v[2].toInt(), v[3].toBooleanStrict(), v[4].toInt(), v[5].toInt(),
            v[6].toLong(), LongArray(Practice.REPORT_LEN) { v[7 + it].toLong() },
        ).takeIf { it.calls > 0 }
    }.getOrNull()

    private fun decode(raw: String?): List<Round> {
        if (raw == null) return emptyList()
        val arr = runCatching { JSONArray(raw) }.getOrNull() ?: return emptyList()
        val out = ArrayList<Round>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val r = o.optJSONArray("r") ?: continue
            if (r.length() != Practice.REPORT_LEN) continue
            out += Round(
                atMs = o.optLong("at"),
                minutes = o.optInt("min", PracticeStore.DEFAULT_MINUTES),
                effects = o.optInt("fx", Practice.DISTRACTION_DEFAULT),
                cooldown = o.optBoolean("cd", true),
                windowStartCs = o.optInt("ws", 90),
                windowEndCs = o.optInt("we", 80),
                calibrationMs = o.optLong("cal"),
                report = LongArray(Practice.REPORT_LEN) { r.optLong(it) },
            )
        }
        return out
    }

    private fun encode(all: List<Round>): String {
        val arr = JSONArray()
        for (r in all) {
            arr.put(
                JSONObject()
                    .put("at", r.atMs).put("min", r.minutes).put("fx", r.effects).put("cd", r.cooldown)
                    .put("ws", r.windowStartCs).put("we", r.windowEndCs).put("cal", r.calibrationMs)
                    .put("r", JSONArray().apply { r.report.forEach { put(it) } }),
            )
        }
        return arr.toString()
    }

    private companion object {
        const val HISTORY = "history"
        const val PENDING = "history.pending."
        const val CLEAR = "history.clear"
    }
}
