package com.allbtimer.overlay

/**
 * Suppresses redundant `TextView.setText` calls on a live-timer surface.
 *
 * The shared clock republishes `nowUtcMs` up to 100 Hz, but
 * `TextView.setText` re-measures and invalidates the view even when the
 * string is byte-for-byte identical to what it already shows. A render
 * loop that pushes every emission unconditionally therefore burns a
 * measure/layout/draw pass per tick on a value that has not visibly
 * changed - the advanced-mode "SS" offset readouts, for instance, only
 * change once a second yet were re-set ~100x/sec.
 *
 * [OverlayService] already guards its renders with inline `lastTimerText`
 * / `lastOffsetTexts` comparisons (it seeds those fields from its live
 * show-ms / offsets buses, so it keeps the inline form). The fullscreen
 * surface has no such live buses, so it uses this small gate instead -
 * one per TextView - bringing both Android live-timer surfaces to the
 * same "only setText on a real change" discipline.
 *
 * File-level class with no Android dependencies, so it loads and is
 * unit-testable on the plain JVM (`./gradlew :app:testDebugUnitTest`)
 * without constructing any `SystemClock`-backed singletons.
 */
internal class TextChangeGate {
    private var last: String? = null

    /**
     * Returns true - and records [value] as the new baseline - only when
     * [value] differs from the last accepted value, i.e. a genuinely
     * visible change. The first call always returns true so the initial
     * render is never suppressed.
     */
    fun accept(value: String): Boolean {
        if (value == last) return false
        last = value
        return true
    }
}
