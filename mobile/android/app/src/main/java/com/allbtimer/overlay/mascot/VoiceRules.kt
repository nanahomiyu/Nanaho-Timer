package com.allbtimer.overlay.mascot

/*
 * Her voice beyond taps, the desktop's
 * ui/src/mascot/voiceRules.ts: the cue that voices a line's opening, her
 * arrival greeting by the hour, the battle call at a real battle moment and the
 * one gate every battle call passes.
 */

/** The clip that voices [utter] (rule kind "cue"), or null. */
fun cueClipFor(clips: Map<String, ClipMeta>, utter: String?): String? {
    if (utter.isNullOrEmpty()) return null
    return clips.entries.filter { (it.value.rule as? LineRule.Cue)?.utter == utter }.map { it.key }.minOrNull()
}

/**
 * Once a session on arrival, by local [hour]. The manifest's greeting windows
 * cover the whole day (06-11, 11-17, 17-23, 23-06) independently of tap rows.
 */
fun greetingFor(clips: Map<String, ClipMeta>, hour: Int): String? =
    clips.entries.filter { e ->
        val r = e.value.rule as? LineRule.Greet ?: return@filter false
        inHours(hour, r.from, r.to)
    }.map { it.key }.minOrNull()

/** The take of the call for [moment] that [seed] picks (the round's seed in practice, the day number on the setup screen). */
fun callFor(clips: Map<String, ClipMeta>, moment: String, seed: Long): String? {
    val takes = clips.entries.filter { (it.value.rule as? LineRule.Call)?.moment == moment }.map { it.key }.sorted()
    if (takes.isEmpty()) return null
    return takes[Math.floorMod(seed, takes.size.toLong()).toInt()]
}

/** Days since 1970-01-01 of a local date (the setup screen's call seed). */
fun localDayNumber(year: Int, month: Int, day: Int): Long = java.time.LocalDate.of(year, month, day).toEpochDay()

/** Only a round's start has a matching voice cue in `voiceRules.ts`. */
enum class PracticeEvent(val key: String, val moment: String?) {
    ROUND_START("roundStart", CALL_START),
    CALL("call", null),
    JUDGED("judged", null),
    EXPIRED("expired", null),
    STRAY("stray", null),
    FINISHED("finished", null),
}

/** The team match's start call (rule kind "call", moment "start"). */
const val CALL_START = "start"

/** The real battle timeline's phase (the core timer model). */
enum class RealPhase { WAITING, PREP, BATTLE, DONE }

/**
 * voiceRules.ts callAllowed: a battle call plays only in the foreground, with
 * her voice on, the device not silenced, and never while a surface shows the
 * real battle timer during the real battle (prep or battle).
 */
fun callAllowed(foreground: Boolean, voice: Boolean, silenced: Boolean, realSurface: Boolean, realPhase: RealPhase): Boolean {
    val realBattle = realSurface && (realPhase == RealPhase.PREP || realPhase == RealPhase.BATTLE)
    return foreground && voice && !silenced && !realBattle
}
