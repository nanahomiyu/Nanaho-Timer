package com.allbtimer.overlay.wizard

import androidx.compose.runtime.Immutable

/*
 * The first-run setup wizard, its pure half (no Compose, no Android): the
 * desktop / browser wizardModel.ts line for line, plus the stored-state rule
 * of the desktop's settings.rs and the guide's no-repeat cue rule.
 *
 * Who sees it: a stored `wizardSeen` of "" opens it on launch (a new user, or
 * the first 2.0.0 launch on a 1.2.x config; `wizardUpgrade` is decided once,
 * from the raw stored keys, before any newer write: ConfigStore). Finishing,
 * skipping or closing it stores WIZARD_VERSION, so it never opens on its own
 * again; the setup screen re-opens it on request (always the full walk).
 *
 * Every step writes through the setup screen's own setters (SetupState); the
 * wizard keeps no settings of its own.
 */

const val WIZARD_VERSION = "2.0.0"

enum class WizardStep(val id: String) {
    WELCOME("welcome"),
    WHATSNEW("whatsnew"),
    BATTLE("battle"),
    SYNC("sync"),
    SURFACE("surface"),
    LOOK("look"),
    OFFSETS("offsets"),
    RHYTHM("rhythm"),
    DONE("done"),
}

enum class WizardFlow { NEW, UPGRADE }

/** What the host offers: a floating window (desktop), the browser's in-page box, or the phones' choice of surfaces. */
enum class WizardSurface { DESKTOP, WEB, NATIVE }

@Immutable
data class WizardHost(val surface: WizardSurface, val practice: Boolean) {
    companion object {
        /** Android: overlay or fullscreen, battle practice ships. */
        val ANDROID = WizardHost(WizardSurface.NATIVE, practice = true)
    }
}

enum class WhatsNewItem(val key: String) { FPS("fps"), OFFSETS("offsets"), LOOK("look"), RHYTHM("rhythm"), PRACTICE("practice") }

enum class WizardAction { NEXT, BACK }

data class WizardState(val flow: WizardFlow, val index: Int)

object WizardModel {
    private val NEW_STEPS = listOf(
        WizardStep.WELCOME, WizardStep.BATTLE, WizardStep.SYNC, WizardStep.SURFACE,
        WizardStep.LOOK, WizardStep.OFFSETS, WizardStep.RHYTHM, WizardStep.DONE,
    )
    private val UPGRADE_STEPS = listOf(WizardStep.WHATSNEW, WizardStep.LOOK, WizardStep.RHYTHM, WizardStep.DONE)
    private val OFFERS_START = Regex("^([^.!。！]+[.!。！]\\s*)[^.!。！]+[.!。！]\\s*(?=\\S)")
    private val VERSION = Regex("\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}")

    /** New users walk every step; upgraders get what's new, the two new things worth trying and the end. */
    fun steps(flow: WizardFlow): List<WizardStep> = if (flow == WizardFlow.UPGRADE) UPGRADE_STEPS else NEW_STEPS

    fun whatsNewItems(host: WizardHost): List<WhatsNewItem> {
        val items = mutableListOf(WhatsNewItem.FPS, WhatsNewItem.OFFSETS, WhatsNewItem.LOOK, WhatsNewItem.RHYTHM)
        if (host.practice) items += WhatsNewItem.PRACTICE
        return items
    }

    /** Opens on launch: no finished version stored yet. An absent value never opens it. */
    fun due(seen: String?): Boolean = seen == ""

    /** One move; null = the wizard ends (Next on the last step). Back on the first step stays put; a stale index is clamped. */
    fun move(s: WizardState, action: WizardAction): WizardState? {
        val last = steps(s.flow).size - 1
        val index = s.index.coerceIn(0, last)
        if (action == WizardAction.BACK) return s.copy(index = maxOf(0, index - 1))
        return if (index >= last) null else s.copy(index = index + 1)
    }

    fun stepAt(s: WizardState): WizardStep {
        val steps = steps(s.flow)
        return steps[s.index.coerceIn(0, steps.size - 1)]
    }

    /** Each step's line, by i18n key: the guide shows its text, her staging reads its record. */
    fun lineKey(step: WizardStep, host: WizardHost, flow: WizardFlow): String = when (step) {
        WizardStep.WHATSNEW -> "wizard_new_line"
        WizardStep.SURFACE -> when (host.surface) {
            WizardSurface.DESKTOP -> "wizard_surface_line"
            WizardSurface.WEB -> "wizard_surface_line_web"
            WizardSurface.NATIVE -> "wizard_surface_line_native"
        }
        WizardStep.DONE -> when {
            flow == WizardFlow.UPGRADE -> "wizard_done_line_upgrade"
            host.surface == WizardSurface.NATIVE -> "wizard_done_line_native"
            else -> "wizard_done_line"
        }
        else -> "wizard_${step.id}_line"
    }

    /**
     * The last page's line while the timer already runs: without its second sentence, which
     * offers to start it (the same place in every language; wizardModel.ts lineWithoutStart).
     */
    fun lineWithoutStart(line: String): String = OFFERS_START.replace(line, "$1")

    /** A stored version like "2.0.0", else "" (never finished). */
    fun sanitizeSeen(value: Any?): String = if (value is String && VERSION.matches(value)) value else ""

    /**
     * Decide (seen, upgrade) before writing new keys so a 1.2.x install remains
     * recognisable. Honour stored wizard state first. Otherwise, only nonempty
     * settings containing exclusively [legacyKeys] count as an upgrade.
     */
    fun decide(stored: Map<String, *>, seenKey: String, upgradeKey: String, legacyKeys: Set<String>): Pair<String, Boolean> {
        if (seenKey in stored) return sanitizeSeen(stored[seenKey]) to (stored[upgradeKey] == true)
        if (stored.isEmpty()) return "" to false
        return "" to stored.keys.all { it in legacyKeys }
    }
}

/** One opening of the wizard: where it stands, its guide run (her stage stages each step once per run) and whether the user asked for it. */
@Immutable
data class WizardSession(val state: WizardState, val run: Int, val manual: Boolean) {
    companion object {
        private var runs = 0

        /** A new run number (process-wide: a reopened wizard stages its first step again). */
        fun nextRun(): Int = ++runs
    }
}
