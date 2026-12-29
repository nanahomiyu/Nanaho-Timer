package com.allbtimer.overlay

/**
 * A scripted player for a practice round (debug builds: `DemoBot` in
 * `src/debug`; `practiceDemoFor` returns null in release, so no player
 * class ships). Hooks only; the round itself is the normal one.
 */
internal interface PracticeDemo {
    /** A call whose window centre is at elapsed [centre]. */
    fun onCall(centre: Long)

    /** The round stands still ([still]) or goes on: what is scheduled waits with it. */
    fun hold(still: Boolean)

    /** Drop anything scheduled (the round ended or the activity is going away). */
    fun cancel()
}
