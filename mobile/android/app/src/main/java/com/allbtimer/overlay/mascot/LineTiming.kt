package com.allbtimer.overlay.mascot

/*
 * Line timing follows `packages/shared/src/mascot/session.ts`.
 *
 *  - [FigureActor.open] accepts taps only outside intro and end clips.
 *  - Idle line: after IDLE_LINE_MS with no interaction at all (a touch, a scroll, the keyboard
 *    up) and no line of hers, she says a line on her own, picked as a tap on her body picks
 *    it. Never while the guide runs.
 */
object LineTiming {
    const val IDLE_LINE_MS = 30_000.0

    /** When her idle line is due: IDLE_LINE_MS after the later of the last interaction and the end of her last line. */
    fun idleLineAt(lastInteraction: Double, lastLineEnd: Double): Double = maxOf(lastInteraction, lastLineEnd) + IDLE_LINE_MS
}
