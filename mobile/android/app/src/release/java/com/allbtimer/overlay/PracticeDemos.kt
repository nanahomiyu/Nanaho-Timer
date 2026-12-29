@file:JvmName("PracticeDemos")

package com.allbtimer.overlay

/** Release builds have no demo player: the `demo` extra is ignored (the bot lives in `src/debug`). */
@Suppress("UNUSED_PARAMETER")
internal fun practiceDemoFor(activity: PracticeActivity): PracticeDemo? = null
